[CmdletBinding()]
param([string]$PreviewFile,[string]$ReportFile=(Join-Path $PSScriptRoot 'evidence\usage-regression.json'))
$ErrorActionPreference='Stop'
$dir=Join-Path ([IO.Path]::GetTempPath()) ('ClaudeUsageTests-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $dir
$src=@'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Web.Script.Serialization;
using System.Windows.Forms;

public static class UsageFixture {
    static readonly List<string> tests=new List<string>();
    static void Require(bool pass,string name){if(!pass)throw new Exception(name);tests.Add(name);}
    static long T(string time){return DateTimeOffset.Parse(time).ToUnixTimeSeconds();}
    static void Automatic(){
        long now=T("2026-12-15T14:13Z");
        var s=new UsageReader.Snapshot{At=now,Scope="A",ProcessStart=10,Zone=UsageTime.Pacific};
        var schedule=new UsageSchedule();
        var b=new UsageBook();
        s.HistoryReport.Windows[1].Used=76;
        schedule.Observe(s);
        Require(!schedule.Pending(now) && !schedule.Take(s,now,true),"first-observation-cannot-open-panels");
        Require(b.AutoCollect,"silent-collection-default");
        Require(UsageReader.MeterValue("已使用 11%",0,100,11)==11 && UsageReader.MeterValue("",0,100,76)==76 &&
            UsageReader.MeterValue("100% used",0,100,100)==100,"localized-and-range-only-meters");
        Require(UsageReader.MeterValue("已使用 US$105.18 / US$500",0,100,21.04)==null &&
            UsageReader.MeterValue("",0,0,0)==null && UsageReader.MeterValue("",0,100,Double.NaN)==null &&
            UsageReader.MeterValue("9%",0,100,70)==null,"ignore-money-empty-invalid-conflicting-meters");
        var report=new UsageReport{OpenedQuota=true};
        UsageReader.Meter(report,"5 小时限额",100,"6:50 重置",s);
        b.Apply(report,now);
        Require(!report.Complete(now) && schedule.Status(b,now).Contains("1/3") && !schedule.Status(b,now).Contains("同步于"),"summary-only-is-partial");
        UsageReader.Meter(report,"每周 · 所有模型",76,"周三12:00 重置",s);
        UsageReader.Meter(report,"每周 · Fable",11,"周三12:00 重置",s);
        UsageReader.Meter(report,"Claude Duet 额度",21,"周三14:00 重置",s);
        Require(report.Complete(now) && report.Windows[0].Until==T("2026-12-15T14:50Z") &&
            report.Windows[1].Until==T("2026-12-16T20:00Z") && report.Windows[2].Until==report.Windows[1].Until &&
            report.Windows[1].Used==76 && report.Windows[2].Used==11,"native-chinese-quota-popup-with-three-meters");
        var missing=new UsageReport();
        UsageReader.Meter(missing,"本周",76,null,s);
        Require(missing.Windows[1].Used==76 && missing.Windows[1].Until==0 && !missing.Complete(now),"no-reset-time-is-incomplete");
        Require(UsageReader.AllowedUsageLink("查看全部：设置中的用量","https://claude.ai/settings/usage") &&
            !UsageReader.AllowedUsageLink("免费重置","https://claude.ai/settings/usage") &&
            !UsageReader.AllowedUsageLink("查看全部：设置中的用量","https://claude.ai/settings/billing") &&
            !UsageReader.AllowedUsageLink("View all","https://elsewhere.invalid/settings/usage"),"only-exact-native-usage-navigation");
        string date="于 12月15日 GMT-8 20:59 到期";
        var card=UsageReader.Offer("完全重置",date,"免费重置 完全重置",true,s);
        Require(card.State=="可用" && card.Until==T("2026-12-16T04:59Z"),"native-enabled-offer-with-timezone");
        Require(UsageReader.Offer("完全重置",date,"免费重置 完全重置",false,s).State=="待核实" &&
            UsageReader.Offer("完全重置",date,"免费重置 每周重置",true,s).State=="待核实" &&
            UsageReader.Offer("完全重置","12月15日 20:59 到期","免费重置",true,s).State=="待核实" &&
            UsageReader.Offer("付费用量",date,"免费重置",true,s)==null,"no-confirmation-for-disabled-mismatch-no-zone-unknown");
        b.Cards.Add(new ResetCard{Kind="完全重置",Source="截图预填",Until=card.Until,Seen=now-100});
        report.OpenedSettings=report.VerifiedSettings=report.CardPage=report.CardPageComplete=true;
        report.Cards.Add(card);
        b.Apply(report,now);b.Apply(report,now);
        Require(b.Cards.Count==1 && b.Cards[0].State=="可用" && b.Cards[0].Source=="用量页" &&
            b.Cards[0].Due(now)==1,"matching-verified-page-confirms-seed-once");
        b.Cards[0].State="已使用";b.Apply(report,now);
        Require(b.Cards.Count==1 && b.Cards[0].State=="已使用","native-sync-keeps-used-card");
        schedule.Record(report,now);
        Require(schedule.Status(b,now).Contains("3/3") && !schedule.Pending(now+600) &&
            !schedule.Pending(now+3600),"full-read-never-schedules-active-ui");
        schedule.Record(new UsageReport(),now+15);
        Require(schedule.LastFull==now && !schedule.Status(b,now+1300).Contains("3/3"),"background-poll-does-not-refresh-complete-timestamp");
        s.HistoryReport.Windows[1].Used=78;s.At=now+22;
        schedule.Observe(s);
        Require(!schedule.Take(s,now+60,true),"changed-history-stays-passive");
        schedule.Request(s,now);
        Require(!schedule.Pending(now) && !UsageReader.Ready(s) &&
            UsageReader.ReadPanel(s,"unused",true,()=>false).Windows.All(w=>w.Used==null),"no-window-does-not-queue");
        s.DesktopPid=100;s.Handle=new IntPtr(1234);
        schedule.Request(s,now);
        Require(!schedule.Take(s,now+2,false) && schedule.Pending(now+3),"input-defers-manual-read");
        Require(schedule.Take(s,now+3,true) && !schedule.Take(s,now+5,true),"manual-grant-consumed-once");
        schedule.Record(new UsageReport{OpenedQuota=true,OpenedSettings=true},now+3);
        Require(!schedule.Take(s,now+124,true) && !schedule.Take(s,now+305,true),"partial-read-no-reopen");
        b.Windows[0].Until=now+5;s.At=now+75;schedule.Observe(s);
        Require(!schedule.Take(s,s.At,true),"expired-quota-cannot-open-panel");
        schedule.Request(s,now);
        Require(!schedule.Take(s,now+60,true),"manual-request-expires");
        schedule.Request(s,now);schedule.Cancel();
        Require(!schedule.Take(s,now+3,true),"manual-request-cancellable");
        schedule.Request(s,now);s.ProcessStart=20;
        Require(!schedule.Take(s,now+2,true) && schedule.LastFull==0,"desktop-relaunch-drops-request");
        schedule.Record(report,now);schedule.Request(s,now);s.Scope="B";
        Require(!schedule.Take(s,now+2,true) && schedule.LastFull==0,"account-change-drops-request");
        schedule.Request(s,now);s.Handle=new IntPtr(2345);
        Require(!schedule.Take(s,now+1,true),"window-change-drops-request");
        schedule.Request(s,now);s.DesktopPid++;
        Require(!schedule.Take(s,now+1,true),"pid-change-drops-request");
    }
    static void Logic(string dir) {
        Automatic();
        var zone=UsageTime.Pacific;long now=T("2026-12-15T11:27Z");
        long reset=UsageTime.Parse("5 小时限额的 73%、6:50 重置",now,zone,0);
        Require(reset==T("2026-12-15T14:50Z") && UsageTime.Stamp(reset)=="12/15 22:50","winter-Pacific-to-Beijing");
        Require(UsageTime.Parse("06:50",T("2026-07-15T10:40Z"),zone,0)==T("2026-07-15T13:50Z"),"summer-Pacific");
        Require(UsageTime.Parse("周三 12:00",now,zone,1)==T("2026-12-16T20:00Z"),"week-crosses-local-day");
        Require(UsageTime.Parse("1月1日 GMT-8 00:10",T("2026-12-31T14:00Z"),zone,-1)==T("2027-01-01T08:10Z"),"missing-year-boundary");
        Require(UsageTime.Parse("12月15日 GMT-8 20:59",now,UsageTime.Beijing,-1)==T("2026-12-16T04:59Z"),"explicit-offset-wins");
        Require(UsageTime.Parse("12月15日 GMT+05:30 20:59",now,zone,-1)==T("2026-12-15T15:29Z"),"fractional-offset");
        Require(UsageTime.Parse("2026-03-08 02:30",now,zone,-1)==0 && UsageTime.Parse("2026-11-01 01:30",now,zone,-1)==0,"DST-gap-and-fold");
        Require(UsageTime.Parse("15:00",now,zone,0)==0 && UsageTime.Parse("6:50",now,null,0)==0,"no-guess-outside-window-or-without-zone");
        Require(UsageTime.Parse("周三 12:00",T("2026-12-16T20:01Z"),zone,1)==0,"stale-week-not-rolled-ahead");
        var report=new UsageReport();
        UsageLabels.Window(report,"用量：5 小时限额的 73%、6:50 重置",now,zone);
        Require(report.Windows[0].Used==73 && report.Windows[0].Until==reset,"real-accessible-button");
        UsageLabels.Window(report,"5小时限额 6:5073%",now,zone);
        Require(report.Windows[0].Used==73,"ocr-time-touching-percent");
        UsageLabels.Group(report,new[]{"套餐使用限额 · Ultra","每周 · 所有模型","周三12:00 重置","69%","每周 · Fable","周三12:00 重置","9%"},now,zone);
        Require(report.Plan=="Ultra" && report.Windows[1].Used==69 && report.Windows[2].Used==9 && report.Windows[2].Until==T("2026-12-16T20:00Z"),"expanded-weekly-panel");
        var book=new UsageBook();book.Apply(report,now);
        var input=new[]{"限额重置","完全重置","于 12月15日 GMT-8 20:59 到期","免费重置","完全重置","于 12月15日 GMT-8 20:59 到期","免费重置","用量额度","US$0","已关闭"};
        var offers=new UsageReport();UsageLabels.Group(offers,input,now,zone);
        book.Apply(offers,now);book.Apply(offers,now);
        Require(book.Cards.Count==2 && book.Cards.All(c=>c.State=="可用"),"repeated-offers-idempotent-preserve-count");
        Require(book.CreditSwitch=="已关闭" && book.Balance=="US$0","credits-separate-from-offers");
        var c1=book.Cards[0];long expiry=c1.Until;
        Require(UsageTime.Stamp(expiry)=="12/16 12:59","explicit-card-expiry");
        var seeded=new UsageBook();
        seeded.Cards.Add(new ResetCard{Kind="完全重置",Source="截图预填",Until=expiry,Seen=now});
        seeded.Apply(offers,now);
        Require(seeded.Cards[0].State=="待核实" && seeded.Cards[0].Due(now)==0,"screenshot-requires-explicit-confirmation");
        var noButton=new UsageReport();
        UsageLabels.Group(noButton,new[]{"限额重置","完全重置","于12月15日 GMT-8 20:59到期","用量额度"},now,zone);
        Require(noButton.Cards.Single().State=="待核实","date-alone-does-not-authorize-reminders");
        var near=new ResetCard{Kind="5 小时重置",Until=now+200000,State="可用"};
        var shortWindow=new UsageBook();
        shortWindow.Windows[0]=new UsageWindow{Used=73,Seen=now,Until=now+500};
        Require(shortWindow.Suggest(near,now).Contains("保留"),"preserve-card-near-natural-reset");
        Require(UsageTime.Parse("20:59",now,zone,-1)==0,"never-infer-unknown-card-day");
        Require(book.Suggest(c1,now).Contains("早于"),"expiry-before-natural-reset");
        book.Windows[0].Used=80;
        Require(book.Suggest(c1,now).Contains("80%"),"targeted-usage-advice");
        var c2=book.Cards[1];
        c2.State="已使用";book.Apply(offers,now);
        Require(c2.Due(now)==0 && c2.Status(now)=="已使用","used-card-not-resurrected");
        Require(c1.Due(expiry-86401)==0 && c1.Due(expiry-86400)==1,"24-hour-threshold");
        c1.Notified=1;
        Require(c1.Due(expiry-10801)==0 && c1.Due(expiry-10800)==2,"three-hour-threshold");
        Require(c1.Due(expiry-1700)==3 && c1.Due(expiry)==0 && c1.Status(expiry)=="已到期","wake-to-most-urgent-expire");
        c1.Notified=3;
        var file=Path.Combine(dir,"cache.json");
        UsageBook.Save(file,new JavaScriptSerializer().Serialize(book));
        var restored=UsageBook.Load(file);
        var prefs=Path.Combine(dir,"prefs.json");
        UsageBook.Save(prefs,"{}");
        Require(UsageBook.Load(prefs).AutoCollect,"legacy-cache-remains-passive");
        restored.AutoCollect=false;
        UsageBook.Save(prefs,new JavaScriptSerializer().Serialize(restored));
        var manualBook=UsageBook.Load(prefs);
        Require(!manualBook.AutoCollect && manualBook.Notify==restored.Notify && manualBook.Windows[0].Seen==restored.Windows[0].Seen,"manual-only-persists-separately-from-reminders");
        Require(restored.Cards[0].Due(expiry-100)==0 && restored.Cards[1].State=="已使用","restart-no-duplicate");
        book.Apply(new UsageReport{CardPage=true,CardPageComplete=true},now+1);
        Require(c1.State=="待核实" && c1.Due(now)==0,"missing-is-not-used");
        c1.Removed=true;book.Apply(offers,now+2);
        Require(!book.Ordered(now).Any(c=>c.Active(now)),"deleted-not-reimported");
        var fresh=book.Windows[0];
        fresh.Merge(new UsageWindow{Used=0,Seen=reset-50},reset+60);
        Require(fresh.Waiting(reset+60),"do-not-invent-reset");
        fresh.Merge(new UsageWindow{Used=0,Seen=reset+30},reset+60);
        Require(!fresh.Waiting(reset+60) && fresh.Used==0,"new-sample-clears-expiry");
        var history=new UsageReader.History{version=2,samples=new[]{
            new UsageReader.Sample{t=(now-1700)*1000,org="A",u=new UsageReader.Counts{fh=93}},
            new UsageReader.Sample{t=(now-1600)*1000,org="B",u=new UsageReader.Counts{fh=50}},
            new UsageReader.Sample{t=(now-1500)*1000,org="B",u=new UsageReader.Counts{fh=0}},
            new UsageReader.Sample{t=now*1000,org="B",u=new UsageReader.Counts{fh=20}},
            new UsageReader.Sample{t=(now+5000)*1000,org="C",u=new UsageReader.Counts{fh=91}}}};
        var snap=new UsageReader.Snapshot{Samples=UsageReader.Filter(history,now),At=now};
        Require(snap.Samples.Length==3 && snap.Trend(1).Contains("+20") && snap.Trend(1).Contains("回落 1"),"per-org-cross-reset-trend");
        Require(UsageReader.Scope("A")!=UsageReader.Scope("B"),"per-org-cache");
        bool noScope=false;try{UsageReader.Filter(new UsageReader.History{version=10},now);}catch(InvalidDataException){noScope=true;}
        Require(noScope,"unrecognized-history-not-trusted");
        File.WriteAllText(file,"{");bool failed=false;try{UsageBook.Load(file);}catch{failed=true;}
        Require(failed && File.ReadAllText(file)=="{","corrupt-cache-preserved");
    }
    static T Field<T>(object o,string name){return (T)o.GetType().GetField(name,BindingFlags.Instance|BindingFlags.NonPublic).GetValue(o);}
    static void Native(string dir,string preview) {
        GuardDpiForm.EnableNativeDpi();
        Application.EnableVisualStyles();
        using(var w=new ClaudeGuardWindow(dir,"unused")){
            w.PreviewOnly=true;w.ShowInTaskbar=false;w.StartPosition=FormStartPosition.Manual;w.Location=new Point(-30000,-30000);
            w.Show();Application.DoEvents();
            var b=Field<UsageBook>(w,"book");b.Plan="Ultra";
            long now=UsageTime.Now;
            for(int i=0;i<3;i++)b.Windows[i]=new UsageWindow{Used=new[]{73,69,9}[i],Seen=now,TimeSeen=now,Until=now+(i==0?9000:96000),Source="窗口",TimeSource="窗口推算"};
            b.Cards.Add(new ResetCard{Until=now+60000,Seen=now,Source="截图预填",State="待核实"});
            var render=w.GetType().GetMethod("RenderUsage",BindingFlags.Instance|BindingFlags.NonPublic);
            render.Invoke(w,null);Application.DoEvents();
            Require(Field<Button>(w,"syncUsage").Visible && !Field<Button>(w,"checkUpdates").Visible,"usage-home-default");
            Require(Field<Button>(w,"usageOptions").Text=="同步与提醒","sync-setting-discoverable");
            var sched=Field<UsageSchedule>(w,"usageSchedule");
            sched.Request(new UsageReader.Snapshot{Scope="A",ProcessStart=42,DesktopPid=10,Handle=new IntPtr(3)},UsageTime.Now);
            render.Invoke(w,null);
            Require(Field<Button>(w,"syncUsage").Text=="取消同步","manual-request-exposes-cancel");
            Field<Button>(w,"syncUsage").PerformClick();Application.DoEvents();
            Require(!sched.Pending(UsageTime.Now) && Field<Button>(w,"syncUsage").Text=="同步信息","cancel-clears-grant-immediately");
            var rows=Field<Control[]>(w,"strips");
            Require(rows.All(row=>row.AccessibleName.Contains("北京") && row.AccessibleName.Contains("美西")),"dual-zone-accessibility");
            Require(Field<Control>(w,"gift").AccessibleName.Contains("待核实"),"pending-card-visible");
            Require(Field<Button>(w,"launch").Visible && Field<Button>(w,"maintenance").Visible,"launch-and-maintenance-visible");
            if(!String.IsNullOrEmpty(preview))using(var img=new Bitmap(w.Width,w.Height)){
                w.DrawToBitmap(img,new Rectangle(0,0,w.Width,w.Height));img.Save(preview,System.Drawing.Imaging.ImageFormat.Png);
            }
            var card=Field<Control>(w,"gift");
            var labels=w.Controls.OfType<Label>().Where(c=>c.Visible).Select(c=>c.Text).ToArray();
            Require(rows[0].Width==card.Width && rows[0].Bottom<rows[1].Top &&
                    rows[1].Top==rows[2].Top && rows[1].Size==rows[2].Size && rows[1].Right<rows[2].Left &&
                    rows[1].Bottom<card.Top,"primary-weekly-and-gift-hierarchy");
            Require(!labels.Any(t=>t.Contains("个百分点") || t.Contains("配套 Code") || t.Contains("余额未同步") ||
                 t.Contains("展开套餐限额")),"secondary-explanations-out-of-home");
            var remaining=rows[0].GetType().GetProperty("Remaining",BindingFlags.Instance|BindingFlags.NonPublic);
            var resetLabel=rows[0].GetType().GetProperty("ResetLabel",BindingFlags.Instance|BindingFlags.NonPublic);
            Require((int)remaining.GetValue(rows[0],null)==27 && (int)remaining.GetValue(rows[1],null)==31 &&
                 (int)remaining.GetValue(rows[2],null)==91,"all-indicators-use-remaining-percent");
            Require(((string)resetLabel.GetValue(rows[0],null)).Contains("预计"),"inferred-time-clearly-marked");
            b.Windows[0].Used=100;b.Windows[0].Seen=b.Windows[1].Seen=now-3600;b.Windows[1].Until=0;
            b.Windows[2]=new UsageWindow();
            render.Invoke(w,null);
            Require((int)remaining.GetValue(rows[0],null)==0 && remaining.GetValue(rows[2],null)==null &&
                 !rows[2].AccessibleName.Contains("0%"),"unknown-not-confused-with-empty-balance");
            Require(Field<bool>(rows[1],"SharedTimestamp") && Field<bool>(rows[1],"CenterWeek") &&
                 Field<bool>(rows[2],"CenterWeek"),"one-timestamp-for-same-sample");
            b.Windows[1].Seen=now-4500;b.Windows[0].Until=now-1;
            render.Invoke(w,null);
            Require(!Field<bool>(rows[1],"SharedTimestamp") && !Field<bool>(rows[1],"CenterWeek") &&
                !Field<bool>(rows[2],"CenterWeek"),"different-sample-times-keep-provenance");
            Require(remaining.GetValue(rows[0],null)==null && !rows[0].AccessibleName.Contains("100%") &&
               (string)resetLabel.GetValue(rows[0],null)=="等待更新","expiry-hides-old-percentage");
            b.Windows[0]=new UsageWindow{Used=0,Until=now+600,Seen=now,Source="窗口",TimeSource="窗口"};
            b.Cards.Add(new ResetCard{Kind="每周重置",State="可用",Until=now+2000,Seen=now});
            render.Invoke(w,null);
            Require((int)remaining.GetValue(rows[0],null)==100 && !((string)resetLabel.GetValue(rows[0],null)).Contains("预计"),"full-allowance-with-explicit-time");
            Require(card.AccessibleName.Contains("1 张可用") && card.AccessibleName.Contains("1 张待核实") &&
                card.AccessibleName.Contains("最近到期") && card.AccessibleName.Contains("美西"),"multiple-cards-next-expiry");
            b.Cards.Clear();render.Invoke(w,null);
            Require(!card.AccessibleName.Contains("待核实") && !card.AccessibleName.Contains("到期时间"),"no-phantom-card-deadline");
            w.Close();
        }
    }
    [STAThread] public static int Main(string[] args){
        try {
            Logic(args[0]);Native(args[0],args.Length>1?args[1]:null);
            Console.WriteLine(new JavaScriptSerializer().Serialize(new{Passed=true,Count=tests.Count,FixtureOnly=true,Checks=tests}));
            return 0;
        }catch(Exception ex){Console.Error.WriteLine(ex.ToString());return 1;}
    }
}
'@
try {
    $runner=Join-Path $dir 'Fixture.cs'
    $exe=Join-Path $dir 'Fixture.exe'
    [IO.File]::WriteAllText($runner,$src,[Text.UTF8Encoding]::new($false))
    $csc=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    & $csc /nologo /utf8output /target:exe /platform:x64 /main:UsageFixture /reference:System.Windows.Forms.dll /reference:System.Drawing.dll /reference:System.Web.Extensions.dll ('/out:'+$exe) (& (Join-Path $PSScriptRoot 'Get-ClaudeLauncherCompilerArgs.ps1')) $runner
    if($LASTEXITCODE){throw 'Dashboard fixture build failed.'}
    $result=& $exe $dir $PreviewFile
    if($LASTEXITCODE -or !($result|ConvertFrom-Json).Passed){throw 'Dashboard regression failed.'}
    $result|Set-Content -LiteralPath $ReportFile -Encoding utf8
    $result
}finally{
    $full=[IO.Path]::GetFullPath($dir)
    if([IO.Path]::GetDirectoryName($full) -ne [IO.Path]::GetTempPath().TrimEnd('\') -or [IO.Path]::GetFileName($full) -notmatch '^ClaudeUsageTests-[a-f0-9]{32}$'){throw 'Unexpected fixture path.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
