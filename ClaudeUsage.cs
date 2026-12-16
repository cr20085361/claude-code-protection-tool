using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

// Only normalized measurements are persisted. All timestamps in this model are UTC seconds.
internal sealed class UsageWindow {
    public int? Used;
    public long Seen, Until, TimeSeen;
    public string Source, TimeSource;
    public bool Waiting(long now) { return Until>0 && Until<=now; }
    public bool Fresh(long now) { return Seen>0 && now>=Seen-60 && now-Seen<=1200 && !Waiting(now); }
    public void Merge(UsageWindow reading,long now) {
        if(reading==null)return;
        bool next=Waiting(now) && reading.Seen>=Until && reading.Seen>Seen;
        if(reading.Used.HasValue && reading.Seen>=Seen && reading.Seen<=now+60 && reading.Used>=0 && reading.Used<=100) {
            if((next && reading.Until==0 && (reading.Used==0 || reading.Used<Used || reading.Source=="历史")) ||
                (reading.Seen>Seen && reading.Used<Used && reading.Until==0 && Until>now && reading.Source=="历史")) {
                Until=TimeSeen=0; TimeSource=null;
            }
            Used=reading.Used; Seen=reading.Seen; Source=reading.Source;
        }
        if(reading.Until>now && reading.TimeSeen>=TimeSeen){
            Until=reading.Until; TimeSeen=reading.TimeSeen; TimeSource=reading.TimeSource;
        }
    }
}
internal sealed class ResetCard {
    public string Key=Guid.NewGuid().ToString("N"), Kind="完全重置", State="待核实", Source="手动登记";
    public long Until, Seen;
    public int Notified;
    public bool Removed,FromPage;
    public string Status(long now) { return State=="已使用" ? State : Until>0 && now>=Until ? "已到期" : State; }
    public bool Active(long now) {return !Removed && (Status(now)=="可用" || Status(now)=="待核实");}
    public int Due(long now) {
        if(Removed || Status(now)!="可用" || Until==0)return 0;
        long s=Until-now;
        int stage=s<=1800?3:s<=10800?2:s<=86400?1:0;
        return stage>Notified?stage:0;
    }
    public ResetCard Copy(){return (ResetCard)MemberwiseClone();}
}
internal sealed class UsageBook {
    public int Schema=1;
    public UsageWindow[] Windows={new UsageWindow(),new UsageWindow(),new UsageWindow()};
    public List<ResetCard> Cards=new List<ResetCard>();
    public string Plan, Balance, CreditSwitch;
    public long PlanAt, BalanceAt, SwitchAt, CardPageAt;
    public bool Notify=true,AutoCollect=true;
    public IEnumerable<ResetCard> Ordered(long now){
        return Cards.Where(c=>!c.Removed).OrderBy(c=>c.Active(now)?0:1).ThenBy(c=>c.Until==0?long.MaxValue:c.Until);
    }
    public void Apply(UsageReport report,long now) {
        for(int i=0;i<Windows.Length;i++)Windows[i].Merge(report.Windows[i],now);
        if(report.Plan!=null){Plan=report.Plan;PlanAt=now;}
        if(report.Balance!=null){Balance=report.Balance;BalanceAt=now;}
        if(report.CreditSwitch!=null){CreditSwitch=report.CreditSwitch;SwitchAt=now;}
        if(!report.CardPage)return;
        CardPageAt=now;
        var matched=new HashSet<ResetCard>();
        foreach(var card in report.Cards){
            // One entry per occurrence, including multiple identical offers. A deletion is a tombstone.
            var existing=Cards.FirstOrDefault(c=>!matched.Contains(c) && c.Kind==card.Kind && c.Until==card.Until);
            if(existing==null) {
                if(Cards.Count>=200)continue;
                existing=card; Cards.Add(card);
            }
            matched.Add(existing);
            if(existing.Removed || existing.State=="已使用")continue;
            // Only a matching, enabled offer in the native account dialog can confirm a screenshot.
            if(existing.Source=="截图预填" && existing.State=="待核实" &&
               !(report.VerifiedSettings && card.State=="可用" && card.Until>now)){
                existing.FromPage=true;continue;
            }
            existing.State=card.State;existing.Seen=now;existing.Source="用量页";existing.FromPage=true;
        }
        if(report.CardPageComplete)
            foreach(var c in Cards.Where(c=>c.Active(now) && !matched.Contains(c) && c.FromPage))
                c.State="待核实";
    }
    public string Suggest(ResetCard card,long now) {
        if(card.Status(now)=="待核实")return "点击「同步信息」核实。确认可用后才会发送提醒。";
        if(!card.Active(now))return "此卡不再提醒。";
        int[] slots=card.Kind=="5 小时重置"?new[]{0}:card.Kind=="每周重置"?new[]{1}:
            card.Kind=="Fable 重置"?new[]{2,0}:card.Kind=="完全重置"?new[]{0,1,2}:new int[0];
        var applicable=slots.Where(i=>Windows[i].Used.HasValue && Windows[i].Fresh(now)).ToArray();
        var early=slots.Where(i=>card.Until>0 && Windows[i].Until>card.Until).ToArray();
        bool soon=card.Until>0 && card.Until-now<=86400;
        string prefix=early.Length==0?"":"早于"+(early[0]==0?" 5 小时":early[0]==2?" Fable 每周":"每周")+"重置到期。";
        if(applicable.Any(i=>Windows[i].Used>=80) && soon)
            return prefix+"已用达 "+applicable.Max(i=>Windows[i].Used)+"%，仍需使用时可考虑此卡。";
        if(early.Length>0)return prefix+"请留意有效期，使用前核对适用范围。";
        if(applicable.Length>0 && applicable.All(i=>Windows[i].Until>now && Windows[i].Until-now<=3600) &&
            card.Until>now+86400)return "自然重置已临近，卡片还有充足时间，可先保留。";
        return "需要时在 Claude 设置的「用量」页使用，重置后无法撤销。";
    }
    public static UsageBook Load(string file) {
        if(!File.Exists(file))return new UsageBook();
        var b=UsageReader.Read<UsageBook>(file,256*1024);
        if(b==null || b.Schema!=1 || b.Windows==null || b.Windows.Length!=3 || b.Cards==null ||
           b.Cards.Count>200 || b.Windows.Any(w=>w==null || w.Used<0 || w.Used>100 ||
            !UsageTime.Valid(w.Until) || !UsageTime.Valid(w.Seen) || !UsageTime.Valid(w.TimeSeen)) ||
           b.Cards.Any(c=>c==null || !UsageTime.Valid(c.Until) || !UsageTime.Valid(c.Seen) ||
               !UsageTime.Kinds.Contains(c.Kind) || !UsageTime.States.Contains(c.State) ||
               c.Notified<0 || c.Notified>3 || String.IsNullOrEmpty(c.Key)) ||
           b.Cards.Select(c=>c.Key).Distinct().Count()!=b.Cards.Count ||
           !UsageTime.Valid(b.BalanceAt) || !UsageTime.Valid(b.PlanAt) || !UsageTime.Valid(b.SwitchAt) ||
           !UsageTime.Valid(b.CardPageAt))throw new InvalidDataException();
        return b;
    }
    public static void Save(string file,string json) {
        if(Encoding.UTF8.GetByteCount(json)>256*1024)throw new InvalidDataException();
        string tmp=file+"."+Guid.NewGuid().ToString("N")+".tmp";
        try {
            using(var fs=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None))
            using(var writer=new StreamWriter(fs,new UTF8Encoding(false)))writer.Write(json);
            if(File.Exists(file))File.Replace(tmp,file,null);else File.Move(tmp,file);
        } finally {if(File.Exists(tmp))File.Delete(tmp);}
    }
}
internal sealed class UsageReport {
    public UsageWindow[] Windows={new UsageWindow(),new UsageWindow(),new UsageWindow()};
    public List<ResetCard> Cards=new List<ResetCard>();
    public bool CardPage,CardPageComplete,VerifiedSettings,OpenedQuota,OpenedSettings;
    public bool Complete(long now) {
        return Windows.All(w=>w.Used.HasValue && w.Seen==now && w.Until>now && w.TimeSeen==now);
    }
    public string Plan,Balance,CreditSwitch;
}
internal static class UsageTime {
    public static readonly string[] Kinds={"完全重置","5 小时重置","每周重置","Fable 重置","其他重置"};
    public static readonly string[] States={"待核实","可用","已使用"};
    public static readonly string[] Names={"5 小时","每周 · 全部","每周 · Fable"};
    public static readonly TimeZoneInfo Beijing=TimeZoneInfo.FindSystemTimeZoneById("China Standard Time");
    public static readonly TimeZoneInfo Pacific=TimeZoneInfo.FindSystemTimeZoneById("Pacific Standard Time");
    public static readonly CultureInfo Chinese=CultureInfo.GetCultureInfo("zh-CN");
    public static long Now { get {return DateTimeOffset.UtcNow.ToUnixTimeSeconds();} }
    public static bool Valid(long t){return t>=0 && t<253402214400L;}
    public static DateTime Local(long utc,TimeZoneInfo zone){
        return TimeZoneInfo.ConvertTime(DateTimeOffset.FromUnixTimeSeconds(utc),zone).DateTime;
    }
    public static string At(long utc,TimeZoneInfo zone) {
        return Local(utc,zone).ToString("MM/dd ddd HH:mm",Chinese);
    }
    public static string Stamp(long utc) {
        return utc<=0?"未同步":Local(utc,Beijing).ToString("MM/dd HH:mm");
    }
    public static string Remaining(long seconds) {
        if(seconds<=0)return "已到期";
        var time=TimeSpan.FromSeconds(seconds);
        if(time.Days>0)return time.Days+"天 "+time.ToString(@"hh\:mm");
        return time.ToString(@"hh\:mm\:ss");
    }
    public static long ToUtc(DateTime wall,TimeZoneInfo zone) {
        wall=DateTime.SpecifyKind(wall,DateTimeKind.Unspecified);
        if(zone.IsInvalidTime(wall) || zone.IsAmbiguousTime(wall))return 0;
        return new DateTimeOffset(TimeZoneInfo.ConvertTimeToUtc(wall,zone)).ToUnixTimeSeconds();
    }
    static readonly Regex Offset=new Regex(@"(?:UTC|GMT)([+-])(1[0-4]|0\d|\d)(?::([0-5]\d))?",RegexOptions.IgnoreCase);
    public static TimeZoneInfo Zone(string text,TimeZoneInfo fallback) {
        var m=Offset.Match(text);
        if(!m.Success)return Regex.IsMatch(text,"GMT|UTC",RegexOptions.IgnoreCase)?null:fallback;
        int mins=m.Groups[3].Success?Int32.Parse(m.Groups[3].Value):0;
        int total=60*Int32.Parse(m.Groups[2].Value)+mins;
        if(mins>59 || total>840)return null;
        return TimeZoneInfo.CreateCustomTimeZone(m.Value,TimeSpan.FromMinutes((m.Groups[1].Value=="-"?-1:1)*total),m.Value,m.Value);
    }
    public static string Normalize(string text) {
        return Regex.Replace((text??"").Normalize(NormalizationForm.FormKC),@"\s+","").Replace('−','-').Replace('–','-');
    }
    // A clock-only label is never an authoritative timestamp. Reject old labels, DST gaps and repeated hours.
    public static long Parse(string raw,long now,TimeZoneInfo fallback,int slot) {
        string text=Normalize(raw);
        var zone=Zone(text,fallback);
        if(zone==null)return 0;
        var bare=Offset.Replace(text," ");
        var clock=Regex.Match(bare,@"(?<!\d)(上午|下午)?(\d{1,2}):([0-5]\d)(am|pm)?",RegexOptions.IgnoreCase);
        if(!clock.Success)return 0;
        int h=Int32.Parse(clock.Groups[2].Value),m=Int32.Parse(clock.Groups[3].Value);
        string meridian=(clock.Groups[1].Value+clock.Groups[4].Value).ToLowerInvariant();
        if(meridian!=""){
            if(h<1 || h>12)return 0;
            h=h%12+((meridian=="下午" || meridian=="pm")?12:0);
        }
        if(h>23)return 0;
        var current=Local(now,zone);
        var date=Regex.Match(bare,@"(?:(\d{4})[年/-])?(\d{1,2})[月/-](\d{1,2})日?");
        DateTime day=current.Date;
        if(date.Success){
            int year=date.Groups[1].Success?Int32.Parse(date.Groups[1].Value):current.Year;
            try {
                day=new DateTime(year,Int32.Parse(date.Groups[2].Value),Int32.Parse(date.Groups[3].Value));
                if(!date.Groups[1].Success && day.Month==1 && current.Month==12)day=day.AddYears(1);
                if(!date.Groups[1].Success && day.Month==12 && current.Month==1)day=day.AddYears(-1);
            } catch(ArgumentOutOfRangeException){return 0;}
        }else{
            if(slot<0)return 0;
            var weekday=Regex.Match(bare,@"(?:星期|周)([日一二三四五六天])|Sun|Mon|Tue|Wed|Thu|Fri|Sat",RegexOptions.IgnoreCase);
            if(weekday.Success){
                int dow=weekday.Groups[1].Success?"日一二三四五六天".IndexOf(weekday.Groups[1].Value)%7:
                    Array.IndexOf(new[]{"sun","mon","tue","wed","thu","fri","sat"},weekday.Value.ToLowerInvariant());
                day=day.AddDays((dow-(int)day.DayOfWeek+7)%7);
            }else if(bare.Contains("明天") || bare.ToLowerInvariant().Contains("tomorrow"))day=day.AddDays(1);
            else if(slot>0 && !bare.Contains("今天") && !bare.ToLowerInvariant().Contains("today"))return 0;
            else if(slot==0 && day.AddHours(h).AddMinutes(m)<=current)day=day.AddDays(1);
        }
        long utc=ToUtc(day.AddHours(h).AddMinutes(m),zone);
        if(slot<0)return utc;
        return utc>now && utc-now<=(slot==0?18000:608400)?utc:0;
    }
}

internal static class UsageLabels {
    public static readonly string[] Anchors={"5 小时限额","5 小时","每周 · 所有模型","每周 · Fable","所有模型","每周限额",
        "Current session","All models","Weekly limits","5-hour limit","Weekly · All models","Weekly · Fable",
        "限额重置","免费重置","Limit resets","Reset for free","用量额度","Usage credits","套餐使用限额","Plan usage limits"};
    public static int Slot(string line) {
        string s=UsageTime.Normalize(line).ToLowerInvariant();
        if(s.Contains("fable") && (s.Contains("每周") || s.Contains("week") || s.StartsWith("fable")))return 2;
        if(s.Contains("5小时") || s.Contains("5-hour") || s.Contains("5hour") || s.Contains("currentsession") || s.StartsWith("当前会话"))return 0;
        if(s.StartsWith("本周") || s.Contains("每周") || s.Contains("所有模型") || s.Contains("allmodels") || s.Contains("weekly"))return 1;
        return -1;
    }
    public static string Kind(string label) {
        string s=UsageTime.Normalize(label).ToLowerInvariant();
        if(s.Contains("fable"))return "Fable 重置";
        if(s.Contains("完全重置") || s.Contains("fullreset"))return "完全重置";
        if(s.Contains("5小时") || s.Contains("5-hour"))return "5 小时重置";
        if(s.Contains("每周") || s.Contains("weekly"))return "每周重置";
        return "其他重置";
    }
    public static void Window(UsageReport report,string line,long now,TimeZoneInfo zone) {
        int slot=Slot(line); if(slot<0)return;
        var entry=report.Windows[slot];
        string text=UsageTime.Normalize(line);
        var pct=Regex.Match(Regex.Replace(text,@"\d{1,2}:[0-5]\d"," "),@"(?<!\d)(100|\d{1,2})%");
        if(pct.Success){
            entry.Used=Int32.Parse(pct.Groups[1].Value);
            if(text.Contains("剩余") || Regex.IsMatch(text,@"remaining|left",RegexOptions.IgnoreCase))entry.Used=100-entry.Used;
            entry.Seen=now;entry.Source="窗口";
        }
        long until=UsageTime.Parse(line,now,zone,slot);
        if(until>0){
            entry.Until=until;entry.TimeSeen=now;
            entry.TimeSource=Regex.IsMatch(text,"GMT|UTC",RegexOptions.IgnoreCase)?"窗口":"窗口推算";
        }
    }
    // Input is a bounded accessibility group, never an entire document or conversation.
    public static void Group(UsageReport report,IEnumerable<string> labels,long now,TimeZoneInfo zone) {
        string pending="",kind="";
        bool credits=false,offers=false;
        int enabledButtons=0;
        var found=new List<ResetCard>();
        foreach(string line in labels){
            string s=UsageTime.Normalize(line);
            if(Regex.IsMatch(s,@"^(Ultra|Pro|Max|Enterprise|Team|Free)$",RegexOptions.IgnoreCase))report.Plan=s;
            if(Regex.IsMatch(s,"套餐使用限额|planusage",RegexOptions.IgnoreCase)) {
                var tier=Regex.Match(s,"Ultra|Pro|Max|Enterprise|Team|Free",RegexOptions.IgnoreCase);
                if(tier.Success)report.Plan=tier.Value;
            }
            if(Regex.IsMatch(s,@"^(限额重置|limitresets)",RegexOptions.IgnoreCase)){
                pending="";offers=true;report.CardPage=true;continue;
            }
            if(Regex.IsMatch(s,@"^(用量额度|usagecredits)",RegexOptions.IgnoreCase)){
                if(offers)report.CardPageComplete=true;
                credits=true;offers=false;pending="";
            }
            if(credits){
                var money=Regex.Match(s,@"(?:US)?\$\d{1,6}(?:\.\d{1,2})?");
                if(money.Success)report.Balance=money.Value;
                if(s=="已开启" || s=="已关闭")report.CreditSwitch=s;
                continue;
            }
            if(offers) {
                if(Regex.IsMatch(s,@"^(免费重置|resetforfree)$",RegexOptions.IgnoreCase)) {
                    enabledButtons++;
                    continue;
                }
                if(Regex.IsMatch(s,@"完全重置|fullreset|fable|每周重置|weeklyreset|5小时重置|5-hourreset",RegexOptions.IgnoreCase))
                    kind=Kind(s);
                if(Regex.IsMatch(s,@"到期|有效期|expir",RegexOptions.IgnoreCase)) {
                    long until=UsageTime.Parse(s,now,zone,-1);
                    if(until>0){
                        bool offset=Regex.IsMatch(s,@"(GMT|UTC)[+-]",RegexOptions.IgnoreCase);
                        found.Add(new ResetCard{Kind=kind!=""?kind:"其他重置",Until=until,Seen=now,
                            State=offset && kind!=""?"可用":"待核实",Source="用量页"});
                    }
                    kind="";
                }
                continue;
            }
            if(Slot(line)>=0)pending=line;
            else if(pending.Length>0 && pending.Length<240)pending+=" "+line;
            if(pending.Length>0)Window(report,pending,now,zone);
        }
        if(found.Count==0 && enabledButtons==1 && kind!="")
            found.Add(new ResetCard{Kind=kind,Seen=now,State="待核实",Source="用量页"});
        if(enabledButtons!=found.Count)foreach(var c in found)c.State="待核实";
        report.Cards.AddRange(found);
    }
}
