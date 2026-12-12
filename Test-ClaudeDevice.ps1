[CmdletBinding()]
param([switch]$AsObject)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Runtime.psm1') -Force -DisableNameChecking
$checks=[Collections.Generic.List[string]]::new()
$issues=[Collections.Generic.List[string]]::new()
function Invoke-DeviceCheck([string]$Label,[scriptblock]$Test,[string]$Hint) {
    try {
        $null=& $Test
        $checks.Add($Label+'    通过')
    } catch {
        $checks.Add($Label+'    '+$Hint)
        $issues.Add($Label)
    }
}

$state=Get-GuardState
$before=Get-GuardHash (Get-GuardPath 'private\deployment.json')
Invoke-DeviceCheck '系统与账号' {
    if(-not [Environment]::Is64BitProcess -or $PSVersionTable.PSVersion -lt [version]'7.4' -or
        $state.UserSid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value){throw 'Wrong deployment environment'}
    Assert-GuardReliabilityFiles $state
} '请核对 x64、PowerShell 7.4+、安装路径和部署账号'
Invoke-DeviceCheck '运行依赖' {
    Resolve-GuardReaderPython
    $node=(Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    & $node -e "process.exit(typeof require('node:zlib').createZstdDecompress === 'function' ? 0 : 1)"
    if($LASTEXITCODE){throw 'Missing Node.js Zstandard support'}
} '请检查 64 位 Python 3 和支持 Zstandard 的 Node.js'
Invoke-DeviceCheck '网络与策略' {
    Assert-GuardPolicy
    Assert-GuardCore
} '请核对本机网卡、专用连接和客户端策略'
Invoke-DeviceCheck '防火墙与 Code' {
    $actual=@(Get-GuardDesktopAuxiliaryExecutables $state.Desktop.Path)
    $approved=@(Get-GuardAuxiliaryPaths $state)
    if($actual.Count -ne $approved.Count -or @($actual|Where-Object {$_ -notin $approved}).Count){throw 'Auxiliary coverage changed'}
    $rules=@{}
    Assert-GuardFirewall -RuleSnapshot $rules
    $probe=Get-GuardPath 'runtime\network-probe.exe'
    Assert-GuardRule $probe $rules.Rules $rules.Snapshot
    Assert-GuardSharedProxyBlock $probe $rules.Rules
} '覆盖范围或文件有变化，请核对后维护版本'
Invoke-DeviceCheck '离线恢复包' {
    $digest=$state.CodeGate.CompressedHash
    if($digest -notmatch '^[0-9a-f]{64}$' -or (Get-GuardHash (Get-GuardPath ('private\code-'+$digest+'.zst'))) -ne $digest){throw 'Recovery archive mismatch'}
} '当前 Code 恢复包缺失或校验失败'
$snapshot=Get-GuardSupervisorSnapshot
$operation=Get-GuardMaintenanceSnapshot
Invoke-DeviceCheck '后台守护' {
    if(-not $snapshot.Ready -or $snapshot.Kind -ne 'Healthy' -or $operation.Active -or $operation.Interrupted -or
        ($operation.Operation -and ($operation.Operation.RecoveryRequired -or $operation.Operation.Status -ne 'Completed')) -or
        $before -ne (Get-GuardHash (Get-GuardPath 'private\deployment.json'))){throw 'Supervisor or deployment is not stable'}
} '请查看主窗口中的守护状态和维护进度'
if($AsObject){
    [pscustomobject]@{Passed=($issues.Count -eq 0);FailedChecks=$issues.ToArray();Snapshot=$snapshot;DeploymentHash=$before}
}else{
    # A hidden pwsh.exe can inherit an OEM code page instead of the launcher's UTF-8 reader.
    if([Console]::IsOutputRedirected){[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)}
    $checks -join [Environment]::NewLine
}
