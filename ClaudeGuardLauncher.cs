using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Threading;
using System.Text;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyVersion("1.17.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.17.0.0")]

// The launcher is a single .NET Framework EXE. Opt in before the first HWND,
// without relying on a machine setting or an adjacent .exe.config file.
public class GuardDpiForm : Form {
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern int GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool AdjustWindowRectExForDpi([In,Out] int[] rect,int style,bool menu,int exStyle,int dpi);
    public static void EnableNativeDpi() {
        try { if(SetProcessDpiAwarenessContext(new IntPtr(-4)))return; } // Per-monitor v2
        catch(EntryPointNotFoundException) { }
        SetProcessDPIAware();
    }

    // All measurements are based on the original 96-DPI layout. Never scale
    // already rounded bounds or let WinForms apply a second scaling pass.
    sealed class Metric {
        public Control Control;
        public Rectangle Bounds;
        public string Face;
        public float Points;
        public FontStyle Style;
        public int[] Columns;
    }
    readonly List<Metric> metrics=new List<Metric>();
    // Labels can still be painting or measuring an inherited font during a
    // monitor transition. Keep one instance per face/size/style for the form
    // lifetime, including when a monitor is revisited.
    readonly Dictionary<Tuple<string,float,FontStyle>,Font> fonts=new Dictionary<Tuple<string,float,FontStyle>,Font>();
    Size designSize;
    int layoutDpi;
    bool layoutReady, dpiQueued;
    readonly System.Windows.Forms.Timer settle=new System.Windows.Forms.Timer {Interval=120};
    protected int Px(int value) { return (value*(layoutDpi==0?96:layoutDpi)+48)/96; }
    public GuardDpiForm() {
        AutoScaleMode=AutoScaleMode.None;
        settle.Tick+=delegate {
            settle.Stop();
            if(IsDisposed || Disposing || !IsHandleCreated || WindowState!=FormWindowState.Normal)return;
            // A pending native move may restore the rounded outer rectangle
            // after layout. Correct it once, without polling or resizing loops.
            var work=Screen.FromHandle(Handle).WorkingArea;
            if(CurrentDpi()!=layoutDpi)ApplyLayoutDpi(CurrentDpi(),work);
            var size=WindowSizeFor(AutoScrollMinSize,layoutDpi);
            Size=new Size(Math.Min(size.Width,work.Width),Math.Min(size.Height,work.Height));
        };
    }
    void Remember(Control control) {
        var item=new Metric {Control=control,Bounds=control.Bounds};
        // Two 9.5pt fonts can be equal even though the label owns its font.
        // Only a shared instance will inherit the parent's new pixel size.
        if(control==this || !Object.ReferenceEquals(control.Font,control.Parent.Font)) {
            item.Face=control.Font.Name;
            item.Points=control.Font.SizeInPoints;
            item.Style=control.Font.Style;
        }
        var list=control as ListView;
        if(list!=null) {
            item.Columns=new int[list.Columns.Count];
            for(int i=0;i<item.Columns.Length;i++)item.Columns[i]=list.Columns[i].Width;
        }
        metrics.Add(item);
        // Composite native controls manage their own internal children.
        if(control==this || control is Panel)
            foreach(Control child in control.Controls)Remember(child);
    }
    int CurrentDpi() {
        try { return GetDpiForWindow(Handle); }
        catch(EntryPointNotFoundException) { using(var g=CreateGraphics())return (int)g.DpiX; }
    }
    Size WindowSizeFor(Size client,int dpi) {
        // ClientSize on legacy WinForms adds the primary screen's caption
        // even on another monitor. Measure the frame for this HWND instead.
        var r=new[]{0,0,client.Width,client.Height};
        var cp=CreateParams;
        const int scrollStyles=0x00300000;
        try {
            if(AdjustWindowRectExForDpi(r,cp.Style & ~scrollStyles,false,cp.ExStyle,dpi))
                return new Size(r[2]-r[0],r[3]-r[1]);
        } catch(EntryPointNotFoundException) { }
        return SizeFromClientSize(client);
    }
    protected override void OnLoad(EventArgs e) {
        if(metrics.Count==0) {
            designSize=AutoScrollMinSize.IsEmpty?ClientSize:AutoScrollMinSize;
            Remember(this);
            layoutReady=true;
            ApplyLayoutDpi(CurrentDpi(),Screen.FromControl(this).WorkingArea);
            if(StartPosition==FormStartPosition.CenterScreen)CenterToScreen();
            if(StartPosition==FormStartPosition.CenterParent)CenterToParent();
        }
        base.OnLoad(e);
    }
    protected void ApplyLayoutDpi(int dpi,Rectangle work) {
        if(dpi<=0 || metrics.Count==0)return;
        layoutDpi=dpi;
        SuspendLayout();
        try {
            AutoScrollPosition=Point.Empty;
            AutoScrollMinSize=Size.Empty;
            AutoScroll=false;
            var target=new Size(Px(designSize.Width),Px(designSize.Height));
            var size=WindowSizeFor(target,CurrentDpi());
            Size=new Size(Math.Min(size.Width,work.Width),Math.Min(size.Height,work.Height));
            foreach(var item in metrics) {
                var c=item.Control;
                if(item.Face!=null) {
                    var key=Tuple.Create(item.Face,item.Points*dpi/72f,item.Style);
                    Font font;
                    if(!fonts.TryGetValue(key,out font)) {
                        font=new Font(key.Item1,key.Item2,key.Item3,GraphicsUnit.Pixel);
                        fonts.Add(key,font);
                    }
                    c.Font=font;
                }
                if(c==this)continue;
                var b=item.Bounds;
                c.Bounds=Rectangle.FromLTRB(Px(b.Left),Px(b.Top),Px(b.Right),Px(b.Bottom));
                if(item.Columns!=null) {
                    var list=(ListView)c;
                    for(int i=0;i<item.Columns.Length;i++)list.Columns[i].Width=Px(item.Columns[i]);
                }
            }
            AutoScrollMinSize=target;
        } finally { ResumeLayout(true); }
        Invalidate(true);
    }
    protected override void OnResizeEnd(EventArgs e) {
        base.OnResizeEnd(e);
        if(layoutReady && !IsDisposed && !Disposing) {
            settle.Stop();
            settle.Start();
        }
    }
    protected override void WndProc(ref Message m) {
        const int WM_DPICHANGED=0x02E0, WM_GETDPISCALEDSIZE=0x02E4;
        // Scale content, not the title bar and frame. The native drag loop
        // otherwise reuses a rounded outer size after the mouse is released.
        if(m.Msg==WM_GETDPISCALEDSIZE && layoutReady && m.LParam!=IntPtr.Zero) {
            int dpi=(int)(m.WParam.ToInt64()&65535);
            if(dpi>0) {
                var client=new Size((designSize.Width*dpi+48)/96,(designSize.Height*dpi+48)/96);
                var size=WindowSizeFor(client,dpi);
                Marshal.WriteInt32(m.LParam,0,size.Width);
                Marshal.WriteInt32(m.LParam,4,size.Height);
                m.Result=new IntPtr(1);
                return;
            }
        }
        if(m.Msg==WM_DPICHANGED && layoutReady && m.LParam!=IntPtr.Zero) {
            // A resize can synchronously deliver another WM_DPICHANGED while
            // fonts are being replaced. Finish that pass before reflowing.
            var suggested=Rectangle.FromLTRB(Marshal.ReadInt32(m.LParam,0),Marshal.ReadInt32(m.LParam,4),
                                             Marshal.ReadInt32(m.LParam,8),Marshal.ReadInt32(m.LParam,12));
            if(!dpiQueued) {
                dpiQueued=true;
                BeginInvoke(new Action(delegate {
                    dpiQueued=false;
                    if(IsDisposed || Disposing || !IsHandleCreated)return;
                    var work=Screen.FromHandle(Handle).WorkingArea;
                    ApplyLayoutDpi(CurrentDpi(),work);
                    settle.Stop();
                    settle.Start();
                    if(WindowState==FormWindowState.Normal && work.IntersectsWith(Bounds))
                        Location=new Point(Math.Max(work.Left,Math.Min(Left,work.Right-Width)),
                                           Math.Max(work.Top,Math.Min(Top,work.Bottom-Height)));
                }));
            }
            Bounds=suggested;
            m.Result=IntPtr.Zero;
            return;
        }
        base.WndProc(ref m);
    }
    protected override void Dispose(bool disposing) {
        if(disposing)settle.Dispose();
        base.Dispose(disposing);
        if(disposing) {
            foreach(var font in fonts.Values)font.Dispose();
            fonts.Clear();
            metrics.Clear();
        }
    }
}

public sealed partial class ClaudeGuardWindow : GuardDpiForm {
    public const string BuildVersion="v1.17.0";
    static readonly Color CanvasBg=Color.FromArgb(245,249,249);
    static readonly Color CardBg=Color.White;
    static readonly Color CardBorder=Color.FromArgb(226,232,240);
    static readonly Color TextPrimary=Color.FromArgb(15,23,42);
    static readonly Color TextSecondary=Color.FromArgb(71,85,105);
    static readonly Color TextMuted=Color.FromArgb(80,98,119);
    static readonly Color BrandTeal=Color.FromArgb(0,108,102);
    static readonly Color BrandIndigo=Color.FromArgb(0,103,123);
    static readonly Color NeutralBtnBg=Color.FromArgb(239,244,246);
    static readonly Color NeutralBtnBorder=Color.FromArgb(215,228,230);
    static string ReadSharedText(string path) {
        var retry=Stopwatch.StartNew();
        while(true) {
            try {
                using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete))
                using(var reader=new StreamReader(stream)) return reader.ReadToEnd();
            } catch(IOException ex) {
                int code=ex.HResult&65535;
                if(retry.ElapsedMilliseconds>=500 || (code!=2 && code!=3 && code!=32 && code!=33))throw;
                Thread.Sleep(10);
            }
        }
    }
    readonly Label status = new Label();
    readonly Button launch = new ActionButton();
    readonly Button check = new ActionButton();
    readonly Button report = new ActionButton();
    readonly Button login = new ActionButton();
    readonly Button maintenance = new ActionButton();
    readonly Label networkHealth = new Label();
    readonly Label installedVersions = new Label();
    readonly Label runtimeVersions = new Label();
    readonly Label updateStatus = new Label();
    readonly Label entryVersion = new Label();
    readonly Label toolBuildVersion = new Label();
    readonly Button checkUpdates = new ActionButton();
    readonly Button downloadUpdates = new ActionButton();
    readonly Button installUpdates = new ActionButton();
    readonly Label downloadStatus = new Label();
    readonly Button networkEnvButton = new ActionButton();
    readonly Label riskBadgeLabel = new Label();
    readonly Label riskCheckedLabel = new Label();
    readonly Label riskSummaryLabel = new Label();
    readonly CheckBox gateToggle = new CheckBox();
    readonly NumericUpDown thresholdInput = new NumericUpDown();
    readonly ComboBox runtimeModeBox = new ComboBox();
    readonly Button quickFixButton = new ActionButton();
    readonly Button refreshScoreButton = new ActionButton();
    bool suppressGateEvents;
    bool riskWatchBusy;
    bool updateDispatchBusy;
    bool officialDownloadReady;
    string catalogUpdate;
    DateTimeOffset catalogCheckedAt;
    string installedDesktopVersion;
    string installedCodeVersion;
    string approvedCodeVersion;
    bool installedMatchesApproved;
    string desktopCommandError;
    bool? lastDesktopOpen;
    readonly System.Windows.Forms.Timer versionTimer = new System.Windows.Forms.Timer();
    bool versionBusy;
    DateTimeOffset nextCatalogCheck=DateTimeOffset.MinValue;
    readonly System.Windows.Forms.Timer healthTimer = new System.Windows.Forms.Timer();
    readonly System.Windows.Forms.Timer riskWatchTimer = new System.Windows.Forms.Timer();
    readonly string root;
    readonly string shell;
    readonly JavaScriptSerializer json = new JavaScriptSerializer();
    string activeActionId;
    string lastSuccessMessage;
    bool guardWarning;
    bool heldControls;
    bool maintenanceControlsHeld;
    enum ProtectionViewState { Pending, Ready, SafetyHold, Maintenance, MaintenanceRecovery }
    ProtectionViewState protectionViewState=ProtectionViewState.Pending;
    RiskScoreResult lastRiskScore;
    bool actionBusy;
    string observedMaintenanceId;
    string activeActionKind;
    DateTimeOffset maintenanceRequestStarted;
    public bool PreviewOnly;
    public bool StatusViewOnly;
    bool maintenanceViewOnly;
    public bool MaintenanceViewOnly {
        get { return maintenanceViewOnly; }
        set { maintenanceViewOnly=value; Text="Claude Pro · "+(value?"版本维护 ":"安全入口 ")+BuildVersion; }
    }
    static GraphicsPath CreateRoundRectPath(Rectangle rect, int radius) {
        var path = new GraphicsPath();
        int d = Math.Max(2, radius * 2);
        if (d > rect.Width) d = rect.Width;
        if (d > rect.Height) d = rect.Height;
        path.AddArc(rect.X, rect.Y, d, d, 180, 90);
        path.AddArc(rect.Right - d, rect.Y, d, d, 270, 90);
        path.AddArc(rect.Right - d, rect.Bottom - d, d, d, 0, 90);
        path.AddArc(rect.X, rect.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }
    sealed class ActionButton : Button {
        bool hasUpdate;
        public bool HasUpdate {
            get{return hasUpdate;}
            set{if(value==hasUpdate)return;hasUpdate=value;ReserveBadge();Invalidate();}
        }
        void ReserveBadge(){Padding=new Padding(0,0,hasUpdate?Height*5/9:0,0);}
        public ActionButton() {
            SizeChanged+=delegate {
                if(Width<3 || Height<3)return;
                if(hasUpdate)ReserveBadge();
                using(var outline=CreateRoundRectPath(new Rectangle(0,0,Width,Height),Math.Max(4,Height/5))) {
                    var previous=Region;
                    Region=new Region(outline);
                    if(previous!=null)previous.Dispose();
                }
            };
        }
        protected override void OnPaint(PaintEventArgs e) {
            if(Enabled || SystemInformation.HighContrast || BackColor!=BrandTeal) {
                base.OnPaint(e);
                if(hasUpdate){
                    int size=Math.Max(14,Height/2);
                    var rect=new Rectangle(Width-size-Height/8,(Height-size)/2,size,size);
                    bool contrast=SystemInformation.HighContrast;
                    var g=e.Graphics;
                    var old=g.SmoothingMode;
                    g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                    using(var shape=CreateRoundRectPath(rect,Math.Max(3,size/3)))
                    using(var fill=new SolidBrush(contrast?SystemColors.Highlight:Color.FromArgb(255,225,161)))
                        g.FillPath(fill,shape);
                    g.SmoothingMode=old;
                    using(var f=new Font(Font.FontFamily,size*.63f,FontStyle.Bold,GraphicsUnit.Pixel))
                        TextRenderer.DrawText(g,"新",f,rect,contrast?SystemColors.HighlightText:Color.FromArgb(99,56,0),
                            TextFormatFlags.HorizontalCenter|TextFormatFlags.VerticalCenter|TextFormatFlags.NoPadding|TextFormatFlags.SingleLine);
                }
                return;
            }
            // The standard disabled button puts dark gray text on dark teal.
            e.Graphics.Clear(Color.FromArgb(67,103,106));
            TextRenderer.DrawText(e.Graphics,Text,Font,ClientRectangle,Color.White,
                TextFormatFlags.HorizontalCenter|TextFormatFlags.VerticalCenter|
                TextFormatFlags.SingleLine|TextFormatFlags.EndEllipsis|TextFormatFlags.NoPrefix);
        }
    }

    static void StylePrimaryButton(Button b, Color bg) {
        b.FlatStyle = FlatStyle.Flat;
        b.BackColor = bg;
        b.ForeColor = Color.White;
        b.FlatAppearance.BorderSize = 0;
        b.FlatAppearance.MouseOverBackColor = Color.FromArgb(Math.Max(0, bg.R - 12), Math.Max(0, bg.G - 12), Math.Max(0, bg.B - 12));
        b.Cursor = Cursors.Hand;
    }
    static void StyleSecondaryButton(Button b) {
        b.FlatStyle = FlatStyle.Flat;
        b.BackColor = NeutralBtnBg;
        b.ForeColor = TextPrimary;
        b.FlatAppearance.BorderSize = 0;
        b.FlatAppearance.BorderColor = NeutralBtnBorder;
        b.FlatAppearance.MouseOverBackColor = Color.FromArgb(220,235,236);
        b.Cursor = Cursors.Hand;
    }
    static void StyleAccentOutlineButton(Button b, Color accent) {
        b.FlatStyle = FlatStyle.Flat;
        b.BackColor = Wash;
        b.ForeColor = accent;
        b.FlatAppearance.BorderSize = 0;
        b.FlatAppearance.BorderColor = Color.FromArgb(191, 219, 254);
        b.FlatAppearance.MouseOverBackColor = Color.FromArgb(200,232,228);
        b.Cursor = Cursors.Hand;
    }
    readonly Label headline = new Label();
    readonly Label trayHint = new Label();
    readonly ActionButton versionsTab = new ActionButton();
    readonly Button protectionTab = new ActionButton();
    readonly Button deviceTab = new ActionButton();
    readonly Button deviceCheck = new ActionButton();
    readonly Button exitLogButton = new ActionButton();
    readonly Label deviceReport = new Label();
    readonly Label networkCaption = new Label();
    readonly Label installationCaption = new Label();
    readonly ToolTip hints = new ToolTip();
    Control[][] pages;
    int selectedPage;
    NotifyIcon tray;
    Icon windowIcon, smallIcon;
    ContextMenuStrip trayMenu;
    ToolStripMenuItem exitItem;
    RegisteredWaitHandle restoreWait;
    bool allowClose;
    bool awaitingExit;
    bool networkDialogOpen;
    int networkOperations;
    bool savingGate;
    bool saveAgain;
    DateTimeOffset nextVersionPoll = DateTimeOffset.MinValue;

    static readonly Color Wash = Color.FromArgb(233,246,244);
    static readonly Color Ink = Color.FromArgb(9,60,73);
    const string TrayInstructions = "关闭窗口后驻留托盘，单击图标即可返回。";
    static void PlaceLabel(Label label,string text,int x,int y,int width,int height,float size,Color color,bool bold) {
        label.SetBounds(x,y,width,height);
        label.Text=text;
        label.AutoEllipsis=true;
        label.TextAlign=ContentAlignment.MiddleLeft;
        label.Font=new Font("Microsoft YaHei UI",size,bold?FontStyle.Bold:FontStyle.Regular);
        label.ForeColor=color;
        label.BackColor=CardBg;
    }
    static void PlaceButton(Button button,string text,int x,int y,int width,int height) {
        button.SetBounds(x,y,width,height);
        button.Text=text;
        StyleSecondaryButton(button);
    }
    void SelectPage(int page) {
        selectedPage=page;
        otherPageUsage.Visible=page!=3;
        var tabs=PageTabs();
        SuspendLayout();
        for(int i=0;i<pages.Length;i++) {
            bool selected=i==page;
            foreach(var control in pages[i])control.Visible=selected;
            tabs[i].ForeColor=selected?BrandTeal:TextSecondary;
            tabs[i].BackColor=CardBg;
            tabs[i].AccessibleDescription=selected?"当前页":null;
        }
        ResumeLayout();
        Invalidate();
    }
    protected override void OnPaint(PaintEventArgs e) {
        base.OnPaint(e);
        var g=e.Graphics;
        g.SmoothingMode=SmoothingMode.AntiAlias;
        int pad=status.Left;
        int right=status.Right;
        int inset=Math.Max(8,headline.Height/3);
        using(var band=CreateRoundRectPath(Rectangle.FromLTRB(pad-inset,headline.Top-inset/2,right+inset,status.Bottom+inset/4),inset))
        using(var fill=new SolidBrush(CanvasBg))g.FillPath(fill,band);
        using(var line=new Pen(CardBorder,Px(1))) {
            g.DrawLine(line,pad,versionsTab.Top-Px(12),right,versionsTab.Top-Px(12));
            g.DrawLine(line,pad,trayHint.Top-Px(7),right,trayHint.Top-Px(7));
            g.DrawLine(line,pad,versionsTab.Bottom,right,versionsTab.Bottom);
            if(selectedPage==3 && strips[1].Visible){
                int split=(strips[1].Right+strips[2].Left)/2;
                g.DrawLine(line,split,strips[1].Top+Px(5),split,strips[1].Bottom-Px(8));
            }
        }
        var selected=PageTabs()[selectedPage];
        using(var mark=new Pen(BrandTeal,Px(2)))g.DrawLine(mark,selected.Left+Px(10),selected.Bottom,selected.Right-Px(10),selected.Bottom);
        int radius=Math.Max(5,headline.Height/7);
        int y=headline.Top+headline.Height/2;
        using(var dot=new SolidBrush(headline.ForeColor))
        using(var halo=new SolidBrush(Color.FromArgb(28,headline.ForeColor))) {
            g.FillEllipse(halo,pad,y-radius*2,radius*4,radius*4);
            g.FillEllipse(dot,pad+radius,y-radius,radius*2,radius*2);
        }
    }
    void RenderHeadline() {
        bool ready=protectionViewState==ProtectionViewState.Ready;
        bool blocked=protectionViewState==ProtectionViewState.SafetyHold || protectionViewState==ProtectionViewState.MaintenanceRecovery;
        bool breached=lastRiskScore!=null && lastRiskScore.GateEnabled && !lastRiskScore.PassedGate;
        string title;
        if(blocked)title="需要维护";
        else if(protectionViewState==ProtectionViewState.Maintenance || activeActionKind=="Update")title="正在维护";
        else if(actionBusy)title="正在核验";
        else if(!ready)title="等待守护核验";
        else if(breached)title="网络评分超限";
        else if(networkHealth.ForeColor==Color.FromArgb(145,99,20))title="部分探测可用";
        else title="守护正常";
        headline.Text=title;
        headline.ForeColor=blocked || (ready && breached)?Color.FromArgb(163,59,42):
            title=="守护正常"?BrandTeal:Color.FromArgb(145,99,20);
        if(tray!=null)tray.Text=awaitingExit?"ClaudeGuard · 等待会话或任务结束后退出":"ClaudeGuard · "+title;
    }
    void BuildHome() {
        SuspendLayout();
        Text="Claude Pro · 安全入口 "+BuildVersion;
        Font=new Font("Microsoft YaHei UI",9.5f);
        BackColor=CardBg;
        ForeColor=TextPrimary;
        StartPosition=FormStartPosition.CenterScreen;
        FormBorderStyle=FormBorderStyle.FixedSingle;
        MaximizeBox=false;
        ClientSize=new Size(720,682);
        AutoScroll=true;
        AutoScrollMinSize=ClientSize;
        var logo=new PictureBox {Bounds=new Rectangle(26,18,38,38),SizeMode=PictureBoxSizeMode.Zoom,AccessibleName="ClaudeGuard"};
        using(var headerIcon=ReadGuardIcon(new Size(128,128)))logo.Image=headerIcon.ToBitmap();
        logo.Disposed+=delegate {logo.Image.Dispose();};
        var brand=new Label {Text="ClaudeGuard",Font=new Font("Segoe UI",16,FontStyle.Bold),ForeColor=Ink,
            TextAlign=ContentAlignment.MiddleLeft,Bounds=new Rectangle(72,17,154,38)};
        PlaceLabel(toolBuildVersion,"安全入口 "+BuildVersion,232,23,168,28,9,TextMuted,false);
        PlaceLabel(riskBadgeLabel,"正在读取网络评分",430,20,262,32,9,TextSecondary,true);
        riskBadgeLabel.TextAlign=ContentAlignment.MiddleCenter;
        riskBadgeLabel.Cursor=Cursors.Hand;
        riskBadgeLabel.Click+=delegate {SelectPage(1);};
        hints.SetToolTip(riskBadgeLabel,"查看网络防护及最近一次评分");
        PlaceLabel(headline,"等待守护核验",56,65,210,34,14,BrandTeal,true);
        headline.ForeColorChanged+=delegate { Invalidate(); };
        PlaceLabel(networkHealth,"后台守护状态待确认。",270,67,422,30,9.25f,TextSecondary,false);
        networkHealth.TextAlign=ContentAlignment.MiddleRight;
        PlaceLabel(status,"正在检查专用网络与客户端运行环境……",28,100,664,72,10,TextPrimary,false);
        status.BackColor=headline.BackColor=networkHealth.BackColor=CanvasBg;
        status.Name="ProtectionStatus";
        status.TextAlign=ContentAlignment.MiddleLeft;
        PlaceButton(launch,"打开 Claude",28,182,168,42);
        launch.Font=new Font("Microsoft YaHei UI",10.5f,FontStyle.Bold);
        StylePrimaryButton(launch,BrandTeal);
        PlaceButton(check,"重新检查",208,182,112,42);
        PlaceButton(maintenance,"维护版本",332,182,112,42);
        PlaceButton(login,"登录链接",456,182,112,42);
        PlaceButton(report,"查看说明",580,182,112,42);
        hints.SetToolTip(maintenance,"先核对本机部署，必要时请求 Windows 管理员授权。按住 Shift 点击可强制完整维护。");
        report.Click+=delegate {
            try {Process.Start(new ProcessStartInfo(Path.Combine(root,"一键使用说明.txt")){UseShellExecute=true});}
            catch {trayHint.Text="无法打开使用说明，请检查安装目录和文本文件关联。";}
        };
        PlaceButton(usageTab,"用量与会话",28,252,104,36);
        PlaceButton(versionsTab,"版本与更新",139,252,104,36);
        PlaceButton(protectionTab,"网络防护",250,252,96,36);
        PlaceButton(deviceTab,"设备自检",353,252,96,36);
        foreach(var tab in PageTabs()) {
            tab.FlatAppearance.BorderSize=0;
            tab.Font=new Font("Microsoft YaHei UI",9.75f,FontStyle.Bold);
        }
        usageTab.Click+=delegate {SelectPage(3);};
        versionsTab.Click+=delegate {SelectPage(0);};
        protectionTab.Click+=delegate {SelectPage(1);};
        deviceTab.Click+=delegate {SelectPage(2);};
        PlaceLabel(installedVersions,"正在读取 Desktop 和配套 Code 版本……",28,301,664,26,10,TextPrimary,true);
        PlaceLabel(runtimeVersions,"本地 Code：运行版本待确认。",28,329,664,24,9.5f,TextSecondary,false);
        PlaceLabel(updateStatus,"官方版本尚未检查。",28,358,534,44,9.25f,TextSecondary,false);
        PlaceButton(checkUpdates,"检查新版",578,361,114,36);
        PlaceLabel(downloadStatus,"尚未下载官方安装包。",28,409,402,46,9.25f,TextSecondary,false);
        PlaceButton(downloadUpdates,"下载官方包",446,413,120,36);
        PlaceButton(installUpdates,"安装并维护",578,413,114,36);
        downloadUpdates.Enabled=installUpdates.Enabled=false;
        StyleAccentOutlineButton(installUpdates,BrandTeal);
        PlaceLabel(entryVersion,"显示窗口时定期检查官方版本。",28,459,664,22,8.75f,TextMuted,false);
        PlaceLabel(riskSummaryLabel,"正在读取最近的网络评分。",28,300,664,42,9.5f,TextPrimary,true);
        PlaceLabel(riskCheckedLabel,"最近评分检查时间待确认",28,346,664,23,9,TextMuted,false);
        gateToggle.Text="启用门限 ≤";
        gateToggle.SetBounds(28,380,114,30);
        gateToggle.Checked=true;
        thresholdInput.SetBounds(144,382,70,30);
        thresholdInput.AccessibleName="网络风险分数上限";
        thresholdInput.Maximum=100;
        thresholdInput.Value=20;
        PlaceLabel(networkCaption,"运行中巡检",254,379,108,30,9.5f,TextSecondary,false);
        runtimeModeBox.DropDownStyle=ComboBoxStyle.DropDownList;
        runtimeModeBox.AccessibleName="运行中巡检方式";
        runtimeModeBox.SetBounds(366,382,224,30);
        runtimeModeBox.Items.AddRange(new object[]{"自动修复并提醒","超限停止 Claude","仅提醒","关闭动态巡检"});
        runtimeModeBox.SelectedIndex=0;
        PlaceButton(quickFixButton,"一键防泄露修复",28,429,166,38);
        StylePrimaryButton(quickFixButton,BrandTeal);
        PlaceButton(refreshScoreButton,"重测评分",206,429,120,38);
        PlaceButton(networkEnvButton,"网络优化",338,429,120,38);
        PlaceLabel(installationCaption,"本机部署检查",28,304,388,30,10,TextPrimary,true);
        PlaceLabel(deviceReport,"检查当前 Windows 账号、运行依赖、守护与防火墙覆盖情况。",28,342,664,136,9.5f,TextSecondary,false);
        deviceReport.TextAlign=ContentAlignment.TopLeft;
        PlaceButton(exitLogButton,"闪退日志",428,301,126,36);
        hints.SetToolTip(exitLogButton,"查看 Claude 闪退、崩溃与保护终止的时间和原因记录");
        exitLogButton.Click+=delegate {ShowExitLogDialog();};
        PlaceButton(deviceCheck,"开始自检",566,301,126,36);
        deviceCheck.Click+=async delegate {await CheckDeviceAsync();};
        PlaceLabel(trayHint,TrayInstructions,28,650,664,24,9,TextMuted,false);
        Controls.AddRange(new Control[]{logo,brand,toolBuildVersion,riskBadgeLabel,headline,networkHealth,status,
            launch,check,maintenance,login,report,usageTab,versionsTab,protectionTab,deviceTab,trayHint});
        pages=new Control[][]{
            new Control[]{installedVersions,runtimeVersions,updateStatus,checkUpdates,downloadStatus,downloadUpdates,installUpdates,entryVersion},
            new Control[]{riskSummaryLabel,riskCheckedLabel,gateToggle,thresholdInput,networkCaption,runtimeModeBox,quickFixButton,refreshScoreButton,networkEnvButton},
            new Control[]{installationCaption,deviceReport,exitLogButton,deviceCheck},
            BuildUsagePage()
        };
        foreach(var page in pages)Controls.AddRange(page);
        int order=0;
        foreach(Control control in Controls)control.TabIndex=order++;
        SelectPage(3);
        ResumeLayout();
    }

    public void AttachTray(EventWaitHandle restore) {
        trayMenu=new ContextMenuStrip();
        trayMenu.Items.Add("打开 ClaudeGuard",null,delegate {RestoreFromTray();});
        trayMenu.Items.Add("查看闪退日志",null,delegate {RestoreFromTray();ShowExitLogDialog();});
        trayMenu.Items.Add(new ToolStripSeparator());
        exitItem=new ToolStripMenuItem("退出入口");
        exitItem.Click+=delegate {
            if(awaitingExit)CancelPendingExit();
            else RequestExit();
        };
        trayMenu.Items.Add(exitItem);
        trayMenu.Opening+=delegate {
            exitItem.Enabled=Enabled;
            exitItem.Text=awaitingExit?"取消等待退出":"退出入口";
        };
        tray=new NotifyIcon {Icon=smallIcon,Text="ClaudeGuard",ContextMenuStrip=trayMenu,Visible=true};
        tray.MouseClick+=delegate(object sender,MouseEventArgs e) {
            if(e.Button==MouseButtons.Left)RestoreFromTray();
        };
        // Only the original UI thread may change window state. The event just requests focus.
        var handle=Handle;
        restoreWait=ThreadPool.RegisterWaitForSingleObject(restore,delegate {
            try { BeginInvoke(new Action(RestoreFromTray)); }
            catch(InvalidOperationException) { /* Window already closed. */ }
        },null,Timeout.Infinite,false);
    }
    void RestoreFromTray() {
        if(IsDisposed || Disposing || allowClose)return;
        if(!Enabled) {
            foreach(Form child in OwnedForms)if(child.Visible)child.Activate();
            return;
        }
        if(!Visible)Show();
        if(WindowState==FormWindowState.Minimized)WindowState=FormWindowState.Normal;
        var area=Screen.FromControl(this).WorkingArea;
        if(!area.IntersectsWith(new Rectangle(Left,Top,Width,32)))Location=area.Location;
        Activate();
        SetForegroundWindow(Handle);
        healthTimer.Interval=2000;
        RefreshDashboard();
        if(!IsDisposed){PollVersionsIfDue();RequestUsage();}
    }
    protected override void OnFormClosing(FormClosingEventArgs e) {
        if(tray!=null && !allowClose && e.CloseReason==CloseReason.UserClosing) {
            e.Cancel=true;
            Hide();
            healthTimer.Interval=awaitingExit?2000:5000;
        }
        base.OnFormClosing(e);
    }
    protected override void Dispose(bool disposing) {
        if(disposing) {
            if(restoreWait!=null){restoreWait.Unregister(null);restoreWait=null;}
            if(tray!=null){tray.Visible=false;tray.Dispose();tray=null;}
            if(trayMenu!=null){trayMenu.Dispose();trayMenu=null;}
            DisposeUsage();
            healthTimer.Dispose();
            riskWatchTimer.Dispose();
            versionTimer.Dispose();
            hints.Dispose();
        }
        base.Dispose(disposing);
        if(disposing) {
            if(smallIcon!=null){smallIcon.Dispose();smallIcon=null;}
            if(windowIcon!=null){windowIcon.Dispose();windowIcon=null;}
        }
    }
    void CancelPendingExit() {
        awaitingExit=false;
        trayHint.Text=TrayInstructions;
        healthTimer.Interval=Visible?2000:5000;
        RenderHeadline();
    }
    void RequestExit() {
        if(!Enabled || allowClose)return;
        awaitingExit=true;
        if(TryFinishExit())return;
        Hide();
        healthTimer.Interval=2000;
        if(!PreviewOnly)tray.ShowBalloonTip(4000,"已安排退出","会话与操作结束后退出入口，可在托盘取消。",ToolTipIcon.Info);
    }
    bool TryFinishExit() {
        if(!awaitingExit || !Enabled)return false;
        bool busy=editingUsage || actionBusy || updateDispatchBusy || savingGate || networkOperations>0 || networkDialogOpen || !deviceCheck.Enabled;
        try {
            var m=ReadMaintenance();
            if(m!=null && m.Status=="Running") {
                busy|=ProcessMatches(m.CoordinatorPid,m.CoordinatorStarted,m.CoordinatorPath) ||
                      ProcessMatches(m.WorkerPid,m.WorkerStarted,m.WorkerPath);
            }
            var update=ReadDesktopUpdate();
            busy|=IsDesktopUpdateActive(update) && ProcessMatches(update.WorkerPid,update.WorkerStarted,update.WorkerPath);
        } catch {
            // An unreadable receipt can't identify a running worker. Independent
            // maintenance survives the UI; keep watching any actual client.
            busy|=File.Exists(Path.Combine(root,"private","maintenance.json"));
        }
        if(busy || HasProtectedSession()) {
            trayHint.Text=busy?"操作完成后将自动退出入口，可在托盘右键取消。":"Claude 或 Code 结束后将自动退出入口，可在托盘右键取消。";
            RenderHeadline();
            return false;
        }
        allowClose=true;
        Close();
        return true;
    }
    readonly int sessionId=GetSessionId();
    static int GetSessionId() {using(var self=Process.GetCurrentProcess())return self.SessionId;}
    bool HasProtectedSession() {
        // Desktop and the local Code engine both use claude.exe. Check all
        // approved paths and the cache roots, not just the main window.
        Process[] clients=null;
        try {
            clients=Process.GetProcessesByName("Claude");
            if(clients.Length==0)return false;
            var state=json.Deserialize<DeploymentResult>(ReadSharedText(Path.Combine(root,"private","deployment.json")));
            foreach(var client in clients) {
                if(client.SessionId!=sessionId)continue;
                string file=client.MainModule.FileName;
                if(String.Equals(file,state.Desktop.Path,StringComparison.OrdinalIgnoreCase))return true;
                if(state.CodePaths!=null && Array.Exists(state.CodePaths,path=>String.Equals(file,path,StringComparison.OrdinalIgnoreCase)))return true;
                if(state.CodeGate!=null && state.CodeGate.Roots!=null) {
                    foreach(string dir in state.CodeGate.Roots)
                        if(file.StartsWith(Path.GetFullPath(dir).TrimEnd('\\')+"\\",StringComparison.OrdinalIgnoreCase))return true;
                }
            }
            return false;
        } catch {return true;}
        finally {if(clients!=null)foreach(var client in clients)client.Dispose();}
    }
    void RefreshDashboard() {
        if(IsDisposed || TryFinishExit() || PreviewOnly)return;
        RefreshNetworkHealth();
        RefreshDesktopUpdate();
        RenderHeadline();
    }
    async void PollVersionsIfDue() {
        if(IsDisposed || PreviewOnly || !Visible || actionBusy || awaitingExit)return;
        var now=DateTimeOffset.UtcNow;
        if(now>=nextVersionPoll || now>=nextCatalogCheck)await RefreshVersionInfo(false,now>=nextCatalogCheck);
    }
    async Task CheckDeviceAsync() {
        if(!deviceCheck.Enabled || actionBusy || updateDispatchBusy)return;
        deviceCheck.Enabled=false;
        deviceReport.Text="正在核对本机依赖、部署和实际防护状态……";
        try {
            string reportText=await Task.Run(delegate {
                var psi=new ProcessStartInfo(shell) {
                    UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root,
                    RedirectStandardOutput=true,RedirectStandardError=true,StandardOutputEncoding=Encoding.UTF8,
                    Arguments="-NoProfile -File \""+Path.Combine(root,"Test-ClaudeDevice.ps1")+"\""
                };
                using(var process=Process.Start(psi)) {
                    var output=process.StandardOutput.ReadToEndAsync();
                    var error=process.StandardError.ReadToEndAsync();
                    if(!process.WaitForExit(90000)) {
                        if(!process.HasExited)process.Kill();
                        return "自检超时，请核对 Windows 防火墙服务和本机 PowerShell。";
                    }
                    error.GetAwaiter().GetResult();
                    string text=output.GetAwaiter().GetResult().Trim();
                    if(process.ExitCode!=0 || String.IsNullOrEmpty(text))throw new InvalidDataException();
                    return text;
                }
            });
            if(!IsDisposed)deviceReport.Text=reportText;
        } catch {if(!IsDisposed)deviceReport.Text="无法完成设备自检，请检查本机部署和 PowerShell 7.4+。";}
        finally {if(!IsDisposed)deviceCheck.Enabled=true;}
    }
    [DllImport("user32.dll",EntryPoint="LoadImageW")]
    static extern IntPtr LoadIconResource(IntPtr module,IntPtr id,uint type,int width,int height,uint flags);
    [DllImport("user32.dll",EntryPoint="LoadImageW",CharSet=CharSet.Unicode,ExactSpelling=true)]
    static extern IntPtr LoadIconFile(IntPtr module,string path,uint type,int width,int height,uint flags);
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll",EntryPoint="SendMessageW")]
    static extern IntPtr SetWindowIcon(IntPtr window,uint message,IntPtr kind,IntPtr icon);

    Icon ReadGuardIcon(Size size) {
        // csc /win32icon creates group 32512. Load the requested frame directly,
        // independent of file associations, the current directory and Explorer's cache.
        const uint imageIcon=1, fromFile=0x10;
        var module=Marshal.GetHINSTANCE(typeof(ClaudeGuardWindow).Module);
        IntPtr handle=LoadIconResource(module,(IntPtr)32512,imageIcon,size.Width,size.Height,0);
        if(handle==IntPtr.Zero) {
            foreach(string file in new[]{Path.Combine(root,"ClaudeGuard.ico"),Path.Combine(root,"runtime","claude-guard.ico")}) {
                if(!File.Exists(file))continue;
                handle=LoadIconFile(IntPtr.Zero,file,imageIcon,size.Width,size.Height,fromFile);
                if(handle!=IntPtr.Zero)break;
            }
        }
        if(handle==IntPtr.Zero)return (Icon)SystemIcons.Application.Clone();
        try {using(var icon=Icon.FromHandle(handle))return (Icon)icon.Clone();}
        finally {DestroyIcon(handle);}
    }
    protected override void CreateHandle() {
        base.CreateHandle();
        ApplyNativeIcons();
    }
    protected override void OnVisibleChanged(EventArgs e) {
        base.OnVisibleChanged(e);
        if(Visible)ApplyNativeIcons();
    }
    void ApplyNativeIcons() {
        // Form.CreateHandle can replace the small icon with a downscaled large
        // one after OnHandleCreated. Reapply the original frame after creation.
        if(IsHandleCreated && windowIcon!=null && smallIcon!=null) {
            SetWindowIcon(Handle,0x80,(IntPtr)1,windowIcon.Handle);
            SetWindowIcon(Handle,0x80,IntPtr.Zero,smallIcon.Handle);
        }
    }
    public ClaudeGuardWindow(string projectRoot, string pwsh) {
        root=projectRoot; shell=pwsh;
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint, true);
        windowIcon=ReadGuardIcon(SystemInformation.IconSize);
        smallIcon=ReadGuardIcon(SystemInformation.SmallIconSize);
        ShowIcon=true;
        Icon=windowIcon;
        BuildHome();
        launch.Click+=async delegate {await RunAction("Start");};
        check.Click+=async delegate {await RunAction("Check");};
        maintenance.Click+=async delegate {await RunAction("Update");};

        login.Click+=async delegate {
            string clipUrl=null;
            try{
                if(Clipboard.ContainsText()){
                    string candidate=Clipboard.GetText().Trim();
                    Uri uri;
                    if(Uri.TryCreate(candidate,UriKind.Absolute,out uri) && uri.Scheme=="https" && String.IsNullOrEmpty(uri.UserInfo) &&
                       Array.Exists(new[]{"claude.ai","claude.com","platform.claude.com","console.anthropic.com","accounts.anthropic.com"},host=>String.Equals(host,uri.Host,StringComparison.OrdinalIgnoreCase))){
                        clipUrl=candidate;
                    }
                }
            }catch{}
            if(!String.IsNullOrEmpty(clipUrl)){
                await RunAction("Login",clipUrl);
                return;
            }
            using(var prompt=new GuardDpiForm {Text="专用登录浏览器",ClientSize=new Size(488,150),StartPosition=FormStartPosition.CenterParent,FormBorderStyle=FormBorderStyle.FixedDialog,MaximizeBox=false,MinimizeBox=false,BackColor=CanvasBg,Font=new Font("Microsoft YaHei UI",9.5f)}){
                var label=new Label{Text="粘贴 Claude 提供的官方登录链接或邮件登录链接：",AutoSize=true,Location=new Point(16,18),BackColor=CanvasBg};
                var input=new TextBox{Location=new Point(16,50),Width=452};
                var open=new Button{Text="打开专用浏览器",Location=new Point(310,95),Width=158,Height=34,DialogResult=DialogResult.OK};
                StylePrimaryButton(open, BrandTeal);
                prompt.Controls.AddRange(new Control[]{label,input,open});prompt.AcceptButton=open;
                if(prompt.ShowDialog(this)==DialogResult.OK){
                    await RunAction("Login",input.Text.Trim());
                }
            }
        };
        checkUpdates.Click+=async delegate {await RefreshVersionInfo(true,true);};
        downloadUpdates.Click+=async delegate {await RunDesktopUpdate("Download");};
        installUpdates.Click+=async delegate {await RunDesktopUpdate("Install");};
        gateToggle.CheckedChanged+=async delegate {if(!suppressGateEvents && !PreviewOnly)await SaveRiskGateConfigAsync();};
        thresholdInput.ValueChanged+=async delegate {if(!suppressGateEvents && !PreviewOnly)await SaveRiskGateConfigAsync();};
        runtimeModeBox.SelectedIndexChanged+=async delegate {if(!suppressGateEvents && !PreviewOnly)await SaveRiskGateConfigAsync();};
        quickFixButton.Click+=async delegate {await RunQuickNetworkFixAsync();};
        refreshScoreButton.Click+=async delegate {await RefreshRiskScoreAsync(false);};
        networkEnvButton.Click+=delegate {
            if(networkDialogOpen)return;
            networkDialogOpen=true;
            try {ShowNetworkEnvDialog();} finally {networkDialogOpen=false;}
        };
        healthTimer.Interval=2000;
        healthTimer.Tick+=delegate {RefreshDashboard();};
        versionTimer.Interval=10000;
        versionTimer.Tick+=delegate {PollVersionsIfDue();};
        riskWatchTimer.Interval=25000;
        riskWatchTimer.Tick+=async delegate {
            if(!PreviewOnly && (Visible || HasProtectedSession()))await PollRuntimeRiskWatchAsync();
        };
        Shown+=async delegate {
            if(PreviewOnly)return;
            bool resume=ResumeMaintenanceOnOpen() || ResumeDesktopUpdateOnOpen();
            if(StatusViewOnly && !resume) {
                guardWarning=true;
                lastSuccessMessage=IsClaudeOpen()?"Claude 已打开。":"点击“打开 Claude”启动客户端。";
            }
            if(MaintenanceViewOnly || resume)SelectPage(0);
            BeginUsage();
            if(MaintenanceViewOnly)status.Text="请完全退出 Claude 和本地 Code 后，点击“维护版本”。";
            RefreshDashboard();
            healthTimer.Start();
            versionTimer.Start();
            riskWatchTimer.Start();
            bool start=!resume && !StatusViewOnly && !MaintenanceViewOnly && !heldControls;
            if(start)await RunAction("Start");
            if(IsDisposed)return;
            PollVersionsIfDue();
            if(lastRiskScore==null && !resume)await RefreshRiskScoreAsync(false);
        };
    }

    public void RenderVersionInfo(VersionResult info) {
        if(info==null || info.SchemaVersion!=1)throw new InvalidDataException("版本观察记录无效。");
        ObserveUsageRuntime(info);
        installedDesktopVersion=info.InstalledDesktopVersion;
        installedCodeVersion=info.InstalledCodeVersion;approvedCodeVersion=info.ApprovedCodeVersion;
        installedMatchesApproved=info.InstalledMatchesApproved;
        DateTimeOffset catalogTime=DateTimeOffset.MinValue;
        officialDownloadReady=info.Catalog!=null && info.Catalog.Status=="Checked" && info.Catalog.LastSuccess!=null && DateTimeOffset.TryParse(info.Catalog.LastSuccess.CheckedAt,out catalogTime) && catalogTime<=DateTimeOffset.UtcNow && DateTimeOffset.UtcNow-catalogTime<=TimeSpan.FromHours(6);
        catalogCheckedAt=catalogTime;
        catalogUpdate=officialDownloadReady && info.UpdateDecision=="Available" &&
            NewerDesktopVersion(info.Catalog.LastSuccess.LatestDesktopVersion,installedDesktopVersion)
            ? info.Catalog.LastSuccess.LatestDesktopVersion:null;
        installedVersions.Text="Desktop "+(info.InstalledDesktopVersion??"未确认")+" · 配套 Code "+(info.InstalledCodeVersion??"未确认")+" · 已核准 Code "+(info.ApprovedCodeVersion??"未确认");
        installedVersions.ForeColor=info.InstalledMatchesApproved?Color.FromArgb(70,79,91):Color.FromArgb(145,99,20);
        if(info.Runtime==null || info.Runtime.Length==0){runtimeVersions.Text="本地 Code：未运行。";runtimeVersions.ForeColor=Color.FromArgb(70,79,91);}
        else {
            var values=new System.Collections.Generic.List<string>();bool approved=true;
            foreach(var p in info.Runtime) {
                string label=p.Identity=="Unreadable"?"运行版本未确认":(p.Version??"未知版本")+"（"+(p.Identity=="Approved"?"已核准进程":p.Identity=="UnknownOrigin"?"来源待确认":"未核准进程")+"）";
                if(!values.Contains(label))values.Add(label);if(p.Identity!="Approved")approved=false;
            }
            runtimeVersions.Text="本地 Code 运行中："+String.Join("、",values.ToArray());runtimeVersions.ForeColor=approved?Color.FromArgb(70,79,91):Color.FromArgb(145,99,20);
        }
        updateStatus.ForeColor=Color.FromArgb(70,79,91);var catalog=info.Catalog;
        if(catalog==null || catalog.Status=="NotChecked")updateStatus.Text="官方版本尚未检查；点击“检查新版”。";
        else if(catalog.Status=="Checking")updateStatus.Text="另一项新版检查正在进行，请稍候。";
        else if(catalog.Status=="Deferred")updateStatus.Text="维护或安全暂停期间暂不检查新版。";
        else if(catalog.Status=="QueryFailed") {
            updateStatus.Text="暂未取得官方更新信息；"+(catalog.LastSuccess==null?"稍后可重新检查。":"上次查到 Desktop "+catalog.LastSuccess.LatestDesktopVersion+"。");
            updateStatus.ForeColor=Color.FromArgb(145,99,20);
        } else if(catalog.LastSuccess!=null) {
            DateTimeOffset checkedAt;string time=DateTimeOffset.TryParse(catalog.LastSuccess.CheckedAt,out checkedAt)?checkedAt.ToLocalTime().ToString("MM-dd HH:mm"):"时间未确认";
            bool fresh=DateTimeOffset.TryParse(catalog.LastSuccess.CheckedAt,out checkedAt) && DateTimeOffset.UtcNow>=checkedAt && DateTimeOffset.UtcNow-checkedAt<=TimeSpan.FromHours(6);
            string result=info.UpdateDecision=="Available"?"发现新版 Desktop "+catalog.LastSuccess.LatestDesktopVersion+"，可安排更新。":info.UpdateDecision=="Current"?"未发现当前渠道的新版本。":info.UpdateDecision=="Ahead"?"本机版本高于官方当前发布，可能存在渠道差异。":"已取得发布版本，当前安装版本尚未确认。";
            updateStatus.Text=(fresh?"官方检查 "+time+"：":"上次检查 "+time+"：")+result;
            if(info.UpdateDecision=="Available" || info.UpdateDecision=="Ahead")updateStatus.ForeColor=Color.FromArgb(145,99,20);
        } else updateStatus.Text="官方更新记录尚未确认，请重新检查。";
        entryVersion.Text="安全入口 "+(info.ToolVersion??"版本未确认")+" · 窗口打开时每 6 小时检查新版，安装由你决定。";
        RefreshDesktopUpdate();
    }
    DesktopUpdateResult ReadDesktopUpdate() {
        var path=Path.Combine(root,"private","active-desktop-update.json");if(!File.Exists(path))return null;
        var d=new JavaScriptSerializer().Deserialize<DesktopUpdateResult>(ReadSharedText(path));
        Guid id;if(d==null || d.SchemaVersion!=1 || !Guid.TryParseExact(d.Id,"N",out id))throw new InvalidDataException("更新记录身份无效。");
        var canonical=Path.Combine(root,"private","desktop-update-"+d.Id+".json");
        if(File.Exists(canonical)){var saved=new JavaScriptSerializer().Deserialize<DesktopUpdateResult>(ReadSharedText(canonical));if(saved==null || saved.SchemaVersion!=1 || saved.Id!=d.Id)throw new InvalidDataException("更新关联无效。");d=saved;}
        if(String.IsNullOrEmpty(d.PackageFile) || !String.Equals(Path.GetFullPath(d.PackageFile),Path.GetFullPath(Path.Combine(root,"private","desktop-package-"+d.Id+".msix")),StringComparison.OrdinalIgnoreCase))throw new InvalidDataException("更新文件路径无效。");
        if(IsDesktopUpdateActive(d) && d.Status!="AwaitingReadiness" && !ProcessMatches(d.WorkerPid,d.WorkerStarted,d.WorkerPath)){d.Status="Interrupted";d.Message=String.IsNullOrEmpty(d.MaintenanceId)?"下载已中断，可重新下载；未改变已安装版本。":"更新中断，需要恢复。请点击“维护版本”。";}
        if(d.Status=="Downloading" && File.Exists(d.PackageFile+".part"))d.PackageBytes=new FileInfo(d.PackageFile+".part").Length;
        return d;
    }
    static bool IsDesktopUpdateActive(DesktopUpdateResult d){return d!=null && (d.Status=="Downloading" || d.Status=="Verifying" || IsDesktopInstallationActive(d));}
    static bool IsDesktopInstallationActive(DesktopUpdateResult d){return d!=null && (d.Status=="PreparingInstall" || d.Status=="PreparingProtection" || d.Status=="AwaitingAuthorization" || d.Status=="Installing" || d.Status=="Maintaining" || d.Status=="AwaitingReadiness");}
    static bool IsDesktopUpdateRetryable(DesktopUpdateResult d){return d!=null && (d.Status=="Ready" || (d.Status=="Failed" && (d.FailureKind=="DesktopUpdateFailed" || d.FailureKind=="PackageResourcesInUse" || d.FailureKind=="InstallPrecondition") && d.Signature=="Valid" && d.PackageHash!=null && System.Text.RegularExpressions.Regex.IsMatch(d.PackageHash,"\\A[A-Fa-f0-9]{64}\\z")));}
    bool ResumeDesktopUpdateOnOpen(){try{var d=ReadDesktopUpdate();RefreshDesktopUpdate();return d!=null && (d.Status=="PreparingInstall" || (!String.IsNullOrEmpty(d.MaintenanceId) && (IsDesktopUpdateActive(d) || d.Status=="Interrupted")));}catch{status.Text="更新记录暂时无法确认，请查看说明并恢复维护。";return true;}}
    static bool NewerDesktopVersion(string a,string b) {
        Version x,y;
        return Version.TryParse(a,out x) && Version.TryParse(b,out y) && x.Build>=0 && y.Build>=0 &&
            new Version(x.Major,x.Minor,x.Build,Math.Max(0,x.Revision))>new Version(y.Major,y.Minor,y.Build,Math.Max(0,y.Revision));
    }
    void ShowVersionBadge(string version,bool ready){
        bool show=!String.IsNullOrEmpty(version);
        versionsTab.HasUpdate=show;
        string name="版本与更新"+(show?"，有新版 Desktop "+version+(ready?"，待安装":""):"");
        if(versionsTab.AccessibleName!=name)versionsTab.AccessibleName=name;
        SetUsageHint(versionsTab,show?"Desktop "+version+(ready?" 已核验，待安装":" 可更新"):"查看版本和更新");
    }
    void RefreshVersionBadge(DesktopUpdateResult d,bool newer){
        var now=DateTimeOffset.UtcNow;
        if(catalogCheckedAt>now || now-catalogCheckedAt>TimeSpan.FromHours(6))officialDownloadReady=false;
        bool ready=newer && IsDesktopUpdateRetryable(d) && d.Signature=="Valid" && d.PackageHash!=null &&
            System.Text.RegularExpressions.Regex.IsMatch(d.PackageHash,@"\A[A-Fa-f0-9]{64}\z");
        string version=ready?d.TargetVersion:officialDownloadReady?catalogUpdate:null;
        if(IsDesktopInstallationActive(d) || (d!=null && d.Status=="Completed" && SameDesktopVersion(d.TargetVersion,version)))
            version=null;
        ShowVersionBadge(version,ready);
    }
    public void RenderDesktopUpdate(DesktopUpdateResult d) {
        bool active=IsDesktopUpdateActive(d);bool repair=d!=null && d.Status=="Interrupted" && !String.IsNullOrEmpty(d.MaintenanceId);bool recovered=false;
        bool newer=d!=null && NewerDesktopVersion(d.TargetVersion,installedDesktopVersion);
        RefreshVersionBadge(d,newer);
        downloadUpdates.Enabled=!updateDispatchBusy && officialDownloadReady && !active && !repair && maintenance.Enabled && check.Enabled;
        installUpdates.Enabled=!updateDispatchBusy && !actionBusy && IsDesktopUpdateRetryable(d) && newer && maintenance.Enabled;
        downloadStatus.ForeColor=Color.FromArgb(70,79,91);
        if(d==null){if(!updateDispatchBusy)downloadStatus.Text=desktopCommandError??"尚未下载官方安装包。";return;}
        if(d.Status=="Downloading")downloadStatus.Text="正在下载 Desktop "+d.TargetVersion+"：已取得 "+(d.PackageBytes/1048576.0).ToString("F1")+" MB。";
        else if(d.Status=="Ready")downloadStatus.Text=d.FailureKind!=null?d.Message:(newer?"官方包已核验：Desktop "+d.TargetVersion+"。\n完全退出 Claude 和本地 Code 后安装。":"官方包已核验，当前版本无需升级。");
        else if(d.Status=="Failed" && !String.IsNullOrEmpty(d.MaintenanceId) && SameDesktopVersion(d.TargetVersion,installedDesktopVersion)){recovered=HasVerifiedLaterMaintenance(d);downloadStatus.Text=recovered?"客户端已安装，后续防护维护已完成。\n当前防护状态请以上方守护检查为准。":"客户端已安装，防护维护未完成。\n请点击“维护版本”恢复并重新核验。";}
        else if(IsDesktopUpdateRetryable(d))downloadStatus.Text="上次安装未完成，官方包已保留。\n点击“安装并维护”自动恢复并继续更新。";
        else downloadStatus.Text=d.Message??"正在观察更新操作。";
        if(active || repair || d.Status=="Failed" || d.FailureKind!=null)downloadStatus.ForeColor=Color.FromArgb(145,99,20);
        if(d.Status=="Completed")downloadStatus.ForeColor=Color.FromArgb(24,106,65);
        if(recovered)downloadStatus.ForeColor=Color.FromArgb(70,79,91);
        if(!active && desktopCommandError!=null){downloadStatus.Text=desktopCommandError;downloadStatus.ForeColor=Color.FromArgb(145,99,20);}
    }
    static bool SameDesktopVersion(string a,string b) {
        Version x,y;
        return Version.TryParse(a,out x) && Version.TryParse(b,out y) && new Version(x.Major,x.Minor,Math.Max(0,x.Build),Math.Max(0,x.Revision)).Equals(new Version(y.Major,y.Minor,Math.Max(0,y.Build),Math.Max(0,y.Revision)));
    }
    bool IsVerifiedMaintenanceAfter(MaintenanceResult m,DesktopUpdateResult update,DeploymentResult d,DateTimeOffset failedAt,DateTimeOffset now,out DateTimeOffset completedAt) {
        completedAt=default(DateTimeOffset);
        if(m==null || m.ActionId==update.MaintenanceId || !DateTimeOffset.TryParse(m.CompletedAt,out completedAt) || completedAt<failedAt || completedAt>now.AddSeconds(5))return false;
        return ReadVerifiedMaintenanceResult(m,d)!=null;
    }
    bool HasVerifiedLaterMaintenance(DesktopUpdateResult update) {
        if(protectionViewState!=ProtectionViewState.Ready || !installedMatchesApproved)return false;
        try {
            DateTimeOffset failedAt,now=DateTimeOffset.UtcNow;
            if(update==null || !DateTimeOffset.TryParse(update.CompletedAt,out failedAt))return false;
            var d=json.Deserialize<DeploymentResult>(ReadSharedText(Path.Combine(root,"private","deployment.json")));
            var h=json.Deserialize<HealthResult>(ReadSharedText(Path.Combine(root,"private","supervisor-health.json")));
            var identity=json.Deserialize<HostIdentity>(ReadSharedText(Path.Combine(root,"private","supervisor-host-identity.json")));
            if(ValidateCurrentHealth(h,d,identity)!=null || d==null || d.Desktop==null || d.CodeGate==null || String.IsNullOrEmpty(installedCodeVersion) || installedDesktopVersion!=d.Desktop.Version || installedCodeVersion!=d.CodeGate.Version || approvedCodeVersion!=d.CodeGate.Version)return false;
            var active=ReadMaintenance();if(active==null)return false;
            DateTimeOffset completedAt;
            if(IsVerifiedMaintenanceAfter(active,update,d,failedAt,now,out completedAt))return true;
            if(active.Status!="Failed" || active.RecoveryRequired || active.BaselineChanged)return false;
            DateTimeOffset bestCompleted=default(DateTimeOffset);bool found=false;
            foreach(string file in Directory.GetFiles(Path.Combine(root,"private"),"maintenance-operation-*.json")) {
                string name=Path.GetFileNameWithoutExtension(file);
                if(name==null || !name.StartsWith("maintenance-operation-",StringComparison.OrdinalIgnoreCase))continue;
                string id=name.Substring("maintenance-operation-".Length);Guid parsed;
                if(id.Length!=32 || !Guid.TryParseExact(id,"N",out parsed))continue;
                MaintenanceResult candidate;
                try{candidate=json.Deserialize<MaintenanceResult>(ReadSharedText(file));}catch{continue;}
                if(candidate==null || candidate.SchemaVersion!=1 || !String.Equals(candidate.ActionId,id,StringComparison.OrdinalIgnoreCase))continue;
                DateTimeOffset candidateCompleted;
                if(IsVerifiedMaintenanceAfter(candidate,update,d,failedAt,now,out candidateCompleted) && (!found || candidateCompleted>bestCompleted)){
                    bestCompleted=candidateCompleted;found=true;
                }
            }
            if(!found)return false;
            foreach(string file in Directory.GetFiles(Path.Combine(root,"private"),"maintenance-operation-*.json")) {
                MaintenanceResult other;
                try{other=json.Deserialize<MaintenanceResult>(ReadSharedText(file));}catch{continue;}
                if(other==null || other.ActionId==null)continue;
                DateTimeOffset otherTime;
                string stamp=!String.IsNullOrEmpty(other.CompletedAt)?other.CompletedAt:other.StartedAt;
                if(DateTimeOffset.TryParse(stamp,out otherTime) && otherTime>bestCompleted && (other.BaselineChanged || other.RecoveryRequired || other.Status=="Running" || other.Status=="Interrupted"))return false;
            }
            return true;
        } catch {return false;}
    }
    void RefreshDesktopUpdate(){try{var d=ReadDesktopUpdate();RenderDesktopUpdate(d);RenderClientState(IsClaudeOpen(),updateDispatchBusy || IsDesktopInstallationActive(d));}catch{ShowVersionBadge(null,false);downloadUpdates.Enabled=installUpdates.Enabled=false;downloadStatus.Text="更新记录暂时无法确认，请查看本地说明。";downloadStatus.ForeColor=Color.FromArgb(163,59,42);}}
    void RefreshDesktopUpdateView(){try{RenderDesktopUpdate(ReadDesktopUpdate());}catch{ShowVersionBadge(null,false);downloadUpdates.Enabled=installUpdates.Enabled=false;downloadStatus.Text="更新记录暂时无法确认，请查看本地说明。";downloadStatus.ForeColor=Color.FromArgb(163,59,42);}}
    public void RenderClientState(bool desktopOpen,bool installing) {
        launch.Text=installing?"更新进行中":activeActionKind=="Start"?"正在核验启动":desktopOpen?"Claude 已打开":"打开 Claude";
        if(desktopOpen && lastDesktopOpen==false && !installing && !PreviewOnly){
            var _=PollRuntimeRiskWatchAsync();
        }
        if(!desktopOpen && lastDesktopOpen==true && !installing && !actionBusy && !guardWarning && check.Enabled && status.ForeColor==Color.FromArgb(24,106,65) && status.Text.Contains("Claude 已打开")){
            lastSuccessMessage="Claude 已退出。点击“打开 Claude”继续。";status.Text=lastSuccessMessage;
        }
        if(lastDesktopOpen.HasValue && lastDesktopOpen.Value!=desktopOpen)nextVersionPoll=DateTimeOffset.MinValue;
        lastDesktopOpen=desktopOpen;
    }
    void RefreshClientState(){try{RenderClientState(IsClaudeOpen(),updateDispatchBusy || IsDesktopInstallationActive(ReadDesktopUpdate()));}catch{launch.Text="状态待确认";}}
    async Task RunDesktopUpdate(string action) {
        if(updateDispatchBusy || actionBusy || IsDisposed)return;
        DesktopUpdateResult current;
        try{current=ReadDesktopUpdate();}catch{RefreshDesktopUpdateView();return;}
        string id=action=="Install"?(current==null?null:current.Id):Guid.NewGuid().ToString("N");if(id==null)return;
        string commandId=Guid.NewGuid().ToString("N");desktopCommandError=null;updateDispatchBusy=true;downloadUpdates.Enabled=installUpdates.Enabled=false;downloadStatus.Text=action=="Download"?"正在确认官方发布并准备下载……":"正在核对退出状态和安装条件……";
        try{
            string failure=await Task.Run(delegate {
                var psi=new ProcessStartInfo(shell){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root,Arguments="-NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(root,"Invoke-ClaudeDesktopUpdate.ps1")+"\" -Action "+action+" -OperationId "+id+" -CommandId "+commandId};
                using(var p=Process.Start(psi)){
                    var watch=Stopwatch.StartNew();
                    do{
                        var receipt=Path.Combine(root,"private","desktop-command-"+commandId+".json");
                        if(File.Exists(receipt)){var result=new JavaScriptSerializer().Deserialize<DesktopCommandResult>(ReadSharedText(receipt));if(result.CommandId==commandId)return result.Message;}
                        try{var op=ReadDesktopUpdate();if(op!=null && op.Id==id && (action=="Download" || op.WorkerPid==p.Id || IsDesktopUpdateActive(op)))return null;}catch{}
                        if(p.HasExited)return "更新操作未能开始，请重新检查后重试。";
                        Thread.Sleep(200);
                    }while(watch.Elapsed.TotalSeconds<45);
                    return "仍在准备更新，稍后将接续显示结果。";
                }
            });
            if(IsDisposed)return;desktopCommandError=failure;RefreshDesktopUpdate();
        }catch{desktopCommandError="更新操作未能启动，请查看说明。";}
        finally{updateDispatchBusy=false;if(!IsDisposed){RefreshClientState();RefreshDesktopUpdate();RefreshNetworkHealth();}}
    }
    async Task RefreshVersionInfo(bool force,bool query) {
        if(versionBusy || IsDisposed || (actionBusy && activeActionKind=="Update"))return;
        versionBusy=true;checkUpdates.Enabled=false;
        nextVersionPoll=DateTimeOffset.UtcNow.AddSeconds(lastDesktopOpen==true?30:120);
        if(query)updateStatus.Text="正在检查官方新版，请稍候……";
        try {
            var info=await Task.Run(delegate {
                var psi=new ProcessStartInfo(shell){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root,RedirectStandardOutput=true,RedirectStandardError=true,
                    Arguments="-NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(root,"Get-ClaudeVersionInfo.ps1")+"\""+(query?" -CheckUpdates":"")+(force?" -Force":"")};
                using(var p=Process.Start(psi)) {
                    var output=p.StandardOutput.ReadToEndAsync();var errors=p.StandardError.ReadToEndAsync();
                    if(!p.WaitForExit(40000)){if(!p.HasExited)p.Kill();throw new InvalidOperationException("版本观察超时。");}
                    if(p.ExitCode!=0)throw new InvalidOperationException("版本观察尚未完成。");
                    return new JavaScriptSerializer().Deserialize<VersionResult>(output.GetAwaiter().GetResult());
                }
            });
            if(IsDisposed)return;
            RenderVersionInfo(info);
            if(query)nextCatalogCheck=DateTimeOffset.UtcNow.AddMinutes(info.Catalog!=null && (info.Catalog.Status=="Deferred" || info.Catalog.Status=="Checking")?1:info.Catalog!=null && info.Catalog.Status=="QueryFailed"?15:360);
        } catch {if(!IsDisposed){officialDownloadReady=false;catalogUpdate=null;RefreshDesktopUpdate();updateStatus.Text="版本观察暂未完成，稍后可点击“检查新版”。";updateStatus.ForeColor=Color.FromArgb(145,99,20);if(query)nextCatalogCheck=DateTimeOffset.UtcNow.AddMinutes(15);}}
        finally{versionBusy=false;if(!IsDisposed)checkUpdates.Enabled=true;}
    }
    MaintenanceResult ReadMaintenance() {
        var path=Path.Combine(root,"private","active-version-maintenance.json");
        if(!File.Exists(path))return null;
        var m=json.Deserialize<MaintenanceResult>(ReadSharedText(path));
        Guid id;if(m==null || m.SchemaVersion!=1 || m.ActionId==null || m.ActionId.Length!=32 || !Guid.TryParseExact(m.ActionId,"N",out id))throw new InvalidDataException("维护记录身份无效。");
        var canonical=Path.Combine(root,"private","maintenance-operation-"+m.ActionId+".json");
        if(File.Exists(canonical)){
            var record=json.Deserialize<MaintenanceResult>(ReadSharedText(canonical));
            if(record==null || record.SchemaVersion!=1 || record.ActionId!=m.ActionId)throw new InvalidDataException("维护记录关联无效。");
            m=record;
        }
        return m;
    }
    bool ResumeMaintenanceOnOpen() {
        try {var m=ReadMaintenance();if(m==null)return false;
            if(m.Status=="Running" || m.Status=="Interrupted" || m.RecoveryRequired){observedMaintenanceId=m.ActionId;return true;}
            return false;
        }catch{observedMaintenanceId="unreadable";return true;}
    }
    public static MaintenanceView AssessMaintenance(MaintenanceResult m,DateTimeOffset now,bool ownerAlive,bool held) {
        var v=new MaintenanceView();if(m==null)return v;
        if(held && (m.Status!="Running" || !ownerAlive)){v.Held=true;v.Message="网络防护已暂停，请退出 Claude 后进行版本维护。";return v;}
        if(m.Status=="Completed"){v.Completed=true;return v;}
        if(m.Status=="Failed" && !m.RecoveryRequired){v.Failed=true;v.Message=IsCacheRepairTimeout(m)?"本地 Code 缓存修复超时，版本维护未完成。\n请退出 Claude 和本地 Code 后，点击“维护版本”重新核验。":m.Reason??"版本维护失败，请查看维护记录。";return v;}
        if(m.RecoveryRequired || m.Status=="Interrupted" || !ownerAlive){v.BlockStart=true;v.Recover=true;v.Message="维护中断，需要恢复。请点击“维护版本”，通过同账号管理员授权恢复后再重试。";return v;}
        v.BlockStart=true;v.Observe=true;
        DateTimeOffset started;
        if(DateTimeOffset.TryParse(m.WorkerPid>0?m.WorkerStarted:m.StartedAt,out started) && (now-started).TotalSeconds>(m.WorkerPid>0?600:660)){
            v.Message="维护仍在进行，暂未取得最终结果。\n请等待，关闭重开入口可接续观察。";return v;
        }
        switch(m.Phase){
            case "Preparing":v.Message="正在准备并核验官方版本。\n下载或校验完成后将请求 Windows 管理员授权。";break;
            case "AwaitingAuthorization":v.Message="等待 Windows 管理员授权。\n请核对授权窗口；尚未收到取消或完成结果。";break;
            case "Migrating":v.Message="版本维护中，后台守护暂时暂停。\n正在迁移规则和本地 Code 防护，请等待。";break;
            case "Restarting":case "Verifying":v.Message="正在恢复并核验守护。\n当次守护和固定出口通过后，维护才算完成。";break;
            case "Recovering":v.Message="正在恢复中断的维护。\n恢复完成后需要重新核验版本防护。";break;
            case "PreparingInstall":v.Message="安装前维护已完成。\n正在接续安装，无需再次点击。";break;
            default:v.Message="版本维护正在进行，请等待最终结果。";break;
        }
        return v;
    }
    bool RenderMaintenance(bool held,out MaintenanceResult m) {
        m=ReadMaintenance();if(m==null)return false;
        DateTimeOffset began;
        bool relevant=m.ActionId==observedMaintenanceId || (activeActionKind=="Update" && m.Status=="Running" && (!DateTimeOffset.TryParse(m.StartedAt,out began) || began>=maintenanceRequestStarted));
        if(!relevant && (m.Status=="Running" || m.Status=="Interrupted" || m.RecoveryRequired))relevant=true;
        if(!relevant)return false;
        observedMaintenanceId=m.ActionId;
        bool live=m.WorkerPid>0?ProcessMatches(m.WorkerPid,m.WorkerStarted,m.WorkerPath):ProcessMatches(m.CoordinatorPid,m.CoordinatorStarted,m.CoordinatorPath);
        var view=AssessMaintenance(m,DateTimeOffset.UtcNow,live,held);
        if(view.Held){
            ShowSafetyHold(null,m);return true;
        }
        if(view.BlockStart){
            maintenanceControlsHeld=true;
            SetProtectionViewState(view.Recover?ProtectionViewState.MaintenanceRecovery:ProtectionViewState.Maintenance);
            if(!actionBusy){launch.Enabled=check.Enabled=login.Enabled=false;maintenance.Enabled=view.Recover;}
            status.Text=view.Message;status.ForeColor=view.Recover?Color.FromArgb(163,59,42):Color.FromArgb(145,99,20);
            networkHealth.Text=view.Recover?"维护中断，等待同账号管理员恢复。":(m.Phase=="Migrating" || m.SupervisorSuspended?"版本维护中，后台守护暂时暂停。":"正在等待版本维护完成。");
            networkHealth.ForeColor=status.ForeColor;guardWarning=false;return true;
        }
        if(view.Completed)return false;
        if(!actionBusy)launch.Enabled=check.Enabled=login.Enabled=maintenance.Enabled=true;
        if(view.Failed){maintenanceControlsHeld=false;status.Text=view.Message;status.ForeColor=Color.FromArgb(163,59,42);guardWarning=false;}
        return false;
    }
    static bool IsCacheRepairTimeout(MaintenanceResult operation) {
        return operation!=null && operation.Status=="Failed" && operation.Reason!=null && operation.Reason.IndexOf("Desktop cache repair timed out",StringComparison.OrdinalIgnoreCase)>=0;
    }
    string FormatUnverifiedPreviewDetail() {
        const string fallback="本机预览连接未能核验，请检查开发服务及端口。";
        try {
            var path=Path.Combine(root,"private","runtime-safety.json");
            if(!File.Exists(path))return fallback;
            var snap=json.Deserialize<RuntimeSafetySummary>(ReadSharedText(path));
            if(snap==null)return fallback;
            if(snap.PreviewServiceChecks!=null) {
                foreach(var c in snap.PreviewServiceChecks) {
                    if(c==null || c.Accepted)continue;
                    string ep=String.IsNullOrWhiteSpace(c.LocalAddress)?"127.0.0.1:"+c.LocalPort:(c.LocalAddress+":"+c.LocalPort);
                    string proc=!String.IsNullOrWhiteSpace(c.ProcessName)?(c.ProcessName+" / PID "+c.Pid):("PID "+c.Pid);
                    string why="核验未通过";
                    if(c.Reason=="ProxyEnvConflict")why="带有其他代理变量，请用 Start-ClaudeLocalPreview.ps1 启动";
                    else if(c.Reason=="NonLoopbackListener")why="存在非回环监听";
                    else if(c.Reason=="EnvironmentMismatch")why="未匹配受管环境或已核准本地服务";
                    else if(c.Reason=="IdentityMismatch" || c.Reason=="ProcessIdentityChanged")why="进程身份核验未通过";
                    else if(c.Reason=="ReaderTimeout" || c.Reason=="EvidenceDeadline")why="进程环境读取超时";
                    return "本机预览连接未能核验（"+ep+"，"+proc+"："+why+"）。";
                }
            }
            if(snap.UnexpectedConnections!=null) {
                foreach(var u in snap.UnexpectedConnections) {
                    if(u==null || String.IsNullOrWhiteSpace(u.RemoteAddress))continue;
                    if(u.RemoteAddress=="::1" || u.RemoteAddress.StartsWith("127.",StringComparison.Ordinal) || u.RemoteAddress.StartsWith("::ffff:127.",StringComparison.OrdinalIgnoreCase))
                        return "本机预览连接未能核验（"+u.RemoteAddress+":"+u.RemotePort+"，未匹配已核准监听进程）。";
                }
            }
        }catch{}
        return fallback;
    }
    void ShowSafetyHold(string healthReason,MaintenanceResult operation) {
        string reason=healthReason??"";
        try {
            var record=json.Deserialize<RecoveryResult>(ReadSharedText(Path.Combine(root,"private","safety-hold.json")));
            if(record!=null && !String.IsNullOrWhiteSpace(record.Reason))reason=record.Reason;
        }catch{}
        string detail="守护检测到防护配置或运行状态异常。";
        if(IsCacheRepairTimeout(operation))detail="本地 Code 缓存修复超时，防护维护未完成。";
        else if(operation!=null && operation.Status=="Failed" && operation.FailureKind=="RuntimeReaderUnavailable")
            detail="维护时未能确认 64 位 Python 3 可运行。请在当前 Windows 账号下检查 Python。";
        else if(reason.Contains("RuntimeReaderUnavailable"))detail="守护未找到可用的 64 位 Python 3。请检查当前 Windows 账号下的 Python 安装及守护日志。";
        else if(reason.Contains("RuntimeEnvironmentUnreadable"))detail="守护无法核验 Claude 的运行环境。请确认 64 位 Python 3 可用，并用同一 Windows 账号打开入口。";
        else if(reason.Contains("RuntimeEnvironmentMismatch"))detail="Claude 的运行环境与核准配置不符。";
        else if(reason.Contains("Fixed egress mismatch"))detail="专用网络的实际出口与核准出口不一致。";
        else if(reason.Contains("UnverifiedLocalPreview"))detail=FormatUnverifiedPreviewDetail();
        else if(reason.Contains("UnexpectedRuntimeNetworkPath"))detail="守护发现未经核准的网络连接，请检查直连或共享代理。";
        status.Text=detail+"\n退出 Claude 和本地 Code 后，点击“维护版本”重新核验并恢复防护。";
        status.ForeColor=Color.FromArgb(163,59,42);networkHealth.ForeColor=status.ForeColor;
        networkHealth.Text="防护已暂停，启动已禁用；专用网络状态待核实。";lastSuccessMessage=null;guardWarning=true;heldControls=true;
        SetProtectionViewState(ProtectionViewState.SafetyHold);
        launch.Enabled=check.Enabled=login.Enabled=false;maintenance.Enabled=!actionBusy;
    }
    MigrationResult ReadVerifiedMaintenanceResult(MaintenanceResult m,DeploymentResult d) {
        Guid action,stage;
        if(m==null || m.Status!="Completed" || m.RecoveryRequired || !Guid.TryParseExact(m.ActionId,"N",out action) || !Guid.TryParseExact(m.StageId,"N",out stage) || !File.Exists(Path.Combine(root,"private","maintenance-operation-"+m.ActionId+".json")) || String.IsNullOrEmpty(m.ResultFile) || d==null || d.Desktop==null || d.CodeGate==null)return null;
        try {
            var canonical=json.Deserialize<MaintenanceResult>(ReadSharedText(Path.Combine(root,"private","maintenance-operation-"+m.ActionId+".json")));
            if(canonical==null || canonical.SchemaVersion!=1 || canonical.ActionId!=m.ActionId || canonical.Status!="Completed" || canonical.RecoveryRequired || canonical.StageId!=m.StageId || canonical.ResultFile!=m.ResultFile)return null;
            string expected=Path.Combine(root,"private");
            if(!String.Equals(Path.GetDirectoryName(Path.GetFullPath(m.ResultFile)),expected,StringComparison.OrdinalIgnoreCase) || !System.Text.RegularExpressions.Regex.IsMatch(Path.GetFileName(m.ResultFile),"\\Aupgrade-result-[0-9a-f]{32}\\.json\\z"))return null;
            var r=json.Deserialize<MigrationResult>(ReadSharedText(m.ResultFile));
            if(r==null || !r.Success || r.ActionId!=m.ActionId || r.StageId!=m.StageId || r.DesktopVersion!=d.Desktop.Version || r.CodeVersion!=d.CodeGate.Version)return null;
            return r;
        }catch{return null;}
    }
    void RenderMaintenanceCompletion(MaintenanceResult m,HealthResult h,DeploymentResult d,bool ready) {
        if(m==null || m.ActionId!=observedMaintenanceId || !ready)return;
        var r=ReadVerifiedMaintenanceResult(m,d);if(r==null)return;
        status.Text="版本维护完成。\nDesktop "+r.DesktopVersion+" / Code "+r.CodeVersion+"。\n后台守护及固定出口检查通过；点击“打开 Claude”继续。";
        status.ForeColor=Color.FromArgb(24,106,65);lastSuccessMessage=status.Text;guardWarning=false;
        // 只在完成时接续一次；后续启动/检查自行维护其操作结果。
        observedMaintenanceId=null;
    }
    string ValidateCurrentHealth(HealthResult health,DeploymentResult deployment,HostIdentity identity) {
        bool identities=health!=null && deployment!=null && deployment.Reliability!=null &&
            ProcessMatches(health.HostPid,health.HostStarted,deployment.Reliability.HostPath) &&
            ProcessMatches(health.SupervisorPid,health.SupervisorStarted,deployment.Reliability.ShellPath);
        return ValidateHealth(health,deployment,identity,DateTimeOffset.UtcNow,identities,
            File.Exists(Path.Combine(root,"private","safety-hold.json")));
    }
    void RefreshNetworkHealth() {
        try {
            MaintenanceResult operation;
            bool persistedHold=File.Exists(Path.Combine(root,"private","safety-hold.json"));
            if(RenderMaintenance(persistedHold,out operation))return;
            if(persistedHold){ShowSafetyHold(null,operation);return;}
            var path=Path.Combine(root,"private","supervisor-health.json");
            if(!File.Exists(path)) { ShowGuardWarning("后台守护状态尚未取得，正在等待自动恢复。");return;}
            var health=new JavaScriptSerializer().Deserialize<HealthResult>(ReadSharedText(path));
            if(health!=null && health.Status=="SafetyHold"){ShowSafetyHold(health.Reason,operation);return;}
            var deployment=json.Deserialize<DeploymentResult>(ReadSharedText(Path.Combine(root,"private","deployment.json")));
            var identity=json.Deserialize<HostIdentity>(ReadSharedText(Path.Combine(root,"private","supervisor-host-identity.json")));
            string failure=ValidateCurrentHealth(health,deployment,identity);
            if(failure!=null){ShowGuardWarning(failure);return;}
            if(maintenanceControlsHeld){
                if(ReadVerifiedMaintenanceResult(operation,deployment)==null){
                    SetProtectionViewState(ProtectionViewState.MaintenanceRecovery);
                    launch.Enabled=check.Enabled=login.Enabled=false;maintenance.Enabled=!actionBusy;
                    status.Text="后台守护已恢复，维护完成记录尚未通过核验。\n请点击“维护版本”恢复并重新核验。";
                    networkHealth.Text="后台守护检查通过；维护结果仍待核验。";status.ForeColor=networkHealth.ForeColor=Color.FromArgb(163,59,42);return;
                }
                if(actionBusy){status.Text="维护完成记录已取得，正在等待当前操作返回结果。\n请等待，核验完成前仍禁止启动。";networkHealth.Text="后台守护检查通过，等待当前维护操作结束。";status.ForeColor=networkHealth.ForeColor=Color.FromArgb(145,99,20);return;}
                observedMaintenanceId=operation.ActionId;maintenanceControlsHeld=false;
                launch.Enabled=check.Enabled=login.Enabled=maintenance.Enabled=true;
            }
            SetProtectionViewState(ProtectionViewState.Ready);
            if(heldControls && !actionBusy){heldControls=false;launch.Enabled=check.Enabled=login.Enabled=maintenance.Enabled=true;}
            RenderMaintenanceCompletion(operation,health,deployment,failure==null);
            networkHealth.ForeColor=Color.FromArgb(163,59,42);
            switch(health.Status) {
                case "Healthy": networkHealth.Text=deployment.ExpectedIps!=null?"后台守护健康，已核准节点池（"+deployment.ExpectedIps.Length+" 条）出口检查通过。":"后台守护健康，固定出口检查通过。";networkHealth.ForeColor=Color.FromArgb(24,106,65);RestoreGuardMessage();break;
                case "ProbeDegraded": networkHealth.Text="一个检测站暂不可用，另一站已确认固定出口。";networkHealth.ForeColor=Color.FromArgb(145,99,20);RestoreGuardMessage();break;
                case "UpstreamUnavailable": networkHealth.Text="固定节点暂不可达，守护正在退避重试。";break;
                case "UpgradeRequired": networkHealth.Text="Claude 版本已变化，请退出客户端后进行版本维护。";break;
                case "InterfaceUnavailable": networkHealth.Text="绑定网卡不可用，请等待原网络恢复或重新核验。";break;
                case "Maintenance": networkHealth.Text="专用组件正在维护，请等待核验完成。";break;
                case "Backoff": networkHealth.Text="专用代理启动重试过于频繁，守护将在退避后重试。";break;
                default: networkHealth.Text="后台防护检查尚未通过，请重新检查并查看说明。";break;
            }
        } catch {ShowGuardWarning("后台状态暂时无法确认，正在等待自动恢复。");}
    }
    void ShowGuardWarning(string reason) {
        if(maintenanceControlsHeld){
            launch.Enabled=check.Enabled=login.Enabled=false;maintenance.Enabled=!actionBusy;
            bool completionRecorded=false;
            try{var m=ReadMaintenance();completionRecorded=m!=null && m.Status=="Completed";}catch{}
            status.Text=completionRecorded?"维护完成记录已取得，后台守护仍待核验。\n核验通过后才能打开 Claude。":"维护状态及后台守护仍待核验。\n请等待核验，或点击“维护版本”恢复。";
            status.ForeColor=Color.FromArgb(145,99,20);
        }
        SetProtectionViewState(ProtectionViewState.Pending);
        networkHealth.Text=reason;networkHealth.ForeColor=Color.FromArgb(163,59,42);
        try {
            var recoveryPath=Path.Combine(root,"private","supervisor-host-recovery.json");
            if(File.Exists(recoveryPath)) {
                var recovery=json.Deserialize<RecoveryResult>(ReadSharedText(recoveryPath));DateTimeOffset next;
                if(recovery!=null && DateTimeOffset.TryParse(recovery.NextRestart,out next) && next>DateTimeOffset.UtcNow)
                    networkHealth.Text="恢复正在退避，下次重试 "+next.ToLocalTime().ToString("HH:mm:ss")+"。请重新检查。";
            }
        } catch {}
        if(check.Enabled) {
            guardWarning=true;
            status.Text=reason+"\n"+(IsClaudeOpen()?"当前会话保留；恢复后状态会自动更新。":"检查通过后才能打开 Claude。恢复后可重新检查。");
            status.ForeColor=Color.FromArgb(163,59,42);
        }
    }
    void RestoreGuardMessage() {
        if(guardWarning && check.Enabled) {guardWarning=false;status.Text=lastSuccessMessage??(IsClaudeOpen()?"Claude 已打开。后台守护已恢复，固定出口检查通过。":"后台守护已恢复。点击“打开 Claude”继续。");status.ForeColor=Color.FromArgb(24,106,65);}
    }
    bool IsClaudeOpen() {
        try {
            var d=json.Deserialize<DeploymentResult>(ReadSharedText(Path.Combine(root,"private","deployment.json")));
            var processes=Process.GetProcessesByName("Claude");
            try {
                foreach(var process in processes) {
                    try {if(process.SessionId==sessionId && String.Equals(process.MainModule.FileName,d.Desktop.Path,StringComparison.OrdinalIgnoreCase))return true;}
                    catch(System.ComponentModel.Win32Exception) {}
                    catch(InvalidOperationException) {}
                }
            } finally {foreach(var process in processes)process.Dispose();}
        } catch {} return false;
    }
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr window,int command);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    public static bool TryActivateWindow(int pid) {
        try {using(var p=Process.GetProcessById(pid)){
            IntPtr handle=p.MainWindowHandle;if(handle==IntPtr.Zero)return false;
            if(IsIconic(handle))ShowWindowAsync(handle,9);
            return SetForegroundWindow(handle);
        }}catch{return false;}
    }
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint access,bool inherit,int pid);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool QueryFullProcessImageName(IntPtr h,uint flags,StringBuilder name,ref uint length);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetProcessTimes(IntPtr h,out long created,out long exited,out long kernel,out long user);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    public static bool ProcessMatches(int pid,string started,string path) {
        DateTimeOffset time;if(pid<=0 || String.IsNullOrEmpty(path) || !DateTimeOffset.TryParse(started,out time))return false;
        IntPtr h=OpenProcess(0x1000,false,pid);if(h==IntPtr.Zero)return false;
        try {long created,exited,kernel,user;uint length=32768;var name=new StringBuilder((int)length);
            return GetProcessTimes(h,out created,out exited,out kernel,out user) && exited==0 && created==time.UtcDateTime.ToFileTimeUtc() && QueryFullProcessImageName(h,0,name,ref length) && name.ToString().Equals(path,StringComparison.OrdinalIgnoreCase);
        } catch {return false;}finally{CloseHandle(h);}
    }
    public static bool SameTime(string a,string b) {DateTimeOffset x,y;return DateTimeOffset.TryParse(a,out x) && DateTimeOffset.TryParse(b,out y) && x.UtcDateTime.Ticks==y.UtcDateTime.Ticks;}
    public static string ValidateHealth(HealthResult h,DeploymentResult d,HostIdentity identity,DateTimeOffset now,bool identities,bool held) {
        DateTimeOffset stamp,safety,egress,started;
        if(held)return "网络防护已暂停，请退出 Claude 后进行维护。";
        if(h==null || h.SchemaVersion!=2 || !DateTimeOffset.TryParse(h.Time,out stamp))return "后台守护状态尚未取得，正在等待自动恢复。";
        double age=(now-stamp).TotalSeconds;if(age < -5 || age>120)return "后台守护状态已过期，正在等待自动恢复。";
        if(!identities || identity==null || d==null || d.Reliability==null || String.IsNullOrEmpty(h.RunId) ||
            identity.RunId!=h.RunId || identity.HostPid!=h.HostPid || !SameTime(identity.HostStarted,h.HostStarted) || identity.SupervisorPid!=h.SupervisorPid || !SameTime(identity.SupervisorStarted,h.SupervisorStarted) ||
            identity.ShellPath!=d.Reliability.ShellPath || !String.Equals(identity.ScriptPath,Path.GetFullPath(Path.Combine(Path.GetDirectoryName(d.Reliability.HostPath),"..",d.Reliability.SupervisorScript)),StringComparison.OrdinalIgnoreCase))
            return "后台守护已停止或身份未确认，正在等待自动恢复。";
        if(h.Status=="SafetyHold")return "网络防护已暂停，请退出 Claude 后进行维护。";
        if(h.Status=="UpstreamUnavailable" || (h.Status=="Checking" && h.ConsecutiveFailures>0)) {
            DateTimeOffset next;
            string retry=DateTimeOffset.TryParse(h.NextProbe,out next) && next>now?"下次重试 "+next.ToLocalTime().ToString("HH:mm:ss")+"。":"后台正在重试。";
            return "固定节点连接检查失败，"+retry+"请检查节点服务和网络。";
        }
        if(h.Status=="Backoff")return "专用代理启动重试过于频繁，后台正在退避重试。";
        if(h.Status=="InterfaceUnavailable")return "绑定网卡不可用，请恢复原网络后重新检查。";
        if(h.Status=="UpgradeRequired")return "Claude 版本已变化，请退出客户端后进行版本维护。";
        if(h.Status!="Healthy" && h.Status!="ProbeDegraded")return "后台守护检查尚未完成，正在等待自动恢复。";
        if(!DateTimeOffset.TryParse(h.SupervisorStarted,out started) || !DateTimeOffset.TryParse(h.LastSafetyCheck,out safety) || !DateTimeOffset.TryParse(h.LastEgressCheck,out egress) ||
            safety<started || egress<started || (now-safety).TotalSeconds < -5 || (now-safety).TotalSeconds>120 || (now-egress).TotalSeconds < -5 || (now-egress).TotalSeconds>120)
            return "本次守护检查未完成或已过期，正在等待恢复。";
        string[] expected=d.ExpectedIps??new string[]{d.ExpectedIp};
        var e=h.LastVerifiedEgress;if(expected.Length==0 || Array.Exists(expected,delegate(string ip){System.Net.IPAddress parsed;return !System.Net.IPAddress.TryParse(ip,out parsed);}) || e==null || e.VerifiedProbeCount<1 ||
            (!String.IsNullOrEmpty(e.CloudflareIp) && Array.IndexOf(expected,e.CloudflareIp)<0) || (!String.IsNullOrEmpty(e.IpifyIp) && Array.IndexOf(expected,e.IpifyIp)<0) ||
            (Array.IndexOf(expected,e.CloudflareIp)<0 && Array.IndexOf(expected,e.IpifyIp)<0))return "本次核准节点出口尚未确认，请重新检查。";
        return null;
    }
    async Task RunAction(string action,string loginUrl=null) {
        if(actionBusy || updateDispatchBusy || IsDisposed)return;
        if(action=="Login" && (String.IsNullOrWhiteSpace(loginUrl) || loginUrl.Length>16384 || loginUrl.IndexOfAny(new[]{'\r','\n','\0'})>=0)) {
            status.Text="请粘贴一条完整的官方登录链接。";
            status.ForeColor=Color.FromArgb(163,59,42);
            return;
        }
        actionBusy=true;activeActionKind=action;if(action=="Update"){maintenanceRequestStarted=DateTimeOffset.UtcNow;SelectPage(0);}else observedMaintenanceId=null;
        SetProtectionViewState(action=="Update"?ProtectionViewState.Maintenance:ProtectionViewState.Pending);
        RenderHeadline();
        string actionId=Guid.NewGuid().ToString("N");activeActionId=actionId;guardWarning=false;
        launch.Enabled=check.Enabled=login.Enabled=maintenance.Enabled=false;
        lastSuccessMessage=null;
        status.ForeColor=Color.FromArgb(70,79,91); status.Text=action=="Update"?"正在核验官方版本和防护配置……\nWindows 提示管理员授权时，请核对后允许。":action=="Start"?"正在检查专用网络与客户端运行环境……\n核验本次启动后会显示结果。":"正在核验专用网络和防护状态……";
        bool checkFirst=action=="Update" && !MaintenanceViewOnly && (ModifierKeys & Keys.Shift)==0;
        try {
            var result=await Task.Run(delegate {
                string resultFile=Path.Combine(root,"private","ui-result-"+Guid.NewGuid().ToString("N")+".json");
                var psi=new ProcessStartInfo(shell);
                psi.Arguments="-NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(root,"ClaudeGuard-UiBridge.ps1")+"\" -Action "+action+" -ActionId "+actionId+" -ResultFile \""+resultFile+"\"";
                if(checkFirst)psi.Arguments+=" -CheckBeforeMaintenance";
                if(action=="Login"){psi.RedirectStandardInput=true;psi.Arguments+=" -LoginFromPipe";}
                psi.WorkingDirectory=root; psi.UseShellExecute=false; psi.CreateNoWindow=true;
                try {
                    using(var p=Process.Start(psi)) {
                        if(action=="Login") {
                            byte[] bytes=Encoding.UTF8.GetBytes(loginUrl);
                            using(var input=p.StandardInput.BaseStream)input.Write(bytes,0,bytes.Length);
                        }
                        if(action=="Update") {
                            // 维护进程独立于窗口存活；只结束观察，不能终止管理员迁移。
                            if(!p.WaitForExit(1320000))return new UiResult{ActionId=actionId,Pending=true,Message="维护仍在进行，暂未取得最终结果。关闭重开入口可接续观察。"};
                        }else if(!p.WaitForExit(180000)){if(!p.HasExited)p.Kill();throw new InvalidOperationException("后台检查尚未完成，暂时无法确认启动状态。");}
                        if(!File.Exists(resultFile)) throw new InvalidOperationException("后台检查无法完成，请查看说明。");
                        var parsed=json.Deserialize<UiResult>(ReadSharedText(resultFile));
                        if(parsed==null || parsed.ActionId!=actionId || (parsed.Success && (!parsed.SupervisorVerified || (action=="Start" && (!parsed.RuntimeVerified || parsed.DesktopPid.GetValueOrDefault()<=0)))) || (p.ExitCode!=0 && parsed.Success)) throw new InvalidOperationException("后台结果不一致。");
                        return parsed;
                    }
                } finally {
                    if(File.Exists(resultFile)) File.Delete(resultFile);
                }
            });
            if(IsDisposed)return;
            if(result.OperationId!=null)observedMaintenanceId=result.OperationId;
            status.Text=result.Message;
            status.ForeColor=result.Success?Color.FromArgb(24,106,65):(result.Pending?Color.FromArgb(145,99,20):Color.FromArgb(163,59,42));
            if(result.RiskScore!=null)ApplyRiskScoreView(result.RiskScore);
            if(result.FailureKind=="NetworkRiskBlocked")status.Text=result.Message+"\n请在“网络防护”检查超限项目并修复后重试。";
            if(result.Success) {
                lastSuccessMessage=result.Message;
                if(action=="Start" || action=="Check")RunApiDiagnostic(actionId);
                if(action=="Start" && Visible)TryActivateWindow(result.DesktopPid.Value);
            }
            RefreshClientState();
        } catch { status.Text="安全检查未能完成，暂时无法确认启动状态。\n请查看说明后重新检查。";status.ForeColor=Color.FromArgb(163,59,42); }
        finally {actionBusy=false;activeActionKind=null;if(!IsDisposed){launch.Enabled=check.Enabled=login.Enabled=maintenance.Enabled=true;RefreshDashboard();}}
    }
    async void RunApiDiagnostic(string actionId) {
        try {
            var result=await Task.Run(delegate {
                string file=Path.Combine(root,"private","ui-result-"+Guid.NewGuid().ToString("N")+".json");
                try {var psi=new ProcessStartInfo(shell){UseShellExecute=false,CreateNoWindow=true,WorkingDirectory=root,Arguments="-NoProfile -ExecutionPolicy Bypass -File \""+Path.Combine(root,"ClaudeGuard-UiBridge.ps1")+"\" -Action Diagnose -ActionId "+actionId+" -ResultFile \""+file+"\""};
                    using(var p=Process.Start(psi)){if(!p.WaitForExit(30000)){if(!p.HasExited)p.Kill();return null;}return File.Exists(file)?new JavaScriptSerializer().Deserialize<UiResult>(ReadSharedText(file)):null;}
                } finally {if(File.Exists(file))File.Delete(file);}
            });
            if(IsDisposed || activeActionId!=actionId || guardWarning || result==null || result.ActionId!=actionId)return;
            if(result.ApiTransport!=null && result.ApiTransport.CurlExitCode!=0 && check.Enabled) {
                lastSuccessMessage+=(" 官方 API 的无账号诊断暂未通过，真实会话可用性待确认。");status.Text=lastSuccessMessage;
            }
        } catch {}
    }
    static string RuntimeModeFromIndex(int idx) {
        switch(idx) {
            case 1: return "StrictTerminate";
            case 2: return "WarnOnly";
            case 3: return "Disabled";
            default: return "AutoHealAndWarn";
        }
    }
    static int RuntimeModeToIndex(string mode) {
        if(mode=="StrictTerminate")return 1;
        if(mode=="WarnOnly")return 2;
        if(mode=="Disabled")return 3;
        return 0;
    }
    void SetProtectionViewState(ProtectionViewState value) {
        bool changed=protectionViewState!=value;
        protectionViewState=value;
        RenderRiskSummary();
        if(changed){RefreshDesktopUpdateView();RenderHeadline();}
    }
    void RenderRiskSummary() {
        var risk=lastRiskScore;
        if(risk==null || IsDisposed)return;
        string gateState=risk.GateEnabled?(risk.PassedGate?"评分门槛通过":"评分门槛未通过"):"评分门禁关闭";
        string protectionState=null;
        switch(protectionViewState) {
            case ProtectionViewState.SafetyHold:protectionState="防护暂停，禁止启动";break;
            case ProtectionViewState.Maintenance:protectionState="版本维护中，暂停启动";break;
            case ProtectionViewState.MaintenanceRecovery:protectionState="维护中断，禁止启动";break;
            case ProtectionViewState.Pending:protectionState="守护待核验，暂不可启动";break;
        }
        if(protectionState!=null) {
            riskSummaryLabel.Text=String.Format("非 TUN 风险: {0}/100 ({1}) · {2} · {3}",risk.Score,risk.Grade??"--",gateState,protectionState);
        } else if(!String.IsNullOrEmpty(risk.RuntimeAlertMessage) && (risk.RuntimeStatus=="AutoHealed" || risk.RuntimeStatus=="Breached" || risk.RuntimeStatus=="TerminatedOnBreach" || risk.RuntimeStatus=="DegradedWithinGate")) {
            riskSummaryLabel.Text=risk.RuntimeAlertMessage;
        } else {
            string watchState=risk.DynamicWatchEnabled?" · 动态巡检中":"";
            string topDesc=(risk.TopRisks!=null && risk.TopRisks.Length>0)?(" | 扣分: "+String.Join("、",risk.TopRisks)):"";
            riskSummaryLabel.Text=String.Format("非 TUN 风险: {0}/100 ({1}) · {2}{3}{4}",risk.Score,risk.Grade??"--",gateState,watchState,topDesc);
        }
        riskSummaryLabel.ForeColor=protectionViewState==ProtectionViewState.Pending?Color.FromArgb(145,99,20):protectionState!=null || (risk.GateEnabled && !risk.PassedGate)?Color.FromArgb(163,59,42):(risk.Score<=8 || risk.RuntimeStatus=="AutoHealed"?Color.FromArgb(24,106,65):TextPrimary);
        Invalidate();
    }
    static string RiskCheckTime(RiskScoreResult risk) {
        DateTimeOffset timestamp;
        return DateTimeOffset.TryParse(risk.Time, out timestamp)
            ? "最近评分检查 " + timestamp.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
            : "最近评分检查时间待确认";
    }
    void ApplyRiskScoreView(RiskScoreResult risk) {
        if(risk==null || IsDisposed || saveAgain)return;
        DateTimeOffset previous, incoming;
        if(lastRiskScore!=null && DateTimeOffset.TryParse(lastRiskScore.Time,out previous) &&
            DateTimeOffset.TryParse(risk.Time,out incoming) && incoming < previous)return;
        lastRiskScore=risk;
        riskCheckedLabel.Text=RiskCheckTime(risk);
        suppressGateEvents=true;
        try {
            gateToggle.Checked=risk.GateEnabled;
            int t=Math.Max(0,Math.Min(100,risk.Threshold));
            if((int)thresholdInput.Value!=t)thresholdInput.Value=t;
            thresholdInput.Enabled=risk.GateEnabled;
            int mIdx=RuntimeModeToIndex(risk.RuntimeEnforcementMode);
            if(runtimeModeBox.SelectedIndex!=mIdx)runtimeModeBox.SelectedIndex=mIdx;
            if(risk.WatchIntervalSeconds>=10 && risk.WatchIntervalSeconds<=300 && riskWatchTimer.Interval!=risk.WatchIntervalSeconds*1000){
                riskWatchTimer.Interval=risk.WatchIntervalSeconds*1000;
            }
        } finally { suppressGateEvents=false; }
        string gateDesc=risk.GateEnabled?("门限 ≤ "+risk.Threshold):"门禁关";
        riskBadgeLabel.Text=String.Format("风险 {0} · {1} | {2}",risk.Score,risk.Grade??"--",gateDesc);
        if(!risk.GateEnabled) {
            riskBadgeLabel.BackColor=Color.FromArgb(241,245,249);
            riskBadgeLabel.ForeColor=TextSecondary;
        } else if(risk.PassedGate) {
            riskBadgeLabel.BackColor=Color.FromArgb(220,252,231);
            riskBadgeLabel.ForeColor=Color.FromArgb(24,106,65);
        } else {
            riskBadgeLabel.BackColor=Color.FromArgb(254,226,226);
            riskBadgeLabel.ForeColor=Color.FromArgb(163,59,42);
        }
        RenderRiskSummary();
        RenderHeadline();
        if(protectionViewState==ProtectionViewState.Ready && risk.TerminatedProtectedProcesses && !actionBusy) {
            status.Text=risk.RuntimeAlertMessage+"\n请在“网络防护”中点击“一键防泄露修复”恢复网络环境后再重新打开 Claude。";
            status.ForeColor=Color.FromArgb(163,59,42);
            RefreshClientState();
        } else if(protectionViewState==ProtectionViewState.Ready && risk.RuntimeStatus=="Breached" && IsClaudeOpen() && !actionBusy) {
            status.Text=risk.RuntimeAlertMessage+"\n当前 Claude 仍在运行，请在“网络防护”中点击“一键防泄露修复”消除暴露风险！";
            status.ForeColor=Color.FromArgb(163,59,42);
        }
        Invalidate();
    }
    bool ShouldProbeConnectivityInWatch() {
        if(!IsClaudeOpen())return false;
        try {
            var path=Path.Combine(root,"private","supervisor-health.json");
            if(!File.Exists(path))return true;
            var h=json.Deserialize<HealthResult>(ReadSharedText(path));DateTimeOffset stamp;
            return h==null || !DateTimeOffset.TryParse(h.Time,out stamp) || (DateTimeOffset.UtcNow-stamp).TotalSeconds>45;
        } catch {return true;}
    }
    async Task PollRuntimeRiskWatchAsync() {
        if(riskWatchBusy || savingGate || networkOperations>0 || actionBusy || updateDispatchBusy || IsDisposed || PreviewOnly)return;
        if(runtimeModeBox.SelectedIndex==3)return;
        riskWatchBusy=true;
        try {
            var res=await RunNetworkEnvBridge("NetworkEnvRuntimeWatch","Auto",null,ShouldProbeConnectivityInWatch(),-1,null,null);
            if(!IsDisposed && res!=null && res.RiskScore!=null)ApplyRiskScoreView(res.RiskScore);
        } catch {} finally { riskWatchBusy=false; }
    }
    async Task RefreshRiskScoreAsync(bool checkConnectivity) {
        try {
            refreshScoreButton.Enabled=false;
            var res=await RunNetworkEnvBridge(HasProtectedSession()?"NetworkEnvRuntimeWatch":"NetworkEnvScore","Auto",null,checkConnectivity,-1,null,null);
            if(!IsDisposed && res!=null && res.RiskScore!=null)ApplyRiskScoreView(res.RiskScore);
        } catch {} finally { if(!IsDisposed)refreshScoreButton.Enabled=true; }
    }
    async Task SaveRiskGateConfigAsync() {
        saveAgain=true;
        if(savingGate)return;
        savingGate=true;
        try {
            while(saveAgain && !IsDisposed) {
                saveAgain=false;
                await Task.Delay(350);
                if(saveAgain || IsDisposed)continue;
                var result=await RunNetworkEnvBridge("NetworkEnvSetGate","Auto",null,false,
                    (int)thresholdInput.Value,gateToggle.Checked,RuntimeModeFromIndex(runtimeModeBox.SelectedIndex));
                if(!IsDisposed && !saveAgain) {
                    if(result!=null && result.Success && result.RiskScore!=null)ApplyRiskScoreView(result.RiskScore);
                    else trayHint.Text="网络设置未能保存，请重新检查设置。";
                }
            }
        } catch {if(!IsDisposed)trayHint.Text="网络设置未能保存，请重试。";}
        finally {savingGate=false;}
    }

    void RenderNetworkFixResult(UiResult res) {
        if(IsDisposed || res==null)return;
        if(res.RiskScore!=null)ApplyRiskScoreView(res.RiskScore);
        if(actionBusy || protectionViewState==ProtectionViewState.SafetyHold || protectionViewState==ProtectionViewState.Maintenance || protectionViewState==ProtectionViewState.MaintenanceRecovery)return;
        if(!res.Success) {
            status.Text=String.IsNullOrEmpty(res.Message)?"一键防泄露修复未完成，请点击“网络优化”查看详情。":res.Message;
            status.ForeColor=res.FailureKind=="AdministratorCancelled"?Color.FromArgb(145,99,20):Color.FromArgb(163,59,42);
        } else if(res.RiskScore!=null && res.RiskScore.PassedGate) {
            string gateState=res.RiskScore.GateEnabled?"评分门槛通过":"评分门禁关闭";
            string next=protectionViewState==ProtectionViewState.Ready?"请重启已打开的浏览器；点击“打开 Claude”时仍会核验防护。":"后台守护仍待核验，核验通过后才能启动 Claude。";
            status.Text="防泄露策略修复已完成，当前风险评分 "+res.RiskScore.Score+" / 100 ("+res.RiskScore.Grade+" 级)，"+gateState+"。\n"+next;
            status.ForeColor=protectionViewState==ProtectionViewState.Ready?Color.FromArgb(24,106,65):Color.FromArgb(145,99,20);
        } else if(res.RiskScore!=null && !res.RiskScore.PassedGate) {
            status.Text="已写入防泄露策略，当前风险分 "+res.RiskScore.Score+" / 100 仍高于门限 "+res.RiskScore.Threshold+"，请点“网络优化”查看其余风险项。";
            status.ForeColor=Color.FromArgb(145,99,20);
        }
    }
    async Task RunQuickNetworkFixAsync() {
        quickFixButton.Enabled=false;refreshScoreButton.Enabled=false;
        try {
            var res=await RunNetworkEnvBridge("NetworkEnvAutoFix","Auto",null,false,-1,null,null);
            RenderNetworkFixResult(res);
        } catch {} finally { if(!IsDisposed){quickFixButton.Enabled=true;refreshScoreButton.Enabled=true;} }
    }
    async Task<UiResult> RunNetworkEnvBridge(string action, string proxyMode, string targetUrl, bool checkConnectivity, int threshold, bool? gateEnabled, string runtimeMode) {
        networkOperations++;
        try {
            return await Task.Run(delegate {
            string file = Path.Combine(root, "private", "ui-result-" + Guid.NewGuid().ToString("N") + ".json");
            try {
                var sb = new StringBuilder();
                sb.Append("-NoProfile -ExecutionPolicy Bypass -File \"").Append(Path.Combine(root, "ClaudeGuard-UiBridge.ps1")).Append("\"");
                sb.Append(" -Action ").Append(action);
                sb.Append(" -ActionId ").Append(Guid.NewGuid().ToString("N"));
                sb.Append(" -ResultFile \"").Append(file).Append("\"");
                if (!String.IsNullOrEmpty(proxyMode)) sb.Append(" -ProxyMode ").Append(proxyMode);
                if (!String.IsNullOrEmpty(targetUrl)) {
                    Uri endpoint;
                    if(!Uri.TryCreate(targetUrl,UriKind.Absolute,out endpoint) || endpoint.Scheme!=Uri.UriSchemeHttps ||
                        !String.IsNullOrEmpty(endpoint.UserInfo) || targetUrl.IndexOfAny(new[]{'"','\\','\r','\n'})>=0)
                        return new UiResult{Success=false,Message="请输入有效的 HTTPS 检测地址。"};
                    sb.Append(" -TargetUrl \"").Append(endpoint.AbsoluteUri).Append("\"");
                }
                if (checkConnectivity) sb.Append(" -CheckConnectivity");
                if (threshold >= 0) sb.Append(" -Threshold ").Append(threshold);
                if (gateEnabled.HasValue) sb.Append(" -GateEnabled ").Append(gateEnabled.Value ? "True" : "False");
                if (!String.IsNullOrEmpty(runtimeMode)) sb.Append(" -RuntimeEnforcementMode ").Append(runtimeMode);
                var psi = new ProcessStartInfo(shell) {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WorkingDirectory = root,
                    Arguments = sb.ToString()
                };
                using (var p = Process.Start(psi)) {
                    if (!p.WaitForExit(120000)) {
                        if (!p.HasExited) p.Kill();
                        return new UiResult { Success = false, Message = "网络环境操作超时，请稍后重试。" };
                    }
                    if (!File.Exists(file)) return new UiResult { Success = false, Message = "未取得网络环境检查结果。" };
                    return new JavaScriptSerializer().Deserialize<UiResult>(ReadSharedText(file));
                }
            } finally {
                if (File.Exists(file)) File.Delete(file);
            }
            });
        } finally {networkOperations--;}
    }
    void ShowNetworkEnvDialog() {
        using (var dlg = new GuardDpiForm {
            Text = "非 TUN 网络环境评分与优化 · " + BuildVersion,
            ClientSize = new Size(808, 560),
            AutoScroll = true, AutoScrollMinSize = new Size(808,560),
            StartPosition = FormStartPosition.CenterParent,
            FormBorderStyle = FormBorderStyle.FixedDialog,
            MaximizeBox = false,
            MinimizeBox = false,
            Font = new Font("Microsoft YaHei UI", 9.5f),
            BackColor = CanvasBg,
            ForeColor = TextPrimary
        }) {
            var scoreCard = new Panel {
                Location = new Point(18, 16),
                Size = new Size(772, 92),
                BackColor = CardBg,
                BorderStyle = BorderStyle.FixedSingle
            };
            var bigScore = new Label {
                Text = "--",
                Location = new Point(16, 12),
                Size = new Size(72, 48),
                Font = new Font("Microsoft YaHei UI", 24f, FontStyle.Bold),
                ForeColor = BrandIndigo,
                TextAlign = ContentAlignment.MiddleCenter
            };
            var gradePill = new Label {
                Text = "评级 --",
                Location = new Point(16, 62),
                Size = new Size(72, 22),
                Font = new Font("Microsoft YaHei UI", 8.5f, FontStyle.Bold),
                BackColor = Color.FromArgb(241, 245, 249),
                ForeColor = TextSecondary,
                TextAlign = ContentAlignment.MiddleCenter
            };
            var scoreHeadline = new Label {
                Text = "正在检测非 TUN 网络环境评分与门禁状态……",
                Location = new Point(102, 16),
                Size = new Size(654, 24),
                Font = new Font("Microsoft YaHei UI", 10.5f, FontStyle.Bold),
                ForeColor = TextPrimary,
                AutoEllipsis = true
            };
            var modeLabel = new Label { Text = "代理:", Location = new Point(102, 52), AutoSize = true, ForeColor = TextSecondary };
            var modeBox = new ComboBox { Location = new Point(144, 48), Width = 96, DropDownStyle = ComboBoxStyle.DropDownList };
            modeBox.Items.AddRange(new object[] { "Auto", "Dedicated", "Shared" });
            modeBox.SelectedIndex = 0;
            var urlLabel = new Label { Text = "检测页:", Location = new Point(250, 52), AutoSize = true, ForeColor = TextSecondary };
            var urlBox = new ComboBox { Location = new Point(304, 48), Width = 264, DropDownStyle = ComboBoxStyle.DropDown };
            urlBox.Items.AddRange(new object[] { "https://ipkk.com/claude-ip-check", "https://claude.ai", "https://chatgpt.com" });
            urlBox.Text = "https://ipkk.com/claude-ip-check";
            var connCheck = new CheckBox { Text = "实测连通性", Location = new Point(580, 50), AutoSize = true, ForeColor = TextSecondary };
            var btnRefresh = new Button { Text = "刷新评分", Location = new Point(682, 46), Size = new Size(78, 30) };
            StyleAccentOutlineButton(btnRefresh, BrandIndigo);
            scoreCard.Controls.AddRange(new Control[] { bigScore, gradePill, scoreHeadline, modeLabel, modeBox, urlLabel, urlBox, connCheck, btnRefresh });

            var breakdownList = new ListView {
                Location = new Point(18, 120),
                Size = new Size(772, 198),
                View = View.Details,
                FullRowSelect = true,
                GridLines = false,
                BackColor = CardBg,
                BorderStyle = BorderStyle.FixedSingle,
                Font = new Font("Microsoft YaHei UI", 9f)
            };
            breakdownList.Columns.Add("状态", 62);
            breakdownList.Columns.Add("检查维度", 140);
            breakdownList.Columns.Add("扣分", 54);
            breakdownList.Columns.Add("详情与优化建议", 492);

            var outputBox = new TextBox {
                Location = new Point(18, 328),
                Size = new Size(772, 130),
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Vertical,
                BackColor = CardBg,
                BorderStyle = BorderStyle.FixedSingle,
                Font = new Font("Consolas", 9f),
                ForeColor = TextSecondary,
                Text = "正在运行非 TUN 基线与评分分析，请稍候……"
            };

            var btnAutoFix = new Button { Text = "一键修复防泄露", Location = new Point(18, 468), Size = new Size(132, 34) };
            var btnEnablePolicy = new Button { Text = "仅写浏览器策略", Location = new Point(158, 468), Size = new Size(124, 34) };
            var btnRestorePolicy = new Button { Text = "还原策略", Location = new Point(290, 468), Size = new Size(88, 34) };
            var btnSafeBrowser = new Button { Text = "打开隔离检测浏览器", Location = new Point(386, 468), Size = new Size(156, 34) };
            var btnCliTerminal = new Button { Text = "打开 CLI 代理终端", Location = new Point(18, 510), Size = new Size(146, 34) };
            var btnCliUserSet = new Button { Text = "写入用户级 CLI 代理", Location = new Point(172, 510), Size = new Size(158, 34) };
            var btnCliUserClear = new Button { Text = "清除用户级 CLI 代理", Location = new Point(338, 510), Size = new Size(158, 34) };
            var btnRuntimeWatch = new Button { Text = "立即动态巡检", Location = new Point(504, 510), Size = new Size(124, 34) };
            var btnClose = new Button { Text = "关闭", Location = new Point(698, 510), Size = new Size(92, 34), DialogResult = DialogResult.Cancel };
            StylePrimaryButton(btnAutoFix, BrandTeal);
            StyleSecondaryButton(btnEnablePolicy);
            StyleSecondaryButton(btnRestorePolicy);
            StyleAccentOutlineButton(btnSafeBrowser, BrandIndigo);
            StyleSecondaryButton(btnCliTerminal);
            StyleSecondaryButton(btnCliUserSet);
            StyleSecondaryButton(btnCliUserClear);
            StyleAccentOutlineButton(btnRuntimeWatch, BrandTeal);
            StyleSecondaryButton(btnClose);

            var actionButtons = new Button[] { btnRefresh, btnAutoFix, btnEnablePolicy, btnRestorePolicy, btnSafeBrowser, btnCliTerminal, btnCliUserSet, btnCliUserClear, btnRuntimeWatch };
            Action<bool> setBusy = delegate(bool busy) {
                foreach (var b in actionButtons) b.Enabled = !busy;
            };
            Action<RiskScoreResult> renderDialogRisk = delegate(RiskScoreResult risk) {
                if (risk == null) return;
                bigScore.Text = risk.Score.ToString();
                gradePill.Text = "评级 " + (risk.Grade ?? "--");
                if (risk.PassedGate) {
                    bigScore.ForeColor = Color.FromArgb(24, 106, 65);
                    gradePill.BackColor = Color.FromArgb(220, 252, 231);
                    gradePill.ForeColor = Color.FromArgb(24, 106, 65);
                } else {
                    bigScore.ForeColor = Color.FromArgb(163, 59, 42);
                    gradePill.BackColor = Color.FromArgb(254, 226, 226);
                    gradePill.ForeColor = Color.FromArgb(163, 59, 42);
                }
                string headline = risk.Summary ?? "";
                if (!String.IsNullOrEmpty(risk.RuntimeAlertMessage)) headline = risk.RuntimeAlertMessage + " | " + headline;
                scoreHeadline.Text = RiskCheckTime(risk) + "  ·  " + headline;
                breakdownList.BeginUpdate();
                breakdownList.Items.Clear();
                if (risk.Breakdown != null) {
                    foreach (var item in risk.Breakdown) {
                        var row = new ListViewItem(item.Status ?? "");
                        row.SubItems.Add(item.Label ?? "");
                        row.SubItems.Add(item.Points > 0 ? "+" + item.Points : "0");
                        string detail = item.Detail ?? "";
                        if (!String.IsNullOrEmpty(item.FixHint) && item.Points > 0) detail += " [建议: " + item.FixHint + "]";
                        row.SubItems.Add(detail);
                        if (item.Status == "Risk") row.ForeColor = Color.FromArgb(163, 59, 42);
                        else if (item.Status == "Warn") row.ForeColor = Color.FromArgb(145, 99, 20);
                        else if (item.Status == "Pass") row.ForeColor = Color.FromArgb(24, 106, 65);
                        else row.ForeColor = TextMuted;
                        breakdownList.Items.Add(row);
                    }
                }
                breakdownList.EndUpdate();
                ApplyRiskScoreView(risk);
            };
            Func<string, Task> invokeAction = async delegate(string act) {
                setBusy(true);
                try {
                    var res = await RunNetworkEnvBridge(act, Convert.ToString(modeBox.SelectedItem), urlBox.Text.Trim(), connCheck.Checked, -1, null, null);
                    if (!dlg.IsDisposed) {
                        string msg = (res != null && !String.IsNullOrEmpty(res.Message)) ? res.Message : "操作已完成。";
                        outputBox.Text = msg.Replace("\r\n", "\n").Replace("\n", Environment.NewLine);
                        if (res != null && res.RiskScore != null) renderDialogRisk(res.RiskScore);
                    }
                } catch (Exception ex) {
                    if (!dlg.IsDisposed) outputBox.Text = "执行异常：" + ex.Message;
                } finally {
                    if (!dlg.IsDisposed) setBusy(false);
                }
            };

            btnRefresh.Click += async delegate { await invokeAction("NetworkEnvCheck"); };
            btnAutoFix.Click += async delegate { await invokeAction("NetworkEnvAutoFix"); };
            btnEnablePolicy.Click += async delegate { await invokeAction("NetworkEnvEnablePolicy"); };
            btnRestorePolicy.Click += async delegate { await invokeAction("NetworkEnvRestorePolicy"); };
            btnSafeBrowser.Click += async delegate { await invokeAction("NetworkEnvLaunchSafeBrowser"); };
            btnCliTerminal.Click += async delegate { await invokeAction("NetworkEnvCliTerminal"); };
            btnCliUserSet.Click += async delegate { await invokeAction("NetworkEnvCliEnable"); };
            btnCliUserClear.Click += async delegate { await invokeAction("NetworkEnvCliClear"); };
            btnRuntimeWatch.Click += async delegate { await invokeAction("NetworkEnvRuntimeWatch"); };

            dlg.Controls.AddRange(new Control[] {
                scoreCard, breakdownList, outputBox,
                btnAutoFix, btnEnablePolicy, btnRestorePolicy, btnSafeBrowser,
                btnCliTerminal, btnCliUserSet, btnCliUserClear, btnRuntimeWatch, btnClose
            });
            dlg.Shown += async delegate { await invokeAction("NetworkEnvCheck"); };
            dlg.ShowDialog(this);
        }
    }
    public class UiResult {public bool Pending {get;set;}public string OperationId {get;set;} public bool Success {get;set;} public string Message {get;set;} public bool SessionVerified {get;set;} public bool SupervisorVerified {get;set;} public bool RuntimeVerified {get;set;} public int? DesktopPid {get;set;} public string FailureKind {get;set;} public string ActionId {get;set;} public ApiResult ApiTransport {get;set;} public RiskScoreResult RiskScore {get;set;} }
    public class RiskScoreResult {public string Time {get;set;} public int Score {get;set;} public string Grade {get;set;} public int Threshold {get;set;} public bool GateEnabled {get;set;} public bool PassedGate {get;set;} public bool DynamicWatchEnabled {get;set;} public int WatchIntervalSeconds {get;set;} public bool AutoHealOnDegrade {get;set;} public string RuntimeEnforcementMode {get;set;} public string RuntimeStatus {get;set;} public string RuntimeAlertMessage {get;set;} public string[] AutoHealedItems {get;set;} public string[] DegradedItems {get;set;} public bool TerminatedProtectedProcesses {get;set;} public int TerminatedProcessCount {get;set;} public string[] TopRisks {get;set;} public string Summary {get;set;} public RiskBreakdownItem[] Breakdown {get;set;} }
    public class RiskBreakdownItem {public string Id {get;set;} public string Label {get;set;} public int Points {get;set;} public int MaxPoints {get;set;} public string Status {get;set;} public string Detail {get;set;} public string FixHint {get;set;} }
    public class ApiResult {public int CurlExitCode {get;set;}}
    public class HealthResult { public int SchemaVersion {get;set;} public string Time {get;set;} public string Status {get;set;} public string Reason {get;set;} public string RunId {get;set;} public int HostPid {get;set;} public string HostStarted {get;set;} public int SupervisorPid {get;set;} public string SupervisorStarted {get;set;} public string LastSafetyCheck {get;set;} public string LastEgressCheck {get;set;} public EgressResult LastVerifiedEgress {get;set;} public int ConsecutiveFailures {get;set;} public string NextProbe {get;set;} }
    public class EgressResult {public int VerifiedProbeCount {get;set;}public string CloudflareIp {get;set;}public string IpifyIp {get;set;}}
    public class HostIdentity {public string RunId {get;set;} public int HostPid {get;set;} public string HostStarted {get;set;} public int SupervisorPid {get;set;} public string SupervisorStarted {get;set;}public string ShellPath {get;set;}public string ScriptPath {get;set;}}
    public class DeploymentResult {public string ConfigDir {get;set;}public string UserSid {get;set;}public string[] CodePaths {get;set;}public ReliabilityResult Reliability {get;set;}public DesktopResult Desktop {get;set;}public CodeResult CodeGate {get;set;}public string ExpectedIp {get;set;}public string[] ExpectedIps {get;set;}}
    public class DesktopResult {public string Family {get;set;}public string Path {get;set;}public string Version {get;set;}}
    public class CodeResult {public string[] Roots {get;set;}public string Version {get;set;}}
    public class ReliabilityResult {public string ShellHash {get;set;}public string HostPath {get;set;}public string ShellPath {get;set;}public string SupervisorScript {get;set;}}
    public class MaintenanceResult {public int SchemaVersion {get;set;}public string ActionId {get;set;}public string StageId {get;set;}public string ResultFile {get;set;}public string Status {get;set;}public string Phase {get;set;}public string StartedAt {get;set;}public string CompletedAt {get;set;}public int CoordinatorPid {get;set;}public string CoordinatorStarted {get;set;}public string CoordinatorPath {get;set;}public int WorkerPid {get;set;}public string WorkerStarted {get;set;}public string WorkerPath {get;set;}public bool RecoveryRequired {get;set;}public bool SupervisorSuspended {get;set;}public bool BaselineChanged {get;set;}public string Reason {get;set;}public string FailureKind {get;set;}}
    public class MaintenanceView {public bool BlockStart;public bool Observe;public bool Recover;public bool Completed;public bool Failed;public bool Held;public string Message;}
    public class MigrationResult {public bool Success {get;set;}public string ActionId {get;set;}public string StageId {get;set;}public string DesktopVersion {get;set;}public string CodeVersion {get;set;}}
    public class RecoveryResult {public string NextRestart {get;set;}public string Reason {get;set;}}
    public class RuntimeSafetySummary {public PreviewCheckSummary[] PreviewServiceChecks {get;set;}public RuntimeConnectionSummary[] UnexpectedConnections {get;set;}}
    public class PreviewCheckSummary {public int Pid {get;set;}public string ProcessName {get;set;}public string LocalAddress {get;set;}public int LocalPort {get;set;}public bool Accepted {get;set;}public string Reason {get;set;}}
    public class RuntimeConnectionSummary {public int OwningProcess {get;set;}public string RemoteAddress {get;set;}public int RemotePort {get;set;}public string State {get;set;}}
    public class VersionResult {public int SchemaVersion {get;set;}public string InstalledDesktopVersion {get;set;}public string InstalledCodeVersion {get;set;}public string ApprovedCodeVersion {get;set;}public bool InstalledMatchesApproved {get;set;}public RuntimeVersion[] Runtime {get;set;}public CatalogResult Catalog {get;set;}public string UpdateDecision {get;set;}public string ToolVersion {get;set;}}
    public class RuntimeVersion {public int Pid {get;set;}public string StartedAt {get;set;}public string Version {get;set;}public string Identity {get;set;}}
    public class CatalogResult {public string Status {get;set;}public string CheckedAt {get;set;}public PublishedVersion LastSuccess {get;set;}}
    public class PublishedVersion {public string CheckedAt {get;set;}public string LatestDesktopVersion {get;set;}}
    public class DesktopUpdateResult {public int SchemaVersion {get;set;}public string Id {get;set;}public string Status {get;set;}public string TargetVersion {get;set;}public string PackageFile {get;set;}public long PackageBytes {get;set;}public string MaintenanceId {get;set;}public string CompletedAt {get;set;}public string Message {get;set;}public string FailureKind {get;set;}public string Signature {get;set;}public string PackageHash {get;set;}public int WorkerPid {get;set;}public string WorkerStarted {get;set;}public string WorkerPath {get;set;}}
    public class DesktopCommandResult {public string CommandId {get;set;}public string Message {get;set;}}
    sealed class ExitLogEvidence {
        public string[] CrashDumps {get;set;}
        public string[] WindowsEvents {get;set;}
        public string[] MainLogSignals {get;set;}
        public string LastMemorySummary {get;set;}
        public string StderrHint {get;set;}
        public string Detail {get;set;}
    }
    sealed class ExitLogEvent {
        public string LocalTime {get;set;}
        public string Time {get;set;}
        public string Category {get;set;}
        public string CategoryLabel {get;set;}
        public bool IsUnexpected {get;set;}
        public string Source {get;set;}
        public string Trigger {get;set;}
        public int? Pid {get;set;}
        public double? DurationSeconds {get;set;}
        public int? ExitCode {get;set;}
        public string ExitCodeHex {get;set;}
        public string Reason {get;set;}
        public ExitLogEvidence Evidence {get;set;}
    }
    static string FormatExitDuration(double? seconds) {
        if(!seconds.HasValue || seconds.Value<0)return "";
        var ts=TimeSpan.FromSeconds(Math.Floor(seconds.Value));
        if(ts.TotalHours>=1)return String.Format("{0}小时{1}分{2}秒",(int)ts.TotalHours,ts.Minutes,ts.Seconds);
        if(ts.TotalMinutes>=1)return String.Format("{0}分{1}秒",ts.Minutes,ts.Seconds);
        return String.Format("{0}秒",ts.Seconds);
    }
    string BuildExitLogReport(bool crashesOnly,out int totalCount,out int unexpectedCount,out int shownCount) {
        totalCount=0;unexpectedCount=0;shownCount=0;
        var list=new List<ExitLogEvent>();
        string privateDir=Path.Combine(root,"private");
        string[] files=new[]{
            Path.Combine(privateDir,"claude-exit-events.jsonl.previous"),
            Path.Combine(privateDir,"claude-exit-events.jsonl")
        };
        foreach(string f in files) {
            if(!File.Exists(f))continue;
            try {
                string raw=ReadSharedText(f);
                foreach(string line in raw.Split(new[]{'\r','\n'},StringSplitOptions.RemoveEmptyEntries)) {
                    try {
                        var ev=json.Deserialize<ExitLogEvent>(line);
                        if(ev!=null)list.Add(ev);
                    } catch {}
                }
            } catch {}
        }
        totalCount=list.Count;
        foreach(var item in list)if(item.IsUnexpected)unexpectedCount++;
        list.Reverse();
        var sb=new StringBuilder();
        foreach(var ev in list) {
            if(crashesOnly && !ev.IsUnexpected)continue;
            if(shownCount>=100)break;
            shownCount++;
            string stamp=!String.IsNullOrEmpty(ev.LocalTime)?ev.LocalTime:(ev.Time??"未知时间");
            string cat=!String.IsNullOrEmpty(ev.CategoryLabel)?ev.CategoryLabel:(ev.Category??"退出");
            sb.AppendFormat("[{0}] 【{1}】",stamp,cat);
            if(ev.Pid.HasValue)sb.AppendFormat(" PID={0}",ev.Pid.Value);
            string dur=FormatExitDuration(ev.DurationSeconds);
            if(!String.IsNullOrEmpty(dur))sb.Append(" · 运行=").Append(dur);
            if(!String.IsNullOrEmpty(ev.ExitCodeHex))sb.AppendFormat(" · 退出码={0}({1})",ev.ExitCode,ev.ExitCodeHex);
            if(!String.IsNullOrEmpty(ev.Trigger))sb.Append(" · 触发=").Append(ev.Trigger);
            sb.AppendLine();
            sb.Append("    原因：").AppendLine(String.IsNullOrEmpty(ev.Reason)?"（无详情）":ev.Reason);
            if(ev.Evidence!=null) {
                var notes=new List<string>();
                if(ev.Evidence.CrashDumps!=null && ev.Evidence.CrashDumps.Length>0)notes.Add("崩溃转储: "+String.Join("; ",ev.Evidence.CrashDumps));
                if(ev.Evidence.WindowsEvents!=null && ev.Evidence.WindowsEvents.Length>0)notes.Add("系统事件: "+String.Join(" || ",ev.Evidence.WindowsEvents));
                if(!String.IsNullOrEmpty(ev.Evidence.LastMemorySummary))notes.Add(ev.Evidence.LastMemorySummary);
                if(!String.IsNullOrEmpty(ev.Evidence.StderrHint))notes.Add("stderr: "+ev.Evidence.StderrHint);
                if(ev.Evidence.MainLogSignals!=null && ev.Evidence.MainLogSignals.Length>0)notes.Add("日志线索: "+String.Join(" || ",ev.Evidence.MainLogSignals));
                if(!String.IsNullOrEmpty(ev.Evidence.Detail))notes.Add("详情: "+ev.Evidence.Detail);
                if(notes.Count>0)sb.Append("    证据：").AppendLine(String.Join(" | ",notes.ToArray()));
            }
            sb.AppendLine();
        }
        if(shownCount==0) {
            if(totalCount==0)sb.AppendLine("当前暂无 Claude 退出或闪退记录。\r\n\r\n当后台守护运行新版逻辑后，只要发生 Claude 崩溃、异常退出、启动核验失败、网络风控终止或保护守护终止，都会自动将精确时间和原因写入：\r\n"+Path.Combine(privateDir,"claude-exit.log"));
            else sb.AppendLine("暂无闪退或异常退出记录（共记录了 "+totalCount+" 次正常关闭；取消勾选上方“仅看闪退与异常”可查看全部）。");
        }
        return sb.ToString();
    }
    void ShowExitLogDialog() {
        using(var dlg=new GuardDpiForm {
            Text="Claude 闪退与退出诊断日志 · "+BuildVersion,
            ClientSize=new Size(760,520),
            AutoScroll=true,AutoScrollMinSize=new Size(760,520),
            StartPosition=FormStartPosition.CenterParent,
            FormBorderStyle=FormBorderStyle.FixedDialog,
            MaximizeBox=false,MinimizeBox=false,
            Font=new Font("Microsoft YaHei UI",9.5f),
            BackColor=CanvasBg,ForeColor=TextPrimary
        }) {
            var summary=new Label {
                Bounds=new Rectangle(20,16,720,24),
                Font=new Font("Microsoft YaHei UI",9.5f,FontStyle.Bold),
                ForeColor=Ink,Text="正在读取退出诊断日志……"
            };
            var crashesOnlyBox=new CheckBox {
                Bounds=new Rectangle(20,48,180,26),
                Text="仅看闪退与异常",Checked=true
            };
            var refreshBtn=new ActionButton {Bounds=new Rectangle(486,44,100,32),Text="刷新"};
            StyleSecondaryButton(refreshBtn);
            var openFileBtn=new ActionButton {Bounds=new Rectangle(596,44,144,32),Text="打开日志文件"};
            StyleAccentOutlineButton(openFileBtn,BrandTeal);
            var box=new TextBox {
                Bounds=new Rectangle(20,86,720,372),
                Multiline=true,ReadOnly=true,ScrollBars=ScrollBars.Vertical,WordWrap=true,
                BackColor=CardBg,ForeColor=TextPrimary,
                Font=new Font("Consolas",9.5f)
            };
            var pathHint=new Label {
                Bounds=new Rectangle(20,470,580,28),
                Font=new Font("Microsoft YaHei UI",8.75f),
                ForeColor=TextMuted,
                Text="日志位置："+Path.Combine(root,"private","claude-exit.log")
            };
            var closeBtn=new ActionButton {Bounds=new Rectangle(640,468,100,34),Text="关闭"};
            StyleSecondaryButton(closeBtn);
            closeBtn.Click+=delegate {dlg.Close();};

            Action reload=delegate {
                int total,unexpected,shown;
                box.Text=BuildExitLogReport(crashesOnlyBox.Checked,out total,out unexpected,out shown);
                summary.Text=String.Format("共 {0} 条退出记录，其中闪退/异常/保护终止 {1} 条（当前显示 {2} 条）",total,unexpected,shown);
            };
            crashesOnlyBox.CheckedChanged+=delegate {reload();};
            refreshBtn.Click+=delegate {reload();};
            openFileBtn.Click+=delegate {
                string logPath=Path.Combine(root,"private","claude-exit.log");
                if(!File.Exists(logPath)) {
                    MessageBox.Show("尚未生成日志文件（还没有记录到退出或闪退事件）：\n"+logPath,"闪退日志",MessageBoxButtons.OK,MessageBoxIcon.Information);
                    return;
                }
                try {Process.Start(new ProcessStartInfo(logPath){UseShellExecute=true});}
                catch {MessageBox.Show("无法打开日志文件："+logPath,"闪退日志",MessageBoxButtons.OK,MessageBoxIcon.Warning);}
            };
            dlg.Controls.AddRange(new Control[]{summary,crashesOnlyBox,refreshBtn,openFileBtn,box,pathHint,closeBtn});
            reload();
            dlg.ShowDialog(this);
        }
    }
}
public static class Launcher {
    static string ApprovedShell(string root) {
        string path=File.ReadAllText(Path.Combine(root,"private","launcher-paths.txt")).Trim();
        var state=new JavaScriptSerializer().Deserialize<ClaudeGuardWindow.DeploymentResult>(
            File.ReadAllText(Path.Combine(root,"private","deployment.json")));
        if(state==null || state.Reliability==null || !String.Equals(state.UserSid,System.Security.Principal.WindowsIdentity.GetCurrent().User.Value,StringComparison.Ordinal))
            throw new InvalidDataException("当前账号与本机部署不匹配。");
        if(!String.Equals(path,state.Reliability.ShellPath,StringComparison.OrdinalIgnoreCase) ||
           !String.Equals(Path.GetFileName(path),"pwsh.exe",StringComparison.OrdinalIgnoreCase) ||
           !String.Equals(Path.GetFullPath(path),path,StringComparison.OrdinalIgnoreCase) || !File.Exists(path))
            throw new InvalidDataException("请核对本机 PowerShell 7.4+ 安装路径。");
        using(var stream=File.OpenRead(path))
        using(var hash=System.Security.Cryptography.SHA256.Create()) {
            string actual=BitConverter.ToString(hash.ComputeHash(stream)).Replace("-","");
            if(!String.Equals(actual,state.Reliability.ShellHash,StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("PowerShell 文件已变化，请重新核准本机部署。");
        }
        return path;
    }
    [STAThread] public static int Main(string[] args) {
        GuardDpiForm.EnableNativeDpi();
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        string root=Path.GetDirectoryName(Path.GetDirectoryName(Application.ExecutablePath));
        if(args.Length==2 && args[0]=="--render-preview") {
            using(var window=new ClaudeGuardWindow(root,"")) {
                window.PreviewOnly=true;
                window.ShowInTaskbar=false;
                window.StartPosition=FormStartPosition.Manual;
                window.Location=new Point(-30000,-30000);
                window.Show();
                Application.DoEvents();
                using(var image=new Bitmap(window.Width,window.Height)) {
                    window.DrawToBitmap(image,new Rectangle(0,0,window.Width,window.Height));
                    image.Save(args[1]);
                }
            }
            return 0;
        }
        bool created;
        using(var restore=new EventWaitHandle(false,EventResetMode.AutoReset,"Local\\ClaudeProGuardLauncher-Show-v1"))
        using(var single=new Mutex(true,"Local\\ClaudeProGuardLauncher-v1",out created)) {
            if(!created) {
                restore.Set();
                return 0;
            }
            string shell;
            try {shell=ApprovedShell(root);}
            catch(Exception ex) {
                string message=ex is InvalidDataException?ex.Message:"本机部署未完成或配置无法读取。";
                MessageBox.Show(message+"\n请在当前 Windows 设备上按 docs\\DEPLOYMENT.md 完成初始化后重试。",
                    "ClaudeGuard · 设备检查",MessageBoxButtons.OK,MessageBoxIcon.Warning);
                return 2;
            }
            using(var window=new ClaudeGuardWindow(root,shell)) {
                window.MaintenanceViewOnly=args.Length==1 && args[0]=="--maintenance";
                window.StatusViewOnly=args.Length==1 && args[0]=="--status";
                window.AttachTray(restore);
                Application.Run(window);
            }
        }
        return 0;
    }
}

