using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Automation;
using AE=System.Windows.Automation.AutomationElement;
using CT=System.Windows.Automation.ControlType;

// Keep the inexpensive local poll independent from opening a native quota panel.
internal sealed class UsageSchedule {
    string scope;
    long processStart,nextQuota,nextSettings,retryAfter;
    int? five,weekly;
    public long LastFull {get;private set;}
    public bool Requested {get;private set;}
    public void Request(){Requested=true;}
    public void Observe(UsageReader.Snapshot s,UsageBook b){
        if(scope!=s.Scope || processStart!=s.ProcessStart){
            scope=s.Scope;processStart=s.ProcessStart;
            LastFull=nextQuota=nextSettings=retryAfter=0;five=weekly=null;
        }
        int? f=s.HistoryReport.Windows[0].Used,w=s.HistoryReport.Windows[1].Used;
        if(LastFull>0 && ((five!=f || weekly!=w) || b.Windows.Any(x=>x.Waiting(s.At))))
            nextQuota=Math.Min(nextQuota,LastFull+60);
        five=f;weekly=w;
    }
    public bool QuotaDue(long now){return Requested || (now>=retryAfter && (now>=nextQuota || SettingsDue(now)));}
    public bool SettingsDue(long now){return Requested || now>=nextSettings;}
    public void Record(UsageReport r,long now){
        bool complete=r.Complete(now);
        if(complete){LastFull=now;nextQuota=now+600;retryAfter=0;}
        else if(r.OpenedQuota)nextQuota=retryAfter=now+120;
        if(r.VerifiedSettings)nextSettings=now+3600;
        else if(r.OpenedSettings || (r.OpenedQuota && (Requested || nextSettings<=now)))nextSettings=now+300;
        if(r.OpenedQuota || (complete && r.VerifiedSettings))Requested=false;
    }
    public string Status(UsageBook book,long now) {
        int ready=book.Windows.Count(x=>x.Fresh(now) && x.Until>now && x.TimeSeen>=now-1200);
        if(ready!=3 || LastFull<=0 || LastFull<now-1200)
            return ready==3?"保留上次额度 · 等待更新":"额度 "+ready+"/3 · 自动补读中";
        return "额度 3/3  ·  "+UsageTime.Local(LastFull,UsageTime.Beijing).ToString("HH:mm:ss");
    }
}

internal static partial class UsageReader {
    [StructLayout(LayoutKind.Sequential)]
    struct InputInfo { public uint Size,Tick; }
    [DllImport("user32.dll")]static extern bool GetLastInputInfo(ref InputInfo info);
    [DllImport("user32.dll")]static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")]static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")]static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")]static extern uint GetWindowThreadProcessId(IntPtr window,out int pid);
    [DllImport("user32.dll")]static extern IntPtr GetAncestor(IntPtr window,uint flags);
    static uint LastInput(){
        var info=new InputInfo{Size=8};
        return GetLastInputInfo(ref info)?info.Tick:unchecked((uint)Environment.TickCount);
    }
    internal static bool Ready(Snapshot s) {
        if(s==null || s.Handle==IntPtr.Zero || !IsWindowVisible(s.Handle) || IsIconic(s.Handle))return false;
        IntPtr fg=GetForegroundWindow();
        int pid;
        GetWindowThreadProcessId(fg,out pid);
        return pid==s.DesktopPid && (fg==s.Handle || GetAncestor(fg,2)==s.Handle) &&
            unchecked((uint)Environment.TickCount-LastInput())>=2500;
    }
    static AE[] Find(AE root,CT type,params string[] names) {
        Condition byType=Match(AE.ControlTypeProperty,type);
        if(names.Length>0){
            var conditions=names.Select(n=>(Condition)Match(AE.NameProperty,n)).ToArray();
            byType=new AndCondition(byType,conditions.Length==1?conditions[0]:new OrCondition(conditions));
        }
        return root.FindAll(TreeScope.Descendants,byType).Cast<AE>().ToArray();
    }
    static T Pattern<T>(AE element,AutomationPattern pattern) where T:class {
        object value;
        return element!=null && element.TryGetCurrentPattern(pattern,out value)?value as T:null;
    }
    static bool Class(AE element,string token) {
        return element!=null && (element.Current.ClassName??"").Split(' ').Contains(token);
    }
    static bool IsTrigger(AE button,int pid){
        var c=button.Current;
        string name=c.Name;
        if(name.Length>150 || !Regex.IsMatch(name,@"^(用量[：:]|Usage:|Plan usage:)",RegexOptions.IgnoreCase) ||
           c.ProcessId!=pid || !c.IsEnabled || c.IsOffscreen || c.FrameworkId!="Chrome" ||
           !Class(button,"cds-reset"))return false;
        var parent=TreeWalker.RawViewWalker.GetParent(button);
        return parent!=null && Class(TreeWalker.RawViewWalker.GetParent(parent),"df-footer-row");
    }
    static bool IsQuota(AE dialog,int pid){
        return dialog.Current.ProcessId==pid && Class(dialog,"bg-surface-popover") &&
            Find(dialog,CT.Text,"套餐使用限额","Plan usage limits").Length==1;
    }
    static bool IsSettings(AE dialog,int pid){
        return dialog.Current.ProcessId==pid && Class(dialog,"cds-dialog") &&
            (dialog.Current.Name=="设置" || dialog.Current.Name=="Settings");
    }
    internal static bool AllowedUsageLink(string name,string location){
        return (name=="查看全部：设置中的用量" || name=="View all: Usage in Settings" ||
            name=="View all: Usage in settings" || name=="View all") &&
            location=="https://claude.ai/settings/usage";
    }
    // Chromium often exposes no separate percentage label. The accessible progress bar
    // supplies a localized value and a range. Treat a missing or conflicting value as unknown.
    internal static int? MeterValue(string caption,double minimum,double maximum,double value) {
        string text=UsageTime.Normalize(caption);
        var percent=Regex.Match(text,@"^(?:已使用|已用|used)?(100|\d{1,2})%(?:used)?$",RegexOptions.IgnoreCase);
        if(text!="" && !percent.Success)return null;
        bool range=minimum==0 && maximum==100 && value>=0 && value<=100;
        if(percent.Success){
            int n=Int32.Parse(percent.Groups[1].Value);
            return range && Math.Abs(n-value)>1?null:(int?)n;
        }
        return range?(int?)Math.Round(value,MidpointRounding.AwayFromZero):null;
    }
    static int? ReadMeter(AE meter) {
        var text=Pattern<ValuePattern>(meter,ValuePattern.Pattern);
        var range=Pattern<RangeValuePattern>(meter,RangeValuePattern.Pattern);
        string label=text==null?"":text.Current.Value;
        if(range==null)return MeterValue(label,0,0,0);
        var r=range.Current;
        return MeterValue(label,r.Minimum,r.Maximum,r.Value);
    }
    static int MeterSlot(string label){
        string s=UsageTime.Normalize(label).ToLowerInvariant();
        if(new[]{"5小时限额","5小时","当前会话","5-hourlimit","5hourlimit","currentsession"}.Contains(s))return 0;
        if(new[]{"每周·所有模型","所有模型","每周·全部模型","本周","weekly·allmodels","allmodels","thisweek"}.Contains(s))return 1;
        if(new[]{"每周·fable","fable","weekly·fable","weeklyfable"}.Contains(s))return 2;
        return -1;
    }
    internal static void Meter(UsageReport report,string name,int? used,string reset,Snapshot s) {
        int i=MeterSlot(name);
        if(i<0 || !used.HasValue)return;
        var slot=new UsageWindow{Used=used,Seen=s.At,Source="窗口"};
        long until=UsageTime.Parse(reset??"",s.At,s.Zone,i);
        if(until>0){
            slot.Until=until;slot.TimeSeen=s.At;
            slot.TimeSource=Regex.IsMatch(reset,"UTC|GMT",RegexOptions.IgnoreCase)?"窗口":"窗口推算";
        }
        report.Windows[i].Merge(slot,s.At);
    }
    static void ReadMeters(AE panel,Snapshot s,UsageReport report) {
        var filter=new OrCondition(Match(AE.ControlTypeProperty,CT.Text),
            Match(AE.ControlTypeProperty,CT.Button),Match(AE.ControlTypeProperty,CT.ProgressBar));
        int pending=-1;
        string reset=null;
        foreach(AE el in panel.FindAll(TreeScope.Descendants,filter).Cast<AE>().Take(120)){
            var c=el.Current;
            string name=c.Name??"";
            if(c.ControlType==CT.ProgressBar){
                int i=MeterSlot(name);
                if(i>=0)Meter(report,name,ReadMeter(el),pending==i?reset:null,s);
                pending=-1;reset=null;continue;
            }
            int heading=MeterSlot(name);
            if(heading>=0){pending=heading;reset=null;}
            if(pending>=0 && name.Length<90 && Regex.IsMatch(name,"重置|reset",RegexOptions.IgnoreCase))reset=name;
            if(Regex.IsMatch(name,"^(Ultra|Pro|Max|Team|Enterprise|Free)$",RegexOptions.IgnoreCase))report.Plan=name;
        }
    }

    internal static bool KnownOffer(string title){
        return Regex.IsMatch(UsageTime.Normalize(title),@"^(完全重置|5小时重置|每周重置|Fable重置|fullreset|5-hourreset|weeklyreset|fablereset|fablelimitreset)$",RegexOptions.IgnoreCase);
    }
    internal static ResetCard Offer(string title,string date,string button,bool enabled,Snapshot s){
        if(!KnownOffer(title))return null;
        string kind=UsageLabels.Kind(title);
        string label=UsageTime.Normalize(button);
        bool same=String.Equals(label,UsageTime.Normalize("免费重置 "+title),StringComparison.OrdinalIgnoreCase) ||
            String.Equals(label,UsageTime.Normalize("Reset for free "+title),StringComparison.OrdinalIgnoreCase) ||
            String.Equals(label,"Resetforfree",StringComparison.OrdinalIgnoreCase) || label=="免费重置";
        long until=UsageTime.Parse(date,s.At,s.Zone,-1);
        bool confirmed=enabled && same && until>s.At && Regex.IsMatch(UsageTime.Normalize(date),@"(?:GMT|UTC)[+-]",RegexOptions.IgnoreCase);
        return new ResetCard{Kind=kind,Until=until,Seen=s.At,Source="用量页",FromPage=true,State=confirmed?"可用":"待核实"};
    }
    static bool UsageTab(AE dlg){
        return Find(dlg,CT.Text,"使用情况","用量","Usage").Length>0;
    }
    static bool ReadSettings(AE dlg,Snapshot s,UsageReport report) {
        if(!UsageTab(dlg))return false;
        var credit=Find(dlg,CT.Text,"用量额度","Usage credits");
        if(credit.Length!=1)return false; // the dialog is still loading, or a different tab is active
        var reset=Find(dlg,CT.Text,"限额重置","Limit resets");
        var toggle=Find(dlg,CT.Button,"用量额度","Usage credits");
        if(toggle.Length==1){
            var pattern=Pattern<TogglePattern>(toggle[0],TogglePattern.Pattern);
            if(pattern!=null){
                var value=pattern.Current.ToggleState;
                if(value!=ToggleState.Indeterminate)report.CreditSwitch=value==ToggleState.On?"已开启":"已关闭";
            }
        }
        // Read money only from the credits section. Promotional amounts and other
        // model-specific progress bars must not be mistaken for the paid balance.
        var walker=TreeWalker.RawViewWalker;
        AE node=credit[0];
        for(int n=0;n<4;n++){
            node=walker.GetParent(node);
            if(node==null || node.Current.ControlType==CT.Window)break;
            var entries=Find(node,CT.Text);
            if(entries.Length>18)break;
            var amount=entries.Select(x=>UsageTime.Normalize(x.Current.Name)).Where(x=>
                Regex.IsMatch(x,@"^(?:US)?\$\d{1,6}(?:\.\d{1,2})?$")).ToArray();
            if(amount.Length==1){report.Balance=amount[0];break;}
        }
        if(reset.Length>1 || (reset.Length==0 && Find(dlg,CT.ProgressBar,"当前会话","Current session","本周","This week").Length==0))return false;
        var offers=new List<ResetCard>();
        if(reset.Length==1){
            var section=walker.GetParent(reset[0]);
            if(section==null || section.Current.ControlType!=CT.Group)return false;
            var groups=Find(section,CT.Group).Where(x=>KnownOffer(x.Current.Name)).Take(201).ToArray();
            if(groups.Length==0 || groups.Length>200)return false;
            foreach(AE group in groups){
                string title=group.Current.Name;
                var lines=Find(group,CT.Text).Select(x=>x.Current.Name).ToArray();
                var expiry=lines.Where(x=>x.Length<120 && Regex.IsMatch(x,"到期|有效期|expir",RegexOptions.IgnoreCase)).ToArray();
                var buttons=Find(group,CT.Button).Where(x=>Regex.IsMatch(x.Current.Name,"^(免费重置|Reset for free)",RegexOptions.IgnoreCase)).ToArray();
                if(!lines.Contains(title) || expiry.Length>1 || buttons.Length>1)return false;
                // Inspect the offer button's state only. Never invoke it.
                var card=Offer(title,expiry.FirstOrDefault()??"",buttons.Length==1?buttons[0].Current.Name:"",
                    buttons.Length==1 && buttons[0].Current.IsEnabled,s);
                if(card==null)return false;
                offers.Add(card);
            }
        }
        ReadMeters(dlg,s,report);
        report.Cards=offers;
        report.VerifiedSettings=report.CardPage=report.CardPageComplete=true;
        return true;
    }
    static void CheckOffers(AE window,AE popup,Snapshot s,UsageReport report,uint input,Func<bool> cancelled) {
        var links=Find(popup,CT.Hyperlink);
        if(links.Length!=1 || !links[0].Current.IsEnabled || links[0].Current.IsOffscreen)return;
        var address=Pattern<ValuePattern>(links[0],ValuePattern.Pattern);
        var open=Pattern<InvokePattern>(links[0],InvokePattern.Pattern);
        if(address==null || open==null || !AllowedUsageLink(links[0].Current.Name,address.Current.Value) ||
           links[0].Current.ProcessId!=s.DesktopPid || cancelled() || !Ready(s) || input!=LastInput())return;
        // Only the verified link in the sidebar popover, never an arbitrary chat link.
        AE owned=null;
        report.OpenedSettings=true;
        var watch=Stopwatch.StartNew();
        try{
            open.Invoke();
            do{
                Thread.Sleep(75);
                if(input!=LastInput())break;
                var dialogs=Find(window,CT.Window,"设置","Settings");
                if(dialogs.Length!=1 || !IsSettings(dialogs[0],s.DesktopPid))continue;
                if(owned!=null && !owned.Equals(dialogs[0]))break;
                owned=dialogs[0];
                if(cancelled() || ReadSettings(owned,s,report))break;
            }while(watch.ElapsedMilliseconds<2350);
        }finally{
            // Never close an existing settings dialog, a different tab or a dialog in use.
            if(owned!=null && input==LastInput() && IsSettings(owned,s.DesktopPid) && UsageTab(owned)){
                var close=Find(owned,CT.Button,"关闭","Close","关闭设置","Close settings");
                if(close.Length==1 && close[0].Current.IsEnabled && !close[0].Current.IsOffscreen){
                    var action=Pattern<InvokePattern>(close[0],InvokePattern.Pattern);
                    if(action!=null && input==LastInput())action.Invoke();
                }
            }
        }
    }
    static void OpenQuota(AE window,AE trigger,Snapshot s,UsageReport report,bool settings,Func<bool> cancelled){
        var expand=Pattern<ExpandCollapsePattern>(trigger,ExpandCollapsePattern.Pattern);
        if(expand==null || expand.Current.ExpandCollapseState!=ExpandCollapseState.Collapsed)return;
        var focused=AE.FocusedElement;
        uint input=LastInput();
        if(!Ready(s) || cancelled() || !IsTrigger(trigger,s.DesktopPid))return;
        var watch=Stopwatch.StartNew();
        try{
            report.OpenedQuota=true;
            expand.Expand();
            do{
                Thread.Sleep(65);
                if(cancelled() || input!=LastInput())break;
                var dialogs=Find(window,CT.Window);
                if(dialogs.Length!=1 || !IsQuota(dialogs[0],s.DesktopPid) ||
                   expand.Current.ExpandCollapseState!=ExpandCollapseState.Expanded)continue;
                var popup=dialogs[0];
                ReadMeters(popup,s,report);
                if(!report.Windows[1].Used.HasValue && watch.ElapsedMilliseconds<600)continue;
                if(settings)CheckOffers(window,popup,s,report,input,cancelled);
                break;
            }while(watch.ElapsedMilliseconds<950);
        }finally{
            // Settings animates out before the sidebar regains its accessibility tree.
            // A cached Chromium Collapse action during that transition can reopen the popup.
            if(report.OpenedSettings)Thread.Sleep(320);
            if(input==LastInput()){
                var remaining=Find(window,CT.Window);
                if(remaining.Length==1 && IsQuota(remaining[0],s.DesktopPid)){
                    var current=Pattern<ExpandCollapsePattern>(trigger,ExpandCollapsePattern.Pattern);
                    if(current!=null && current.Current.ExpandCollapseState==ExpandCollapseState.Expanded &&
                       input==LastInput() && IsTrigger(trigger,s.DesktopPid)){
                        current.Collapse();
                        Thread.Sleep(220);
                    }
                }
                if(input==LastInput() && Ready(s) && focused!=null && focused.Current.ProcessId==s.DesktopPid &&
                    focused.Current.IsKeyboardFocusable && !focused.Current.IsOffscreen && !focused.Current.HasKeyboardFocus &&
                    Find(window,CT.Window).Length==0 && input==LastInput())focused.SetFocus();
            }
        }
    }
    public static UsageReport ReadPanel(Snapshot s,string root,bool due,bool settings,Func<bool> cancelled) {
        var report=new UsageReport();
        if(s.Handle==IntPtr.Zero || IsIconic(s.Handle) || cancelled() || !SameDesktop(s,root,false))return report;
        var window=AE.FromHandle(s.Handle);
        if(window.Current.ProcessId!=s.DesktopPid)throw new InvalidOperationException();
        var dialogs=Find(window,CT.Window);
        foreach(var dlg in dialogs.Take(6)){
            if(IsQuota(dlg,s.DesktopPid))ReadMeters(dlg,s,report);
            if(IsSettings(dlg,s.DesktopPid))ReadSettings(dlg,s,report);
        }
        var triggers=Visible(window,Match(AE.ControlTypeProperty,CT.Button)).Take(512)
            .Where(b=>IsTrigger(b,s.DesktopPid)).Take(2).ToArray();
        if(triggers.Length==1){
            UsageLabels.Window(report,triggers[0].Current.Name,s.At,s.Zone);
            if(due && dialogs.Length==0 && Ready(s) && SameDesktop(s,root,true) &&
               Find(window,CT.Window).Length==0 && Find(window,CT.Menu).Length==0){
                try{OpenQuota(window,triggers[0],s,report,settings,cancelled);}
                catch(ElementNotAvailableException){ /* A closing dialog can invalidate its UIA node. */ }
                catch(InvalidOperationException){ /* Keep any validated fields, retry later. */ }
                catch(COMException){ /* Electron rebuilt its accessibility tree. */ }
            }
        }
        if(!SameDesktop(s,root,true))throw new InvalidOperationException();
        return report;
    }
}
