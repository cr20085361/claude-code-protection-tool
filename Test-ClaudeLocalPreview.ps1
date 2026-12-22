[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$runtimePath=Join-Path $PSScriptRoot 'ClaudeGuard-Runtime.psm1'
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($runtimePath,[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors.Message -join '; ')}
$functions=@($ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ne 'Stop-GuardUnsafeRuntime'},$false)|ForEach-Object {$_.Extent.Text}) -join [Environment]::NewLine
$cases=@()
$module=New-Module -ScriptBlock ([scriptblock]::Create($functions))
try{
    $cases=@(& $module {
        $script:started=[datetime]'2026-10-31T01:00:00Z'
        function Get-GuardState{[pscustomobject]@{Desktop=[pscustomobject]@{Path='desktop'};CodePaths=@('code')}}
        function Get-CimInstance{$script:processes}
        function Get-NetTCPConnection{if($script:enumerationFails){throw 'Fixture TCP enumeration failure'};$script:tcp}
        function Get-GuardTcpListeners{if($script:listenerFails){throw 'Fixture listener inventory failure'};$script:inventory}
        function Test-GuardTcpPassive($row){$row.RemotePort -in @(50000,51111,55078)}
        function Get-GuardPairBirths{$script:births}
        $script:births=@{}
        function Join-Path{param($Path,$ChildPath) $ChildPath}
        function Get-GuardReaderPythonCandidates{[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName}
        function Test-GuardReaderPythonPath{$true}
        function Get-Process{param($Id)
            $t=if($script:reusePid -and $Id -eq 200){$script:started.AddSeconds($script:reads)}
               elseif($name -eq 'inherited-parent-newer' -and $Id -eq 199){$script:started.AddSeconds(5)}
               elseif($Id -eq 199){$script:started.AddSeconds(-5)}
               else{$script:started}
            [pscustomobject]@{StartTime=$t}
        }
        function Invoke-GuardEnvironmentReader{
            param($PythonPath,$ReaderPath,$ProcessId,$TimeoutMilliseconds,$LocalServicePath,$LocalServiceStarted)
            $script:reads++
            if($script:timeout -and $LocalServicePath){return [pscustomobject]@{ExitCode=124;TimedOut=$true;Output=''}}
            $isScrubbedChild=($ProcessId -eq 200 -and $name -like 'inherited-*')
            $isApprovedChild=($ProcessId -eq 200 -and $name -like 'approved-*')
            $isParent=($ProcessId -eq 199)
            $parentManaged=($isParent -and $name -ne 'inherited-unmanaged-parent')
            $proxyClean=($name -notin @('standalone-proxy-conflict','inherited-proxy-conflict','approved-proxy-conflict'))
            $standaloneKind=$(if($ProcessId -eq 200 -and $name -eq 'standalone-uvicorn'){'uvicorn'}elseif($ProcessId -eq 200 -and $name -like 'standalone-*'){'vite'}else{''})
            $approvedName=$(if($isApprovedChild){'spms-local-workspace'}else{''})
            $approvedLoopbackOnly=($name -ne 'approved-wildcard-allowed')
            $e=@{Pid=$ProcessId;ApprovedPath=($ProcessId -eq 100);LocalServiceIdentityVerified=$script:identity;
                ConfigDirMatches=$(if($isParent){$parentManaged}else{$script:environment -and -not ($script:badWorker -and $ProcessId -eq 201) -and -not ($ProcessId -eq 200 -and ($name -like 'standalone-*' -or $isScrubbedChild -or $isApprovedChild))});
                HttpProxyMatches=$(if($isParent){$parentManaged}else{-not $isScrubbedChild -and -not $isApprovedChild -and $proxyClean});
                HttpsProxyMatches=$(if($isParent){$parentManaged}else{-not $isScrubbedChild -and -not $isApprovedChild -and $proxyClean});
                AllProxyMatches=$(if($isParent){$parentManaged}else{-not $isScrubbedChild -and -not $isApprovedChild -and $proxyClean});
                NoProxyOnlyLoopback=$(if($isParent){$parentManaged}else{-not $isScrubbedChild -and -not $isApprovedChild});
                ProxyEnvClean=$(if($isParent){$parentManaged}else{$proxyClean});
                EnvironmentScrubbed=($isScrubbedChild -and $proxyClean);
                TlsVerificationEnabled=($name -ne 'standalone-unsafe-tls');UnexpectedTlsOverrideNames=@();UnexpectedProviderOverrideNames=@();
                StandaloneWebServer=$standaloneKind;ApprovedLocalPreview=$approvedName;ApprovedLocalPreviewLoopbackOnly=$approvedLoopbackOnly}
            [pscustomobject]@{ExitCode=0;TimedOut=$false;Output=($e|ConvertTo-Json -Compress)}
        }
        $pairedCases=@('wildcard-random-port','wildcard-ipv6','dual-stack','wrong-peer-port','wrong-peer-owner','detached-backend','detached-backend-direct','detached-backend-shared','detached-backend-bad-env','wildcard-bad-env','standalone-verified','standalone-uvicorn','standalone-proxy-conflict','standalone-unsafe-tls','standalone-unpaired','approved-verified','approved-wildcard-rejected','approved-wildcard-allowed','approved-proxy-conflict','approved-direct-outbound','inherited-verified','inherited-unmanaged-parent','inherited-parent-newer','inherited-proxy-conflict','inherited-direct-outbound')
        $extraCases=@('self-ipv4','self-ipv6','self-missing','self-other-owner','self-shared','self-plus-direct','self-plus-shared',
            'callback-v4','callback-v6','callback-missing-peer','callback-active','callback-no-listener','callback-reserved',
            'drain-ok','drain-expired','drain-other-pid','drain-client-reused','drain-server-reused','drain-port-rebound','drain-no-evidence',
            'drain-active-open','drain-direct','drain-lost-identity','drain-worker-restarted','drain-unseen')
        foreach($name in (@('detached-roadmap','unknown-environment','wrong-account-or-image','pid-reused','reader-timeout','wildcard-listener','ipv6-wildcard-listener','unknown-listener','wrong-address-same-port','shared-proxy-10808','shared-proxy-10813','preview-direct-ipv4','preview-direct-ipv6','preview-shared-proxy','preview-child-direct','preview-fixed-proxy','accepted-inbound','listener-state-unknown','owned-service','external-desktop','tcp-enumeration-failure','listener-enumeration-failure','non-listening-bind','gateway-worker','worker-unknown-environment','worker-wildcard-listener','unknown-persistent-recheck','vanished-loopback-recheck')+$pairedCases+$extraCases)){
            $script:GuardPreviewHistory=@{};$script:births=@{}
            $script:processes=@([pscustomobject]@{ProcessId=100;ParentProcessId=1;ExecutablePath='desktop';CommandLine='--proxy-server=http://127.0.0.1:10818'},
                [pscustomobject]@{ProcessId=200;ParentProcessId=$(if($name -like 'inherited-*'){199}else{999});ExecutablePath='C:\Python311\python.exe';CommandLine='roadmap serve --port 8765'},
                [pscustomobject]@{ProcessId=201;ParentProcessId=200;ExecutablePath='child';CommandLine=''})
            if($name -like 'inherited-*'){
                $script:processes+=@([pscustomobject]@{ProcessId=199;ParentProcessId=999;ExecutablePath='C:\venv\Scripts\python.exe';CommandLine='launcher'})
            }
            $connection=[pscustomobject]@{OwningProcess=100;LocalAddress='127.0.0.1';LocalPort=50000;RemoteAddress='127.0.0.1';RemotePort=8765;State='Established'}
            $listener=[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=8765;RemoteAddress='0.0.0.0';RemotePort=0;State='Listen'}
            $script:tcp=@($connection,$listener);$script:environment=$true;$script:identity=$true;$script:reusePid=$false;$script:timeout=$false;$script:reads=0;$script:enumerationFails=$false;$script:listenerFails=$false;$script:badWorker=$false
            $safe=$name -in @('self-ipv4','self-ipv6','callback-v4','callback-v6','drain-ok','detached-roadmap','preview-fixed-proxy','accepted-inbound','listener-state-unknown','owned-service','non-listening-bind','gateway-worker','vanished-loopback-recheck','worker-wildcard-listener','wildcard-random-port','wildcard-ipv6','dual-stack','detached-backend','standalone-verified','standalone-uvicorn','approved-verified','approved-wildcard-allowed','inherited-verified')
            switch($name){
                'unknown-environment' {$script:environment=$false}
                'wrong-account-or-image' {$script:identity=$false}
                'pid-reused' {$script:reusePid=$true}
                'reader-timeout' {$script:timeout=$true}
                'wildcard-listener' {$listener.LocalAddress='0.0.0.0'}
                'ipv6-wildcard-listener' {$script:tcp+=@([pscustomobject]@{OwningProcess=200;LocalAddress='::';LocalPort=8765;RemoteAddress='::';RemotePort=0;State='Listen'})}
                'unknown-listener' {$script:tcp=@($connection)}
                'wrong-address-same-port' {$connection.RemoteAddress='127.0.0.2'}
                'shared-proxy-10808' {$connection.RemotePort=10808;$listener.LocalPort=10808}
                'shared-proxy-10813' {$connection.RemotePort=10813;$listener.LocalPort=10813}
                'listener-state-unknown' {$listener.State='Closed'}
                'owned-service' {$script:processes[1].ParentProcessId=100}
                'external-desktop' {$connection.RemoteAddress='203.0.113.1';$connection.RemotePort=443}
                'tcp-enumeration-failure' {$script:enumerationFails=$true}
                'listener-enumeration-failure' {$script:listenerFails=$true}
                'unknown-persistent-recheck' {$script:tcp=@($connection)}
                'vanished-loopback-recheck' {$script:tcp=@($connection)}
                'worker-unknown-environment' {$script:badWorker=$true}

            }
            if($name -in @('preview-direct-ipv4','preview-direct-ipv6','preview-shared-proxy','preview-child-direct','preview-fixed-proxy','accepted-inbound')){
                $extra=[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=50001;RemoteAddress='203.0.113.1';RemotePort=443;State='Established'}
                switch($name){
                    'preview-direct-ipv6' {$extra.RemoteAddress='2001:db8::1'}
                    'preview-shared-proxy' {$extra.RemoteAddress='127.0.0.1';$extra.RemotePort=10808}
                    'preview-child-direct' {$extra.OwningProcess=201}
                    'preview-fixed-proxy' {$extra.RemoteAddress='127.0.0.1';$extra.RemotePort=10818}
                    'accepted-inbound' {$extra.LocalPort=8765;$extra.RemoteAddress='127.0.0.1';$extra.RemotePort=50000}
                }
                $script:tcp+=@($extra)
            }
            if($name -in $pairedCases){
                $connection.RemotePort=Get-Random -Minimum 20000 -Maximum 40000
                $listener.LocalPort=$connection.RemotePort
                $listener.LocalAddress=if($name -in 'wildcard-ipv6','dual-stack'){'::'}elseif($name -in 'approved-verified','approved-proxy-conflict','approved-direct-outbound','inherited-verified','inherited-unmanaged-parent','inherited-parent-newer','inherited-proxy-conflict','inherited-direct-outbound'){'127.0.0.1'}else{'0.0.0.0'}
                if($name -eq 'wildcard-ipv6'){$connection.LocalAddress='::1';$connection.RemoteAddress='::1'}
                $accept=[pscustomobject]@{OwningProcess=200;State='Established';LocalAddress=$connection.RemoteAddress;LocalPort=$connection.RemotePort;RemoteAddress=$connection.LocalAddress;RemotePort=$connection.LocalPort}
                if($name -eq 'dual-stack'){$accept.LocalAddress='::ffff:127.0.0.1';$accept.RemoteAddress='::ffff:127.0.0.1'}
                if($name -in 'wrong-peer-port','standalone-unpaired'){$accept.RemotePort++}
                if($name -eq 'wrong-peer-owner'){$accept.OwningProcess=999}
                if($name -eq 'wildcard-bad-env'){$script:environment=$false}
                $script:tcp+=@($accept)
                if($name -in 'approved-direct-outbound','inherited-direct-outbound'){
                    $script:tcp+=[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=55119;RemoteAddress='203.0.113.9';RemotePort=443;State='Established'}
                }
                if($name -like 'detached-backend*'){
                    $script:processes[2].ParentProcessId=999
                    $script:badWorker=$name -eq 'detached-backend-bad-env'
                    $script:tcp+=@([pscustomobject]@{OwningProcess=201;LocalAddress='0.0.0.0';LocalPort=48001;RemotePort=0;State='Listen'},
                        [pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=51111;RemoteAddress='127.0.0.1';RemotePort=48001;State='Established'},
                        [pscustomobject]@{OwningProcess=201;LocalAddress='127.0.0.1';LocalPort=48001;RemoteAddress='127.0.0.1';RemotePort=51111;State='Established'})
                    if($name -in 'detached-backend-direct','detached-backend-shared'){
                        $external=$name -eq 'detached-backend-direct'
                        $script:tcp+=[pscustomobject]@{OwningProcess=201;LocalAddress='127.0.0.1';LocalPort=51112;RemoteAddress=$(if($external){'203.0.113.4'}else{'127.0.0.1'});RemotePort=$(if($external){443}else{10808});State='Established'}
                    }
                }
            }
            $script:inventory=@($script:tcp|Where-Object {$_.RemotePort -eq 0})
            if($name -eq 'non-listening-bind'){$script:tcp+=@([pscustomobject]@{OwningProcess=200;LocalAddress='0.0.0.0';LocalPort=55078;RemoteAddress='0.0.0.0';RemotePort=0;State='Bound'})}
            if($name -in @('gateway-worker','worker-unknown-environment','worker-wildcard-listener')){
                $worker=[pscustomobject]@{OwningProcess=201;LocalAddress=$(if($name -eq 'worker-wildcard-listener'){'0.0.0.0'}else{'127.0.0.1'});LocalPort=51383;RemoteAddress='0.0.0.0';RemotePort=0;State='Listen'}
                $script:inventory+=@($worker)
                $script:tcp+=@($worker,[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=55078;RemoteAddress='127.0.0.1';RemotePort=51383;State='Established'},
                    [pscustomobject]@{OwningProcess=201;LocalAddress='127.0.0.1';LocalPort=51383;RemoteAddress='127.0.0.1';RemotePort=55078;State='Established'})
            }
            if($name -eq 'vanished-loopback-recheck'){
                function Get-NetTCPConnection{if($script:reads -gt 0){@()}else{$script:tcp}}
            }else{function Get-NetTCPConnection{if($script:enumerationFails){throw 'Fixture TCP enumeration failure'};$script:tcp}}
            if($name -like 'self-*'){
                $address=if($name -eq 'self-ipv6'){'::1'}else{'127.0.0.1'}
                $port=if($name -eq 'self-shared'){10808}else{8034}
                $script:tcp+=[pscustomobject]@{OwningProcess=200;LocalAddress=$address;LocalPort=8033;RemoteAddress=$address;RemotePort=$port;State='Established'}
                if($name -ne 'self-missing'){
                    $script:tcp+=[pscustomobject]@{OwningProcess=$(if($name -eq 'self-other-owner'){999}else{200});LocalAddress=$address;LocalPort=$port;RemoteAddress=$address;RemotePort=8033;State='Established'}
                }
                if($name -eq 'self-plus-direct'){$script:tcp+=[pscustomobject]@{OwningProcess=200;LocalAddress=$address;LocalPort=55111;RemoteAddress='203.0.113.1';RemotePort=443;State='Established'}}
                if($name -eq 'self-plus-shared'){$script:tcp+=[pscustomobject]@{OwningProcess=200;LocalAddress=$address;LocalPort=55111;RemoteAddress=$address;RemotePort=10813;State='Established'}}
            }
            if($name -like 'callback-*'){
                $address=if($name -eq 'callback-v6'){'::1'}else{'127.0.0.1'}
                $port=switch($name){'callback-active'{50001};'callback-reserved'{10813};default{50000}}
                $script:processes[0].ExecutablePath='code'
                $script:inventory=@(if($name -ne 'callback-no-listener'){[pscustomobject]@{OwningProcess=100;LocalAddress=$address;LocalPort=6891;ReportedState=2}})
                $script:tcp=@([pscustomobject]@{OwningProcess=100;LocalAddress=$address;LocalPort=6891;RemoteAddress=$address;RemotePort=$port;State='Established'})
                if($name -ne 'callback-missing-peer'){$script:tcp+=[pscustomobject]@{OwningProcess=999;LocalAddress=$address;LocalPort=$port;RemoteAddress=$address;RemotePort=6891;State='Established'}}
            }
            if($name -like 'drain-*'){
                $client='100|127.0.0.1|50000|127.0.0.1|8765'
                $server='200|127.0.0.1|8765|127.0.0.1|50000'
                $birth=$script:started.ToUniversalTime().ToFileTimeUtc()+10000
                $script:births=@{$client=$birth;$server=$birth+1}
                $accept=[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=8765;RemoteAddress='127.0.0.1';RemotePort=50000;State='Established'}
                $script:tcp=@($connection,$accept)
                if($name -ne 'drain-unseen'){
                    $prior=Get-GuardRuntimeSafety
                    if(!$prior.Safe -or $script:GuardPreviewHistory.Count -ne 1){throw "No proof built for $name"}
                    $proof=@($script:GuardPreviewHistory.Values)[0]
                }
                $script:inventory=@()
                switch($name){
                    'drain-expired' {$proof.At-=151*[Diagnostics.Stopwatch]::Frequency}
                    'drain-other-pid' {$accept.OwningProcess=555}
                    'drain-client-reused' {$script:births[$client]++}
                    'drain-server-reused' {$script:births[$server]++}
                    'drain-port-rebound' {$listener.OwningProcess=999;$script:inventory=@($listener)}
                    'drain-no-evidence' {$script:births=@{}}
                    'drain-active-open' {$accept.RemotePort=50001}
                    'drain-direct' {$script:tcp+=[pscustomobject]@{OwningProcess=200;LocalAddress='127.0.0.1';LocalPort=55112;RemoteAddress='203.0.113.2';RemotePort=443;State='Established'}}
                    'drain-lost-identity' {$script:identity=$false}
                    'drain-worker-restarted' {$proof.ServerStart++}
                }
            }
            $thrown=$false
            try{$observed=Get-GuardRuntimeSafety -EvidenceBudgetMilliseconds 3000}catch{if($name -notin @('tcp-enumeration-failure','listener-enumeration-failure')){throw};$thrown=$true}
            if($name -in @('tcp-enumeration-failure','listener-enumeration-failure')){if(-not $thrown){throw 'Enumeration failure was silently approved.'}}
            elseif($observed.Safe -ne $safe){throw ('Local preview regression failed: '+$name+' '+($observed|ConvertTo-Json -Depth 10 -Compress))}
            if($name -in 'self-ipv4','self-ipv6' -and $observed.InternalSocketRows -ne 2){throw 'Missing internal socket pair.'}
            if($name -in 'callback-v4','callback-v6' -and $observed.LocalCallbackCount -ne 1){throw 'Missing local passive proof.'}
            if($name -eq 'drain-ok' -and ($observed.DrainingPairCount -ne 1 -or @($observed.PreviewServices).Count -ne 1 -or @($script:GuardPreviewHistory.Values)[0].At -ne $proof.At)){throw 'Draining connection not reverified or lifetime extended.'}
            if($name -in 'self-plus-direct','self-plus-shared' -and ($observed.UnexpectedConnections.Count -ne 1 -or $observed.Issues -contains 'UnverifiedLocalPreview')){throw 'Local pair hid a prohibited outgoing connection.'}
            if($name -eq 'unknown-persistent-recheck' -and $observed.Issues -notcontains 'UnverifiedLocalPreview'){throw 'Persistent unknown loopback was not identified.'}
            if($name -eq 'unknown-persistent-recheck' -and -not $observed.PSObject.Properties['LoopbackRecheck']){throw 'Persistent unknown loopback was not rechecked.'}
            if($name -eq 'detached-roadmap' -and (@($observed.PreviewServices).Count -ne 1 -or 201 -notin $observed.PreviewMonitoredPids)){throw 'Detached service monitoring omitted its child.'}
            if($name -eq 'standalone-proxy-conflict' -and @($observed.PreviewServiceChecks|Where-Object {$_.Reason -eq 'ProxyEnvConflict' -and $_.ProcessName -eq 'python.exe'}).Count -ne 1){throw 'ProxyEnvConflict diagnostic or ProcessName missing.'}
            if($name -eq 'approved-wildcard-rejected' -and @($observed.PreviewServiceChecks|Where-Object {$_.Reason -eq 'NonLoopbackListener'}).Count -ne 1){throw 'LoopbackOnly approved preview did not reject wildcard listener.'}
            if($name -eq 'approved-verified' -and @($observed.PreviewServiceChecks|Where-Object {$_.Accepted -and $_.Reason -eq 'VerifiedApprovedLocalPreview'}).Count -ne 1){throw 'Approved local preview acceptance reason mismatch.'}
            if($name -eq 'inherited-verified' -and @($observed.PreviewServiceChecks|Where-Object {$_.Accepted -and $_.Reason -eq 'VerifiedInheritedPreview'}).Count -ne 1){throw 'Inherited preview acceptance reason mismatch.'}
            [pscustomobject]@{Name=$name;Passed=$true;ExpectedSafe=$safe}
        }
    })
}finally{Remove-Module $module -Force}
# 原生进程令牌、启动时间和映像比较在独立本机服务上验证，不启动生产 Claude。
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Runtime.psm1')
$fixture=Join-Path $PSScriptRoot ('private\preview-fixture-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $fixture 'private')|Out-Null
$server=$null
try{
    $reader=Join-Path $fixture 'Read-ClaudeProcessEnvironment.py'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Read-ClaudeProcessEnvironment.py') -Destination $reader
    $state=Get-GuardState
    $state|ConvertTo-Json -Depth 40|Set-Content -LiteralPath (Join-Path $fixture 'private\deployment.json') -Encoding utf8
    $info=[Diagnostics.ProcessStartInfo]::new();$info.FileName=Resolve-GuardReaderPython;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.ArgumentList.Add('-c');$info.ArgumentList.Add('import socket,time; s=socket.socket(); s.bind(("127.0.0.1",0)); s.listen(); time.sleep(30)')
    $environment=New-GuardDesktopEnvironment $state
    foreach($key in $environment.Keys){if($null -eq $environment[$key]){$null=$info.Environment.Remove($key)}else{$info.Environment[$key]=[string]$environment[$key]}}
    $server=[Diagnostics.Process]::Start($info)
    $started=$server.StartTime.ToUniversalTime().ToFileTimeUtc()
    $output=& $info.FileName $reader $server.Id --local-service-path $info.FileName --local-service-started $started 2>$null
    if($LASTEXITCODE -ne 0){throw 'Native local service proof failed.'}
    $e=$output|ConvertFrom-Json
    if(-not $e.LocalServiceIdentityVerified -or $e.ApprovedPath -or -not $e.ConfigDirMatches -or -not $e.HttpProxyMatches){throw 'Native local service proof was not bound to its environment.'}
    $cases+=@([pscustomobject]@{Name='native-same-account-image-start-environment';Passed=$true})
    foreach($case in @('default-path-denied','wrong-start','wrong-image','wrong-account')){
        $arguments=@($reader,[string]$server.Id)
        if($case -ne 'default-path-denied'){$arguments+=@('--local-service-path',$(if($case -eq 'wrong-image'){'C:\Windows\not-the-server.exe'}else{$info.FileName}),'--local-service-started',[string]$(if($case -eq 'wrong-start'){$started+1}else{$started}))}
        if($case -eq 'wrong-account'){$state.UserSid='S-1-5-18';$state|ConvertTo-Json -Depth 40|Set-Content -LiteralPath (Join-Path $fixture 'private\deployment.json') -Encoding utf8}
        $output=& $info.FileName @arguments 2>$null
        if($LASTEXITCODE -eq 0 -or $output){throw ('Native local service negative proof failed: '+$case)}
        $cases+=@([pscustomobject]@{Name=('native-'+$case);Passed=$true})
    }
    # Restore real account state after wrong-account negative check, then verify Python flag skipping
    # (-I -B -X utf8) and machine-local approved preview script matching in BOTH Python and native C# PEB readers.
    $state=Get-GuardState
    $state|ConvertTo-Json -Depth 40|Set-Content -LiteralPath (Join-Path $fixture 'private\deployment.json') -Encoding utf8
    $scriptFile=Join-Path $fixture 'local_preview_stub.py'
    $otherScript=Join-Path $fixture 'other_stub.py'
    [IO.File]::WriteAllText($scriptFile,"import socket,time`ns=socket.socket(); s.bind(('127.0.0.1',0)); s.listen(); time.sleep(30)`n",[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($otherScript,"import time; time.sleep(30)`n",[Text.UTF8Encoding]::new($false))
    $pyExe=$info.FileName
    $allowlistDoc=@{SchemaVersion=1;Entries=@(@{Name='fixture-custom-app';ExecutablePath=$pyExe;ScriptPath=$scriptFile;LoopbackOnly=$true})}
    $allowlistDoc|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $fixture 'private\approved-local-previews.json') -Encoding utf8
    $approvedObj=[pscustomobject]@{Names=@('fixture-custom-app');Exes=@($pyExe);Scripts=@($scriptFile);LoopbackOnly=@($true)}
    $bareInterpObj=[pscustomobject]@{Names=@('bare-python');Exes=@($pyExe);Scripts=@('');LoopbackOnly=@($true)}
    $customProc=$null;$flagProc=$null;$conflictProc=$null;$otherProc=$null
    try{
        $ci=[Diagnostics.ProcessStartInfo]::new();$ci.FileName=$pyExe;$ci.UseShellExecute=$false;$ci.CreateNoWindow=$true
        foreach($a in @('-I','-B','-X','utf8',$scriptFile,'--port','18080')){$ci.ArgumentList.Add($a)}
        foreach($k in @('CLAUDE_CONFIG_DIR','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','NO_PROXY')){$null=$ci.Environment.Remove($k)}
        $customProc=[Diagnostics.Process]::Start($ci)
        $cStarted=$customProc.StartTime.ToUniversalTime().ToFileTimeUtc()
        $pyCustom=(& $pyExe $reader $customProc.Id --local-service-path $pyExe --local-service-started $cStarted 2>$null)|ConvertFrom-Json
        $natCustom=(Invoke-GuardNativeEnvironmentRead -ProcessId $customProc.Id -State $state -LocalServicePath $pyExe -LocalServiceStarted $cStarted -ApprovedPreviews $approvedObj).Output|ConvertFrom-Json
        if($pyCustom.ApprovedLocalPreview -ne 'fixture-custom-app' -or $natCustom.ApprovedLocalPreview -ne 'fixture-custom-app' -or -not $pyCustom.ProxyEnvClean -or -not $natCustom.ProxyEnvClean -or -not $pyCustom.EnvironmentScrubbed -or -not $natCustom.EnvironmentScrubbed){
            throw ('Native/Python approved preview script proof failed: py='+($pyCustom|ConvertTo-Json -Compress)+' nat='+($natCustom|ConvertTo-Json -Compress))
        }
        $natBare=(Invoke-GuardNativeEnvironmentRead -ProcessId $customProc.Id -State $state -LocalServicePath $pyExe -LocalServiceStarted $cStarted -ApprovedPreviews $bareInterpObj).Output|ConvertFrom-Json
        if($natBare.ApprovedLocalPreview){throw 'Interpreter entry without ScriptPath must be rejected.'}
        $cases+=@([pscustomobject]@{Name='native-approved-script-with-python-flags-parity';Passed=$true})
        $cases+=@([pscustomobject]@{Name='native-bare-interpreter-allowlist-rejected';Passed=$true})

        $oi=[Diagnostics.ProcessStartInfo]::new();$oi.FileName=$pyExe;$oi.UseShellExecute=$false;$oi.CreateNoWindow=$true
        foreach($a in @('-I','-B','-X','utf8',$otherScript)){$oi.ArgumentList.Add($a)}
        foreach($k in @('CLAUDE_CONFIG_DIR','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','NO_PROXY')){$null=$oi.Environment.Remove($k)}
        $otherProc=[Diagnostics.Process]::Start($oi)
        $oStarted=$otherProc.StartTime.ToUniversalTime().ToFileTimeUtc()
        $pyOther=(& $pyExe $reader $otherProc.Id --local-service-path $pyExe --local-service-started $oStarted 2>$null)|ConvertFrom-Json
        $natOther=(Invoke-GuardNativeEnvironmentRead -ProcessId $otherProc.Id -State $state -LocalServicePath $pyExe -LocalServiceStarted $oStarted -ApprovedPreviews $approvedObj).Output|ConvertFrom-Json
        if($pyOther.ApprovedLocalPreview -or $natOther.ApprovedLocalPreview){throw 'Unapproved Python script matched allowlist.'}
        $cases+=@([pscustomobject]@{Name='native-unapproved-script-rejected';Passed=$true})

        $pi=[Diagnostics.ProcessStartInfo]::new();$pi.FileName=$pyExe;$pi.UseShellExecute=$false;$pi.CreateNoWindow=$true
        foreach($a in @('-I','-B','-X','utf8',$scriptFile)){$pi.ArgumentList.Add($a)}
        $pi.Environment['HTTP_PROXY']='http://127.0.0.1:10808'
        $conflictProc=[Diagnostics.Process]::Start($pi)
        $pStarted=$conflictProc.StartTime.ToUniversalTime().ToFileTimeUtc()
        $pyConf=(& $pyExe $reader $conflictProc.Id --local-service-path $pyExe --local-service-started $pStarted 2>$null)|ConvertFrom-Json
        $natConf=(Invoke-GuardNativeEnvironmentRead -ProcessId $conflictProc.Id -State $state -LocalServicePath $pyExe -LocalServiceStarted $pStarted -ApprovedPreviews $approvedObj).Output|ConvertFrom-Json
        if($pyConf.ProxyEnvClean -or $natConf.ProxyEnvClean -or $pyConf.ApprovedLocalPreview -or $natConf.ApprovedLocalPreview){throw 'Shared proxy env was not rejected for approved script.'}
        $cases+=@([pscustomobject]@{Name='native-shared-proxy-env-rejected';Passed=$true})

        $fi=[Diagnostics.ProcessStartInfo]::new();$fi.FileName=$pyExe;$fi.UseShellExecute=$false;$fi.CreateNoWindow=$true
        foreach($a in @('-I','-B','-X','utf8','-m','http.server','0','--bind','127.0.0.1')){$fi.ArgumentList.Add($a)}
        foreach($k in @('CLAUDE_CONFIG_DIR','HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','NO_PROXY')){$null=$fi.Environment.Remove($k)}
        $flagProc=[Diagnostics.Process]::Start($fi)
        $fStarted=$flagProc.StartTime.ToUniversalTime().ToFileTimeUtc()
        $pyFlag=(& $pyExe $reader $flagProc.Id --local-service-path $pyExe --local-service-started $fStarted 2>$null)|ConvertFrom-Json
        $natFlag=(Invoke-GuardNativeEnvironmentRead -ProcessId $flagProc.Id -State $state -LocalServicePath $pyExe -LocalServiceStarted $fStarted -ApprovedPreviews $approvedObj).Output|ConvertFrom-Json
        if($pyFlag.StandaloneWebServer -ne 'python-http' -or $natFlag.StandaloneWebServer -ne 'python-http'){throw 'Python -I -B -X utf8 -m http.server was not recognized.'}
        $cases+=@([pscustomobject]@{Name='native-python-flags-http-server-parity';Passed=$true})
    }finally{
        foreach($proc in @($customProc,$flagProc,$conflictProc,$otherProc)){
            if($proc){if(-not $proc.HasExited){$proc.Kill();$null=$proc.WaitForExit(2000)};$proc.Dispose()}
        }
    }
}finally{
    if($server){if(-not $server.HasExited){$server.Kill();$null=$server.WaitForExit(2000)};$server.Dispose()}
    $full=[IO.Path]::GetFullPath($fixture);$private=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'private'))
    if(-not $full.StartsWith($private+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^preview-fixture-[a-f0-9]{32}$'){throw 'Unsafe fixture cleanup.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
$result=[pscustomobject]@{Time=(Get-Date).ToString('o');Passed=$true;FixtureOnly=$true;NativeLocalServiceEvidence=$true;ProductionProcessesTouched=$false;Cases=$cases}
$result|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $PSScriptRoot 'evidence\local-preview-regression.json') -Encoding utf8
$result
