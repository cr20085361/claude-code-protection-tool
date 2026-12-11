[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$SkipFirewall
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Cleanup.psm1') -Force
$d=Get-GuardState
if([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $d.UserSid){throw 'Cleanup requires the original Windows account.'}
$result=Invoke-GuardOldVersionCleanup -Root $PSScriptRoot -IncludeFirewall:(-not $SkipFirewall) -DryRun:$DryRun
$result | ConvertTo-Json -Depth 6
if(-not $result.Success){exit 1}
