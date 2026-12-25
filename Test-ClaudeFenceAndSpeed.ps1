# Isolated regression suite for v1.12.0 security fence, Win32 TCP/NIC speedups, and deduplicated payload helpers.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Cleanup.psm1') -Force
$checks=[Collections.Generic.List[string]]::new()
function Require([bool]$Ok,[string]$Name){if(-not $Ok){throw ('Fence/speed regression failed: '+$Name)};$checks.Add($Name)}

$scratch=Join-Path ([IO.Path]::GetTempPath()) ('ClaudeFenceSpeed-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $scratch,(Join-Path $scratch 'app\resources')
try {
    # 1. Process-level environment hardening: TZ / LANG / proxy invariants while preserving Remote Control flags
    $prevNonEssential=[Environment]::GetEnvironmentVariable('CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC','Process')
    $prevTelemetry=[Environment]::GetEnvironmentVariable('DISABLE_TELEMETRY','Process')
    try {
        [Environment]::SetEnvironmentVariable('CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC','1','Process')
        [Environment]::SetEnvironmentVariable('DISABLE_TELEMETRY','1','Process')
        $state=[pscustomobject]@{ConfigDir='C:\fixture\cfg';ProxyUrl='http://127.0.0.1:10818'}
        $envMap=New-GuardDesktopEnvironment $state
    } finally {
        [Environment]::SetEnvironmentVariable('CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC',$prevNonEssential,'Process')
        [Environment]::SetEnvironmentVariable('DISABLE_TELEMETRY',$prevTelemetry,'Process')
    }
    Require ($envMap['HTTP_PROXY'] -eq 'http://127.0.0.1:10818' -and $envMap['HTTPS_PROXY'] -eq 'http://127.0.0.1:10818' -and $envMap['ALL_PROXY'] -eq 'http://127.0.0.1:10818') 'desktop-env-retains-fixed-proxy'
    Require ($envMap['DISABLE_AUTOUPDATER'] -eq '1' -and $envMap['DISABLE_ERROR_REPORTING'] -eq '1' -and $envMap['NODE_TLS_REJECT_UNAUTHORIZED'] -eq '1') 'desktop-env-retains-autoupdater-error-reporting-and-tls-guards'
    Require (($null -eq $envMap['CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC']) -and ($null -eq $envMap['DISABLE_TELEMETRY'])) 'desktop-env-clears-remote-control-blocking-flags'
    Require ($envMap['LANG'] -eq 'en_US.UTF-8' -and -not [string]::IsNullOrWhiteSpace($envMap['TZ']) -and $envMap['TZ'] -ne 'Asia/Shanghai') 'desktop-env-sets-non-cn-locale-and-timezone'
    Require ((Get-GuardTimezoneForCountry 'US') -eq 'America/Los_Angeles' -and (Get-GuardTimezoneForCountry 'JP') -eq 'Asia/Tokyo' -and (Get-GuardTimezoneForCountry 'GB') -eq 'Europe/London') 'country-timezone-mapping-works'

    # 2. Start-GuardDesktop Chromium anti-leak flags & Claude Desktop forbidden switch guard
    $guardSrc=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Raw
    $ast=[Management.Automation.Language.Parser]::ParseInput($guardSrc,[ref]$null,[ref]$null)
    $startFn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-GuardDesktop'},$true)
    $startText=$startFn.Extent.Text
    Require ($startText.Contains('--force-webrtc-ip-handling-policy=disable_non_proxied_udp') -and $startText.Contains('--disable-quic') -and $startText.Contains('--lang=en-US')) 'desktop-launch-includes-webrtc-quic-lang-hardening'
    $forbiddenSwitches=@('--host-resolver-rules','--host-rules','--remote-debugging-port','--remote-debugging-pipe','--ignore-certificate-errors','--disable-web-security')
    $hitForbidden=@($forbiddenSwitches | Where-Object { $startText.Contains($_) })
    Require ($hitForbidden.Count -eq 0) 'desktop-launch-avoids-official-forbidden-network-override-switches'
    Require ($guardSrc.Contains('Desktop exited before proxy connection could be verified')) 'desktop-network-check-fast-fails-on-early-exit'

    # 3. Auxiliary MSIX executable discovery excludes main Claude.exe and includes nested helpers
    $mainExe=Join-Path $scratch 'app\Claude.exe'
    $aux1=Join-Path $scratch 'app\resources\cowork-svc.exe'
    $aux2=Join-Path $scratch 'app\resources\github-mcp-server.exe'
    foreach($f in @($mainExe,$aux1,$aux2)){[IO.File]::WriteAllBytes($f,[byte[]]@(1,2,3,4))}
    $discovered=@(Get-GuardDesktopAuxiliaryExecutables $mainExe)
    Require ($discovered.Count -eq 2 -and ($aux1 -in $discovered) -and ($aux2 -in $discovered) -and ($mainExe -notin $discovered)) 'msix-auxiliary-executables-discovered-accurately'

    # 4. Native Win32 GetExtendedTcpTable runs in sub-second time and returns valid rows
    $sw=[Diagnostics.Stopwatch]::StartNew()
    $tcpRows=@(Get-GuardTcpConnections)
    $elapsedMs=$sw.ElapsedMilliseconds
    Require ($elapsedMs -lt 1000 -and $tcpRows.Count -gt 0 -and $tcpRows[0].PSObject.Properties['OwningProcess'] -and $tcpRows[0].PSObject.Properties['LocalPort']) 'native-win32-tcp-table-fast-and-structured'

    # 5. NTFS hardlink deduplication creates genuine same-inode hardlink on same volume
    $srcBin=Join-Path $scratch 'src.bin'
    $dstBin=Join-Path $scratch 'dst.bin'
    [IO.File]::WriteAllBytes($srcBin,[byte[]]@(9,8,7,6,5,4,3,2))
    $linked=Copy-GuardCodePayloadDeduplicated -SourcePath $srcBin -DestinationPath $dstBin -ExistingVerifiedPath $srcBin
    $idA=Get-GuardCleanupFileIdentity $srcBin
    $idB=Get-GuardCleanupFileIdentity $dstBin
    Require ($linked -and (Test-Path -LiteralPath $dstBin) -and $null -ne $idA -and $idA -ceq $idB -and (Get-GuardHash $srcBin) -ceq (Get-GuardHash $dstBin)) 'ntfs-hardlink-deduplication-shares-inode-and-hash'

    # 6. Pre-launch auto-heal hook present in UiBridge and clipboard fast-path in Launcher
    $bridgeSrc=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ClaudeGuard-UiBridge.ps1') -Raw
    $launcherSrc=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ClaudeGuardLauncher.cs') -Raw
    Require ($bridgeSrc.Contains('Invoke-NetworkEnvAutoFix') -and $bridgeSrc.Contains('autoHealedBeforeLaunch')) 'ui-bridge-attempts-silent-auto-heal-before-blocking'
    Require ($launcherSrc.Contains('Clipboard.ContainsText()') -and $launcherSrc.Contains('console.anthropic.com')) 'launcher-supports-one-click-clipboard-login'

    [pscustomobject]@{Passed=$true;FixtureOnly=$true;Count=$checks.Count;NativeTcpMs=$elapsedMs;Checks=$checks.ToArray()} | ConvertTo-Json -Depth 4
} finally {
    $full=[IO.Path]::GetFullPath($scratch);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if(-not $full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^ClaudeFenceSpeed-[a-f0-9]{32}$'){throw 'Unsafe scratch cleanup.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
