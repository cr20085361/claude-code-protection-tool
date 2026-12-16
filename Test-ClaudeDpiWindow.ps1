[CmdletBinding()]
param([string]$LauncherAssembly=(Join-Path $PSScriptRoot 'runtime\ClaudeProGuard.exe'))
$ErrorActionPreference='Stop'
$assembly=(Resolve-Path -LiteralPath $LauncherAssembly).Path
$runner=@'
using System;
using System.Drawing;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Web.Script.Serialization;
using System.Windows.Forms;
public static class DpiProbe {
    [DllImport("user32.dll")] static extern int GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindowDpiAwarenessContext(IntPtr h);
    [DllImport("user32.dll")] static extern bool AreDpiAwarenessContextsEqual(IntPtr a,IntPtr b);
    const BindingFlags Private=BindingFlags.Instance|BindingFlags.NonPublic;
    static int checks;
    static void Check(bool ok,string name) {
        if(!ok)throw new Exception(name);
        checks++;
    }
    static Control Get(Form w,string name) { return (Control)w.GetType().GetField(name,Private).GetValue(w); }
    // Use a separate, transparent preview for native monitor transitions.
    // A simulated layout pass cannot reproduce nested WM_DPICHANGED events.
    static int[] VisitDisplays(Type type,string root) {
        var screens=Screen.AllScreens;
        var visited=new List<int>();
        if(screens.Length<2)return visited.ToArray();
        using(var w=(Form)Activator.CreateInstance(type,root,"")) {
            type.GetField("PreviewOnly").SetValue(w,true);
            w.ShowInTaskbar=false;
            w.Opacity=0;
            w.StartPosition=FormStartPosition.Manual;
            for(int i=screens.Length;i>=0;i--) {
                var screen=screens[(i+screens.Length-1)%screens.Length];
                var area=screen.WorkingArea;
                w.Location=new Point(area.Left+8,area.Top+8);
                if(!w.Visible)w.Show();
                for(int j=0;j<8;j++){Application.DoEvents();System.Threading.Thread.Sleep(20);}
                var dpi=GetDpiForWindow(w.Handle);
                visited.Add(dpi);
                Check(Screen.FromHandle(w.Handle).DeviceName==screen.DeviceName,"Monitor selection");
                var body=Get(w,"runtimeVersions");
                Check(Math.Abs(body.Font.Size-9.5f*dpi/72)<0.05 && TextRenderer.MeasureText(body.Text,body.Font).Height<=body.Height,"Body text on "+screen.DeviceName);
                var target=new Size((720*dpi+48)/96,(682*dpi+48)/96);
                Check(w.AutoScrollMinSize==target,"Native layout on "+screen.DeviceName);
                if(w.Width<area.Width && w.Height<area.Height)
                    Check(w.ClientSize==target,"Native frame on "+screen.DeviceName);
                using(var bitmap=new Bitmap(w.Width,w.Height)) {
                    foreach(string name in new[]{"usageTab","deviceTab","protectionTab","versionsTab"}) {
                        ((Button)Get(w,name)).PerformClick();
                        Application.DoEvents();
                        w.DrawToBitmap(bitmap,new Rectangle(Point.Empty,w.Size));
                        foreach(Control c in w.Controls)if(c.Visible && c is Label)
                            Check(c.Font.GetHeight()>0 && c.Font.SizeInPoints>0,"Live font on "+screen.DeviceName);
                    }
                }
            }
        }
        return visited.ToArray();
    }
    [STAThread] public static int Main(string[] args) {
        try {
            var dll=Assembly.LoadFrom(args[0]);
            var type=dll.GetType("ClaudeGuardWindow",true);
            var layout=type.BaseType.GetMethod("ApplyLayoutDpi",Private);
            type.BaseType.GetMethod("EnableNativeDpi").Invoke(null,null);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using(var w=(Form)Activator.CreateInstance(type,args[1],"")) {
                type.GetField("PreviewOnly").SetValue(w,true);
                w.StartPosition=FormStartPosition.Manual;
                w.Location=new Point(-30000,-30000);
                w.ShowInTaskbar=false;
                w.Show();
                Application.DoEvents();
                var native=GetDpiForWindow(w.Handle);
                Check(AreDpiAwarenessContextsEqual(GetWindowDpiAwarenessContext(w.Handle),new IntPtr(-4)),"Per-monitor v2");
                var status=Get(w,"status");
                var launch=(Button)Get(w,"launch");
                Check(status.Width==(664*native+48)/96,"Native status geometry");
                Check(Math.Abs(status.Font.Size-10f*native/72)<0.05,"Native font pixels");
                var versionTab=Get(w,"versionsTab");
                var badge=versionTab.GetType().GetProperty("HasUpdate");
                badge.SetValue(versionTab,true,null);
                var steps=new[]{96,120,144,168,192,216,240,288,144,96,native};
                foreach(int dpi in steps) {
                    layout.Invoke(w,new object[]{dpi,new Rectangle(0,0,5000,3500)});
                    Application.DoEvents();
                    var canvas=new Size((720*dpi+48)/96,(682*dpi+48)/96);
                    var frame=(Size)type.BaseType.GetMethod("WindowSizeFor",Private).Invoke(w,new object[]{canvas,GetDpiForWindow(w.Handle)});
                    var limit=SystemInformation.MaxWindowTrackSize;
                    Check(w.AutoScrollMinSize==canvas && w.DisplayRectangle.Size==canvas,"Full content at "+dpi+" "+w.DisplayRectangle);
                    if(frame.Width<=limit.Width && frame.Height<=limit.Height) {
                        Check(w.ClientSize==canvas,"Client area at "+dpi+" "+w.ClientSize);
                    } else {
                        // WinForms clamps a top-level window to the physical system limit even in a simulated 5000px work area.
                        Check(w.Size==new Size(Math.Min(limit.Width,frame.Width),Math.Min(limit.Height,frame.Height)),
                              "OS frame limit at "+dpi+" "+w.Size+" "+limit+" "+frame);
                        Check((w.ClientSize.Width>=canvas.Width || w.HorizontalScroll.Visible) &&
                              (w.ClientSize.Height>=canvas.Height || w.VerticalScroll.Visible),"Scrollable full content at "+dpi);
                    }
                    var tabLabel=TextRenderer.MeasureText(versionTab.Text,versionTab.Font,new Size(2000,1000),TextFormatFlags.SingleLine|TextFormatFlags.NoPadding);
                    Check(versionTab.Padding.Right>=versionTab.Height/2 &&
                          tabLabel.Width+versionTab.Padding.Right<versionTab.Width &&
                          versionTab.Right<Get(w,"protectionTab").Left,"Version tab badge fits at "+dpi);
                    Check(status.Font.Unit==GraphicsUnit.Pixel && Math.Abs(status.Font.Size-10f*dpi/72)<0.05,"Font at "+dpi);
                    foreach(string field in new[]{"runtimeVersions","networkCaption","deviceReport","check","gift","syncUsage"}) {
                        var text=Get(w,field);
                        Check(text.Font.Unit==GraphicsUnit.Pixel && Math.Abs(text.Font.Size-9.5f*dpi/72)<0.05,
                              "Explicit and inherited body fonts at "+dpi+" "+field);
                    }
                    var rows=(Control[])type.GetField("strips",Private).GetValue(w);
                    Check(rows[0].Width==(664*dpi+48)/96 && rows[0].Height==(100*dpi+48)/96 &&
                          rows[1].Width==rows[2].Width && rows[1].Top==rows[2].Top &&
                          rows[2].Bottom<Get(w,"gift").Top,"Dashboard layout at "+dpi);
                    Check(launch.Left==(28*dpi+48)/96 && launch.Bottom==(224*dpi+48)/96,"Button bounds at "+dpi);
                    foreach(string tab in new[]{"usageTab","deviceTab","protectionTab","versionsTab"}) {
                        ((Button)Get(w,tab)).PerformClick();
                        Application.DoEvents();
                        var visible=new List<Control>();
                        foreach(Control c in w.Controls)if(c.Visible) {
                            Check(w.DisplayRectangle.Contains(c.Bounds),"Outside at "+dpi+" "+c.Text);
                            foreach(var prev in visible)Check(!prev.Bounds.IntersectsWith(c.Bounds),"Overlap at "+dpi+" "+c.Text+" / "+prev.Text);
                            visible.Add(c);
                            if(c is Button || c==Get(w,"toolBuildVersion") || c==Get(w,"trayHint") || c==Get(w,"clocks")) {
                                var size=TextRenderer.MeasureText(c.Text,c.Font,Size.Empty,TextFormatFlags.SingleLine);
                                Check(size.Width<=c.Width && size.Height<=c.Height,"Text clipped at "+dpi+" "+c.Text);
                            }
                        }
                    }
                }
                layout.Invoke(w,new object[]{native==192?168:192,new Rectangle(0,0,900,640)});
                Application.DoEvents();
                Check(w.Width<=900 && w.Height<=640 && w.DisplayRectangle.Contains(Get(w,"trayHint").Bounds),"Scroll access on small screen");
                launch.Text="正在核验启动";
                launch.Enabled=false;
                using(var img=new Bitmap(launch.Width,launch.Height)) {
                    launch.DrawToBitmap(img,launch.ClientRectangle);
                    int white=0;
                    for(int y=0;y<img.Height;y++)for(int x=0;x<img.Width;x++) {
                        var pixel=img.GetPixel(x,y);
                        if(pixel.R>240 && pixel.G>240 && pixel.B>240)white++;
                    }
                    if(!SystemInformation.HighContrast)Check(white>80 && white<img.Width*img.Height/2,"Disabled primary label");
                }
                var monitors=VisitDisplays(type,args[1]);
                Console.WriteLine(new JavaScriptSerializer().Serialize(new {Passed=true,NativeDpi=native,PerMonitorV2=true,LayoutDpi=steps,MonitorDpi=monitors,Checks=checks}));
            }
            return 0;
        } catch(Exception ex) { Console.Error.WriteLine(ex);return 1; }
    }
}
'@
$scratch=Join-Path ([IO.Path]::GetTempPath()) ('ClaudeDpi-'+[guid]::NewGuid().ToString('N'))
$null=[IO.Directory]::CreateDirectory($scratch)
$source=Join-Path $scratch 'Probe.cs'
$probe=Join-Path $scratch 'Probe.exe'
try{
    [IO.File]::WriteAllText($source,$runner,[Text.UTF8Encoding]::new($false))
    & (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe') /nologo /platform:x64 /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll ('/out:'+$probe) $source
    if($LASTEXITCODE){throw 'DPI test compilation failed'}
    $result=& $probe $assembly $scratch
    if($LASTEXITCODE){throw 'DPI window regression failed'}
    $result|ConvertFrom-Json
}finally{
    foreach($path in @($probe,$source)){if([IO.File]::Exists($path)){Remove-Item -LiteralPath $path}}
    [IO.Directory]::Delete($scratch,$false)
}
