# Isolated regression suite for Claude exit/crash diagnostic logging (ClaudeGuard-ExitLog.psm1 & Get-ClaudeExitLog.ps1).
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-ExitLog.psm1') -Force
$checks = [Collections.Generic.List[string]]::new()
function Require([bool]$Ok, [string]$Name) {
    if (-not $Ok) { throw ('ExitLog regression failed: ' + $Name) }
    $checks.Add($Name)
}

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('ClaudeExitLog-' + [guid]::NewGuid().ToString('N'))
$privateDir = Join-Path $scratch 'private'
$crashDir = Join-Path $scratch 'crashpad'
New-Item -ItemType Directory -Path $privateDir, $crashDir -Force | Out-Null

try {
    # 1. Exit code decoding accuracy
    $av = Resolve-GuardExitCodeInfo (-1073741819)
    Require ($av.Hex -eq '0xC0000005' -and $av.Kind -eq 'Crash' -and $av.Label -like '*ACCESS_VIOLATION*') 'decode-access-violation-crash'
    $oom = Resolve-GuardExitCodeInfo (-536870904)
    Require ($oom.Hex -eq '0xE0000008' -and $oom.Kind -eq 'Crash' -and $oom.Label -like '*OOM*') 'decode-v8-oom-crash'
    $okCode = Resolve-GuardExitCodeInfo 0
    Require ($okCode.Hex -eq '0x00000000' -and $okCode.Kind -eq 'Normal') 'decode-normal-exit-zero'
    $extCode = Resolve-GuardExitCodeInfo (-1073741510)
    Require ($extCode.Hex -eq '0xC000013A' -and $extCode.Kind -eq 'External') 'decode-external-ctrl-c'

    # 2. Supervisor-initiated termination logs reason + suppresses duplicate watcher entry
    $t1 = [datetime]::UtcNow.AddMinutes(-5)
    $ev1 = Write-GuardExitEvent -Category 'GuardTerminated' -Source 'Supervisor' -Trigger 'SafetyHold' -Reason '安全暂停保护终止：Fixed egress mismatch (sk-ant-secret123456789)' -ProcessId 41001 -AffectedPids @(41001, 41002) -RegisterSuppress -RootPath $scratch -OccurredAtUtc $t1
    Require ($ev1.Category -eq 'GuardTerminated' -and $ev1.IsUnexpected -eq $true -and $ev1.Reason -notlike '*sk-ant-secret*' -and $ev1.Reason -like '*REDACTED*') 'supervisor-stop-redacts-secrets'
    Require (Test-GuardSuppressedExitPid -ProcessId 41001 -RootPath $scratch -NowUtc $t1.AddSeconds(10)) 'suppressed-pid-prevents-duplicate-within-ttl'
    $dup = Write-GuardObservedDesktopExit -ProcessId 41001 -StartedUtc $t1.AddMinutes(-30) -ExitTimeUtc $t1.AddSeconds(5) -ExitCode (-1) -RootPath $scratch -ClaudeMainLogPath (Join-Path $scratch 'missing.log') -CrashpadDir $crashDir -SkipWindowsEventLog
    Require ($null -eq $dup) 'observed-exit-deduplicates-guard-terminated-pid'

    # 3. Observed Crash with Crashpad dump + main.log memory & crash signals
    $t2 = [datetime]::UtcNow.AddMinutes(-2)
    $dmpPath = Join-Path $crashDir 'ab12cd34.dmp'
    [IO.File]::WriteAllBytes($dmpPath, [byte[]]@(1, 2, 3, 4, 5, 6))
    (Get-Item -LiteralPath $dmpPath).LastWriteTimeUtc = $t2
    $mainLog = Join-Path $scratch 'main.log'
    @(
        '2026-12-25 00:50:00 [info] [process-memory] trigger=interval tree_rss_sum=18420MB tree_footprint_sum=14000MB sys_free=1200MB/65231MB',
        '2026-12-25 00:50:10 [error] [renderer] render-process-gone reason=oom exitCode=-536870904'
    ) | Set-Content -LiteralPath $mainLog -Encoding UTF8

    $evCrash = Write-GuardObservedDesktopExit -ProcessId 42001 -StartedUtc $t2.AddMinutes(-45) -ExitTimeUtc $t2 -ExitCode (-536870904) -RootPath $scratch -ClaudeMainLogPath $mainLog -CrashpadDir $crashDir -SkipWindowsEventLog
    Require ($evCrash.Category -eq 'Crash' -and $evCrash.IsUnexpected -eq $true -and $evCrash.ExitCodeHex -eq '0xE0000008') 'observed-oom-crash-classified'
    Require ($evCrash.Reason -like '*OOM*' -and $evCrash.Reason -like '*Crashpad*' -and $evCrash.Reason -like '*18420MB*') 'observed-crash-includes-memory-and-crashpad-reason'
    Require (@($evCrash.Evidence.CrashDumps).Count -eq 1 -and @($evCrash.Evidence.MainLogSignals).Count -ge 1) 'observed-crash-captures-evidence-artifacts'

    # 4. Normal exit (exit code 0 + before-quit signal, no fresh crashpad dump)
    $t3 = [datetime]::UtcNow
    $mainLogNormal = Join-Path $scratch 'main-normal.log'
    @('2026-12-25 01:00:00 [info] app before-quit triggered by user') | Set-Content -LiteralPath $mainLogNormal -Encoding UTF8
    $evNormal = Write-GuardObservedDesktopExit -ProcessId 43001 -StartedUtc $t3.AddMinutes(-10) -ExitTimeUtc $t3 -ExitCode 0 -RootPath $scratch -ClaudeMainLogPath $mainLogNormal -CrashpadDir (Join-Path $scratch 'empty-crashpad') -SkipWindowsEventLog
    Require ($evNormal.Category -eq 'NormalExit' -and $evNormal.IsUnexpected -eq $false -and $evNormal.Reason -like '*正常关闭*') 'observed-normal-exit-classified'

    # 5. Query API and CLI script (-CrashesOnly vs all, newest-first order)
    $all = @(Get-GuardExitEvents -Limit 10 -RootPath $scratch)
    $onlyCrashes = @(Get-GuardExitEvents -Limit 10 -CrashesOnly -RootPath $scratch)
    Require ($all.Count -eq 3 -and $all[0].Category -eq 'NormalExit' -and $all[1].Category -eq 'Crash' -and $all[2].Category -eq 'GuardTerminated') 'events-returned-newest-first'
    Require ($onlyCrashes.Count -eq 2 -and (@($onlyCrashes | Where-Object { $_.Category -eq 'NormalExit' }).Count -eq 0)) 'crashes-only-filter-excludes-normal-exit'

    $textLog = Get-Content -LiteralPath (Join-Path $privateDir 'claude-exit.log') -Raw
    Require ($textLog.Contains('【保护守护终止】') -and $textLog.Contains('【Claude 崩溃闪退】') -and $textLog.Contains('【正常退出】')) 'human-readable-log-contains-chinese-categories'

    $cliJson = (& (Join-Path $PSScriptRoot 'Get-ClaudeExitLog.ps1') -ProjectRoot $scratch -CrashesOnly -AsJson) | ConvertFrom-Json
    Require ($cliJson.Count -eq 2 -and $cliJson.CrashesOnly -eq $true -and $cliJson.Events[0].Category -eq 'Crash') 'cli-query-script-json-works'

    $cliText = (& (Join-Path $PSScriptRoot 'Get-ClaudeExitLog.ps1') -ProjectRoot $scratch -CrashesOnly) -join "`n"
    Require ($cliText.Contains('Claude 崩溃闪退') -and -not $cliText.Contains('正常退出')) 'cli-query-script-text-filters-crashes'

    [pscustomobject]@{ Passed = $true; FixtureOnly = $true; Count = $checks.Count; Checks = $checks.ToArray() } | ConvertTo-Json -Depth 4
} finally {
    $full = [IO.Path]::GetFullPath($scratch)
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if (-not $full.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^ClaudeExitLog-[a-f0-9]{32}$') {
        throw 'Unsafe scratch cleanup.'
    }
    Remove-Item -LiteralPath $full -Recurse -Force
}
