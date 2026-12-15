using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Automation;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;
using Windows.Foundation;
using CT=System.Windows.Automation.ControlType;
using AE=System.Windows.Automation.AutomationElement;

internal static partial class UsageReader {
    internal sealed class Counts {public int? fh {get;set;} public int? sd {get;set;}}
    internal sealed class Sample {public long t {get;set;} public string org {get;set;} public Counts u {get;set;}}
    internal sealed class History {public int version {get;set;} public Sample[] samples {get;set;}}
    sealed class Session {
        public int pid {get;set;} public string procStart {get;set;} public string sessionId {get;set;}
        public string hostSessionId {get;set;} public string status {get;set;} public string entrypoint {get;set;}
    }
    sealed class SessionMetadata {
        public string cliSessionId {get;set;} public string sessionId {get;set;} public long lastActivityAt {get;set;}
        public string model {get;set;}
    }
    sealed class LaunchReceipt {
        public int Pid {get;set;} public string ProcessStart {get;set;}
        public Egress Egress {get;set;}
    }
    sealed class Egress {public string CloudflareCountry {get;set;}}
    internal sealed class Snapshot {
        public string Scope,SessionText="等待核对 Code 会话",DesktopVersion,CodeVersion;
        public int DesktopPid;
        public long ProcessStart;
        public IntPtr Handle;
        public TimeZoneInfo Zone;
        public Sample[] Samples=new Sample[0];
        public UsageReport HistoryReport=new UsageReport();
        public long At;
        public string Trend(int hours) {
            long start=At-hours*3600L;
            var entries=Samples.Where(s=>s.t/1000>=start && s.u.fh.HasValue).ToArray();
            if(entries.Length<2)return "样本不足";
            int total=0,resets=0;
            for(int i=1;i<entries.Length;i++){
                int delta=entries[i].u.fh.Value-entries[i-1].u.fh.Value;
                if(delta<0){resets++;continue;}
                total+=delta;
            }
            return "+"+total+" 个百分点"+(resets>0?" · 回落 "+resets+" 次":"");
        }
    }
    public static T Read<T>(string path,int limit) {
        if((File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException();
        using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete)) {
            if(stream.Length>limit)throw new InvalidDataException();
            using(var reader=new StreamReader(stream,Encoding.UTF8)){
                var serializer=new JavaScriptSerializer{MaxJsonLength=limit};
                return serializer.Deserialize<T>(reader.ReadToEnd());
            }
        }
    }
    static bool DirectoryOK(string path) {
        return Directory.Exists(path) && (File.GetAttributes(path)&FileAttributes.ReparsePoint)==0;
    }
    internal static string Scope(string org){
        using(var sha=SHA256.Create())return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(org.ToLowerInvariant()))).Replace("-","").ToLowerInvariant();
    }
    internal static string Cache(string root,string scope){
        if(scope==null || !Regex.IsMatch(scope,@"\A[a-f0-9]{64}\z"))throw new InvalidDataException();
        return Path.Combine(root,"private","usage-"+scope+".json");
    }
    internal static Sample[] Filter(History history,long now){
        if(history==null || history.version!=2 || history.samples==null)throw new InvalidDataException();
        var samples=history.samples.Where(s=>s!=null && s.t>0 && s.t<=now*1000+60000 &&
            !String.IsNullOrWhiteSpace(s.org) && s.org.Length<=128).OrderBy(s=>s.t).ToArray();
        if(samples.Length==0)throw new InvalidDataException();
        string current=samples.Last().org;
        var result=samples.Where(s=>s.org==current && s.u!=null && (s.u.fh.HasValue || s.u.sd.HasValue) &&
            !(s.u.fh<0 || s.u.fh>100 || s.u.sd<0 || s.u.sd>100)).ToArray();
        if(result.Length==0)throw new InvalidDataException();
        return result;
    }
    static string ZoneId(string country){
        switch(country){
            case "US":return "Pacific Standard Time";
            case "CA":return "Eastern Standard Time";
            case "UK":case "GB":return "GMT Standard Time";
            case "DE":case "NL":return "W. Europe Standard Time";
            case "FR":return "Romance Standard Time";
            case "KR":return "Korea Standard Time";
            case "JP":return "Tokyo Standard Time";
            case "SG":return "Singapore Standard Time";
            case "AU":return "AUS Eastern Standard Time";
            case "TW":return "Taipei Standard Time";
            default:return null;
        }
    }
    static void Desktop(Snapshot result,ClaudeGuardWindow.DeploymentResult state,string root) {
        foreach(var p in Process.GetProcessesByName("Claude"))using(p){
            try{
                if(p.MainWindowHandle==IntPtr.Zero || p.SessionId!=CurrentSession ||
                   !String.Equals(p.MainModule.FileName,state.Desktop.Path,StringComparison.OrdinalIgnoreCase))continue;
                result.ProcessStart=p.StartTime.ToFileTimeUtc();result.DesktopPid=p.Id;result.Handle=p.MainWindowHandle;
                var last=Read<LaunchReceipt>(Path.Combine(root,"evidence","last-launch.json"),32768);
                DateTimeOffset start;
                if(last.Pid==p.Id && DateTimeOffset.TryParse(last.ProcessStart,out start) &&
                    Math.Abs((start.UtcDateTime-p.StartTime.ToUniversalTime()).TotalSeconds)<1 && last.Egress!=null) {
                    string zone=ZoneId(last.Egress.CloudflareCountry);
                    if(zone!=null)result.Zone=TimeZoneInfo.FindSystemTimeZoneById(zone);
                }
            }catch(Exception){ /* No verified launch zone: show percentages only. */ }
        }
    }
    static readonly int CurrentSession=Process.GetCurrentProcess().SessionId;
    static string Sessions(string desktopDir,ClaudeGuardWindow.DeploymentResult state,string org,
        ClaudeGuardWindow.RuntimeVersion[] runtime,long now) {
        if(runtime==null)return "Code 会话核验中";
        if(runtime.Length==0)return "暂无 Code 会话";
        int live=0,busy=0;long latest=0;
        var models=new List<string>();
        string folder=Path.Combine(state.ConfigDir,"sessions");
        string metaRoot=Path.Combine(desktopDir,"claude-code-sessions");
        Guid orgId;
        if(!DirectoryOK(folder) || !DirectoryOK(metaRoot) || !Guid.TryParseExact(org,"D",out orgId))return "会话身份待核实";
        var accounts=Directory.EnumerateDirectories(metaRoot).Where(DirectoryOK).Take(32).ToArray();
        foreach(var r in runtime.Where(a=>a.Identity=="Approved" && a.Pid>0)){
            try{
                DateTimeOffset when;
                using(var p=Process.GetProcessById(r.Pid)){
                    if(!DateTimeOffset.TryParse(r.StartedAt,out when) || when.UtcDateTime!=p.StartTime.ToUniversalTime() ||
                       !state.CodePaths.Contains(p.MainModule.FileName,StringComparer.OrdinalIgnoreCase))continue;
                    var s=Read<Session>(Path.Combine(folder,r.Pid+".json"),65536);
                    if(s.pid!=p.Id || s.procStart!=p.StartTime.ToFileTimeUtc().ToString() || s.entrypoint!="claude-desktop" ||
                       !Regex.IsMatch(s.hostSessionId??"",@"\Alocal_[0-9a-fA-F-]{36}\z") || String.IsNullOrEmpty(s.sessionId))continue;
                    foreach(string account in accounts){
                        string dir=Path.Combine(account,org);
                        if(!DirectoryOK(dir))continue;
                        string path=Path.Combine(dir,s.hostSessionId+".json");
                        if(!File.Exists(path))continue;
                        var meta=Read<SessionMetadata>(path,1024*1024);
                        if(s.hostSessionId!=meta.sessionId || meta.cliSessionId!=s.sessionId)continue;
                        live++;if(s.status=="busy")busy++;
                        if(meta.lastActivityAt/1000<=now+60)latest=Math.Max(latest,meta.lastActivityAt/1000);
                        var match=Regex.Match(meta.model??"",@"^claude-(opus|sonnet|haiku|fable)-(\d+)(?:-(\d{1,2})\b)?",RegexOptions.IgnoreCase);
                        if(match.Success){
                            string name=match.Groups[1].Value;
                            name=Char.ToUpperInvariant(name[0])+name.Substring(1)+" "+match.Groups[2].Value+
                                (match.Groups[3].Success?"."+match.Groups[3].Value:"");
                            if(!models.Contains(name))models.Add(name);
                        }
                        break;
                    }
                }
            }catch(Exception){ /* A closed session or changed file does not count as active. */ }
        }
        if(live==0)return "未能匹配当前组织的已核准会话";
        return live+" 个会话 · "+busy+" 忙碌 · "+(models.Count>0?String.Join(" / ",models):"模型待核实")+
            (latest>0?" · 活动 "+UsageTime.Local(latest,UsageTime.Beijing).ToString("HH:mm"):"");
    }
    public static Snapshot Local(string root,ClaudeGuardWindow.RuntimeVersion[] runtime) {
        var result=new Snapshot{At=UsageTime.Now};
        var state=Read<ClaudeGuardWindow.DeploymentResult>(Path.Combine(root,"private","deployment.json"),262144);
        if(state==null || state.Desktop==null || state.UserSid!=System.Security.Principal.WindowsIdentity.GetCurrent().User.Value ||
           !Regex.IsMatch(state.Desktop.Family??"",@"\A[A-Za-z0-9_.-]+\z") || !state.Desktop.Family.StartsWith("Claude_",StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException();
        string desktopDir=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Packages",state.Desktop.Family,"LocalCache","Roaming","Claude");
        if(!DirectoryOK(desktopDir))throw new InvalidDataException();
        result.Samples=Filter(Read<History>(Path.Combine(desktopDir,"plan-usage-history.json"),2*1024*1024),result.At);
        string org=result.Samples.Last().org;
        result.Scope=Scope(org);
        result.DesktopVersion=state.Desktop.Version;result.CodeVersion=state.CodeGate.Version;
        for(int i=0;i<2;i++){
            var last=result.Samples.LastOrDefault(s=>(i==0?s.u.fh:s.u.sd).HasValue);
            if(last!=null)result.HistoryReport.Windows[i]=new UsageWindow{Used=i==0?last.u.fh:last.u.sd,Seen=last.t/1000,Source="历史"};
        }
        try{result.SessionText=Sessions(desktopDir,state,org,runtime,result.At);}catch{result.SessionText="会话数据暂不可用";}
        Desktop(result,state,root);
        return result;
    }

    static PropertyCondition Match(AutomationProperty prop,object value){return new PropertyCondition(prop,value);}
    static IEnumerable<AE> Visible(AE parent,Condition filter) {
        return parent.FindAll(TreeScope.Descendants,new AndCondition(filter,Match(AE.IsOffscreenProperty,false))).Cast<AE>();
    }
    // Recheck the identity before interacting with the approved Desktop window and before
    // accepting a result. Discard readings if the user changed organization during the poll.
    static bool SameDesktop(Snapshot local,string root,bool checkScope) {
        var state=Read<ClaudeGuardWindow.DeploymentResult>(Path.Combine(root,"private","deployment.json"),262144);
        using(var p=Process.GetProcessById(local.DesktopPid)){
            if(p.SessionId!=CurrentSession || p.MainWindowHandle!=local.Handle ||
                p.StartTime.ToFileTimeUtc()!=local.ProcessStart ||
                !String.Equals(p.MainModule.FileName,state.Desktop.Path,StringComparison.OrdinalIgnoreCase))return false;
        }
        if(!checkScope)return true;
        if(!Regex.IsMatch(state.Desktop.Family??"",@"\AClaude_[A-Za-z0-9_.-]+\z",RegexOptions.IgnoreCase))return false;
        string path=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Packages",state.Desktop.Family,"LocalCache","Roaming","Claude","plan-usage-history.json");
        return Scope(Filter(Read<History>(path,2*1024*1024),UsageTime.Now).Last().org)==local.Scope;
    }
}

// Windows ships these WinRT metadata files. No SDK, web OCR, clipboard monitor or temporary image is needed.
internal static class UsageOcr {
    static void Wait(IAsyncInfo op) {
        var watch=Stopwatch.StartNew();
        while(op.Status==AsyncStatus.Started){
            if(watch.ElapsedMilliseconds>8000){op.Cancel();throw new TimeoutException();}
            Thread.Sleep(15);
        }
        if(op.Status!=AsyncStatus.Completed)throw new InvalidDataException();
    }
    public static string Read(byte[] png) {
        var engine=OcrEngine.TryCreateFromLanguage(new Windows.Globalization.Language("zh-Hans")) ??
            OcrEngine.TryCreateFromUserProfileLanguages();
        if(engine==null)throw new NotSupportedException();
        using(var memory=new InMemoryRandomAccessStream()){
            using(var writer=new DataWriter(memory)){
                writer.WriteBytes(png);
                var write=writer.StoreAsync();Wait(write);write.GetResults();writer.DetachStream();
            }
            memory.Seek(0);
            var decoderOp=BitmapDecoder.CreateAsync(memory);Wait(decoderOp);
            var decoder=decoderOp.GetResults();
            var limit=Math.Min((double)OcrEngine.MaxImageDimension,4000);
            double scale=Math.Min(3,limit/Math.Max(decoder.PixelWidth,decoder.PixelHeight));
            var transform=new BitmapTransform{ScaledWidth=(uint)(decoder.PixelWidth*scale),
                ScaledHeight=(uint)(decoder.PixelHeight*scale),InterpolationMode=BitmapInterpolationMode.Cubic};
            var decode=decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8,BitmapAlphaMode.Ignore,transform,
                ExifOrientationMode.IgnoreExifOrientation,ColorManagementMode.DoNotColorManage);
            Wait(decode);
            using(var bitmap=decode.GetResults()){
                var recognize=engine.RecognizeAsync(bitmap);Wait(recognize);
                var lines=recognize.GetResults().Lines;
                // OCR returns headings and values in column order on some machines. Group by the row center.
                var rows=new List<Tuple<double,double,string>>();
                foreach(var line in lines){
                    if(line.Words.Count==0)continue;
                    var box=line.Words[0].BoundingRect;
                    rows.Add(Tuple.Create(box.Y+box.Height/2,box.X,UsageTime.Normalize(line.Text)));
                }
                var ordered=rows.OrderBy(r=>r.Item1).ToList();
                var result=new List<string>();
                while(ordered.Count>0){
                    var row=ordered.TakeWhile(a=>a.Item1-ordered[0].Item1<Math.Max(5,scale*8)).ToList();
                    result.Add(String.Join(" ",row.OrderBy(a=>a.Item2).Select(a=>a.Item3)));
                    ordered.RemoveRange(0,row.Count);
                }
                return String.Join("\n",result);
            }
        }
    }
}
