[CmdletBinding()]
param([string]$ShortcutDirectory=[Environment]::GetFolderPath('DesktopDirectory'))
$ErrorActionPreference='Stop'
$exe=Join-Path $PSScriptRoot 'runtime\ClaudeProGuard.exe'
$link=Join-Path $ShortcutDirectory 'Claude Pro（安全入口）.lnk'
$verified=& (Join-Path $PSScriptRoot 'Test-ClaudeIterationVersion.ps1') -LauncherAssembly $exe
$resources=& (Join-Path $PSScriptRoot 'Test-ClaudeIconResources.ps1') -LauncherAssembly $exe
$ico=Join-Path $PSScriptRoot 'ClaudeGuard.ico'
if(!(Test-Path -LiteralPath $link -PathType Leaf)){throw 'Desktop shortcut is missing. Run Build-ClaudeShortcut.ps1 -ShortcutOnly.'}
$shortcut=(New-Object -ComObject WScript.Shell).CreateShortcut($link)
if($shortcut.TargetPath -ne $exe -or $shortcut.WorkingDirectory -ne $PSScriptRoot -or $shortcut.Arguments -or $shortcut.IconLocation -ne ($exe+',0')){throw 'Incorrect desktop shortcut. Run Build-ClaudeShortcut.ps1 -ShortcutOnly.'}
if((Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'runtime\claude-guard.ico')).Hash -ne $resources.IconHash){throw 'Runtime icon is stale.'}

# Use the delivered assembly in a separate .NET Framework process. PreviewOnly
# prevents launch, maintenance and network polling. The test owns its tray icon.
$code=@'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using System.Web.Script.Serialization;
public static class GuardIconProbe {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct ShellInfo {
        public IntPtr Icon;
        public int Index;
        public uint Attributes;
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=260)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=80)] public string TypeName;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct TrayId { public int Size; public IntPtr Window; public int Id; public Guid Guid; }
    [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
    static extern IntPtr SHGetFileInfo(string path,uint attributes,out ShellInfo result,uint length,uint flags);
    [DllImport("shell32.dll")] static extern int Shell_NotifyIconGetRect(ref TrayId id,out Rectangle rect);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)]
    static extern IntPtr LoadImage(IntPtr instance,string path,uint type,int width,int height,uint flags);
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr w,int msg,IntPtr p,IntPtr l);
    [DllImport("user32.dll")] static extern bool DrawIconEx(IntPtr dc,int x,int y,IntPtr h,int cx,int cy,uint step,IntPtr brush,uint flags);
    static Dictionary<string,object> checks=new Dictionary<string,object>();
    static Bitmap Render(IntPtr icon,Size size) {
        if(icon==IntPtr.Zero)throw new Exception("No icon handle");
        var image=new Bitmap(size.Width,size.Height);
        using(var g=Graphics.FromImage(image)){
            g.Clear(Color.White);
            var dc=g.GetHdc();
            try {if(!DrawIconEx(dc,0,0,icon,size.Width,size.Height,0,IntPtr.Zero,3))throw new Exception("DrawIconEx failed");}
            finally {g.ReleaseHdc(dc);}
        }
        return image;
    }
    static void Compare(string key,IntPtr actual,Size size,string source,bool overlay) {
        IntPtr original=LoadImage(IntPtr.Zero,source,1,size.Width,size.Height,0x10);
        try {
            using(var expected=Render(original,size))
            using(var image=Render(actual,size)){
                int mismatch=0, pixels=0, ink=0;
                for(int y=0;y<size.Height;y++)for(int x=0;x<size.Width;x++){
                    if(overlay && x<size.Width/2 && y>=size.Height/2)continue; // Windows shortcut arrow
                    Color a=expected.GetPixel(x,y),b=image.GetPixel(x,y);
                    if(a.R<205)ink++;
                    if(Math.Abs(a.R-b.R)+Math.Abs(a.G-b.G)+Math.Abs(a.B-b.B)>60)mismatch++;
                    pixels++;
                }
                double rate=Math.Round(100.0*mismatch/pixels,2);
                if(ink<pixels/8 || rate>5)throw new Exception(key+" icon pixel mismatch "+rate+"%");
                checks[key+"MismatchPercent"]=rate;
            }
        } finally {if(original!=IntPtr.Zero)DestroyIcon(original);}
    }
    static void ShellCheck(string key,string path,string ico,bool overlay) {
        ShellInfo info;
        if(SHGetFileInfo(path,0,out info,(uint)Marshal.SizeOf(typeof(ShellInfo)),0x100)==IntPtr.Zero)
            throw new Exception("Shell icon missing: "+key);
        try {Compare(key,info.Icon,SystemInformation.IconSize,ico,overlay);}
        finally {DestroyIcon(info.Icon);}
    }
    static object Field(object target,string name) {
        var field=target.GetType().GetField(name,BindingFlags.NonPublic|BindingFlags.Instance);
        return field==null?null:field.GetValue(target);
    }
    static bool TrayRegistered(NotifyIcon icon) {
        var window=Field(icon,"window") as NativeWindow;
        object index=Field(icon,"id");
        if(window==null||index==null)return false;
        var id=new TrayId{Size=Marshal.SizeOf(typeof(TrayId)),Window=window.Handle,Id=(int)index};
        Rectangle rect;
        for(int i=0;i<20;i++){
            Application.DoEvents();
            if(Shell_NotifyIconGetRect(ref id,out rect)>=0)return true;
            Thread.Sleep(50);
        }
        return false;
    }
    [STAThread] public static int Main(string[] args){
        try{
            Application.EnableVisualStyles();
            string exe=args[0],ico=args[1],lnk=args[2],root=args[3];
            ShellCheck("Exe",exe,ico,false);
            ShellCheck("Shortcut",lnk,ico,true);
            var type=Assembly.LoadFrom(exe).GetType("ClaudeGuardWindow",true);
            using(var signal=new EventWaitHandle(false,EventResetMode.AutoReset))
            using(var form=(Form)Activator.CreateInstance(type,root,"")){
                type.GetField("PreviewOnly").SetValue(form,true);
                form.StartPosition=FormStartPosition.Manual;
                form.Location=new Point(-30000,-30000);
                type.GetMethod("AttachTray").Invoke(form,new object[]{signal});
                form.Show();
                Application.DoEvents();
                if(!form.ShowIcon||!form.ShowInTaskbar)throw new Exception("Taskbar/window icons disabled");
                Compare("WindowSmall",SendMessage(form.Handle,0x7F,IntPtr.Zero,IntPtr.Zero),SystemInformation.SmallIconSize,ico,false);
                Compare("TaskbarLarge",SendMessage(form.Handle,0x7F,(IntPtr)1,IntPtr.Zero),SystemInformation.IconSize,ico,false);
                var tray=(NotifyIcon)Field(form,"tray");
                form.Close();
                Application.DoEvents();
                if(form.Visible||!tray.Visible)throw new Exception("Tray did not persist after close");
                Compare("Tray",tray.Icon.Handle,SystemInformation.SmallIconSize,ico,false);
                checks["TrayRegistered"]=TrayRegistered(tray);
                signal.Set();
                for(int i=0;i<100&&!form.Visible;i++){Application.DoEvents();Thread.Sleep(20);}
                if(!form.Visible)throw new Exception("Tray restore failed");
                Compare("RestoredSmall",SendMessage(form.Handle,0x7F,IntPtr.Zero,IntPtr.Zero),SystemInformation.SmallIconSize,ico,false);
                Compare("RestoredTaskbar",SendMessage(form.Handle,0x7F,(IntPtr)1,IntPtr.Zero),SystemInformation.IconSize,ico,false);
            }
            Console.WriteLine(new JavaScriptSerializer().Serialize(checks));
            return 0;
        } catch(Exception e){Console.Error.WriteLine(e.ToString());return 1;}
    }
}
'@
$dir=Join-Path ([IO.Path]::GetTempPath()) ('ClaudeIconProbe-'+[guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($dir)
$cs=Join-Path $dir 'Probe.cs'
$test=Join-Path $dir 'Probe.exe'
try{
    [IO.File]::WriteAllText($cs,$code,[Text.UTF8Encoding]::new($false))
    & (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe') /nologo /platform:x64 /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll ('/out:'+$test) $cs
    if($LASTEXITCODE){throw 'Icon test compile failed.'}
    $output=& $test $exe $ico $link $PSScriptRoot
    if($LASTEXITCODE){throw 'Native icon verification failed.'}
    $checks=$output|ConvertFrom-Json
    if(!$checks.TrayRegistered){throw 'Tray registration not confirmed. Test from an interactive Windows desktop with Explorer running.'}
    [pscustomobject]@{Passed=$true;Version=$verified.Version;IconSizes=$resources.Sizes;ShellAndWindow=$checks;PreviewOnly=$true;LauncherHash=(Get-FileHash -LiteralPath $exe).Hash}
}finally{
    foreach($file in @($cs,$test)){if([IO.File]::Exists($file)){Remove-Item -LiteralPath $file -Force}}
    [IO.Directory]::Delete($dir,$false)
}
