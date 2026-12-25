Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion -lt [version]'7.4') { throw 'Use PowerShell 7.4 or newer (pwsh) for isolated process environment support.' }
$script:Root = $PSScriptRoot
$script:Policy = 'HKCU:\SOFTWARE\Policies\Claude'
$script:Group = 'ClaudeProGuard-v1'
$script:RemoteRanges = @('0.0.0.0-126.255.255.255','128.0.0.0-255.255.255.255','::-::','::2-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff')

function Get-GuardPath([string]$Name) { Join-Path $script:Root $Name }
function Read-GuardJson([string]$Path) {
    $retry=[Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $stream=[IO.FileStream]::new($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
            try{$reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true);try{return ($reader.ReadToEnd()|ConvertFrom-Json)}finally{$reader.Dispose()}}finally{$stream.Dispose()}
        }catch{
            $failure=$_.Exception;while($failure.InnerException){$failure=$failure.InnerException}
            if(($failure.HResult -band 65535) -notin @(2,3,32,33) -or $retry.ElapsedMilliseconds -ge 500){throw}
            [Threading.Thread]::Sleep(10)
        }
    }while($true)
}
function Write-GuardJson([string]$Path, $Value) {
    $temp=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try {
        [IO.File]::WriteAllText($temp, ($Value | ConvertTo-Json -Depth 40), [Text.UTF8Encoding]::new($false))
        $retry=[Diagnostics.Stopwatch]::StartNew()
        do {
            try{
                if([IO.File]::Exists($Path)){[IO.File]::Replace($temp,$Path,[NullString]::Value)}else{[IO.File]::Move($temp,$Path)}
                break
            }
            catch {
                $failure=$_.Exception;while($failure.InnerException){$failure=$failure.InnerException}
                $nativeCode=$failure.HResult -band 65535
                # ReplaceFile 1175 保留源/目标原名，可与短暂占用一起有限重试；1176/1177 不保证目标仍在。
                if($nativeCode -notin @(5,32,33,1175) -or $retry.ElapsedMilliseconds -ge 2000){throw}
                [Threading.Thread]::Sleep(50)
            }
        }while($true)
    } finally { if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp} }
}
function Get-GuardState { Read-GuardJson (Get-GuardPath 'private\deployment.json') }
function Get-GuardSupervisorScript($Reliability) {
    $name=if($Reliability.PSObject.Properties['SupervisorScript']){[string]$Reliability.SupervisorScript}else{'ClaudeGuard-Supervisor.ps1'}
    if($name -notin @('ClaudeGuard-Supervisor.ps1','ClaudeGuard-Supervisor-v2.ps1')){throw 'Supervisor script policy changed.'}
    Get-GuardPath $name
}
. (Get-GuardPath 'ClaudeGuard-Lifecycle.ps1')
. (Get-GuardPath 'ClaudeGuard-Health.ps1')
function New-GuardIPv4Config($Config) {
    $copy=$Config|ConvertTo-Json -Depth 40|ConvertFrom-Json
    if($copy.PSObject.Properties['routing']){return $copy} # Xray node pools already reject literal IPv6 and use IPv4 node sockets.
    $copy.dns.strategy='ipv4_only'
    $copy.route|Add-Member -NotePropertyName rules -NotePropertyValue @([ordered]@{ip_version=6;action='reject'},[ordered]@{action='resolve';strategy='ipv4_only'}) -Force
    $copy
}
function Get-GuardHash([string]$Path) {
    # Full SHA-256 on every call. Large sequential reads avoid small-read overhead
    # on the large Desktop/Code payloads; no timestamp cache or stale hash reuse.
    $stream=[IO.FileStream]::new($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read,1048576,[IO.FileOptions]::SequentialScan)
    try {
        $sha=[Security.Cryptography.SHA256]::Create()
        try { [Convert]::ToHexString($sha.ComputeHash($stream)) } finally { $sha.Dispose() }
    } finally { $stream.Dispose() }
}
function Get-GuardCorePath($State=(Get-GuardState)) {
    $engine=Get-GuardLifecycleValue $State 'ProxyEngine' 'sing-box'
    switch($engine){'sing-box'{Get-GuardPath 'runtime\sing-box.exe'} 'xray'{Get-GuardPath 'runtime\xray.exe'} default{throw 'Unsupported dedicated proxy engine.'}}
}
function Test-GuardProxyConfiguration([string]$Path,$State=(Get-GuardState)) {
    $core=Get-GuardCorePath $State
    if((Get-GuardLifecycleValue $State 'ProxyEngine' 'sing-box') -eq 'xray'){$output=& $core run -test -c $Path 2>&1}else{$output=& $core check -c $Path 2>&1}
    if($LASTEXITCODE -ne 0){throw 'Dedicated proxy configuration validation failed.'}
}
function New-GuardXrayNodePool($Nodes,[string]$InterfaceName,[int]$Port=10818) {
    $approved=@($Nodes|ConvertTo-Json -Depth 40|ConvertFrom-Json)
    if(-not $approved.Count){throw 'At least one approved node is required.'}
    $tags=@()
    for($i=0;$i -lt $approved.Count;$i++){
        $n=$approved[$i];$ip=$null
        if($n.protocol -ne 'vless' -or -not [Net.IPAddress]::TryParse([string]$n.settings.address,[ref]$ip) -or $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or $n.settings.port -lt 1 -or $n.settings.port -gt 65535 -or $n.streamSettings.security -ne 'reality' -or $n.streamSettings.network -notin @('raw','tcp')){throw 'Node pool requires explicit IPv4 VLESS Reality nodes.'}
        # Rebuild from approved fields: never import direct routes, DNS, mux or proxy chaining from the shared client.
        $tag='node-'+$i;$tags+=$tag
        $approved[$i]=[pscustomobject]@{tag=$tag;protocol='vless';settings=$n.settings;streamSettings=@{network='raw';security='reality';realitySettings=$n.streamSettings.realitySettings;sockopt=@{interface=$InterfaceName;domainStrategy='UseIPv4'}}}
    }
    if($approved.Count -eq 1){
        # 单核准节点不挂载 observatory+block 负载均衡，避免单次 gstatic 探测抖动触发整轮 30 秒自黑洞；
        # 仍保持 IPv6 拒绝、专用网卡绑定且无直连/freedom 出站。
        return [pscustomobject]@{
            log=@{loglevel='warning'}
            inbounds=@(@{tag='local';listen='127.0.0.1';port=$Port;protocol='mixed';settings=@{auth='noauth';udp=$false};sniffing=@{enabled=$true;destOverride=@('http','tls');routeOnly=$true}})
            outbounds=@($approved)+@(@{tag='block';protocol='blackhole'})
            routing=@{domainStrategy='AsIs';rules=@(@{type='field';ip=@('::/0');outboundTag='block'},@{type='field';network='tcp,udp';outboundTag='node-0'})}
        }
    }
    [pscustomobject]@{
        log=@{loglevel='warning'}
        inbounds=@(@{tag='local';listen='127.0.0.1';port=$Port;protocol='mixed';settings=@{auth='noauth';udp=$false};sniffing=@{enabled=$true;destOverride=@('http','tls');routeOnly=$true}})
        outbounds=@($approved)+@(@{tag='block';protocol='blackhole'})
        observatory=@{subjectSelector=@('node-');probeUrl='https://www.gstatic.com/generate_204';probeInterval='15s';enableConcurrency=$true}
        routing=@{domainStrategy='AsIs';rules=@(@{type='field';ip=@('::/0');outboundTag='block'},@{type='field';network='tcp,udp';balancerTag='approved-nodes'});balancers=@(@{tag='approved-nodes';selector=@('node-');fallbackTag='block';strategy=@{type='leastPing'}})}
    }
}
function Assert-GuardXrayNodePool($Config,$State) {
    $nodes=@($Config.outbounds|Where-Object protocol -eq 'vless')
    $expected=@(Get-GuardExpectedIps $State)
    if(-not $nodes.Count -or @($Config.outbounds).Count -ne $nodes.Count+1){throw 'Approved node pool invariant failed.'}
    foreach($node in $nodes){if([string]$node.settings.address -notin $expected){throw 'Approved node pool endpoint changed.'}}
    $canonical=New-GuardXrayNodePool $nodes $State.InterfaceName
    # Compare structural invariants independent of JSON property ordering; config hash covers every byte.
    if($Config.inbounds.Count -ne 1 -or $Config.inbounds[0].listen -ne '127.0.0.1' -or $Config.inbounds[0].port -ne 10818 -or $Config.inbounds[0].protocol -ne 'mixed' -or $Config.outbounds[-1].protocol -ne 'blackhole' -or $Config.outbounds[-1].tag -ne 'block'){throw 'Approved node pool listener or fallback changed.'}
    if($Config.inbounds[0].PSObject.Properties['sniffing'] -and $null -ne $Config.inbounds[0].sniffing){
        $sn=$Config.inbounds[0].sniffing
        $overrides=@($sn.destOverride)
        if(-not $sn.routeOnly -or @($overrides|Where-Object {$_ -notin @('http','tls')}).Count){throw 'Approved node pool sniffing policy changed.'}
    }
    if($Config.routing.domainStrategy -ne 'AsIs' -or $Config.routing.rules.Count -ne 2 -or $Config.routing.rules[0].ip[0] -ne '::/0' -or $Config.routing.rules[0].outboundTag -ne 'block'){throw 'Approved node pool routing changed.'}
    $routeRule=$Config.routing.rules[1]
    $hasBalancers=$Config.routing.PSObject.Properties['balancers'] -and @($Config.routing.balancers).Count -gt 0
    $singleDirect=$nodes.Count -eq 1 -and $routeRule.PSObject.Properties['outboundTag'] -and $routeRule.outboundTag -eq 'node-0' -and -not $routeRule.PSObject.Properties['balancerTag'] -and -not $hasBalancers -and $routeRule.PSObject.Properties['network'] -and $routeRule.network -eq 'tcp,udp'
    $pooledRoute=$routeRule.PSObject.Properties['balancerTag'] -and $routeRule.balancerTag -eq 'approved-nodes' -and -not $routeRule.PSObject.Properties['outboundTag'] -and $hasBalancers -and @($Config.routing.balancers).Count -eq 1 -and $Config.routing.balancers[0].fallbackTag -eq 'block' -and $Config.routing.balancers[0].strategy.type -eq 'leastPing'
    if(-not ($singleDirect -or $pooledRoute)){throw 'Approved node pool routing changed.'}
    foreach($node in $nodes){if($node.streamSettings.sockopt.interface -ne $State.InterfaceName -or $node.streamSettings.sockopt.domainStrategy -ne 'UseIPv4'){throw 'Approved node pool interface changed.'}}
}
function Test-GuardLocalCodeAcceptance {
    $d=Get-GuardState
    if($d.CodeCoverage -ne 'verified' -or -not $d.PSObject.Properties['LocalCodeAcceptance']){return $false}
    try {
        $current=Get-GuardDesktop
        if($current.Path -ne $d.Desktop.Path -or $current.Hash -ne $d.Desktop.Hash -or $current.Version -ne $d.Desktop.Version){return $false}
        if($d.LocalCodeAcceptance.EvidenceFile -ne 'evidence\local-code-acceptance.json'){return $false}
        $path=Get-GuardPath $d.LocalCodeAcceptance.EvidenceFile
        if((Get-GuardHash $path) -ne $d.LocalCodeAcceptance.EvidenceHash){return $false}
        $a=Read-GuardJson $path
        if(-not $a.BasicAccepted -or -not $a.AuthenticatedCodeResponseVerified -or -not $a.LocalFileReadVerified -or $a.DesktopHash -ne $d.Desktop.Hash -or $a.CodeHash -ne $d.CodeGate.PayloadHash){return $false}
        if($a.RuntimeEvidenceFile -ne 'evidence\local-code-runtime-accepted.json' -or $a.TestSessionEvidenceFile -ne 'evidence\test-session-summary.json'){return $false}
        ((Get-GuardHash (Get-GuardPath $a.RuntimeEvidenceFile)) -eq $a.RuntimeEvidenceHash -and (Get-GuardHash (Get-GuardPath $a.TestSessionEvidenceFile)) -eq $a.TestSessionEvidenceHash)
    }catch{return $false}
}
function Test-GuardAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Protect-GuardDirectory([string]$Path) {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($s in @($sid,'S-1-5-18','S-1-5-32-544')) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($s),'FullControl','ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}
function Get-GuardDesktop {
    $p = @(Get-AppxPackage -Name Claude)
    if ($p.Count -ne 1) { throw 'Expected exactly one installed Claude package.' }
    $exe = Join-Path $p[0].InstallLocation 'app\Claude.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw 'Claude executable not found.' }
    [pscustomobject]@{ Version=$p[0].Version.ToString(); Path=$exe; Family=$p[0].PackageFamilyName; Hash=(Get-GuardHash $exe) }
}
function Assert-GuardNoMachinePolicy {
    foreach ($path in @('HKLM:\SOFTWARE\Policies\Claude','HKLM:\SOFTWARE\WOW6432Node\Policies\Claude')) {
        if (Test-Path $path) {
            if ((Get-Item $path).GetValueNames().Count -gt 0) { throw 'HKLM Claude policy overrides HKCU; deployment stopped.' }
        }
    }
}
function Get-GuardPolicyValue([string]$Name) {
    if (-not (Test-Path $script:Policy)) { return $null }
    (Get-Item $script:Policy).GetValue($Name,$null)
}
function Assert-GuardPolicy([switch]$RuntimeOnly) {
    Assert-GuardNoMachinePolicy
    $proxyPolicy=Get-GuardPolicyValue 'egressProxyUrl'
    if ($null -eq $proxyPolicy) { throw 'Pinned desktop proxy policy is missing.' }
    if ($proxyPolicy -ne 'http://127.0.0.1:10818') { throw 'Pinned desktop proxy policy changed.' }
    $d = Get-GuardState
    if($d.PSObject.Properties['Reliability'] -and (Get-GuardPolicyValue 'disableAutoUpdates') -ne 1){throw 'Managed desktop update policy is missing or changed.'}
    if (Get-GuardPolicyValue 'egressProxyPacUrl') { throw 'PAC policy takes precedence; startup stopped.' }
    $d = Get-GuardState
    $settings = Read-GuardJson (Join-Path $d.ConfigDir 'settings.json')
    if ($settings.PSObject.Properties.Name -contains 'env') {
        foreach ($key in $settings.env.PSObject.Properties.Name) {
            if ($key -match 'ANTHROPIC|BEDROCK|VERTEX|FOUNDRY|CLAUDE_CODE_OAUTH') { throw 'Provider or credential override detected in Pro settings.' }
        }
    }
    if ($d.CodeCoverage -in @('prepared','verified')) {
        if($settings.env.HTTP_PROXY -ne $d.ProxyUrl -or $settings.env.HTTPS_PROXY -ne $d.ProxyUrl){throw 'Dedicated Code proxy settings changed.'}
        if($settings.env.ALL_PROXY -ne $d.ProxyUrl -or $settings.env.NO_PROXY -ne 'localhost,127.0.0.1,::1'){throw 'Dedicated Code proxy bypass settings changed.'}
        if($settings.env.PSObject.Properties['NODE_TLS_REJECT_UNAUTHORIZED'] -and $settings.env.NODE_TLS_REJECT_UNAUTHORIZED -eq '0'){throw 'TLS certificate verification is disabled in Code settings.'}
    }
    if (-not $RuntimeOnly -and (Get-GuardHash $d.OriginalCli.Path) -ne $d.OriginalCli.Hash) { throw 'Original CLI settings changed; review before continuing.' }
}
function Initialize-Guard {
    $statePath = Get-GuardPath 'private\deployment.json'
    if (Test-Path $statePath) { throw 'Already initialized; use diagnostics or removal, not a new snapshot.' }
    Assert-GuardNoMachinePolicy
    if (Get-GuardPolicyValue 'egressProxyPacUrl') { throw 'Existing PAC policy conflicts.' }
    $desktop = Get-GuardDesktop
    $configDir = Join-Path $env:USERPROFILE '.claude-pro-desktop'
    if (Test-Path $configDir) { throw 'Pro config directory already exists; refusing to overwrite.' }
    $local = Read-GuardJson (Get-GuardPath 'private\bootstrap-local.json')
    $source = [string]$local.SourceConfig
    $coreSource = [string]$local.CorePath
    $node = @((Read-GuardJson $source).outbounds | Where-Object { $_.tag -eq 'proxy' -and $_.type -eq 'vless' })
    if ($node.Count -ne 1 -or $node[0].server -ne $local.ExpectedIp) { throw 'Source fixed VPS did not match approved node.' }
    $nic = @(Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' })
    if ($nic.Count -ne 1) { throw 'Physical interface is ambiguous; explicit review required.' }
    foreach ($dir in @('private','runtime','evidence','browser-profile')) { New-Item -ItemType Directory -Path (Get-GuardPath $dir) -Force | Out-Null; Protect-GuardDirectory (Get-GuardPath $dir) }
    New-Item -ItemType Directory -Path $configDir | Out-Null
    Protect-GuardDirectory $configDir
    Write-GuardJson (Join-Path $configDir 'settings.json') @{autoUpdatesChannel='stable';env=@{HTTP_PROXY='http://127.0.0.1:10818';HTTPS_PROXY='http://127.0.0.1:10818';ALL_PROXY='http://127.0.0.1:10818';NO_PROXY='localhost,127.0.0.1,::1';DISABLE_AUTOUPDATER='1'}}
    Copy-Item -LiteralPath $coreSource -Destination (Get-GuardPath 'runtime\sing-box.exe')
    Copy-Item -LiteralPath "$env:SystemRoot\System32\curl.exe" -Destination (Get-GuardPath 'runtime\network-probe.exe')
    $out = $node[0]
    $out.tag = 'fixed-vps'
    $out | Add-Member -NotePropertyName bind_interface -NotePropertyValue $nic[0].Name -Force
    foreach ($key in @('detour','domain_resolver','domain_strategy','routing_mark')) { $out.PSObject.Properties.Remove($key) }
    $proxyConfig = @{
        log=@{level='warn';timestamp=$true;output=(Get-GuardPath 'private\proxy.log')}
        dns=@{servers=@(@{type='https';tag='vps-doh';server='1.1.1.1';server_port=443;path='/dns-query';tls=@{enabled=$true;server_name='cloudflare-dns.com'};detour='fixed-vps'});final='vps-doh';strategy='prefer_ipv4'}
        inbounds=@(@{type='mixed';tag='local';listen='127.0.0.1';listen_port=10818})
        outbounds=@($out)
        route=@{final='fixed-vps';default_domain_resolver='vps-doh'}
    }
    $cfgPath = Get-GuardPath 'private\proxy.json'
    Write-GuardJson $cfgPath $proxyConfig
    $check = & (Get-GuardPath 'runtime\sing-box.exe') check -c $cfgPath 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Dedicated sing-box config check failed (details suppressed to protect credentials).' }
    $state = @{
        Schema=1;Created=(Get-Date -Format o);UserSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        ProxyUrl='http://127.0.0.1:10818';ExpectedIp=[string]$local.ExpectedIp;InterfaceName=$nic[0].Name;InterfaceGuid=$nic[0].InterfaceGuid.ToString()
        ConfigDir=$configDir;Desktop=$desktop;CoreHash=(Get-GuardHash (Get-GuardPath 'runtime\sing-box.exe'));ProxyConfigHash=(Get-GuardHash $cfgPath)
        OriginalCli=@{Path=(Join-Path $env:USERPROFILE '.claude\settings.json');Hash=(Get-GuardHash (Join-Path $env:USERPROFILE '.claude\settings.json'))}
        SourceSnapshots=@(@{Path=$source;Hash=(Get-GuardHash $source)},@{Path=[string]$local.GuiConfig;Hash=(Get-GuardHash ([string]$local.GuiConfig))})
        PolicyBackup=@{KeyExisted=(Test-Path $script:Policy);Value=(Get-GuardPolicyValue 'egressProxyUrl');Kind=$null}
        CodeCoverage='unverified';CodePaths=@();FirewallInstalled=$false;PolicyInstalled=$false
    }
    if ($null -ne $state.PolicyBackup.Value) { $state.PolicyBackup.Kind=(Get-Item $script:Policy).GetValueKind('egressProxyUrl').ToString() }
    Write-GuardJson $statePath $state
    Write-Output 'Initialized dedicated proxy, restricted credential storage, and Pro config. No desktop policy changed yet.'
}
function Install-GuardUserPolicy {
    $d=Get-GuardState
    if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $d.UserSid) { throw 'Cannot install policy for a different Windows account.' }
    Assert-GuardNoMachinePolicy
    if (Get-GuardPolicyValue 'egressProxyPacUrl') { throw 'PAC conflict.' }
    $now = Get-GuardPolicyValue 'egressProxyUrl'
    if ($now -ne $d.PolicyBackup.Value -and $now -ne $d.ProxyUrl) { throw 'Existing policy changed since backup.' }
    New-Item -Path $script:Policy -Force | Out-Null
    New-ItemProperty -Path $script:Policy -Name egressProxyUrl -Value $d.ProxyUrl -PropertyType String -Force | Out-Null
    if($d.PSObject.Properties['Reliability']) {
        $update=Get-GuardPolicyValue 'disableAutoUpdates'
        if($null -ne $update -and $update -ne 1){throw 'Existing update policy changed externally.'}
        New-ItemProperty -Path $script:Policy -Name disableAutoUpdates -Value 1 -PropertyType DWord -Force|Out-Null
    }
    $d.PolicyInstalled=$true
    Write-GuardJson (Get-GuardPath 'private\deployment.json') $d
    Assert-GuardPolicy
}
function Get-GuardCodeCacheRoots($Desktop) {
    # Desktop 3.x moved its user data outside MSIX LocalCache. Keep legacy caches gated.
    if (-not $Desktop -or $Desktop.Family -notmatch '^[A-Za-z0-9]+_[A-Za-z0-9]+$') { throw 'Invalid Claude package family for Code cache paths.' }
    @(
        (Join-Path $env:APPDATA 'Claude\claude-code'),
        (Join-Path $env:LOCALAPPDATA ('Packages\'+$Desktop.Family+'\LocalCache\Roaming\Claude\claude-code')),
        (Join-Path $env:LOCALAPPDATA ('Claude-Data\'+$Desktop.Family.ToLowerInvariant()+'\claude-code'))
    )
}
function Get-GuardDesktopAuxiliaryExecutables([string]$DesktopPath) {
    if([string]::IsNullOrWhiteSpace($DesktopPath) -or -not (Test-Path -LiteralPath $DesktopPath)){return @()}
    $desktopFull=[IO.Path]::GetFullPath($DesktopPath)
    $appDir=Split-Path $desktopFull -Parent
    if(-not (Test-Path -LiteralPath $appDir)){return @()}
    if((Get-Item -LiteralPath $appDir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){return @()}
    $exes=@(Get-ChildItem -LiteralPath $appDir -Recurse -File -Filter '*.exe' -Force -ErrorAction SilentlyContinue | Where-Object {
        -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
        -not ([IO.Path]::GetFullPath($_.FullName)).Equals($desktopFull,[StringComparison]::OrdinalIgnoreCase)
    } | ForEach-Object { [IO.Path]::GetFullPath($_.FullName) } | Sort-Object -Unique)
    $exes
}
function Get-GuardAuxiliaryPaths($State) {
    if(-not $State -or -not $State.PSObject.Properties['AuxiliaryPaths']){return @()}
    @($State.AuxiliaryPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
}
function Copy-GuardCodePayloadDeduplicated([string]$SourcePath,[string]$DestinationPath,[string]$ExistingVerifiedPath=$null) {
    # 同卷 NTFS 硬链接可使 3 处完全相同且 ACL 一致的 claude.exe 共享物理存储，失败自动回退普通复制。
    $destFull=[IO.Path]::GetFullPath($DestinationPath)
    $linked=$false
    if(-not [string]::IsNullOrWhiteSpace($ExistingVerifiedPath) -and (Test-Path -LiteralPath $ExistingVerifiedPath)){
        $existingFull=[IO.Path]::GetFullPath($ExistingVerifiedPath)
        if(-not $existingFull.Equals($destFull,[StringComparison]::OrdinalIgnoreCase) -and ([IO.Path]::GetPathRoot($existingFull) -ieq [IO.Path]::GetPathRoot($destFull))){
            if(-not ('ClaudeGuardHardLink' -as [type])){
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ClaudeGuardHardLink {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool CreateHardLink(string lpFileName, string lpExistingFileName, IntPtr lpSecurityAttributes);
}
'@
            }
            if([ClaudeGuardHardLink]::CreateHardLink($destFull,$existingFull,[IntPtr]::Zero)){$linked=$true}
        }
    }
    if(-not $linked){Copy-Item -LiteralPath $SourcePath -Destination $destFull -Force}
    $linked
}
function Resolve-GuardCodePayloadSource($State) {
    $payload=if($State.CodeGate.PSObject.Properties['PayloadPath'] -and -not [string]::IsNullOrWhiteSpace([string]$State.CodeGate.PayloadPath)){[string]$State.CodeGate.PayloadPath}else{Get-GuardPath 'private\official-code.exe'}
    if(Test-Path -LiteralPath $payload){
        if((Get-GuardHash $payload).ToLowerInvariant() -ne ([string]$State.CodeGate.PayloadHash).ToLowerInvariant()){throw 'Pinned Code source payload changed.'}
        return [pscustomobject]@{Path=$payload;Temporary=$false}
    }
    if($State.CodeGate.PSObject.Properties['CompressedHash'] -and -not [string]::IsNullOrWhiteSpace([string]$State.CodeGate.CompressedHash)){
        $compressed=Get-GuardPath ('private\code-'+$State.CodeGate.CompressedHash+'.zst')
        if(Test-Path -LiteralPath $compressed){
            if((Get-GuardHash $compressed).ToLowerInvariant() -ne ([string]$State.CodeGate.CompressedHash).ToLowerInvariant()){throw 'Pinned compressed Code archive changed.'}
            $tempExe=Get-GuardPath ('private\code-expand-'+[guid]::NewGuid().ToString('N')+'.exe')
            try{
                $null=& node (Get-GuardPath 'Expand-VerifiedCode.cjs') $compressed $tempExe $State.CodeGate.CompressedHash
                if($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempExe)){throw 'Verified Code decompression failed.'}
                if((Get-GuardHash $tempExe).ToLowerInvariant() -ne ([string]$State.CodeGate.PayloadHash).ToLowerInvariant()){throw 'Decompressed Code payload hash mismatch.'}
                return [pscustomobject]@{Path=$tempExe;Temporary=$true}
            }catch{
                if(Test-Path -LiteralPath $tempExe){Remove-Item -LiteralPath $tempExe -Force -ErrorAction SilentlyContinue}
                throw
            }
        }
    }
    throw 'Pinned Code source payload is missing.'
}
function Repair-GuardDesktopCodeCache {
    # 仅补齐桌面上下文缺失的已核准载荷；已有目录/文件必须通过原门禁。
    if (-not (Test-GuardAdmin)) { throw 'Same-account administrator rights are required for Code cache deployment.' }
    $d=Get-GuardState
    if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $d.UserSid) { throw 'Cannot repair Code cache for a different Windows account.' }
    if ($d.CodeCoverage -notin @('prepared','verified')) { throw 'Code cache repair requires an approved deployment.' }
    $expectedRoots=@(Get-GuardCodeCacheRoots $d.Desktop)
    if (@(Compare-Object @($expectedRoots|Sort-Object) @($d.CodeGate.Roots|Sort-Object)).Count) { throw 'Code cache roots differ from the approved desktop paths.' }
    $relativeCode=if($d.PSObject.Properties['Reliability']){$d.CodeGate.Version+'\'+$d.CodeGate.CompressedHash.Substring(0,12)+'\claude.exe'}else{$d.CodeGate.Version+'\claude.exe'}
    $expectedPaths=@($expectedRoots|ForEach-Object {Join-Path $_ $relativeCode})
    if (@(Compare-Object @($expectedPaths|Sort-Object) @($d.CodePaths|Sort-Object)).Count) { throw 'Code binary paths differ from the approved deployment.' }
    $payloadSource=Resolve-GuardCodePayloadSource $d
    $payload=$payloadSource.Path
    try{
    if ((Get-GuardHash $d.CodeGate.ArchivePath) -ne $d.CodeGate.ArchiveHash) { throw 'Desktop engine metadata changed; cache repair refused.' }
    $fwContext=@{}
    Assert-GuardFirewall -DesktopOnly -RuleSnapshot $fwContext
    $activeRules=$null;if($fwContext.ContainsKey('Rules')){$activeRules=@($fwContext['Rules'])}
    $firewallSnap=if($fwContext.ContainsKey('Snapshot')){$fwContext['Snapshot']}else{$null}
    Import-Module (Join-Path $script:Root 'ClaudeCodeGate.psm1')
    # 先完整预检，避免修复第一处后才发现第二处已有配置冲突。
    foreach($root in $expectedRoots) { if (Test-Path -LiteralPath $root) { Assert-CodeCacheGate $root } }
    $primaryExisting=$null
    foreach($path in $expectedPaths) {
        if($null -ne $activeRules){
            Assert-GuardRule $path $activeRules $firewallSnap
            Assert-GuardSharedProxyBlock $path $activeRules
        } else {
            Assert-GuardRule $path
            Assert-GuardSharedProxyBlock $path
        }
        if (Test-Path -LiteralPath $path) {
            if ((Get-GuardHash $path) -ne $d.CodeGate.PayloadHash) { throw 'Existing Code binary differs from the approved payload; repair refused.' }
            if (-not $primaryExisting) { $primaryExisting=$path }
        }
    }
    $created=@()
    foreach($root in $expectedRoots) {
        if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force|Out-Null; Set-CodeCacheGate $root; $created+=$root }
        $path=Join-Path $root $relativeCode
        $versionDir=Split-Path $path -Parent
        if (-not (Test-Path -LiteralPath $path)) {
            New-Item -ItemType Directory -Path $versionDir -Force|Out-Null
            Copy-Item -LiteralPath $payload -Destination $path -Force
            [IO.File]::WriteAllText((Join-Path $versionDir '.verified'),$d.CodeGate.CompressedHash,[Text.UTF8Encoding]::new($false))
            Write-GuardJson (Join-Path $versionDir '.payload') @{sha256=$d.CodeGate.PayloadHash;size=(Get-Item -LiteralPath $path).Length}
        }
        # An existing verified payload may still inherit the cache's execution deny.
        if($null -ne $activeRules){Protect-CodeBinary $path $activeRules $firewallSnap}else{Protect-CodeBinary $path}
    }
    Test-CodeCacheGate
    if($null -ne $activeRules){Assert-CodePrepared $activeRules $firewallSnap}else{Assert-CodePrepared}
    Write-GuardJson (Get-GuardPath 'evidence\code-cache-desktop-repair.json') @{Time=(Get-Date -Format o);Success=$true;CreatedRoots=$created;CodeVersion=$d.CodeGate.Version;PayloadHash=$d.CodeGate.PayloadHash;UnknownExecutableBlocked=$true;CodeCoverage=$d.CodeCoverage}
    }finally{
        if($payloadSource -and $payloadSource.Temporary -and (Test-Path -LiteralPath $payloadSource.Path)){
            Remove-Item -LiteralPath $payloadSource.Path -Force -ErrorAction SilentlyContinue
        }
    }
}
function Install-GuardDesktopUserPolicy([switch]$RepairCodeCache) {
    # 由交互式桌面用户令牌执行安装，并以该进程的回读作为验收依据。
    $d=Get-GuardState
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($sid -ne $d.UserSid) { throw 'Cannot install policy for a different Windows account.' }
    if (-not (Test-GuardAdmin)) { throw 'Same-account administrator rights are required to install desktop policy.' }
    $id=[guid]::NewGuid().ToString('N')
    $taskName='ClaudeProGuard-PolicyRepair-'+$id
    $resultPath=Get-GuardPath ('private\policy-install-'+$id+'.json')
    $launcherPaths=Get-GuardPath 'private\launcher-paths.txt'
    $shell=if (Test-Path -LiteralPath $launcherPaths) { (Get-Content -LiteralPath $launcherPaths -Raw).Trim() } else { (Get-Command pwsh -ErrorAction Stop).Source }
    if (-not (Test-Path -LiteralPath $shell -PathType Leaf)) { throw 'Launcher PowerShell runtime is missing.' }
    $service=New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    $folder=$service.GetFolder('\')
    $definition=$service.NewTask(0)
    $definition.RegistrationInfo.Description='Claude 安全入口：同账号桌面会话的一次性代理策略修复。'
    $definition.Principal.UserId=$sid
    $definition.Principal.LogonType=3 # InteractiveToken，无密码，沿用已授权的管理员权限。
    $definition.Principal.RunLevel=1
    $definition.Settings.Hidden=$true
    $definition.Settings.AllowDemandStart=$true
    $definition.Settings.DisallowStartIfOnBatteries=$false
    $definition.Settings.StopIfGoingOnBatteries=$false
    $definition.Settings.ExecutionTimeLimit='PT1M'
    $action=$definition.Actions.Create(0)
    $action.Path=$shell
    $action.WorkingDirectory=$script:Root
    $action.Arguments='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+(Get-GuardPath 'Install-ClaudeGuard.ps1')+'" -PolicyWorker -ResultFile "'+$resultPath+'"'
    if ($RepairCodeCache) { $action.Arguments+=' -RepairCodeCache' }
    $registered=$null
    try {
        $registered=$folder.RegisterTaskDefinition($taskName,$definition,6,$sid,$null,3,$null)
        $null=$registered.Run($null)
        $watch=[Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $resultPath)) {
            if ($watch.Elapsed.TotalSeconds -ge 60) { throw 'Desktop policy installation timed out; startup remains stopped.' }
            Start-Sleep -Milliseconds 200
        }
        $result=Read-GuardJson $resultPath
        Write-GuardJson (Get-GuardPath 'evidence\policy-install-desktop-context.json') $result
        if (-not $result.Success) { throw ('Desktop policy installation failed: '+$result.Reason) }
        if ($result.UserSid -ne $d.UserSid -or $result.ProxyPolicy -ne $d.ProxyUrl -or -not $result.PolicyVerified) { throw 'Desktop policy installation readback is inconsistent.' }
    } finally {
        if ($registered) {
            # 只清理本次创建的唯一任务，不影响既有计划任务。
            $registered.Stop(0)
            $folder.DeleteTask($taskName,0)
        }
        if (Test-Path -LiteralPath $resultPath) { Remove-Item -LiteralPath $resultPath }
    }
}
function Test-GuardLoopbackAccept([int]$Port=10818) {
    $client=[Net.Sockets.TcpClient]::new()
    try {
        $connect=$client.ConnectAsync([Net.IPAddress]::Loopback,$Port)
        $connect.Wait(500) -and $client.Connected
    }catch{$false}finally{$client.Dispose()}
}
function Get-GuardTcpConnections([int]$LocalPort=0) {
    # 生产环境使用原生 Win32 GetExtendedTcpTable（< 2ms）替代耗时 ~6.7s 的 CIM Get-NetTCPConnection；
    # 若测试夹具注入了本地脚本级 Get-NetTCPConnection mock，则优先调用夹具以保持隔离回归完全兼容。
    $tcpCmd=Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue
    if($tcpCmd -and $tcpCmd.ModuleName -ne 'NetTCPIP'){
        if($LocalPort -gt 0){return @(Get-NetTCPConnection -LocalPort $LocalPort -ErrorAction Stop)}
        return @(Get-NetTCPConnection -ErrorAction Stop)
    }
    if(-not ('ClaudeGuardNativeTcp' -as [type])){
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Runtime.InteropServices;
public sealed class ClaudeGuardTcpRow {
    public string LocalAddress;
    public int LocalPort;
    public string RemoteAddress;
    public int RemotePort;
    public string State;
    public int OwningProcess;
}
public static class ClaudeGuardNativeTcp {
    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedTcpTable(IntPtr table, ref uint size, bool order, uint family, int tableClass, uint reserved);
    private static string StateName(int s) {
        switch (s) {
            case 1: return "Closed";
            case 2: return "Listen";
            case 3: return "SynSent";
            case 4: return "SynReceived";
            case 5: return "Established";
            case 6: return "FinWait1";
            case 7: return "FinWait2";
            case 8: return "CloseWait";
            case 9: return "Closing";
            case 10: return "LastAck";
            case 11: return "TimeWait";
            case 12: return "DeleteTCB";
            default: return s.ToString();
        }
    }
    private static int DecodePort(int raw) { return ((raw & 255) << 8) | ((raw >> 8) & 255); }
    public static ClaudeGuardTcpRow[] Read(int localPortFilter) {
        var result = new List<ClaudeGuardTcpRow>();
        foreach (uint family in new uint[] { 2, 23 }) {
            uint size = 0;
            uint code = GetExtendedTcpTable(IntPtr.Zero, ref size, false, family, 5, 0);
            if (code != 122 && code != 0) throw new InvalidOperationException("TCP table sizing failed: " + code);
            if (size < 4) continue;
            bool complete = false;
            for (int attempt = 0; attempt < 5; attempt++) {
                if (size < 4 || size > 67108864) throw new InvalidOperationException("Invalid TCP table size.");
                int cap = (int)size;
                IntPtr buf = Marshal.AllocHGlobal(cap);
                try {
                    code = GetExtendedTcpTable(buf, ref size, false, family, 5, 0);
                    if (code == 122) continue;
                    if (code != 0) throw new InvalidOperationException("TCP table read failed: " + code);
                    int count = Marshal.ReadInt32(buf);
                    int stride = (family == 2) ? 24 : 56;
                    if (count < 0 || count > (cap - 4) / stride) throw new InvalidOperationException("Truncated TCP table.");
                    for (int i = 0; i < count; i++) {
                        IntPtr row = IntPtr.Add(buf, 4 + i * stride);
                        int lport = DecodePort(Marshal.ReadInt32(row, (family == 2) ? 8 : 20));
                        if (localPortFilter > 0 && lport != localPortFilter) continue;
                        string laddr, raddr;
                        int rport, stateVal, pid;
                        if (family == 2) {
                            stateVal = Marshal.ReadInt32(row, 0);
                            laddr = new IPAddress((long)(uint)Marshal.ReadInt32(row, 4)).ToString();
                            raddr = new IPAddress((long)(uint)Marshal.ReadInt32(row, 12)).ToString();
                            rport = DecodePort(Marshal.ReadInt32(row, 16));
                            pid = Marshal.ReadInt32(row, 20);
                        } else {
                            var lb = new byte[16]; Marshal.Copy(row, lb, 0, 16);
                            laddr = new IPAddress(lb, (long)(uint)Marshal.ReadInt32(row, 16)).ToString();
                            var rb = new byte[16]; Marshal.Copy(IntPtr.Add(row, 24), rb, 0, 16);
                            raddr = new IPAddress(rb, (long)(uint)Marshal.ReadInt32(row, 40)).ToString();
                            rport = DecodePort(Marshal.ReadInt32(row, 44));
                            stateVal = Marshal.ReadInt32(row, 48);
                            pid = Marshal.ReadInt32(row, 52);
                        }
                        result.Add(new ClaudeGuardTcpRow {
                            LocalAddress = laddr, LocalPort = lport,
                            RemoteAddress = raddr, RemotePort = rport,
                            State = StateName(stateVal), OwningProcess = pid
                        });
                    }
                    complete = true;
                    break;
                } finally { Marshal.FreeHGlobal(buf); }
            }
            if (!complete) throw new InvalidOperationException("TCP table kept changing.");
        }
        return result.ToArray();
    }
}
'@
    }
    @([ClaudeGuardNativeTcp]::Read($LocalPort))
}
function Get-GuardListener {
    # 本机曾把同一监听端点报告为 0、Closed、FinWait1；State 不能作为存在性的依据。
    # 只保留无远端的端点，并实际验证接受连接；调用方仍核验地址和进程身份。
    try{
        $tcpCmd=Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue
        $rows=if($tcpCmd -and $tcpCmd.ModuleName -ne 'NetTCPIP'){@(Get-NetTCPConnection -LocalPort 10818 -ErrorAction Stop)}elseif(Get-Command Get-GuardTcpConnections -ErrorAction SilentlyContinue){@(Get-GuardTcpConnections -LocalPort 10818)}else{@(Get-NetTCPConnection -LocalPort 10818 -ErrorAction Stop)}
    }
    catch{if($_.CategoryInfo.Category -eq 'ObjectNotFound'){return};throw}
    $endpoints=@($rows|Where-Object {$_.RemotePort -eq 0 -and $_.RemoteAddress -in @('0.0.0.0','::')})
    if($endpoints.Count -and (Test-GuardLoopbackAccept)){$endpoints}
}
function Get-GuardProxyProcessIdentity($Listener) {
    $d=Get-GuardState;$core=Get-GuardCorePath $d;$cfg=Get-GuardPath 'private\proxy.json'
    if(-not $Listener -or $Listener.LocalAddress -ne '127.0.0.1'){throw 'Proxy absent or unexpected listeners.'}
    $live=Get-Process -Id $Listener.OwningProcess -ErrorAction Stop
    try {
        $null=$live.Handle
        $proc=Get-CimInstance Win32_Process -Filter "ProcessId=$($Listener.OwningProcess)" -ErrorAction Stop
        $command='^\s*"?'+[regex]::Escape($core)+'"?\s+run\s+-c\s+"'+[regex]::Escape($cfg)+'"\s*$'
        if(-not $proc -or $proc.ExecutablePath -ne $core -or $proc.CommandLine -notmatch $command -or $live.HasExited){throw 'Port belongs to another program or configuration.'}
        [pscustomobject]@{Pid=[int]$live.Id;Started=$live.StartTime.ToUniversalTime().ToString('o')}
    }finally{$live.Dispose()}
}
function Sync-GuardProxyProcess([switch]$SupervisorWorker) {
    Assert-GuardCore -ConfigurationOnly
    $listeners=@(Get-GuardListener)
    if($listeners.Count -ne 1){throw 'Proxy absent or unexpected listeners.'}
    $identity=Get-GuardProxyProcessIdentity $listeners[0]
    $path=Get-GuardPath 'private\proxy-process.json'
    $tracked=if(Test-Path -LiteralPath $path){Read-GuardJson $path}else{$null}
    try{$liveProc=Get-Process -Id $identity.Pid -ErrorAction SilentlyContinue;if($liveProc -is [Diagnostics.Process] -and $liveProc.PriorityClass -in @([Diagnostics.ProcessPriorityClass]::BelowNormal,[Diagnostics.ProcessPriorityClass]::Idle)){$liveProc.PriorityClass=[Diagnostics.ProcessPriorityClass]::Normal}}catch{}
    if($tracked -and $tracked.Pid -eq $identity.Pid -and ([datetime]$tracked.Started).ToUniversalTime().Ticks -eq ([datetime]$identity.Started).ToUniversalTime().Ticks){return $false}
    # 只接管已核验的同一路径、同一配置和真实端点；不根据陈旧 PID 结束任何进程。
    Write-GuardJson $path @{Pid=$identity.Pid;Started=$identity.Started;SupervisorOwned=[bool]$SupervisorWorker}
    return $true
}
function Assert-GuardCore([switch]$ConfigurationOnly,$ProcessIdentity=$null) {
    $d=Get-GuardState
    $core=Get-GuardCorePath $d
    $cfg=Get-GuardPath 'private\proxy.json'
    if ((Get-GuardHash $core) -ne $d.CoreHash -or (Get-GuardHash $cfg) -ne $d.ProxyConfigHash) { throw 'Proxy runtime or fixed config changed.' }
    $c=Read-GuardJson $cfg
    if((Get-GuardLifecycleValue $d 'ProxyEngine' 'sing-box') -eq 'xray'){Assert-GuardXrayNodePool $c $d}
    elseif (@($c.outbounds).Count -ne 1 -or $c.outbounds[0].type -ne 'vless' -or $c.outbounds[0].server -ne $d.ExpectedIp -or $c.route.final -ne 'fixed-vps') { throw 'Fixed outbound invariant failed.' }
    if((Get-GuardLifecycleValue $d 'ProxyEngine' 'sing-box') -eq 'sing-box' -and $d.PSObject.Properties['Reliability'] -and $d.Reliability.PSObject.Properties['Ipv4Only'] -and $d.Reliability.Ipv4Only) {
        if($c.dns.strategy -ne 'ipv4_only' -or @($c.route.rules).Count -ne 2 -or $c.route.rules[0].ip_version -ne 6 -or $c.route.rules[0].action -ne 'reject' -or $c.route.rules[1].action -ne 'resolve' -or $c.route.rules[1].strategy -ne 'ipv4_only'){throw 'IPv4-only proxy invariant failed.'}
    }
    $nicCmd=Get-Command Get-NetAdapter -ErrorAction SilentlyContinue
    if($nicCmd -and $nicCmd.ModuleName -ne 'NetAdapter'){
        $nic = Get-NetAdapter -Name $d.InterfaceName -ErrorAction Stop
        if ($nic.Status -ne 'Up' -or $nic.InterfaceGuid.ToString() -ne $d.InterfaceGuid) { throw 'Bound physical interface unavailable or replaced.' }
    } else {
        $nic = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object { $_.Name -eq $d.InterfaceName })
        if ($nic.Count -ne 1 -or $nic[0].OperationalStatus -ne [Net.NetworkInformation.OperationalStatus]::Up -or $nic[0].Id -ine $d.InterfaceGuid) { throw 'Bound physical interface unavailable or replaced.' }
    }
    if($ConfigurationOnly){return}
    $listeners=@(Get-GuardListener)
    if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -ne '127.0.0.1') { throw 'Proxy absent or unexpected listeners.' }
    $identity=Get-GuardProxyProcessIdentity $listeners[0]
    $runtime=if($ProcessIdentity){$ProcessIdentity}else{Read-GuardJson (Get-GuardPath 'private\proxy-process.json')}
    if ($runtime.Pid -ne $identity.Pid -or ([datetime]$runtime.Started).ToUniversalTime().Ticks -ne ([datetime]$identity.Started).ToUniversalTime().Ticks) { throw 'Proxy process identity does not match tracked instance.' }
}
function Start-GuardProxy([switch]$SupervisorWorker,[datetime]$DeadlineUtc=[datetime]::MaxValue) {
    $d=Get-GuardState
    if(-not $SupervisorWorker -and $d.PSObject.Properties['Reliability']) {
        if(Test-Path (Get-GuardPath 'private\safety-hold.json')){throw 'SafetyHold: reviewed maintenance is required before restarting protected traffic.'}
        $task=Get-ScheduledTask -TaskName $d.Reliability.TaskName -ErrorAction Stop
        Assert-GuardSupervisorTask $task $d
        if($task.State.ToString() -ne 'Running'){Start-ScheduledTask -TaskName $d.Reliability.TaskName}
        $null=Wait-GuardSupervisorReady -TimeoutSeconds 90 -DeadlineUtc $DeadlineUtc
        Assert-GuardCore
        return
    }
    $mutex=[Threading.Mutex]::new($false,'Local\ClaudeProGuardProxy-v1')
    $held=$false
    try {
    try{$held=$mutex.WaitOne(10000)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(-not $held){throw 'Dedicated proxy startup is busy.'}
    Assert-GuardCore -ConfigurationOnly
    if (@(Get-GuardListener).Count) { $null=Sync-GuardProxyProcess -SupervisorWorker:$SupervisorWorker; Assert-GuardCore; return }
    $core=Get-GuardCorePath $d
    if ((Get-GuardHash $core) -ne $d.CoreHash -or (Get-GuardHash (Get-GuardPath 'private\proxy.json')) -ne $d.ProxyConfigHash) { throw 'Proxy hash changed.' }
    $configured=@(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {$_.ExecutablePath -eq $core -and $_.CommandLine -match ('^\s*"?'+[regex]::Escape($core)+'"?\s+run\s+-c\s+"'+[regex]::Escape((Get-GuardPath 'private\proxy.json'))+'"\s*$')})
    if($configured.Count){throw 'Dedicated proxy is already running; listener could not be verified.'}
    $p=Start-Process -FilePath $core -ArgumentList @('run','-c',('"'+(Get-GuardPath 'private\proxy.json')+'"')) -WindowStyle Hidden -PassThru -RedirectStandardOutput (Get-GuardPath 'private\proxy.stdout.log') -RedirectStandardError (Get-GuardPath 'private\proxy.stderr.log')
    $committed=$false
    try {
        $null=$p.Handle
        try{if($p -is [Diagnostics.Process]){$p.PriorityClass=[Diagnostics.ProcessPriorityClass]::Normal}}catch{}
        $identity=[pscustomobject]@{Pid=$p.Id;Started=$p.StartTime.ToUniversalTime().ToString('o');SupervisorOwned=[bool]$SupervisorWorker}
        for ($i=0;$i -lt 30;$i++) { if($p.HasExited){throw 'Dedicated proxy failed to start.'}; if (@(Get-GuardListener).Count) { break }; Start-Sleep -Milliseconds 100 }
        Assert-GuardCore -ProcessIdentity $identity
        if($p.HasExited){throw 'Dedicated proxy failed to start.'}
        # 只有本次创建的进程已实际监听且全部核验通过后，才提交进程身份。
        Write-GuardJson (Get-GuardPath 'private\proxy-process.json') $identity
        $committed=$true
    }finally{if(-not $committed -and -not $p.HasExited){$p.Kill()};$p.Dispose()}
    } finally {if($held){$mutex.ReleaseMutex()};$mutex.Dispose()}
}
function Stop-GuardProxy {
    if (@(Get-GuardListener).Count) { Assert-GuardCore; $p=Read-GuardJson (Get-GuardPath 'private\proxy-process.json'); Stop-Process -Id $p.Pid }
}
function Stop-GuardProxyEmergency {
    $path=Get-GuardPath 'private\proxy-process.json'
    if(-not (Test-Path $path)){return}
    $tracked=Read-GuardJson $path
    $process=Get-CimInstance Win32_Process -Filter "ProcessId=$($tracked.Pid)" -ErrorAction SilentlyContinue
    $running=Get-Process -Id $tracked.Pid -ErrorAction SilentlyContinue
    if($process -and $running -and $process.ExecutablePath -eq (Get-GuardCorePath) -and $running.StartTime.ToUniversalTime().Ticks -eq ([datetime]$tracked.Started).ToUniversalTime().Ticks){Stop-Process -Id $tracked.Pid -ErrorAction SilentlyContinue}
}
function Invoke-GuardProbe([string]$Url,[string]$Proxy='http://127.0.0.1:10818',[int]$MaxTime=12) {
    $out=& (Get-GuardPath 'runtime\network-probe.exe') --silent --show-error --fail --connect-timeout 6 --max-time $MaxTime --proxy $Proxy --noproxy '' $Url 2>$null
    $code=$LASTEXITCODE
    [pscustomobject]@{ExitCode=$code;Body=($out -join "`n")}
}
function Resolve-GuardEgressProbes($Cloudflare,$Ipify,[string[]]$ExpectedIp) {
    $ip1='';$ip2=''
    if($Cloudflare.ExitCode -eq 0){$ip1=([regex]::Match($Cloudflare.Body,'(?m)^ip=(.+)$')).Groups[1].Value.Trim()}
    if($Ipify.ExitCode -eq 0){try{$ip2=[string](($Ipify.Body|ConvertFrom-Json).ip)}catch{}}
    $valid=@()
    foreach($value in @($ip1,$ip2)) {
        if($value) {
            $parsed=$null
            if([Net.IPAddress]::TryParse($value,[ref]$parsed)) {
                if($value -notin $ExpectedIp){throw 'Fixed egress mismatch; protected traffic must stop.'}
                $valid+=$value
            }
        }
    }
    if(-not $valid.Count){throw 'Neutral egress probes failed; desktop startup refused.'}
    [pscustomobject]@{Time=(Get-Date -Format o);CloudflareIp=$ip1;IpifyIp=$ip2;CloudflareCountry=([regex]::Match($Cloudflare.Body,'(?m)^loc=(.+)$')).Groups[1].Value.Trim();VerifiedProbeCount=$valid.Count;ProbeDegraded=($valid.Count -lt 2);CloudflareExitCode=$Cloudflare.ExitCode;IpifyExitCode=$Ipify.ExitCode}
}
function Test-GuardEgress {
    Assert-GuardCore
    $d=Get-GuardState
    $expected=@(Get-GuardExpectedIps $d)
    for($attempt=1;$attempt -le 2;$attempt++){
        $a=Invoke-GuardProbe 'https://www.cloudflare.com/cdn-cgi/trace'
        $b=Invoke-GuardProbe 'https://api.ipify.org?format=json'
        try { return (Resolve-GuardEgressProbes $a $b $expected) }
        catch {
            if($_.Exception.Message -match '^Neutral egress probes failed'){
                if($attempt -lt 2){ Start-Sleep -Milliseconds 1500; continue }
                throw ('Neutral egress probes failed; desktop startup refused. Cloudflare exit='+$a.ExitCode+'; Ipify exit='+$b.ExitCode+'.')
            }
            throw
        }
    }
}
function Test-GuardApiTransport {
    $code=& (Get-GuardPath 'runtime\network-probe.exe') --silent --show-error --connect-timeout 6 --max-time 12 --proxy 'http://127.0.0.1:10818' --noproxy '' --output NUL --write-out '%{http_code}' 'https://api.anthropic.com/v1/models' 2>$null
    $exit=$LASTEXITCODE
    $http=[string]($code -join '')
    [pscustomobject]@{Time=(Get-Date -Format o);CurlExitCode=$exit;HttpStatus=$http;TlsTransportReached=($exit -eq 0 -and $http -match '^[1-5][0-9]{2}$');AccountAcceptanceTested=$false}
}
function Get-GuardTimezoneForCountry([string]$CountryCode) {
    $cc=if([string]::IsNullOrWhiteSpace($CountryCode)){'US'}else{$CountryCode.Trim().ToUpperInvariant()}
    switch($cc){
        'US' {'America/Los_Angeles'}
        'CA' {'America/Toronto'}
        'GB' {'Europe/London'}
        'UK' {'Europe/London'}
        'DE' {'Europe/Berlin'}
        'FR' {'Europe/Paris'}
        'NL' {'Europe/Amsterdam'}
        'JP' {'Asia/Tokyo'}
        'SG' {'Asia/Singapore'}
        'KR' {'Asia/Seoul'}
        'AU' {'Australia/Sydney'}
        'TW' {'Asia/Taipei'}
        default {'America/Los_Angeles'}
    }
}
function New-GuardDesktopEnvironment($State) {
    $environment=@{}
    foreach ($k in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
        if ([string]$k -match '^(ANTHROPIC_|CLAUDE_CODE_|CLAUDE_CONFIG_DIR$|CLAUDE_ENV_FILE$|DISABLE_TELEMETRY$|DISABLE_GROWTHBOOK$|HTTP_PROXY$|HTTPS_PROXY$|ALL_PROXY$|NO_PROXY$|BEDROCK_|AWS_|GOOGLE_|VERTEX_|AZURE_|NODE_OPTIONS$|ELECTRON_RUN_AS_NODE$|NODE_TLS_REJECT_UNAUTHORIZED$|NODE_EXTRA_CA_CERTS$|SSL_CERT_|CURL_CA_BUNDLE$|REQUESTS_CA_BUNDLE$|GLOBAL_AGENT_HTTP_PROXY$|npm_config_(proxy|https_proxy|noproxy)$)') { $environment[[string]$k]=$null }
    }
    $environment['CLAUDE_CONFIG_DIR']=$State.ConfigDir
    $environment['DISABLE_AUTOUPDATER']='1'
    # 不注入 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC / DISABLE_TELEMETRY，
    # 避免 Claude Code 跳过远程特性开关（GrowthBook）导致会话 Remote Control 初始化失败；
    # 仍保留 DISABLE_AUTOUPDATER / DISABLE_ERROR_REPORTING 及全量代理、防火墙、WebRTC/DNS、TZ/LANG 围栏。
    $environment['DISABLE_ERROR_REPORTING']='1'
    $country='US'
    $egressFile=Get-GuardPath 'private\last-good-egress.json'
    if(Test-Path -LiteralPath $egressFile){
        try{
            $eg=Read-GuardJson $egressFile
            if($eg -and $eg.PSObject.Properties['CloudflareCountry'] -and -not [string]::IsNullOrWhiteSpace([string]$eg.CloudflareCountry)){$country=[string]$eg.CloudflareCountry}
        }catch{}
    }
    $environment['TZ']=Get-GuardTimezoneForCountry $country
    $environment['LANG']='en_US.UTF-8'
    foreach($key in @('HTTP_PROXY','HTTPS_PROXY','ALL_PROXY')){$environment[$key]=$State.ProxyUrl}
    $environment['NO_PROXY']='localhost,127.0.0.1,::1'
    $environment['NODE_TLS_REJECT_UNAUTHORIZED']='1'
    $environment
}
function Get-GuardRuleName([string]$Path) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $hex=[BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Path.ToLowerInvariant()))).Replace('-',''); 'ClaudeProGuard-'+$hex.Substring(0,20) } finally { $sha.Dispose() }
}
function Assert-GuardRule([string]$Path,[object[]]$ActiveRules=$null,$Snapshot=$null) {
    $name=Get-GuardRuleName $Path
    $r=if($null -ne $ActiveRules){Select-UniqueFirewallRule $ActiveRules $name}else{Get-NetFirewallRule -PolicyStore ActiveStore -Name $name -ErrorAction Stop}
    Confirm-DirectFirewallRule $r $Path $Snapshot
}
function Confirm-DirectFirewallRule($r,[string]$Path,$Snapshot=$null) {
    $app=$r | Get-NetFirewallApplicationFilter -ErrorAction Stop
    $addr=$r | Get-NetFirewallAddressFilter
    $port=$r | Get-NetFirewallPortFilter
    if ($r.Enabled.ToString() -ne 'True' -or $r.Direction.ToString() -ne 'Outbound' -or $r.Action.ToString() -ne 'Block' -or $r.Profile.ToString() -ne 'Any' -or $app.Program -ne $Path -or $port.Protocol.ToString() -ne 'Any') { throw 'Firewall rule is incomplete or changed.' }
    $actual=@($addr.RemoteAddress | Sort-Object)
    # Windows may normalize ranges; compare to the persistent, system-normalized snapshot.
    $snap=if($null -ne $Snapshot){$Snapshot}else{Read-GuardJson (Get-GuardPath 'private\firewall.json')}
    $s=@($snap.Rules | Where-Object { $_.Path -eq $Path -and $_.Name -eq (Get-GuardRuleName $Path) })
    if ($s.Count -ne 1 -or @(Compare-Object $actual @($s[0].RemoteAddress | Sort-Object)).Count) { throw 'Firewall address coverage changed.' }
}
function Install-GuardFirewall([hashtable]$RuleSnapshot=$null) {
    if (-not (Test-GuardAdmin)) { throw 'Administrator rights required to install firewall rules.' }
    $d=Get-GuardState
    $current=Get-GuardDesktop
    if ($current.Path -ne $d.Desktop.Path -or $current.Hash -ne $d.Desktop.Hash) { throw 'Desktop changed since preparation; review and reinitialize coverage.' }
    $paths=@(@($d.Desktop.Path,(Get-GuardPath 'runtime\network-probe.exe')) + @($d.CodePaths) + @(Get-GuardAuxiliaryPaths $d) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    # 一次性枚举既有规则，避免逐条按名称扫描防火墙存储导致安装阶段耗尽预算。
    $existingRules=@(Get-NetFirewallRule -Name 'ClaudeProGuard*' -ErrorAction SilentlyContinue)
    $existingByName=@{}
    foreach($er in $existingRules){
        if(-not $existingByName.ContainsKey($er.Name)){$existingByName[$er.Name]=@()}
        $existingByName[$er.Name]+=@($er)
    }
    foreach ($path in $paths) {
        $name=Get-GuardRuleName $path
        $existingList=@(if($existingByName.ContainsKey($name)){$existingByName[$name]})
        if($existingList.Count -gt 1){throw "Firewall rule missing or ambiguous: $name"}
        $existing=if($existingList.Count -eq 1){$existingList[0]}else{$null}
        if ($existing -and $existing.Group -ne $script:Group) { throw 'Firewall rule name collision.' }
        if (-not $existing) {
            New-NetFirewallRule -Name $name -DisplayName ('Claude Pro guard: '+[IO.Path]::GetFileName($path)) -Group $script:Group -Direction Outbound -Action Block -Enabled True -Profile Any -Program $path -Protocol Any -RemoteAddress $script:RemoteRanges | Out-Null
        } else {
            Set-NetFirewallRule -InputObject $existing -Direction Outbound -Action Block -Enabled True -Profile Any -Program $path -Protocol Any -RemoteAddress $script:RemoteRanges | Out-Null
        }
        foreach($protocol in @('TCP','UDP')) {
            $proxyName='ClaudeProGuardProxy-'+$protocol+'-'+$name.Substring('ClaudeProGuard-'.Length)
            $proxyList=@(if($existingByName.ContainsKey($proxyName)){$existingByName[$proxyName]})
            if($proxyList.Count -gt 1){throw "Firewall rule missing or ambiguous: $proxyName"}
            $proxyRule=if($proxyList.Count -eq 1){$proxyList[0]}else{$null}
            if($proxyRule -and $proxyRule.Group -ne $script:Group){throw 'Alternative proxy rule name collision.'}
            if($proxyRule){
                Set-NetFirewallRule -InputObject $proxyRule -Direction Outbound -Action Block -Enabled True -Profile Any -Program $path -Protocol $protocol -RemoteAddress @('127.0.0.0/8') -RemotePort @('10808','10813') | Out-Null
            }else{
                New-NetFirewallRule -Name $proxyName -DisplayName 'Claude Pro: block shared proxy' -Group $script:Group -Direction Outbound -Action Block -Enabled True -Profile Any -Program $path -Protocol $protocol -RemoteAddress @('127.0.0.0/8') -RemotePort @('10808','10813') | Out-Null
            }
        }
    }
    # 写入后对 ActiveStore 做一次实时枚举，同步提取规范化地址范围并校验全部目标规则。
    $activeRules=@(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'ClaudeProGuard*' -ErrorAction Stop)
    $records=@()
    foreach ($path in $paths) {
        $name=Get-GuardRuleName $path
        $r=Select-UniqueFirewallRule $activeRules $name
        $records+=@{Name=$name;Path=$path;RemoteAddress=@(($r | Get-NetFirewallAddressFilter).RemoteAddress)}
        foreach($protocol in @('TCP','UDP')) {
            $proxyName='ClaudeProGuardProxy-'+$protocol+'-'+$name.Substring('ClaudeProGuard-'.Length)
            $records+=@{Name=$proxyName;Path=$path;Purpose='shared-proxy-block';RemoteAddress=@('127.0.0.0/8')}
        }
    }
    Write-GuardJson (Get-GuardPath 'private\firewall.json') @{Created=(Get-Date -Format o);Rules=$records;RequestedRanges=$script:RemoteRanges}
    $snap=Read-GuardJson (Get-GuardPath 'private\firewall.json')
    if($null -ne $RuleSnapshot){$RuleSnapshot['Rules']=$activeRules;$RuleSnapshot['Snapshot']=$snap}
    foreach ($path in $paths) { Assert-GuardRule $path $activeRules $snap }
    $d.FirewallInstalled=$true
    Write-GuardJson (Get-GuardPath 'private\deployment.json') $d
}
function Assert-GuardFirewall([switch]$DesktopOnly,[hashtable]$RuleSnapshot=$null) {
    $d=Get-GuardState
    foreach ($p in Get-NetFirewallProfile -PolicyStore ActiveStore) { if ($p.Enabled.ToString() -ne 'True') { throw 'A firewall profile is disabled.' } }
    $current=Get-GuardDesktop
    if ($current.Path -ne $d.Desktop.Path -or $current.Version -ne $d.Desktop.Version -or $current.Hash -ne $d.Desktop.Hash) { throw 'Desktop updated; this version is not approved. Do not launch until coverage is refreshed.' }
    $paths=@($current.Path) + @(Get-GuardAuxiliaryPaths $d)
    if (-not $DesktopOnly) {
        if ($d.CodeCoverage -notin @('prepared','verified') -or @($d.CodePaths).Count -eq 0) { throw 'Actual local Code runtime coverage is not verified. Pro launcher is locked.' }
        $paths+=@($d.CodePaths)
    }
    $paths=@($paths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
    # One live ActiveStore enumeration per invocation. Select by exact name before
    # obtaining filters from each concrete rule object; never reuse a previous round.
    $snap=Read-GuardJson (Get-GuardPath 'private\firewall.json')
    $rules=@(Get-NetFirewallRule -PolicyStore ActiveStore -Name 'ClaudeProGuard*' -ErrorAction Stop)
    if($null -ne $RuleSnapshot){$RuleSnapshot['Rules']=$rules;$RuleSnapshot['Snapshot']=$snap}
    foreach($path in $paths){
        $name=Get-GuardRuleName $path
        $direct=Select-UniqueFirewallRule $rules $name
        Confirm-DirectFirewallRule $direct $path $snap
        foreach($protocol in 'TCP','UDP'){
            $proxyName='ClaudeProGuardProxy-'+$protocol+'-'+$name.Substring('ClaudeProGuard-'.Length)
            $proxyRule=Select-UniqueFirewallRule $rules $proxyName
            Confirm-ProxyFirewallRule $proxyRule $path $protocol
        }
    }
    if(-not $DesktopOnly){
        Import-Module (Join-Path $script:Root 'ClaudeCodeGate.psm1')
        Assert-CodePrepared $rules $snap
    }
}
function Select-UniqueFirewallRule($Rules,[string]$Name) {
    $matches=@($Rules | Where-Object Name -eq $Name)
    if($matches.Count -ne 1){throw "Firewall rule missing or ambiguous: $Name"}
    $matches[0]
}
function Assert-GuardSharedProxyBlock([string]$Path,[object[]]$ActiveRules=$null) {
    foreach($protocol in @('TCP','UDP')) {
        $name=Get-GuardRuleName $Path
        $proxyName='ClaudeProGuardProxy-'+$protocol+'-'+$name.Substring('ClaudeProGuard-'.Length)
        $r=if($null -ne $ActiveRules){Select-UniqueFirewallRule $ActiveRules $proxyName}else{Get-NetFirewallRule -PolicyStore ActiveStore -Name $proxyName -ErrorAction Stop}
        Confirm-ProxyFirewallRule $r $Path $protocol
    }
}
function Confirm-ProxyFirewallRule($r,[string]$Path,[string]$protocol) {
    $app=$r|Get-NetFirewallApplicationFilter;$port=$r|Get-NetFirewallPortFilter;$addr=$r|Get-NetFirewallAddressFilter
    $loopbackOnly=(@($addr.RemoteAddress).Count -eq 1 -and @($addr.RemoteAddress)[0] -in @('127.0.0.0/8','127.0.0.0/255.0.0.0'))
    if($r.Enabled.ToString() -ne 'True' -or $r.Action.ToString() -ne 'Block' -or $r.Direction.ToString() -ne 'Outbound' -or $r.Profile.ToString() -ne 'Any' -or $app.Program -ne $Path -or $port.Protocol.ToString() -ne $protocol -or @(Compare-Object @($port.RemotePort|Sort-Object) @('10808','10813')).Count -or -not $loopbackOnly){throw 'Shared proxy exclusion rule is missing or changed.'}
}
function Get-GuardDesktopProcesses {
    $d=Get-GuardState
    @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -eq $d.Desktop.Path })
}
function Get-GuardDesktopNetwork([int]$ProcessId) {
    $d=Get-GuardState
    $processes=@(Get-GuardDesktopProcesses)
    $main=@($processes|Where-Object ProcessId -eq $ProcessId)
    # CIM process metadata can briefly be absent just after CreateProcess.
    if($main.Count -ne 1 -or [string]::IsNullOrWhiteSpace($main[0].CommandLine)){
        return [pscustomobject]@{Time=(Get-Date -Format o);Pid=$ProcessId;Initializing=$true;ExpectedProxyObserved=$false;UnexpectedConnections=@();Connections=@()}
    }
    if($main[0].CommandLine -notmatch '--proxy-server=http://127.0.0.1:10818'){throw 'Protected Desktop fixed proxy argument is missing.'}
    $connections=@((Get-GuardTcpConnections)|Where-Object {$_.OwningProcess -in @($processes.ProcessId) -and $_.State -in 'Established','SynSent'}|Select-Object OwningProcess,@{n='State';e={$_.State.ToString()}},RemoteAddress,RemotePort)
    $unexpected=@($connections|Where-Object {($_.RemoteAddress -ne '::1' -and $_.RemoteAddress -notlike '127.*' -and $_.RemoteAddress -notlike '::ffff:127.*') -or $_.RemotePort -in @(10808,10813)})
    $network=@($processes|Where-Object {$_.CommandLine -match 'network.mojom.NetworkService'})
    $fixed=@($connections|Where-Object {$_.OwningProcess -in @($network.ProcessId) -and $_.RemoteAddress -eq '127.0.0.1' -and $_.RemotePort -eq 10818 -and $_.State -eq 'Established'})
    [pscustomobject]@{Time=(Get-Date -Format o);Pid=$ProcessId;Initializing=$false;ExpectedProxyObserved=($fixed.Count -gt 0);UnexpectedConnections=$unexpected;Connections=$connections}
}
function Assert-GuardDesktopNetwork([int]$ProcessId,[datetime]$DeadlineUtc=[datetime]::MaxValue) {
    $watch=[Diagnostics.Stopwatch]::StartNew()
    do {
        $snapshot=Get-GuardDesktopNetwork $ProcessId
        if($snapshot.UnexpectedConnections.Count){throw 'Unexpected Desktop network path observed; do not continue login.'}
        if($snapshot.ExpectedProxyObserved){
            Write-GuardJson (Get-GuardPath 'evidence\startup-network.json') $snapshot
            return
        }
        $alive=Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if(-not $alive -and $watch.Elapsed.TotalSeconds -ge 1){
            $stderrPath=Get-GuardPath 'private\desktop.stderr.log'
            $stderrHint=''
            if(Test-Path -LiteralPath $stderrPath){
                try{
                    $firstLine=@(Get-Content -LiteralPath $stderrPath -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -First 1
                    if($firstLine){$stderrHint=' ('+$firstLine.Trim()+')'}
                }catch{}
            }
            throw ('Desktop exited before proxy connection could be verified'+$stderrHint+'.')
        }
        Start-Sleep -Milliseconds 750
    } while($watch.Elapsed.TotalSeconds -lt 45 -and [datetime]::UtcNow -lt $DeadlineUtc)
    throw 'Actual Desktop proxy connection could not be verified; do not continue login.'
}
function Start-GuardDesktop([datetime]$DeadlineUtc=[datetime]::MaxValue) {
    Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Runtime.psm1')
    $null=Resolve-GuardReaderPython
    Assert-GuardPolicy
    Assert-GuardFirewall
    Start-GuardProxy -DeadlineUtc $DeadlineUtc
    $egress=Get-GuardVerifiedEgress
    if (@(Get-GuardDesktopProcesses).Count) { throw 'Claude is already running. Fully exit it before using this launcher.' }
    $d=Get-GuardState
    # Process-only environment: do not modify global/user environment or the ordinary CLI.
    $environment=New-GuardDesktopEnvironment $d
    # Separate log files prevent a long-lived Desktop from keeping the launcher's JSON pipes open.
    # 注意：Claude Desktop 19.x 明确拒绝 host-resolver-rules 等网络覆写调试参数；
    # HTTP 代理（--proxy-server）已将域名解析托管至专用 Xray，叠加客户端内置 dnsPrefetchingEnabled=false
    # 与全包 39 条防火墙规则已阻断所有非回环 UDP/TCP 出站，无需传递被官方拒启的开关。
    $arguments=@(
        ('--proxy-server='+$d.ProxyUrl),
        '--proxy-bypass-list=localhost;127.0.0.1;[::1]',
        '--disable-quic',
        '--force-webrtc-ip-handling-policy=disable_non_proxied_udp',
        '--lang=en-US'
    )
    $proc=Start-Process -FilePath $d.Desktop.Path -WorkingDirectory $script:Root -ArgumentList $arguments -Environment $environment -WindowStyle Normal -PassThru -RedirectStandardOutput (Get-GuardPath 'private\desktop.stdout.log') -RedirectStandardError (Get-GuardPath 'private\desktop.stderr.log')
    Write-GuardJson (Get-GuardPath 'evidence\last-launch.json') @{Time=(Get-Date -Format o);Pid=$proc.Id;ProcessStart=$proc.StartTime.ToUniversalTime().ToString('o');Path=$d.Desktop.Path;ConfigDir=$d.ConfigDir;Proxy=$d.ProxyUrl;Egress=$egress;Mode='pro-local-code';RealCodeSessionVerified=(Test-GuardLocalCodeAcceptance)}
    try {
        Assert-GuardDesktopNetwork $proc.Id -DeadlineUtc $DeadlineUtc
        Assert-GuardLaunchedRuntime $proc.Id $proc.StartTime $DeadlineUtc
        $null=Get-GuardVerifiedEgress
    } catch {
        $launchErr=$_.Exception.Message
        $stoppedPids=@($proc.Id)
        # This launch began with no existing Desktop. Stop only its exact executable tree.
        $owned=@(Get-GuardDesktopProcesses)
        $main=@($owned|Where-Object ProcessId -eq $proc.Id)
        if($main.Count -eq 1 -and (Get-Process -Id $proc.Id).StartTime.ToUniversalTime().Ticks -eq $proc.StartTime.ToUniversalTime().Ticks){
            $allowed=@($proc.Id)
            do{$added=@($owned|Where-Object {$_.ParentProcessId -in $allowed -and $_.ProcessId -notin $allowed}|ForEach-Object {$_.ProcessId});$allowed+=$added}while($added.Count)
            $stoppedPids=@($allowed)
            foreach($ownedPid in $allowed){Stop-Process -Id $ownedPid -ErrorAction SilentlyContinue}
        }
        try {
            $exitMod=Get-GuardPath 'ClaudeGuard-ExitLog.psm1'
            if(Test-Path -LiteralPath $exitMod){
                Import-Module $exitMod -Force -ErrorAction SilentlyContinue
                $stderrText=$null
                $stderrFile=Get-GuardPath 'private\desktop.stderr.log'
                if(Test-Path -LiteralPath $stderrFile){
                    $line=@(Get-Content -LiteralPath $stderrFile -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -First 2
                    if($line){$stderrText=($line -join ' | ')}
                }
                $dur=try{[Math]::Max(0.0,([datetime]::UtcNow-$proc.StartTime.ToUniversalTime()).TotalSeconds)}catch{$null}
                $exitCode=try{if($proc.HasExited){[int]$proc.ExitCode}else{$null}}catch{$null}
                $null=Write-GuardExitEvent -Category 'LaunchFailed' -Source 'Start-GuardDesktop' -Trigger 'LaunchVerificationFailed' -Reason ('安全入口启动后核验未通过，已停止本次会话：'+$launchErr) -ProcessId $proc.Id -AffectedPids $stoppedPids -ProcessStartedUtc $proc.StartTime.ToUniversalTime().ToString('o') -ExitCode $exitCode -DurationSeconds $dur -Evidence ([pscustomobject]@{StderrHint=$stderrText}) -RegisterSuppress -RootPath $script:Root
            }
        } catch {}
        throw
    }
    $proc.Id
}
Export-ModuleMember -Function *-Guard*
