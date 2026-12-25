[CmdletBinding()]
param(
    [ValidateRange(1, 500)][int]$Limit = 30,
    [switch]$CrashesOnly,
    [switch]$AsJson,
    [string]$ProjectRoot = $PSScriptRoot
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-ExitLog.psm1') -Force

$events = @(Get-GuardExitEvents -Limit $Limit -CrashesOnly:$CrashesOnly -RootPath $ProjectRoot)
$logPath = Join-Path $ProjectRoot 'private\claude-exit.log'

if ($AsJson) {
    [pscustomobject]@{
        LogFile     = $logPath
        CrashesOnly = [bool]$CrashesOnly
        Count       = $events.Count
        Events      = $events
    } | ConvertTo-Json -Depth 10
    exit 0
}

Write-Output ('Claude 闪退与退出诊断日志：{0}' -f $logPath)
if ($events.Count -eq 0) {
    if ($CrashesOnly) {
        Write-Output '当前暂无闪退或异常退出记录。'
    } else {
        Write-Output '当前暂无 Claude 退出记录。运行后如发生闪退、崩溃或被保护终止，将自动记录时间和原因。'
    }
    exit 0
}

foreach ($ev in $events) {
    $dur = if ($null -ne $ev.DurationSeconds) { ' · 运行=' + (Format-GuardExitDuration $ev.DurationSeconds) } else { '' }
    $code = if ($ev.ExitCodeHex) { (' · 退出码={0}({1})' -f $ev.ExitCode, $ev.ExitCodeHex) } else { '' }
    $pidPart = if ($ev.Pid) { 'PID=' + $ev.Pid } else { 'PID=未知' }
    Write-Output ('[{0}] 【{1}】 {2}{3}{4}' -f $ev.LocalTime, $ev.CategoryLabel, $pidPart, $dur, $code)
    Write-Output ('    原因：{0}' -f $ev.Reason)
    if ($ev.Evidence) {
        $notes = [Collections.Generic.List[string]]::new()
        if ($ev.Evidence.PSObject.Properties['CrashDumps'] -and @($ev.Evidence.CrashDumps).Count -gt 0) { $notes.Add('崩溃转储: ' + (@($ev.Evidence.CrashDumps) -join '; ')) }
        if ($ev.Evidence.PSObject.Properties['WindowsEvents'] -and @($ev.Evidence.WindowsEvents).Count -gt 0) { $notes.Add('系统事件: ' + (@($ev.Evidence.WindowsEvents) -join ' || ')) }
        if ($ev.Evidence.PSObject.Properties['LastMemorySummary'] -and -not [string]::IsNullOrWhiteSpace([string]$ev.Evidence.LastMemorySummary)) { $notes.Add([string]$ev.Evidence.LastMemorySummary) }
        if ($ev.Evidence.PSObject.Properties['StderrHint'] -and -not [string]::IsNullOrWhiteSpace([string]$ev.Evidence.StderrHint)) { $notes.Add('stderr: ' + [string]$ev.Evidence.StderrHint) }
        if ($ev.Evidence.PSObject.Properties['MainLogSignals'] -and @($ev.Evidence.MainLogSignals).Count -gt 0) { $notes.Add('日志线索: ' + (@($ev.Evidence.MainLogSignals) -join ' || ')) }
        if ($ev.Evidence.PSObject.Properties['Detail'] -and -not [string]::IsNullOrWhiteSpace([string]$ev.Evidence.Detail)) { $notes.Add('详情: ' + [string]$ev.Evidence.Detail) }
        if ($notes.Count -gt 0) {
            Write-Output ('    证据：{0}' -f ($notes -join ' | '))
        }
    }
}
