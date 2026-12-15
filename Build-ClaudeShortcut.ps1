[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(ParameterSetName='Build')][switch]$CompileOnly,
    [Parameter(ParameterSetName='Build')][switch]$LauncherOnly,
    [Parameter(ParameterSetName='Repair',Mandatory)][switch]$ShortcutOnly,
    [string]$ShortcutDirectory
)
$ErrorActionPreference='Stop'
$checker=Join-Path $PSScriptRoot 'Test-ClaudeIterationVersion.ps1'
$versionCheck=& $checker
if(-not $versionCheck.Passed){throw 'Iteration version consistency check failed.'}
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force -DisableNameChecking

# A source checkout has no private data. Building UI assets must not initialize
# the machine or invent an approved shell. Installed machines retain their checks.
$pwsh=$null
if(Test-Path -LiteralPath (Get-GuardPath 'private\deployment.json')){
    $state=Get-GuardState
    if($state.UserSid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value){throw 'Use the deployment account.'}
    $pwsh=Get-GuardApprovedShellPath $state.Reliability
}
$iconPath=Join-Path $PSScriptRoot 'ClaudeGuard.ico'
$iconHash=(Get-FileHash -LiteralPath $iconPath).Hash
if($iconHash -ne 'BE37616997C75515CF43E2AC7A8805B05D4EC117BCB1F9341E253D2A492B5EAC'){throw 'ClaudeGuard.ico integrity check failed.'}
$runtime=Get-GuardPath 'runtime'
$exe=Get-GuardPath 'runtime\ClaudeProGuard.exe'
$hostExe=Get-GuardPath 'runtime\ClaudeSupervisorHost.exe'
$runtimeIcon=Get-GuardPath 'runtime\claude-guard.ico'
$resourceCheck=Join-Path $PSScriptRoot 'Test-ClaudeIconResources.ps1'
$desktop=[Environment]::GetFolderPath('DesktopDirectory')
if(!$CompileOnly){
    if(!$ShortcutDirectory){$ShortcutDirectory=$desktop}
    if(!$ShortcutDirectory -or !(Test-Path -LiteralPath $ShortcutDirectory -PathType Container)){throw 'Desktop folder not found.'}
    $ShortcutDirectory=(Resolve-Path -LiteralPath $ShortcutDirectory).Path
    $shortcutPath=Join-Path $ShortcutDirectory 'Claude Pro（安全入口）.lnk'
    $shell=New-Object -ComObject WScript.Shell
    if(Test-Path -LiteralPath $shortcutPath){
        $previous=$shell.CreateShortcut($shortcutPath)
        if($previous.TargetPath -ne $exe -and ($previous.TargetPath -notlike '*\runtime\ClaudeProGuard.exe' -or (Test-Path -LiteralPath $previous.TargetPath))){
            throw '同名快捷方式属于其他程序或部署，已保留原快捷方式。请先将其改名。'
        }
    }
}
function Confirm-GuardLauncherFile([string]$File) {
    $version=& $checker -LauncherAssembly $File
    if(!$version.Passed -or !$version.BinaryVerified){throw 'Launcher version verification failed.'}
    & $resourceCheck -LauncherAssembly $File
}
function Publish-GuardFile([string]$From,[string]$To) {
    if([IO.File]::Exists($To)){[IO.File]::Replace($From,$To,[NullString]::Value)}
    else{[IO.File]::Move($From,$To)}
}
if(!$ShortcutOnly){
    $targets=if($LauncherOnly){@($exe)}else{@($exe,$hostExe)}
    if(@(Get-CimInstance Win32_Process -Filter "Name='ClaudeProGuard.exe' OR Name='ClaudeSupervisorHost.exe'"|Where-Object {$_.ExecutablePath -in $targets}).Count){
        throw '待更新程序仍在运行。请从托盘退出入口。只更新入口时使用 -LauncherOnly，保留后台守护。'
    }
    $compiler=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $stage=Join-Path $runtime ('build-'+[guid]::NewGuid().ToString('N'))
    $null=[IO.Directory]::CreateDirectory($stage)
    $ui=Join-Path $stage 'ClaudeProGuard.exe'
    $supervisor=Join-Path $stage 'ClaudeSupervisorHost.exe'
    try{
        & $compiler /nologo /target:winexe /platform:x64 /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll ('/win32icon:'+$iconPath) ('/out:'+$ui) (& (Join-Path $PSScriptRoot 'Get-ClaudeLauncherCompilerArgs.ps1'))
        if($LASTEXITCODE -ne 0){throw 'GUI launcher compilation failed.'}
        $null=Confirm-GuardLauncherFile $ui
        if(!$LauncherOnly){
            & $compiler /nologo /target:winexe /platform:x64 /reference:System.Web.Extensions.dll ('/out:'+$supervisor) (Join-Path $PSScriptRoot 'ClaudeSupervisorHost.cs')
            if($LASTEXITCODE -ne 0){throw 'Supervisor host compilation failed.'}
            Publish-GuardFile $supervisor $hostExe
        }
        Publish-GuardFile $ui $exe
    }finally{
        foreach($file in @($ui,$supervisor)){if([IO.File]::Exists($file)){Remove-Item -LiteralPath $file -Force}}
        [IO.Directory]::Delete($stage,$false)
    }
}
$icons=Confirm-GuardLauncherFile $exe
if(!(Test-Path -LiteralPath $runtimeIcon -PathType Leaf) -or (Get-FileHash -LiteralPath $runtimeIcon).Hash -ne $iconHash){
    $tmp=$runtimeIcon+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [IO.File]::Copy($iconPath,$tmp)
        if((Get-FileHash -LiteralPath $tmp).Hash -ne $iconHash){throw 'Staged icon differs from source.'}
        Publish-GuardFile $tmp $runtimeIcon
    }finally{if([IO.File]::Exists($tmp)){Remove-Item -LiteralPath $tmp -Force}}
}
$targetHash=Get-GuardHash $exe
if($CompileOnly){
    [pscustomobject]@{LauncherPath=$exe;LauncherHash=$targetHash;HostPath=$hostExe;HostHash=if(Test-Path -LiteralPath $hostExe){Get-GuardHash $hostExe};ShellPath=$pwsh;IconHash=$iconHash;IconSizes=$icons.Sizes}
    return
}

# Always use the target machine's EXE and first icon group. Do not inherit old
# arguments, window state or machine-specific paths from a stale .lnk.
function Confirm-GuardLink([string]$Path) {
    $link=$shell.CreateShortcut($Path)
    if($link.TargetPath -ne $exe -or $link.WorkingDirectory -ne $PSScriptRoot -or $link.Arguments -or $link.IconLocation -ne ($exe+',0')){
        throw 'Desktop shortcut target, arguments, working directory or icon verification failed.'
    }
    $link
}
$tmpLink=Join-Path $ShortcutDirectory ('ClaudeGuard-'+[guid]::NewGuid().ToString('N')+'.lnk')
try{
    $shortcut=$shell.CreateShortcut($tmpLink)
    $shortcut.TargetPath=$exe
    $shortcut.WorkingDirectory=$PSScriptRoot
    $shortcut.IconLocation=$exe+',0'
    $shortcut.Description='ClaudeGuard 安全入口'
    $shortcut.Save()
    $null=Confirm-GuardLink $tmpLink
    Publish-GuardFile $tmpLink $shortcutPath
    $readback=Confirm-GuardLink $shortcutPath
}finally{if([IO.File]::Exists($tmpLink)){Remove-Item -LiteralPath $tmpLink -Force}}
if(-not ('ClaudeGuardIconRefresh' -as [type])){
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ClaudeGuardIconRefresh {
    [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
    public static extern void SHChangeNotify(int id,uint flags,[MarshalAs(UnmanagedType.LPWStr)]string path,IntPtr unused);
}
'@
}
foreach($path in @($runtimeIcon,$exe,$shortcutPath)){[ClaudeGuardIconRefresh]::SHChangeNotify(0x2000,5,$path,[IntPtr]::Zero)}
if($ShortcutDirectory -eq $desktop){
    $null=[IO.Directory]::CreateDirectory((Get-GuardPath 'evidence'))
    Write-GuardJson (Get-GuardPath 'evidence\desktop-shortcut.json') @{Time=(Get-Date -Format o);Path=$shortcutPath;Target=$readback.TargetPath;WorkingDirectory=$readback.WorkingDirectory;IconLocation=$readback.IconLocation;IconSizes=$icons.Sizes;IconHash=$iconHash;TargetHash=$targetHash;ConsoleSubsystem=$false;VerifiedByShortcutReadback=$true;ActualDoubleClickVerified=$false}
}
Write-Output $shortcutPath
