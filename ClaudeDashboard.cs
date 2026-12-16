using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Web.Script.Serialization;

public sealed partial class ClaudeGuardWindow {
    readonly Button usageTab=new ActionButton(),syncUsage=new ActionButton(),importUsage=new ActionButton(),
        manageCards=new ActionButton(),usageOptions=new ActionButton(),usageDetail=new ActionButton();
    readonly Label clocks=new Label(),usagePlan=new Label(),sessions=new Label(),
        otherPageUsage=new Label();
    readonly UsageStrip[] strips={new UsageStrip(),new UsageStrip(),new UsageStrip()};
    readonly CardStrip gift=new CardStrip();
    readonly Timer usageTimer=new Timer{Interval=1000};
    UsageBook book=new UsageBook();
    UsageReader.Snapshot snapshot;
    RuntimeVersion[] approvedRuntime;
    string cacheFile,cacheError,readError="正在读取本机用量",savedJson;
    bool usageBusy,editingUsage,refreshRequested,cacheDamaged;
    long nextRead,lastRead;
    Task<UsageReport> pendingPanel;
    readonly UsageSchedule usageSchedule=new UsageSchedule();
    volatile bool usageDisposed;
    long nextManualCheck;
    static readonly Color Amber=Color.FromArgb(157,87,10),Critical=Color.FromArgb(173,51,34);
    static Color Level(int? used){return used>=90?Critical:used>=70?Amber:BrandTeal;}
    Button[] PageTabs(){return new[]{versionsTab,protectionTab,deviceTab,usageTab};}
    static void SetCaption(Label l,string text){if(l.Text!=text)l.Text=text;}
    static string BeijingTime(long t){return UsageTime.Local(t,UsageTime.Beijing).ToString("HH:mm:ss");}
    static string Both(long t){
        return "北京 "+UsageTime.At(t,UsageTime.Beijing)+"    美西 "+UsageTime.At(t,UsageTime.Pacific);
    }
    static string WindowInfo(int slot,UsageWindow item,long now){
        string val=item.Waiting(now)?"等待额度更新":!item.Used.HasValue?"未同步":"已用 "+item.Used+"% · 剩余 "+(100-item.Used.Value)+"%";
        return UsageTime.Names[slot]+"    "+val;
    }
    static string ClockStamp(long time,long now){
        if(time<=0)return "";
        var value=UsageTime.Local(time,UsageTime.Beijing);
        return value.ToString(value.Date==UsageTime.Local(now,UsageTime.Beijing).Date?"HH:mm":"MM/dd HH:mm");
    }
    static string DurationLabel(long seconds){
        if(seconds<=0)return "已到期";
        if(seconds<60)return "不足 1 分钟";
        var span=TimeSpan.FromSeconds(seconds);
        if(span.Days>0)return span.Days+" 天 "+span.Hours+" 小时";
        if(span.Hours==0)return span.Minutes+" 分钟";
        return span.Hours+" 小时 "+span.Minutes.ToString("00")+" 分";
    }
    static string UsageSource(UsageWindow w,long now){
        if(w.Seen<=0 || w.Waiting(now))return "";
        return (w.Fresh(now) && w.Source!="历史"?"采样于 ":"上次记录 ")+ClockStamp(w.Seen,now);
    }
    static string ResetSource(UsageWindow w){
        return w.TimeSource=="窗口推算"?"按启动时区推算":w.TimeSource??"";
    }
    abstract class UsageSurface:Control {
        protected UsageSurface(){
            SetStyle(ControlStyles.UserPaint|ControlStyles.OptimizedDoubleBuffer|ControlStyles.AllPaintingInWmPaint,true);
            AccessibleRole=AccessibleRole.StaticText;
            BackColor=CardBg;
            TabStop=false;
        }
        // The parent sets a 9.5 pt body font in pixels at the current monitor's DPI.
        protected float ScaleFactor {get{return Font.Unit==GraphicsUnit.Pixel?Font.Size*72f/(9.5f*96f):1f;}}
        protected int U(float logical){return (int)Math.Round(logical*ScaleFactor);}
        protected Rectangle Box(float x,float y,float w,float h){
            return Rectangle.FromLTRB(U(x),U(y),U(x+w),U(y+h));
        }
        protected Font SurfaceFont(float points,FontStyle style=FontStyle.Regular){
            return new Font(Font.FontFamily,points*ScaleFactor*96f/72f,style,GraphicsUnit.Pixel);
        }
        protected Font NumberFont(float points){
            return new Font("Segoe UI Semibold",points*ScaleFactor*96f/72f,FontStyle.Regular,GraphicsUnit.Pixel);
        }
        protected void Write(Graphics g,string text,Font font,Color ink,Rectangle box,HorizontalAlignment align=HorizontalAlignment.Left){
            var flags=TextFormatFlags.SingleLine|TextFormatFlags.VerticalCenter|TextFormatFlags.NoPrefix|
                TextFormatFlags.NoPadding|TextFormatFlags.EndEllipsis;
            if(align==HorizontalAlignment.Right)flags|=TextFormatFlags.Right;
            if(align==HorizontalAlignment.Center)flags|=TextFormatFlags.HorizontalCenter;
            TextRenderer.DrawText(g,text??"",font,box,ink,flags);
        }
        protected void PanelFill(Graphics g,Color background,int radius){
            using(var outline=CreateRoundRectPath(new Rectangle(0,0,Width-1,Height-1),U(radius)))
            using(var fill=new SolidBrush(background))g.FillPath(fill,outline);
        }
        protected void Zones(Graphics g,long utc,int center){
            using(var label=SurfaceFont(9f))
            using(var clock=NumberFont(12f)){
                for(int i=0;i<2;i++){
                    var time=UsageTime.Local(utc,i==0?UsageTime.Beijing:UsageTime.Pacific);
                    int y=center+(i==0?-25:1);
                    Write(g,i==0?"北京":"美西",label,TextSecondary,Box(468,y,40,24));
                    Write(g,time.ToString("MM/dd"),label,TextSecondary,Box(513,y,52,24));
                    Write(g,time.ToString("HH:mm"),clock,i==0?Ink:TextSecondary,Box(567,y,54,24),HorizontalAlignment.Right);
                }
            }
        }
    }
    sealed class UsageStrip:UsageSurface {
        int index;
        UsageWindow item=new UsageWindow();
        long now;
        internal bool CenterWeek;
        internal bool SharedTimestamp;
        internal int? Remaining {get{return item.Waiting(now)||!item.Used.HasValue?(int?)null:100-item.Used.Value;}}
        internal string ResetLabel {get{return item.Waiting(now)?"等待更新":item.Until>now?
            (item.TimeSource=="窗口推算"?"距重置（预计）":"距下次重置"):"重置时间待同步";}}
        public void ShowData(int i,UsageWindow w,long time){
            index=i;item=w;now=time;
            string description=WindowInfo(i,w,time);
            if(w.Until>time)description+="   "+Both(w.Until)+"  "+ResetSource(w);
            if(w.Seen>0 && !w.Waiting(time))description+="   "+UsageSource(w,time);
            if(AccessibleName!=description)AccessibleName=description;
            Invalidate();
        }
        protected override void OnPaint(PaintEventArgs e){
            var g=e.Graphics;
            g.SmoothingMode=SmoothingMode.AntiAlias;
            if(index==0)DrawCurrent(g);else DrawWeek(g);
        }
        void DrawCurrent(Graphics g){
            PanelFill(g,Color.FromArgb(239,248,247),14);
            var left=Remaining;
            var accent=left.HasValue?Level(item.Used):TextMuted;
            var ring=Box(19,15,70,70);
            using(var track=new Pen(Color.FromArgb(211,229,227),U(5)))
            using(var line=new Pen(accent,U(5))){
                if(left.HasValue)g.DrawEllipse(track,ring);
                else {track.DashStyle=DashStyle.Dot;g.DrawEllipse(track,ring);}
                if(left==100)g.DrawEllipse(line,ring);
                else if(left>0){
                    line.StartCap=line.EndCap=LineCap.Round;
                    g.DrawArc(line,ring,-90f,3.6f*left.Value);
                }
            }
            using(var percent=NumberFont(left==100?14f:16.5f))
            using(var caption=SurfaceFont(9f))
            using(var title=SurfaceFont(12f,FontStyle.Bold))
            using(var count=NumberFont(23f))
            using(var divider=new Pen(Color.FromArgb(205,226,223),Math.Max(1,U(1)))){
                var mid=HorizontalAlignment.Center;
                Write(g,left.HasValue?left+"%":"—",percent,accent,Box(23,left.HasValue?24:34,62,30),mid);
                if(left.HasValue)Write(g,"剩余",caption,TextSecondary,Box(24,53,60,20),mid);
                Write(g,"5 小时额度",title,Ink,Box(108,23,135,28));
                string source=item.Waiting(now)?"已到重置时间":left.HasValue?UsageSource(item,now):"尚无用量记录";
                Write(g,source,caption,TextSecondary,Box(108,53,140,23));
                g.DrawLine(divider,U(251),U(25),U(251),U(75));
                if(item.Until>now){
                    Write(g,ResetLabel,caption,TextSecondary,Box(258,16,186,24),mid);
                    Write(g,UsageTime.Remaining(item.Until-now),count,BrandTeal,Box(257,37,188,43),mid);
                    g.DrawLine(divider,U(449),U(25),U(449),U(75));
                    Zones(g,item.Until,50);
                }else{
                    Write(g,ResetLabel,title,Ink,Box(282,21,355,30));
                    Write(g,item.Waiting(now)?"下一次采样后显示新额度":"在 Claude 中展开套餐限额，或导入截图",
                        caption,TextSecondary,Box(282,52,360,24));
                }
            }
        }
        void DrawWeek(Graphics g){
            int offset=CenterWeek?12:0;
            var left=Remaining;
            var tone=left.HasValue?Level(item.Used):TextMuted;
            var value=left.HasValue?"剩余 "+left+"%":item.Waiting(now)?"等待更新":"未同步";
            using(var name=SurfaceFont(10f,FontStyle.Bold))
            using(var small=SurfaceFont(9f)){
                Write(g,index==1?"每周 · 全部模型":"每周 · Fable",name,TextPrimary,Box(0,1+offset,181,25));
                Write(g,value,left.HasValue?name:small,tone,Box(181,1+offset,123,25),HorizontalAlignment.Right);
                var track=Box(0,34+offset,304,5);
                if(left.HasValue){
                    using(var rail=CreateRoundRectPath(track,U(3)))
                    using(var fill=new SolidBrush(Color.FromArgb(229,237,239)))g.FillPath(fill,rail);
                    if(left>0){
                        track.Width=Math.Max(1,(track.Width*left.Value+50)/100);
                        using(var bar=CreateRoundRectPath(track,U(3)))
                        using(var fill=new SolidBrush(tone))g.FillPath(fill,bar);
                    }
                }else{
                    using(var line=new Pen(CardBorder,Math.Max(1,U(1)))){
                        line.DashStyle=DashStyle.Dash;
                        g.DrawLine(line,track.Left,U(36+offset),track.Right,U(36+offset));
                    }
                }
                if(item.Until>now){
                    string prefix=item.TimeSource=="窗口推算"?"预计  ":"";
                    string beijing=UsageTime.Local(item.Until,UsageTime.Beijing).ToString("MM/dd HH:mm");
                    string west=UsageTime.Local(item.Until,UsageTime.Pacific).ToString("MM/dd HH:mm");
                    Write(g,prefix+"北京 "+beijing+"    美西 "+west,small,TextMuted,Box(0,45,304,24));
                }else if(left.HasValue && !item.Fresh(now) && !SharedTimestamp){
                    Write(g,UsageSource(item,now),small,TextMuted,Box(0,45,304,24));
                }
            }
        }
    }
    sealed class CardStrip:UsageSurface {
        string title="",summary="",advice="";
        bool urgent,hasActive,multiple;
        long expiry,now;
        public void ShowData(UsageBook b,long time){
            now=time;
            var available=b.Ordered(now).Where(c=>c.Active(now)).ToArray();
            var first=available.FirstOrDefault();
            hasActive=first!=null;
            multiple=available.Length>1;
            expiry=first==null?0:first.Until;
            urgent=expiry>now && expiry-now<=86400;
            int confirmed=available.Count(c=>c.Status(now)=="可用");
            int pending=available.Length-confirmed;
            title=first==null || multiple?"赠送重置卡":first.Kind+"卡";
            summary=String.Join("  ·  ",new[]{confirmed>0?confirmed+" 张可用":null,pending>0?pending+" 张待核实":null}.Where(x=>x!=null));
            if(first==null)summary=b.CardPageAt>0?"暂无可用记录":"尚未核实";
            advice=first==null?"点击「同步信息」核对重置卡。":b.Suggest(first,now);
            var label=title+"  "+summary+(multiple && expiry>now?"  最近到期的卡片":"")+(expiry>0?"   "+Both(expiry)+" 到期":"")+"  "+advice;
            if(AccessibleName!=label)AccessibleName=label;
            Invalidate();
        }
        void Ticket(Graphics g,Color accent){
            using(var pen=new Pen(accent,Math.Max(1.5f,1.7f*ScaleFactor)))
            using(var path=new GraphicsPath()){
                pen.LineJoin=LineJoin.Round;
                path.AddLine(U(26),U(25),U(57),U(25));
                path.AddLine(U(57),U(25),U(57),U(32));
                path.AddArc(Box(53,32,8,8),270,-180);
                path.AddLine(U(57),U(40),U(57),U(47));
                path.AddLine(U(57),U(47),U(26),U(47));
                path.AddLine(U(26),U(47),U(26),U(40));
                path.AddArc(Box(22,32,8,8),90,-180);
                path.CloseFigure();
                g.DrawPath(pen,path);
                for(int y=28;y<46;y+=6)g.DrawLine(pen,U(46),U(y),U(46),U(y+3));
            }
        }
        protected override void OnPaint(PaintEventArgs e){
            var g=e.Graphics;g.SmoothingMode=SmoothingMode.AntiAlias;
            Color accent=urgent?Amber:BrandTeal;
            PanelFill(g,urgent?Color.FromArgb(255,248,232):CanvasBg,12);
            Ticket(g,accent);
            using(var titleFont=SurfaceFont(11f,FontStyle.Bold))
            using(var small=SurfaceFont(9f))
            using(var pen=new Pen(accent,1.6f*ScaleFactor)){
                Write(g,title,titleFont,TextPrimary,Box(76,10,185,26));
                Write(g,summary,small,accent,Box(76,37,195,23));
                if(expiry>now){
                    Write(g,multiple?"最近到期":"距到期",small,TextSecondary,Box(273,10,156,22),HorizontalAlignment.Center);
                    Write(g,DurationLabel(expiry-now),titleFont,accent,Box(273,32,156,29),HorizontalAlignment.Center);
                    Zones(g,expiry,36);
                }else{
                    Write(g,!hasActive?"查看或登记重置卡":"到期时间待核实",small,TextSecondary,Box(275,20,330,32),HorizontalAlignment.Right);
                }
                g.DrawLines(pen,new[]{new Point(U(639),U(31)),new Point(U(644),U(36)),new Point(U(639),U(41))});
            }
        }
    }
    Control[] BuildUsagePage(){
        PlaceLabel(clocks,"",458,252,234,36,9.25f,TextSecondary,false);
        clocks.TextAlign=ContentAlignment.MiddleRight;
        strips[0].SetBounds(28,302,664,100);
        strips[1].SetBounds(40,415,304,70);
        strips[2].SetBounds(376,415,304,70);
        gift.SetBounds(28,494,664,72);
        gift.Cursor=Cursors.Hand;gift.Click+=delegate{ManageUsageCards();};
        PlaceLabel(sessions,"",28,571,380,26,9f,TextSecondary,false);
        PlaceLabel(usagePlan,"",410,571,282,26,9f,TextMuted,false);
        usagePlan.TextAlign=ContentAlignment.MiddleRight;
        PlaceButton(syncUsage,"同步信息",28,604,108,34);
        StylePrimaryButton(syncUsage,BrandTeal);
        PlaceButton(usageDetail,"用量详情",146,604,108,34);
        PlaceButton(importUsage,"导入截图",339,604,104,34);
        PlaceButton(manageCards,"重置卡管理",451,604,123,34);
        PlaceButton(usageOptions,"同步与提醒",582,604,110,34);
        foreach(Button button in new[]{importUsage,manageCards,usageOptions}){
            button.BackColor=CardBg;button.ForeColor=TextSecondary;
            button.FlatAppearance.MouseOverBackColor=Wash;
        }
        syncUsage.Click+=delegate{
            if(usageSchedule.Pending(UsageTime.Now)){usageSchedule.Cancel();RenderUsage();return;}
            RequestUsage(true);
        };
        usageDetail.Click+=delegate{UsageDetails();};
        importUsage.Click+=async delegate{await ImportScreenshot();};
        manageCards.Click+=delegate{ManageUsageCards();};
        usageOptions.Click+=delegate{ReminderOptions();};
        hints.SetToolTip(importUsage,"选择截图或从剪贴板粘贴，在本机识别后核对。");
        hints.SetToolTip(usageDetail,"查看用量来源、历史趋势、会话和付费用量。");
        PlaceLabel(otherPageUsage,"",28,502,664,119,9.5f,Ink,false);
        otherPageUsage.Padding=new Padding(16,0,10,0);
        otherPageUsage.BackColor=CanvasBg;otherPageUsage.Cursor=Cursors.Hand;
        otherPageUsage.Click+=delegate{SelectPage(3);};
        Controls.Add(otherPageUsage);
        RenderUsage();
        return new Control[]{clocks,usagePlan,strips[0],strips[1],strips[2],gift,sessions,
            syncUsage,usageDetail,importUsage,manageCards,usageOptions};
    }
    void SetUsageHint(Control c,string text){
        if(hints.GetToolTip(c)!=text)hints.SetToolTip(c,text);
    }
    string SessionLine(){
        if(snapshot==null)return "会话待核实";
        return snapshot.SessionText;
    }
    string ConnectionLine(){
        if(cacheError!=null)return "缓存异常 · 查看用量详情";
        if(usageSchedule.Pending(UsageTime.Now))return "请切回 Claude · 等待空闲";
        if(!book.AutoCollect && readError==null)return "手动同步 · 保留上次数据";
        if(readError!=null){
            if(snapshot!=null && snapshot.Handle==IntPtr.Zero && readError.StartsWith("未找到 Claude"))
                return book.Windows.Any(w=>w.Seen>0)?"Claude 未打开 · 历史数据":"打开 Claude 后同步";
            if(lastRead==0 && (usageBusy || readError=="正在读取本机用量"))return "正在同步…";
            return "同步未完成 · 查看用量详情";
        }
        if(snapshot==null || lastRead==0)return "等待同步";
        return usageSchedule.Status(book,UsageTime.Now);
    }
    string SyncHint(){
        if(usageSchedule.LastFull==0 || usageSchedule.LastFull<UsageTime.Now-1200)
            return book.AutoCollect?"静默读取本机记录和已显示的用量。点击「同步信息」可打开额度面板核对。":"静默同步已关闭。点击「同步信息」可更新额度。";
        return "三项额度上次完整读取于 "+BeijingTime(usageSchedule.LastFull)+"。重置卡和付费信息单独核对。";
    }
    void RenderUsage(){
        long now=UsageTime.Now;
        var local=UsageTime.Local(now,UsageTime.Beijing);var west=UsageTime.Local(now,UsageTime.Pacific);
        string clockText="北京 "+local.ToString("HH:mm")+"      美西 "+west.ToString("HH:mm");
        SetCaption(clocks,clockText);
        SetUsageHint(clocks,Both(now));
        SetCaption(usagePlan,ConnectionLine());
        usagePlan.ForeColor=cacheError!=null || (readError!=null && lastRead>0 && snapshot!=null && snapshot.Handle!=IntPtr.Zero)?Amber:TextMuted;
        SetUsageHint(usagePlan,cacheError??readError??SyncHint());
        // Keep both weekly rows aligned, without repeating a shared sample time.
        bool center=true;
        for(int i=1;i<3;i++){
            var w=book.Windows[i];
            strips[i].SharedTimestamp=w.Seen>0 && w.Seen==book.Windows[0].Seen &&
                book.Windows[0].Used.HasValue && !book.Windows[0].Waiting(now);
            if(w.Until>now || (w.Used.HasValue && !w.Waiting(now) && !w.Fresh(now) && !strips[i].SharedTimestamp))center=false;
        }
        for(int i=0;i<3;i++){
            var w=book.Windows[i];
            strips[i].CenterWeek=center;
            strips[i].ShowData(i,w,now);
            string hint=strips[i].AccessibleName;
            if(w.Until==0)hint+="\n点击「同步信息」读取重置时间。";
            SetUsageHint(strips[i],hint);
        }
        gift.ShowData(book,now);
        SetUsageHint(gift,gift.AccessibleName);
        SetCaption(sessions,SessionLine());
        SetUsageHint(sessions,SessionLine());
        var first=book.Ordered(now).FirstOrDefault(c=>c.Active(now));
        var current=book.Windows[0];
        string overview="5 小时额度    "+(current.Waiting(now)?"等待更新":current.Used.HasValue?"剩余 "+(100-current.Used.Value)+"%":"未同步")+
            (current.Until>now?"     "+Both(current.Until)+(current.TimeSource=="窗口推算"?"  预计重置":"  重置"):"")+
            "\n\n"+(first==null?"赠送重置卡    暂无已确认的记录":first.Kind+"卡    "+first.Status(now)+
            (first.Until>0?"     "+Both(first.Until)+"  到期":"    到期待核实"));
        SetCaption(otherPageUsage,overview);
        bool allowed=cacheFile!=null && !cacheDamaged && !editingUsage;
        manageCards.Enabled=usageOptions.Enabled=importUsage.Enabled=allowed;
        syncUsage.Enabled=!usageBusy && !editingUsage;
        bool waiting=usageSchedule.Pending(now);
        syncUsage.Text=usageBusy?"同步中…":waiting?"取消同步":"同步信息";
        SetUsageHint(syncUsage,waiting?"请在 60 秒内切回 Claude，停止输入约 3 秒。再次点击可取消。":
            "先读取本机记录。请在 60 秒内切回 Claude，空闲时将打开一次用量面板核对额度和重置卡。");
    }

    // Scope passive UI events to the approved Desktop process.
    delegate void UsageEvent(IntPtr hook,uint id,IntPtr hwnd,int obj,int child,uint thread,uint time);
    [DllImport("user32.dll")]static extern IntPtr SetWinEventHook(uint first,uint last,IntPtr module,UsageEvent callback,uint pid,uint tid,uint flags);
    [DllImport("user32.dll")]static extern bool UnhookWinEvent(IntPtr hook);
    [DllImport("user32.dll")]static extern IntPtr GetForegroundWindow();
    UsageEvent usageEvent;
    IntPtr showHook,nameHook;
    int hookedPid;
    long passiveAfter,nextReminder;
    void Listen(int pid){
        if(hookedPid==pid)return;
        if(showHook!=IntPtr.Zero)UnhookWinEvent(showHook);
        if(nameHook!=IntPtr.Zero)UnhookWinEvent(nameHook);
        hookedPid=pid;showHook=nameHook=IntPtr.Zero;
        if(pid<=0)return;
        usageEvent=delegate(IntPtr hook,uint id,IntPtr hwnd,int obj,int child,uint thread,uint time){
            if(snapshot==null || snapshot.Handle!=GetForegroundWindow() || editingUsage || IsDisposed)return;
            if(passiveAfter==0)passiveAfter=UsageTime.Now+1;
        };
        showHook=SetWinEventHook(0x8002,0x8002,IntPtr.Zero,usageEvent,(uint)pid,0,0);
        nameHook=SetWinEventHook(0x800c,0x800c,IntPtr.Zero,usageEvent,(uint)pid,0,0);
    }
    void ObserveUsageRuntime(VersionResult info){
        approvedRuntime=info.Runtime;
        if(!PreviewOnly && usageTimer.Enabled && Visible)nextRead=Math.Min(nextRead,UsageTime.Now+1);
    }
    void BeginUsage() {
        if(PreviewOnly)return;
        usageTimer.Tick+=delegate{
            long now=UsageTime.Now;
            bool pending=usageSchedule.Pending(now);
            bool manualDue=pending && now>=nextManualCheck && UsageReader.Ready(snapshot);
            bool passive=book.AutoCollect && (now>=nextRead || refreshRequested ||
                (passiveAfter!=0 && now>=passiveAfter && now-lastRead>=5));
            if(!editingUsage && !usageBusy && (manualDue || passive))RequestUsage();
            if(Visible && WindowState!=FormWindowState.Minimized)RenderUsage();
            if(!editingUsage && !usageBusy && now>=nextReminder){nextReminder=now+5;CheckReminders(now);}
        };
        usageTimer.Start();
        RequestUsage();
    }
    void DisposeUsage(){
        usageDisposed=true;
        Listen(0);
        usageTimer.Dispose();
    }
    bool SaveBook(){
        if(cacheDamaged || cacheFile==null)return false;
        try{
            string serialized=new JavaScriptSerializer().Serialize(book);
            if(savedJson!=serialized){UsageBook.Save(cacheFile,serialized);savedJson=serialized;}
            cacheError=null;
            return true;
        }catch{
            cacheError="用量记录未保存，请检查 private 目录权限。";
            return false;
        }
    }
    void CheckReminders(long now){
        if(tray==null || !book.Notify || cacheDamaged || cacheFile==null || IsDisposed || PreviewOnly || awaitingExit)return;
        var due=book.Ordered(now).Where(c=>c.Due(now)>0).ToList();
        if(due.Count==0)return;
        // Persist the most urgent stage before showing one combined balloon, even after sleep or restart.
        int[] previous=due.Select(c=>c.Notified).ToArray();
        foreach(var c in due)c.Notified=c.Due(now);
        if(!SaveBook()){
            for(int i=0;i<due.Count;i++)due[i].Notified=previous[i];
            return;
        }
        var first=due[0];
        try{
            tray.ShowBalloonTip(10000,"ClaudeGuard · "+due.Count+" 张重置卡临近到期",
                first.Kind+" · 北京 "+UsageTime.Stamp(first.Until)+" 到期，剩余 "+UsageTime.Remaining(first.Until-now)+
                "。请在 Claude 用量页确认仍可用。",ToolTipIcon.Warning);
        }catch(InvalidOperationException){
            for(int i=0;i<due.Count;i++)due[i].Notified=previous[i];
            SaveBook();
        }
    }
    void UseScope(string scope){
        string file=UsageReader.Cache(root,scope);
        if(cacheFile==file && !cacheDamaged)return;
        cacheFile=file;cacheDamaged=false;cacheError=null;savedJson=null;
        book=new UsageBook();
        try{
            book=UsageBook.Load(file);
            savedJson=new JavaScriptSerializer().Serialize(book);
        }catch{
            cacheDamaged=true;cacheError="用量缓存损坏或不可读，已保留原文件。仍可查看本次采样。";
        }
    }
    async void RequestUsage(bool manual=false){
        if(PreviewOnly || IsDisposed || Disposing || !usageTimer.Enabled || awaitingExit)return;
        if(usageBusy || editingUsage){refreshRequested=true;return;}
        if(!manual && !book.AutoCollect && !usageSchedule.Pending(UsageTime.Now))return;
        long clickedAt=UsageTime.Now;
        refreshRequested=false;usageBusy=true;passiveAfter=0;
        syncUsage.Enabled=false;syncUsage.Text="同步中…";
        var runtime=approvedRuntime;
        try{
            var local=await Task.Run(()=>UsageReader.Local(root,runtime));
            if(IsDisposed || Disposing || editingUsage)return;
            snapshot=local;
            UseScope(local.Scope);
            usageSchedule.Observe(local);
            if(manual && !cacheDamaged)usageSchedule.Request(local,clickedAt);
            bool pending=usageSchedule.Pending(UsageTime.Now);
            Listen(book.AutoCollect?local.DesktopPid:0);
            if(!book.AutoCollect && !manual && !pending){
                local.Samples=new UsageReader.Sample[0];
                local.SessionText="已关闭静默同步";
                readError=null;
                return;
            }
            book.Apply(local.HistoryReport,local.At);
            readError=local.Handle==IntPtr.Zero?"未找到 Claude 窗口，显示上次记录。打开 Claude 后可同步。":null;
            if(local.Handle!=IntPtr.Zero){
                if(pendingPanel==null || pendingPanel.IsCompleted){
                    if(pendingPanel!=null && pendingPanel.IsFaulted)pendingPanel.Exception.Handle(e=>true);
                    long requestEnd=usageSchedule.ExpiresAt;
                    bool open=pending && !cacheDamaged && usageSchedule.Take(local,UsageTime.Now,UsageReader.Ready(local));
                    var deadline=DateTime.UtcNow.AddSeconds(5);
                    pendingPanel=Task.Run(()=>UsageReader.ReadPanel(local,root,open,
                        ()=>usageDisposed || editingUsage || awaitingExit || (open && UsageTime.Now>=requestEnd) || DateTime.UtcNow>=deadline));
                    if(await Task.WhenAny(pendingPanel,Task.Delay(6500))==pendingPanel){
                        var report=await pendingPanel;
                        if(IsDisposed || Disposing || editingUsage || snapshot!=local)return;
                        book.Apply(report,local.At);
                        usageSchedule.Record(report,local.At);
                        if(report.Complete(local.At) && report.VerifiedSettings)usageSchedule.Cancel();
                        if(open && !report.Complete(local.At))
                            readError="未取得全部额度，已保留最近记录。需要时请再次点击「同步信息」。";
                    }else readError="读取用量控件超时，已保留上次记录。";
                }else readError="上次窗口读取仍未完成，已更新本地采样。";
            }
            lastRead=local.At;
            SaveBook();
        }catch{
            if(IsDisposed || Disposing)return;
            usageSchedule.Cancel();
            readError="未能读取最新用量，已保留上次记录。需要时请再次点击「同步信息」。";
        }finally{
            usageBusy=false;
            if(!IsDisposed && !Disposing){
                nextManualCheck=UsageTime.Now+1;
                nextRead=UsageTime.Now+(snapshot==null || snapshot.Handle==IntPtr.Zero?6:
                    Visible && WindowState!=FormWindowState.Minimized?15:60);
                RenderUsage();
                if(!editingUsage)CheckReminders(UsageTime.Now);
            }
        }
    }

    Form UsageDialog(string title,int width,int height) {
        var dlg=new GuardDpiForm{Text=title,Font=new Font("Microsoft YaHei UI",9.5f),BackColor=CardBg,
            FormBorderStyle=FormBorderStyle.FixedDialog,MinimizeBox=false,MaximizeBox=false,ShowInTaskbar=false,
            StartPosition=FormStartPosition.CenterParent,
            ClientSize=new Size(width,height),AutoScroll=true,AutoScrollMinSize=new Size(width,height),Icon=Icon};
        return dlg;
    }
    static Label Note(Form form,string text,int left,int top,int width,int height,bool bold=false) {
        var label=new Label();
        PlaceLabel(label,text,left,top,width,height,9.5f,bold?Ink:TextSecondary,bold);
        form.Controls.Add(label);
        return label;
    }
    static Button Option(Form form,string text,int left,int top,int width,bool primary=false){
        var button=new ActionButton();
        PlaceButton(button,text,left,top,width,35);
        if(primary)StylePrimaryButton(button,BrandTeal);
        form.Controls.Add(button);
        return button;
    }
    static DateTimePicker DateBox(Form form,int left,int top,DateTime value,bool hasDate,string label) {
        var dt=new DateTimePicker{Format=DateTimePickerFormat.Custom,CustomFormat="yyyy-MM-dd HH:mm",
            ShowCheckBox=true,AccessibleName=label,Value=value,Checked=hasDate};
        dt.SetBounds(left,top,224,30);
        form.Controls.Add(dt);
        return dt;
    }
    void EndEdit(){
        editingUsage=false;
        if(!IsDisposed){
            SaveBook();RenderUsage();CheckReminders(UsageTime.Now);
        }
    }
    bool BeginEdit(){
        if(editingUsage || cacheFile==null || cacheDamaged || PreviewOnly)return false;
        usageSchedule.Cancel();editingUsage=true;
        return true;
    }
    bool CommitBook(IWin32Window parent){
        if(SaveBook())return true;
        MessageBox.Show(parent,"本次更改只在内存中生效，未写入本机。请检查 private 目录权限。","ClaudeGuard",MessageBoxButtons.OK,MessageBoxIcon.Warning);
        return false;
    }
    void ReminderOptions(){
        if(!BeginEdit())return;
        try{
            using(var dlg=UsageDialog("用量同步与提醒",500,320)){
                var collect=new CheckBox{Text="静默同步用量",Checked=book.AutoCollect,AutoSize=true,Location=new Point(22,20)};
                var option=new CheckBox{Text="开启托盘到期提醒",Checked=book.Notify,AutoSize=true,Location=new Point(22,151)};
                dlg.Controls.AddRange(new Control[]{collect,option});
                Note(dlg,"仅读取本机记录和已显示的额度，不弹窗。关闭后保留本组织上次采样，改为手动同步。",22,50,456,48);
                Note(dlg,"点击「同步信息」后，在 60 秒内切回 Claude，空闲时可打开一次用量面板核对。",22,99,456,48);
                Note(dlg,"已确认可用的重置卡在剩余 24 小时、3 小时、30 分钟时各提醒一次。关闭到托盘仍可提醒，退出入口后停止。",22,181,456,72);
                Option(dlg,"取消",250,265,104).DialogResult=DialogResult.Cancel;
                Option(dlg,"保存",364,265,112,true).DialogResult=DialogResult.OK;
                if(dlg.ShowDialog(this)==DialogResult.OK){
                    book.Notify=option.Checked;book.AutoCollect=collect.Checked;
                    if(!book.AutoCollect){Listen(0);passiveAfter=0;refreshRequested=false;readError=null;}
                    else nextRead=0;
                    CommitBook(this);
                }
            }
        }finally{EndEdit();}
    }
    bool EditGift(IWin32Window owner,ResetCard card,bool fromImage){
        using(var dlg=UsageDialog(fromImage?"核对截图中的重置卡":"重置卡信息",560,340)){
            Note(dlg,fromImage?"请对照截图确认类型和时间。未核实的卡片不会发送通知。":
                "以 Claude「设置 → 用量」为准。这里只记录状态，不会使用卡片。",20,12,522,45,true);
            Note(dlg,"重置类型",20,69,110,30);
            var kind=new ComboBox{DropDownStyle=ComboBoxStyle.DropDownList,AccessibleName="重置类型"};
            kind.Items.AddRange(UsageTime.Kinds);kind.SelectedItem=card.Kind;
            kind.SetBounds(146,69,224,30);dlg.Controls.Add(kind);
            Note(dlg,"状态",20,109,110,30);
            var state=new ComboBox{DropDownStyle=ComboBoxStyle.DropDownList,AccessibleName="重置卡状态"};
            state.Items.AddRange(UsageTime.States);state.SelectedItem=card.State;
            state.SetBounds(146,109,224,30);dlg.Controls.Add(state);
            Note(dlg,"到期 · 北京",20,149,116,30);
            var dt=DateBox(dlg,146,149,UsageTime.Local(card.Until>0?card.Until:UsageTime.Now+86400,UsageTime.Beijing),
                card.Until>0,"北京时间到期");
            var west=Note(dlg,"",20,187,520,30,true);
            Action change=delegate{
                long until=dt.Checked?UsageTime.ToUtc(dt.Value,UsageTime.Beijing):0;
                west.Text=until>0?"美西时间      "+UsageTime.At(until,UsageTime.Pacific)+(until<=UsageTime.Now?"   已到期":""):
                    "未指定有效期，不触发定时提醒。";
            };
            dt.ValueChanged+=delegate{change();};change();
            Note(dlg,"勾选日期后按北京时间填写。确认仍可使用，请将状态改为「可用」。",20,224,520,45);
            Option(dlg,"取消",306,285,110).DialogResult=DialogResult.Cancel;
            Option(dlg,"确认保存",428,285,112,true).DialogResult=DialogResult.OK;
            if(dlg.ShowDialog(owner)!=DialogResult.OK)return false;
            long time=dt.Checked?UsageTime.ToUtc(dt.Value,UsageTime.Beijing):0;
            time-=time%60;
            if(card.Until!=time || card.Kind!=kind.Text)card.Notified=0;
            card.Kind=kind.Text;card.State=state.Text;card.Until=time;card.Seen=UsageTime.Now;
            card.Source=fromImage?"截图确认":"手动登记";
            return true;
        }
    }
    void AddGift(IWin32Window owner,ResetCard card,bool fromImage){
        if(!EditGift(owner,card,fromImage))return;
        var duplicate=book.Cards.FirstOrDefault(c=>!c.Removed && c.Kind==card.Kind && c.Until==card.Until && c.State!="已使用");
        if(duplicate!=null) {
            var choice=MessageBox.Show(owner,"已有相同类型和到期时间的记录。是否更新原记录？选择“否”可另存一张。","核对卡片",MessageBoxButtons.YesNoCancel);
            if(choice==DialogResult.Cancel)return;
            if(choice==DialogResult.Yes){
                card.Key=duplicate.Key;card.Notified=duplicate.Notified;
                book.Cards[book.Cards.IndexOf(duplicate)]=card;CommitBook(owner);return;
            }
        }
        if(book.Cards.Count>=200){MessageBox.Show(owner,"记录数量已达上限。请先清理历史记录。");return;}
        book.Cards.Add(card);CommitBook(owner);
    }
    void ManageUsageCards(){
        if(!BeginEdit())return;
        try{
            using(var dlg=UsageDialog("赠送重置卡",680,393)){
                Note(dlg,"按有效期排序。标记已用只更新本机记录，真正重置请在 Claude 内完成。",18,10,646,32,true);
                var list=new ListView{View=View.Details,FullRowSelect=true,MultiSelect=false,HideSelection=false,
                    AccessibleName="重置卡列表",HeaderStyle=ColumnHeaderStyle.Nonclickable};
                list.SetBounds(18,50,644,180);
                string[] cols={"类型","状态","到期 · 北京","到期 · 美西","来源"};
                int[] sizes={117,78,155,155,109};
                for(int i=0;i<cols.Length;i++)list.Columns.Add(cols[i],sizes[i]);
                dlg.Controls.Add(list);
                var advice=Note(dlg,"",18,239,640,75);
                var add=Option(dlg,"新增",18,336,94,true);var edit=Option(dlg,"核实 / 编辑",122,336,112);
                var use=Option(dlg,"标记已用",244,336,106);var del=Option(dlg,"删除记录",360,336,104);
                Option(dlg,"完成",552,336,110).DialogResult=DialogResult.OK;
                Func<ResetCard> selected=()=>list.SelectedItems.Count==0?null:list.SelectedItems[0].Tag as ResetCard;
                Action update=delegate{
                    var c=selected();edit.Enabled=del.Enabled=c!=null;use.Enabled=c!=null && c.Active(UsageTime.Now);
                    advice.Text=c==null?"还没有记录。点击「同步信息」核对重置卡。":
                        book.Suggest(c,UsageTime.Now)+"\n上次核实或记录（北京） "+UsageTime.Stamp(c.Seen)+
                        (c.Until>UsageTime.Now?"    剩余 "+UsageTime.Remaining(c.Until-UsageTime.Now):"");
                };
                Action rebuild=delegate{
                    list.Items.Clear();
                    foreach(var c in book.Ordered(UsageTime.Now)){
                        var row=list.Items.Add(new ListViewItem(new[]{c.Kind,c.Status(UsageTime.Now),
                            c.Until==0?"未知":UsageTime.At(c.Until,UsageTime.Beijing),
                            c.Until==0?"未知":UsageTime.At(c.Until,UsageTime.Pacific),c.Source}));
                        row.Tag=c;
                    }
                    if(list.Items.Count>0)list.Items[0].Selected=true;
                    update();
                };
                list.SelectedIndexChanged+=delegate{update();};
                add.Click+=delegate{AddGift(dlg,new ResetCard(),false);rebuild();};
                edit.Click+=delegate{
                    var c=selected();if(c==null)return;var copy=c.Copy();
                    if(EditGift(dlg,copy,false)){book.Cards[book.Cards.IndexOf(c)]=copy;CommitBook(dlg);rebuild();}
                };
                list.DoubleClick+=delegate{edit.PerformClick();};
                use.Click+=delegate{
                    var c=selected();if(c==null)return;
                    if(MessageBox.Show(dlg,"确认已在 Claude 中使用这张卡？此操作只更新本地记录。","标记已用",MessageBoxButtons.OKCancel)==DialogResult.OK){
                        c.State="已使用";c.Seen=UsageTime.Now;CommitBook(dlg);rebuild();
                    }
                };
                del.Click+=delegate{
                    var c=selected();if(c==null)return;
                    if(MessageBox.Show(dlg,"删除这条本机记录并停止提醒？","删除记录",MessageBoxButtons.OKCancel)==DialogResult.OK){
                        if(c.FromPage && c.Active(UsageTime.Now))c.Removed=true;
                        else book.Cards.Remove(c);
                        CommitBook(dlg);rebuild();
                    }
                };
                dlg.Shown+=delegate{rebuild();};
                dlg.ShowDialog(this);
            }
        }finally{EndEdit();}
    }

    sealed class HistoryPlot:UsageSurface {
        readonly UsageReader.Snapshot data;
        readonly int hours;
        internal HistoryPlot(UsageReader.Snapshot value,int period){
            data=value;hours=period;
            AccessibleName="近 "+period+" 小时的 5 小时已用比例变化   "+(data==null?"样本不足":data.Trend(hours));
        }
        protected override void OnPaint(PaintEventArgs e){
            var g=e.Graphics;
            g.SmoothingMode=SmoothingMode.AntiAlias;
            PanelFill(g,CanvasBg,10);
            int top=U(43),bottom=Height-U(18),left=U(47),right=Width-U(14);
            var points=data==null?null:data.Samples.Where(s=>s.u.fh.HasValue && s.t/1000>=data.At-hours*3600 && s.t/1000<=data.At).ToArray();
            using(var label=SurfaceFont(9f,FontStyle.Bold))
            using(var small=SurfaceFont(8.5f)){
                Write(g,"近 "+hours+" 小时",label,Ink,Box(13,6,78,24));
                if(points==null || points.Length<2){
                    Write(g,"暂无足够采样",Font,TextMuted,new Rectangle(0,top,Width,bottom-top),HorizontalAlignment.Center);
                    return;
                }
                Write(g,data.Trend(hours),small,BrandTeal,Box(88,6,209,24),HorizontalAlignment.Right);
                using(var grid=new Pen(CardBorder,ScaleFactor))
                using(var line=new Pen(BrandTeal,2f*ScaleFactor))
                using(var dot=new SolidBrush(BrandTeal)){
                    for(int i=0;i<3;i++){
                        int y=top+(bottom-top)*i/2;
                        g.DrawLine(grid,left,y,right,y);
                        Write(g,(100-i*50)+"%",small,TextMuted,new Rectangle(0,y-U(11),left-U(6),U(22)),HorizontalAlignment.Right);
                    }
                    PointF? last=null;
                    foreach(var sample in points){
                        var pt=new PointF(right-(data.At-sample.t/1000)*(right-left)/(3600f*hours),
                            bottom-sample.u.fh.Value*(bottom-top)/100f);
                        if(last.HasValue && pt.Y<=last.Value.Y)g.DrawLine(line,last.Value,pt);
                        float r=2f*ScaleFactor;
                        g.FillEllipse(dot,pt.X-r,pt.Y-r,2*r,2*r);
                        last=pt;
                    }
                }
            }
        }
    }
    static void DetailLabel(Form dlg,string text,int x,int y,int width,int height,float pt,Color color,bool bold=false,bool right=false){
        var c=new Label();
        PlaceLabel(c,text,x,y,width,height,pt,color,bold);
        if(right)c.TextAlign=ContentAlignment.MiddleRight;
        dlg.Controls.Add(c);
    }
    static string EntryStamp(string text,long at){
        return text==null?"—":text+(at>0?"  "+UsageTime.Stamp(at):"");
    }
    void UsageDetails(){
        if(editingUsage)return;
        editingUsage=true;
        try{
            using(var dlg=UsageDialog("用量与会话 · 数据来源",684,674)){
                long now=UsageTime.Now;
                DetailLabel(dlg,"额度明细",24,14,126,30,13f,Ink,true);
                DetailLabel(dlg,"记录时间均为北京时间",164,14,496,30,9f,TextMuted,false,true);
                DetailLabel(dlg,"范围",24,54,122,22,9f,TextMuted);
                DetailLabel(dlg,"已用 / 剩余",150,54,118,22,9f,TextMuted);
                DetailLabel(dlg,"重置时间",270,54,254,22,9f,TextMuted);
                DetailLabel(dlg,"距重置",530,54,130,22,9f,TextMuted,false,true);
                for(int i=0;i<3;i++){
                    var w=book.Windows[i];int y=80+i*57;
                    bool waiting=w.Waiting(now);
                    bool reset=w.Until>now;
                    DetailLabel(dlg,UsageTime.Names[i],24,y,124,25,9.5f,Ink,true);
                    DetailLabel(dlg,waiting?"等待更新":w.Used.HasValue?w.Used+"% / "+(100-w.Used.Value)+"%":"未同步",
                        150,y,115,25,9.5f,TextPrimary);
                    if(w.Seen>0)DetailLabel(dlg,EntryStamp(w.Source??"记录",w.Seen),24,y+25,236,22,8.75f,TextMuted);
                    if(reset){
                        string times="北京 "+UsageTime.Local(w.Until,UsageTime.Beijing).ToString("MM/dd HH:mm")+
                            "    美西 "+UsageTime.Local(w.Until,UsageTime.Pacific).ToString("MM/dd HH:mm");
                        DetailLabel(dlg,times,270,y,272,25,9.25f,TextPrimary);
                        DetailLabel(dlg,EntryStamp(ResetSource(w),w.TimeSeen),270,y+25,380,22,8.75f,TextMuted);
                        DetailLabel(dlg,UsageTime.Remaining(w.Until-now),544,y,116,25,9.5f,BrandTeal,true,true);
                    }else{
                        DetailLabel(dlg,waiting?"已到重置时间":"—",270,y,300,25,9.25f,TextMuted);
                    }
                }
                DetailLabel(dlg,cacheError??readError??SyncHint(),
                    24,249,636,32,9f,cacheError==null?TextMuted:Amber);
                DetailLabel(dlg,"5 小时用量趋势",24,291,200,28,11f,Ink,true);
                DetailLabel(dlg,"增幅只累计正向变化，跨重置时可能低于实际用量",228,291,432,28,8.75f,TextMuted,false,true);
                dlg.Controls.Add(new HistoryPlot(snapshot,1){Bounds=new Rectangle(24,327,310,123)});
                dlg.Controls.Add(new HistoryPlot(snapshot,24){Bounds=new Rectangle(350,327,310,123)});
                DetailLabel(dlg,"会话与套餐",24,464,173,27,11f,Ink,true);
                string versions=snapshot==null?"":"Desktop "+(installedDesktopVersion??snapshot.DesktopVersion)+
                    "     Code "+(installedCodeVersion??snapshot.CodeVersion);
                DetailLabel(dlg,versions,204,464,456,27,9f,TextMuted,false,true);
                DetailLabel(dlg,SessionLine(),24,497,636,25,9.5f,TextSecondary);
                DetailLabel(dlg,"套餐",24,528,184,20,8.75f,TextMuted);
                DetailLabel(dlg,EntryStamp(book.Plan,book.PlanAt),24,549,184,25,9.5f,TextPrimary);
                DetailLabel(dlg,"付费用量",216,528,196,20,8.75f,TextMuted);
                DetailLabel(dlg,EntryStamp(book.Balance,book.BalanceAt),216,549,196,25,9.5f,TextPrimary);
                DetailLabel(dlg,"付费开关",428,528,232,20,8.75f,TextMuted);
                DetailLabel(dlg,EntryStamp(book.CreditSwitch,book.SwitchAt),428,549,232,25,9.5f,TextPrimary);
                DetailLabel(dlg,book.CardPageAt>0?"最近读取重置卡页面  "+UsageTime.Stamp(book.CardPageAt):"点击「同步信息」核对重置卡和付费用量。",
                    24,583,636,26,9f,TextMuted);
                var manual=Option(dlg,"手动补录额度",24,620,144);
                manual.Enabled=cacheFile!=null && !cacheDamaged;
                manual.Click+=delegate{dlg.DialogResult=DialogResult.Yes;};
                Option(dlg,"关闭",544,620,116,true).DialogResult=DialogResult.OK;
                if(dlg.ShowDialog(this)==DialogResult.Yes)EditWindows(null);
            }
        }finally{EndEdit();}
    }
    void EditWindows(UsageReport report){
        bool image=report!=null;
        using(var dlg=UsageDialog(image?"核对截图中的用量":"手动补录用量",596,348)){
            Note(dlg,"按北京时间核对重置日期和时刻，仅更新已勾选的值。",20,13,558,35,true);
            Note(dlg,"额度",20,53,110,26);
            Note(dlg,"更新已用比例",145,53,152,26);
            Note(dlg,"更新重置时间（北京）",328,53,249,26);
            var include=new CheckBox[3];var numbers=new NumericUpDown[3];var times=new DateTimePicker[3];
            for(int i=0;i<3;i++){
                var w=image?report.Windows[i]:book.Windows[i];
                int y=89+47*i;
                Note(dlg,UsageTime.Names[i],20,y,115,30,true);
                include[i]=new CheckBox{Checked=image && w.Used.HasValue,AccessibleName=UsageTime.Names[i]+" 更新比例"};
                include[i].SetBounds(150,y,24,28);dlg.Controls.Add(include[i]);
                numbers[i]=new NumericUpDown{Minimum=0,Maximum=100,Value=w.Used??0,AccessibleName=UsageTime.Names[i]+" 百分比"};
                numbers[i].SetBounds(178,y,86,30);dlg.Controls.Add(numbers[i]);
                Note(dlg,"%",270,y,35,30);
                times[i]=DateBox(dlg,328,y,UsageTime.Local(w.Until>0?w.Until:UsageTime.Now,UsageTime.Beijing),
                    image && w.Until>0,UsageTime.Names[i]+" 北京重置时间");
            }
            Note(dlg,image?"识别结果可能有误，保存前请与原图逐项核对。":"输入 0 到 100 的已用比例，仅勾选你想补录的字段。",20,225,552,39);
            Option(dlg,"取消",318,285,116).DialogResult=DialogResult.Cancel;
            Option(dlg,"确认保存",446,285,126,true).DialogResult=DialogResult.OK;
            if(dlg.ShowDialog(this)!=DialogResult.OK)return;
            string source=image?"截图确认":"手动登记";long now=UsageTime.Now;
            for(int i=0;i<3;i++){
                var w=book.Windows[i];
                if(include[i].Checked){w.Used=(int)numbers[i].Value;w.Seen=now;w.Source=source;}
                if(times[i].Checked){w.Until=UsageTime.ToUtc(times[i].Value,UsageTime.Beijing);w.Until-=w.Until%60;w.TimeSeen=now;w.TimeSource=source;}
            }
            CommitBook(this);
        }
    }
    static Image ChooseScreenshot(IWin32Window owner){
        var answer=MessageBox.Show(owner,"从剪贴板粘贴一张截图？\n选择“否”可从文件打开。只在本机识别，不保存图片。","导入截图",MessageBoxButtons.YesNoCancel);
        if(answer==DialogResult.Cancel)return null;
        if(answer==DialogResult.Yes){
            var bitmap=Clipboard.GetImage();
            if(bitmap==null)MessageBox.Show(owner,"剪贴板中没有图片。");
            return bitmap;
        }
        using(var dialog=new OpenFileDialog{Filter="截图|*.png;*.jpg;*.jpeg;*.bmp",CheckFileExists=true,Multiselect=false}){
            if(dialog.ShowDialog(owner)!=DialogResult.OK)return null;
            if(new FileInfo(dialog.FileName).Length>24*1024*1024)throw new InvalidDataException();
            return Image.FromFile(dialog.FileName);
        }
    }
    async Task ImportScreenshot(){
        if(!BeginEdit())return;
        try{
            byte[] pixels;
            using(var image=ChooseScreenshot(this)){
                if(image==null)return;
                if((long)image.Width*image.Height>20000000)throw new InvalidDataException();
                using(var stream=new MemoryStream()){
                    image.Save(stream,System.Drawing.Imaging.ImageFormat.Png);
                    pixels=stream.ToArray();
                }
            }
            importUsage.Text="识别中…";RenderUsage();
            string text=await Task.Run(()=>UsageOcr.Read(pixels));
            if(IsDisposed || Disposing)return;
            long now=UsageTime.Now;
            var report=new UsageReport();
            long expiry=0;
            foreach(var row in text.Split('\n')){
                if(Regex.IsMatch(row,@"到期|GMT|UTC|expir",RegexOptions.IgnoreCase))
                    expiry=Math.Max(expiry,UsageTime.Parse(row,now,snapshot==null?null:snapshot.Zone,-1));
                if(UsageLabels.Slot(row)>=0)UsageLabels.Window(report,row,now,snapshot==null?null:snapshot.Zone);
            }
            if(Regex.IsMatch(text,@"免费重置|到期|限额重置|Reset for free|expir",RegexOptions.IgnoreCase) ||
                (expiry>0 && report.Windows.All(w=>!w.Used.HasValue))){
                AddGift(this,new ResetCard{Until=expiry,Kind=UsageLabels.Kind(text)},true);
            }else if(report.Windows.Any(w=>w.Until>0 || w.Used.HasValue))EditWindows(report);
            else MessageBox.Show(this,"未能识别额度或到期时间。请截取清晰的用量区域，或手动登记。");
        }catch(Exception){
            if(!IsDisposed)MessageBox.Show(this,"未能完成本机识别，请检查图片尺寸和 Windows 中文 OCR 组件，或手动登记。");
        }finally{
            if(!IsDisposed)importUsage.Text="导入截图";
            EndEdit();
        }
    }
}
