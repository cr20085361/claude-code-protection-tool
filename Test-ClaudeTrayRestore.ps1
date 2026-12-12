# Shared by the installed-window tests. Only exercise a launcher the caller already owns.
[CmdletBinding()]
param([Parameter(Mandatory)][Diagnostics.Process]$Launcher)
$ErrorActionPreference='Stop'
$exe=Join-Path $PSScriptRoot 'runtime\ClaudeProGuard.exe'
if(-not ('ClaudeGuardTrayClose' -as [type])){
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ClaudeGuardTrayClose {
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window,uint message,IntPtr wParam,IntPtr lParam);
}
'@
}
$Launcher.Refresh()
if($Launcher.HasExited -or $Launcher.Path -ne $exe -or $Launcher.MainWindowHandle -eq [IntPtr]::Zero){throw 'Installed launcher is not visible.'}
# Title-bar X and Alt+F4 send WM_SYSCOMMAND/SC_CLOSE. CloseMainWindow posts
# WM_CLOSE directly, which WinForms can classify as TaskManagerClosing.
if(-not [ClaudeGuardTrayClose]::PostMessage($Launcher.MainWindowHandle,0x112,[IntPtr]0xF060,[IntPtr]::Zero)){throw 'Cannot send the title-bar close command.'}
$deadline=[datetime]::UtcNow.AddSeconds(10)
do {
    Start-Sleep -Milliseconds 100
    $Launcher.Refresh()
    if($Launcher.HasExited){throw 'Closing the window killed the resident launcher.'}
    if($Launcher.MainWindowHandle -eq [IntPtr]::Zero){break}
}while([datetime]::UtcNow -lt $deadline)
if($Launcher.MainWindowHandle -ne [IntPtr]::Zero){throw 'Launcher window did not hide.'}
$other=Start-Process -FilePath $exe -ArgumentList '--status' -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -PassThru
try {
    if(-not $other.WaitForExit(10000) -or $other.ExitCode -ne 0){throw 'Secondary launcher did not hand off to the resident instance.'}
}finally{$other.Dispose()}
$deadline=[datetime]::UtcNow.AddSeconds(10)
do {
    Start-Sleep -Milliseconds 100
    $Launcher.Refresh()
    if($Launcher.HasExited){throw 'Launcher identity changed during restore.'}
    if($Launcher.MainWindowHandle -ne [IntPtr]::Zero){return}
}while([datetime]::UtcNow -lt $deadline)
throw 'Resident launcher did not restore its window.'
