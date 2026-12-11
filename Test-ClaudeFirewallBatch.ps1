# Isolated checks of the production rule selector and validators. No Windows rules are changed.
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$module=Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -PassThru -Force
& $module {
    # Fixture filters are attached to the selected rule. Reordering the rules
    # deliberately gives the objects a different order from the expected paths.
    function Get-NetFirewallApplicationFilter { process { [pscustomobject]@{Program=$_.Program} } }
    function Get-NetFirewallAddressFilter { process { [pscustomobject]@{RemoteAddress=$_.Addresses} } }
    function Get-NetFirewallPortFilter { process { [pscustomobject]@{Protocol=$_.Protocol;RemotePort=$_.Ports} } }
    function Get-NetFirewallProfile { param($PolicyStore) [pscustomobject]@{Enabled=$true} }
    function Get-GuardDesktop { [pscustomobject]@{Path='C:\fixture\client.exe';Hash='abc';Version='1'} }
    function Get-GuardState { [pscustomobject]@{Desktop=(Get-GuardDesktop)} }
    $client=(Get-GuardDesktop).Path
    $name=Get-GuardRuleName $client
    $tcpName=$name.Replace('ClaudeProGuard-','ClaudeProGuardProxy-TCP-')
    $udpName=$name.Replace('ClaudeProGuard-','ClaudeProGuardProxy-UDP-')
    function Read-GuardJson { [pscustomobject]@{Rules=@([pscustomobject]@{Path=$client;Name=$name;RemoteAddress=@('203.0.113.0/24')})} }
    function Get-NetFirewallRule {
        param($Name,$PolicyStore)
        if($Name -ne 'ClaudeProGuard*' -or $PolicyStore -ne 'ActiveStore'){throw 'Unexpected store or lookup'}
        $readCount.Value++
        $ruleSet
    }
    foreach($case in 'healthy','missing','duplicate','wrong-program','wrong-ports','wrong-address','protocol','direct-coverage','disabled'){
        $readCount=[ref]0
        $ruleSet=@(foreach($n in $udpName,$name,$tcpName){
            $protocol=if($n -eq $name){'Any'}elseif($n -eq $tcpName){'TCP'}else{'UDP'}
            [pscustomobject]@{Name=$n;Program=$client;Protocol=$protocol;Enabled=$true;Action='Block';Direction='Outbound';Profile='Any';Ports=@('10808','10813');Addresses=if($n -eq $name){@('203.0.113.0/24')}else{@('127.0.0.0/8')}}
        })
        switch($case){
            'missing' {$ruleSet=@($ruleSet[0],$ruleSet[1])}
            'duplicate' {$ruleSet+=@($ruleSet[2])}
            'wrong-program' {$ruleSet[0].Program='C:\fixture\other.exe'}
            'wrong-ports' {$ruleSet[2].Ports=@('10808')}
            'wrong-address' {$ruleSet[2].Addresses=@('0.0.0.0/0')}
            'protocol' {$ruleSet[2].Protocol='UDP'}
            'direct-coverage' {$ruleSet[1].Addresses=@('127.0.0.0/8')}
            'disabled' {$ruleSet[1].Enabled=$false}
        }
        $failure=$null
        try{Assert-GuardFirewall -DesktopOnly}catch{$failure=$_.Exception.Message}
        if($readCount.Value -ne 1 -or (($null -eq $failure) -ne ($case -eq 'healthy'))){throw "Unexpected outcome for $case ($failure)"}
    }
    # 非 DesktopOnly 完整校验必须复用同一轮实时 ActiveStore 枚举，避免 Assert-CodePrepared 重复扫描。
    $codePaths=@('C:\fixture\code1\claude.exe','C:\fixture\code2\claude.exe','C:\fixture\code3\claude.exe')
    function Get-GuardState { [pscustomobject]@{Desktop=(Get-GuardDesktop);CodeCoverage='prepared';CodePaths=$codePaths} }
    function Import-Module {}
    $script:preparedCalls=0
    function Assert-CodePrepared($ActiveRules,$Snapshot) {
        $script:preparedCalls++
        if($null -eq $ActiveRules -or $null -eq $Snapshot){throw 'Assert-CodePrepared did not receive live rule batch.'}
        foreach($cp in $codePaths){Assert-GuardRule $cp $ActiveRules $Snapshot}
    }
    $allPaths=@($client)+$codePaths
    function Read-GuardJson { [pscustomobject]@{Rules=@($allPaths|ForEach-Object {[pscustomobject]@{Path=$_;Name=(Get-GuardRuleName $_);RemoteAddress=@('203.0.113.0/24')}})} }
    $readCount=[ref]0
    $ruleSet=@(foreach($p in $allPaths){
        $dn=Get-GuardRuleName $p
        $tn=$dn.Replace('ClaudeProGuard-','ClaudeProGuardProxy-TCP-')
        $un=$dn.Replace('ClaudeProGuard-','ClaudeProGuardProxy-UDP-')
        [pscustomobject]@{Name=$dn;Program=$p;Protocol='Any';Enabled=$true;Action='Block';Direction='Outbound';Profile='Any';Ports=@();Addresses=@('203.0.113.0/24')}
        [pscustomobject]@{Name=$tn;Program=$p;Protocol='TCP';Enabled=$true;Action='Block';Direction='Outbound';Profile='Any';Ports=@('10808','10813');Addresses=@('127.0.0.0/8')}
        [pscustomobject]@{Name=$un;Program=$p;Protocol='UDP';Enabled=$true;Action='Block';Direction='Outbound';Profile='Any';Ports=@('10808','10813');Addresses=@('127.0.0.0/8')}
    })
    $snapshotOut=@{}
    Assert-GuardFirewall -RuleSnapshot $snapshotOut
    if($readCount.Value -ne 1 -or $script:preparedCalls -ne 1 -or $snapshotOut['Rules'].Count -ne 12){throw "Full firewall verification performed $($readCount.Value) enumerations."}

    # Install-GuardFirewall 批量枚举与 StrictMode 空/单/多规则分支回归（覆盖新版 Desktop 首次建规、混合升级、重复规则及组冲突）。
    $probePath=Get-GuardPath 'runtime\network-probe.exe'
    $installCodePaths=@('C:\fixture\code1\claude.exe')
    $installDesktop=[pscustomobject]@{Path='C:\fixture\Claude_19.9903.0.0\Claude.exe';Hash='new-hash';Version='19.9903.0.0'}
    $installAllPaths=@($installDesktop.Path,$probePath)+$installCodePaths
    $writtenJson=@{}
    function Test-GuardAdmin { $true }
    function Get-GuardDesktop { $installDesktop }
    function Get-GuardState { [pscustomobject]@{Desktop=$installDesktop;CodeCoverage='prepared';CodePaths=$installCodePaths;FirewallInstalled=$false} }
    function Write-GuardJson([string]$Path,$Data) {
        $writtenJson[$Path]=($Data|ConvertTo-Json -Depth 20|ConvertFrom-Json)
    }
    function Read-GuardJson([string]$Path) {
        if($writtenJson.ContainsKey($Path)){return $writtenJson[$Path]}
        throw "Unexpected Read-GuardJson path: $Path"
    }
    function New-RuleObj([string]$RuleName,[string]$Program,[string]$Protocol,[string]$Group=$script:Group) {
        $ports=if($Protocol -eq 'Any'){@()}else{@('10808','10813')}
        $addrs=if($Protocol -eq 'Any'){@('203.0.113.0/24')}else{@('127.0.0.0/8')}
        [pscustomobject]@{Name=$RuleName;Group=$Group;Program=$Program;Protocol=$Protocol;Enabled=$true;Action='Block';Direction='Outbound';Profile='Any';Ports=$ports;Addresses=$addrs}
    }
    $installCases=0
    foreach($installCase in 'fresh-all-new','mixed-new-desktop-and-existing','duplicate-direct','duplicate-proxy','collision-direct','collision-proxy'){
        $installCases++
        $writtenJson=@{}
        $storeRules=[Collections.Generic.List[object]]::new()
        if($installCase -ne 'fresh-all-new'){
            foreach($p in @($probePath)+$installCodePaths){
                $dn=Get-GuardRuleName $p
                $storeRules.Add((New-RuleObj $dn $p 'Any'))
                $storeRules.Add((New-RuleObj ($dn.Replace('ClaudeProGuard-','ClaudeProGuardProxy-TCP-')) $p 'TCP'))
                $storeRules.Add((New-RuleObj ($dn.Replace('ClaudeProGuard-','ClaudeProGuardProxy-UDP-')) $p 'UDP'))
            }
        }
        $deskDirect=Get-GuardRuleName $installDesktop.Path
        $deskTcp=$deskDirect.Replace('ClaudeProGuard-','ClaudeProGuardProxy-TCP-')
        switch($installCase){
            'duplicate-direct' { $storeRules.Add((New-RuleObj $deskDirect $installDesktop.Path 'Any')); $storeRules.Add((New-RuleObj $deskDirect $installDesktop.Path 'Any')) }
            'duplicate-proxy'  { $storeRules.Add((New-RuleObj $deskTcp $installDesktop.Path 'TCP')); $storeRules.Add((New-RuleObj $deskTcp $installDesktop.Path 'TCP')) }
            'collision-direct' { $storeRules.Add((New-RuleObj $deskDirect $installDesktop.Path 'Any' 'Other Group')) }
            'collision-proxy'  { $storeRules.Add((New-RuleObj $deskTcp $installDesktop.Path 'TCP' 'Other Group')) }
        }
        $storeEnumCount=[ref]0;$activeEnumCount=[ref]0;$newCalls=[ref]0;$setCalls=[ref]0
        function Get-NetFirewallRule {
            param($Name,$PolicyStore,$ErrorAction)
            if($Name -ne 'ClaudeProGuard*'){throw "Unexpected rule filter: $Name"}
            if($PolicyStore -eq 'ActiveStore'){$activeEnumCount.Value++}else{$storeEnumCount.Value++}
            @($storeRules.ToArray())
        }
        function New-NetFirewallRule {
            param($Name,$DisplayName,$Group,$Direction,$Action,$Enabled,$Profile,$Program,$Protocol,$RemoteAddress,$RemotePort)
            $newCalls.Value++
            $r=New-RuleObj $Name $Program $Protocol $Group
            $storeRules.Add($r)
            $r
        }
        function Set-NetFirewallRule {
            param($InputObject,$Direction,$Action,$Enabled,$Profile,$Program,$Protocol,$RemoteAddress,$RemotePort)
            if($null -eq $InputObject){throw 'Set-NetFirewallRule missing InputObject'}
            $setCalls.Value++
            $InputObject.Program=$Program;$InputObject.Protocol=$Protocol
            $InputObject
        }
        $instSnap=@{}
        $instErr=$null
        try{Install-GuardFirewall -RuleSnapshot $instSnap}catch{$instErr=$_.Exception.Message}
        switch($installCase){
            'fresh-all-new' {
                if($null -ne $instErr -or $storeEnumCount.Value -ne 1 -or $activeEnumCount.Value -ne 1 -or $newCalls.Value -ne 9 -or $setCalls.Value -ne 0 -or $instSnap['Rules'].Count -ne 9){
                    throw "fresh-all-new failed: err=$instErr store=$($storeEnumCount.Value) active=$($activeEnumCount.Value) new=$($newCalls.Value) set=$($setCalls.Value)"
                }
            }
            'mixed-new-desktop-and-existing' {
                if($null -ne $instErr -or $storeEnumCount.Value -ne 1 -or $activeEnumCount.Value -ne 1 -or $newCalls.Value -ne 3 -or $setCalls.Value -ne 6 -or $instSnap['Rules'].Count -ne 9){
                    throw "mixed-new-desktop-and-existing failed: err=$instErr store=$($storeEnumCount.Value) active=$($activeEnumCount.Value) new=$($newCalls.Value) set=$($setCalls.Value)"
                }
            }
            'duplicate-direct' { if($instErr -notlike 'Firewall rule missing or ambiguous: ClaudeProGuard-*'){throw "Expected duplicate direct error, got: $instErr"} }
            'duplicate-proxy'  { if($instErr -notlike 'Firewall rule missing or ambiguous: ClaudeProGuardProxy-TCP-*'){throw "Expected duplicate proxy error, got: $instErr"} }
            'collision-direct' { if($instErr -ne 'Firewall rule name collision.'){throw "Expected direct collision error, got: $instErr"} }
            'collision-proxy'  { if($instErr -ne 'Alternative proxy rule name collision.'){throw "Expected proxy collision error, got: $instErr"} }
        }
    }
    [pscustomobject]@{Passed=$true;Cases=(10+$installCases)}
} | ForEach-Object { $guardResult=$_ }
# Assert-CodePrepared 传入空规则数组时不得因 if 表达式解包退化为 $null 并重复扫描 ActiveStore。
$gateModule=Import-Module (Join-Path $PSScriptRoot 'ClaudeCodeGate.psm1') -PassThru -Force
& $gateModule {
    $root='C:\fixture\cache-root'
    $codePath='C:\fixture\cache-root\2.1.341\e781a361fa48\claude.exe'
    function Get-GuardState { [pscustomobject]@{UserSid='S-1-5-21-1-2-3-1001';Desktop=[pscustomobject]@{Path='C:\fixture\Claude.exe'};CodeCoverage='prepared';CodePaths=@($codePath);CodeGate=[pscustomobject]@{Schema=1;Roots=@($root);ArchivePath='C:\fixture\app.asar';ArchiveHash='h1';PayloadHash='p1'}} }
    function Get-GuardCodeCacheRoots { @($root) }
    function Get-GuardHash { 'h1' }
    function Assert-CodeCacheGate {}
    function Get-ChildItem { @() }
    $fallbackCount=[ref]0
    function Get-NetFirewallRule { $fallbackCount.Value++; throw 'Unexpected fallback ActiveStore enumeration' }
    $seenRules=[ref]$null;$seenNull=[ref]$false
    function Assert-GuardRule([string]$Path,[object[]]$ActiveRules=$null,$Snapshot=$null) {
        if($null -eq $ActiveRules){$seenNull.Value=$true}
        $seenRules.Value=@($ActiveRules)
        throw 'Firewall rule missing or ambiguous: empty-batch'
    }
    $err=$null
    try{Assert-CodePrepared -ActiveRules @() -Snapshot ([pscustomobject]@{Rules=@()})}catch{$err=$_.Exception.Message}
    if($fallbackCount.Value -ne 0 -or $seenNull.Value -or $null -eq $seenRules.Value -or @($seenRules.Value).Count -ne 0 -or $err -ne 'Firewall rule missing or ambiguous: empty-batch'){
        throw "Empty ActiveRules batch check failed: fallback=$($fallbackCount.Value) seenNull=$($seenNull.Value) err=$err"
    }
}
[pscustomobject]@{Passed=$true;Cases=($guardResult.Cases+1)}
