# Isolated regression suite for ClaudeGuard-Cleanup.psm1. No production files or real firewall rules are touched.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

$project=$PSScriptRoot
$guardMod=Import-Module (Join-Path $project 'ClaudeGuard.psm1') -PassThru -Force
$cleanupMod=Import-Module (Join-Path $project 'ClaudeGuard-Cleanup.psm1') -PassThru -Force

$fixture=Join-Path ([IO.Path]::GetTempPath()) ('ClaudeCleanupTests-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $fixture,(Join-Path $fixture 'private'),(Join-Path $fixture 'evidence'),(Join-Path $fixture 'runtime')
$checks=[Collections.Generic.List[string]]::new()

try {
    & $cleanupMod {
        param($Fixture,$Checks)
        function Require([bool]$Ok,[string]$Name) {
            if(-not $Ok){throw ('Cleanup fixture failed: '+$Name)}
            $Checks.Add($Name)
        }
        function Write-SizedFile([string]$Path,[int]$Bytes=1024,[string]$Text=$null) {
            $dir=Split-Path $Path -Parent
            if(-not (Test-Path -LiteralPath $dir)){$null=New-Item -ItemType Directory -Path $dir -Force}
            if(-not [string]::IsNullOrEmpty($Text)){[IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false))}
            else{[IO.File]::WriteAllBytes($Path,(New-Object byte[] $Bytes))}
        }

        $priv=Join-Path $Fixture 'private'
        $evid=Join-Path $Fixture 'evidence'
        $curDesktop=Join-Path $Fixture 'WindowsApps\Claude_19.9903.0.0\Claude.exe'
        $curAuxExe=Join-Path $Fixture 'WindowsApps\Claude_19.9903.0.0\resources\cowork-svc.exe'
        $oldDesktopMissing=Join-Path $Fixture 'WindowsApps\Claude_18.57950.2.0\Claude.exe'
        $oldDesktopStillOnDisk=Join-Path $Fixture 'WindowsApps\Claude_18.9999.0.0\Claude.exe'
        $probeExe=Join-Path $Fixture 'runtime\network-probe.exe'
        Write-SizedFile $curDesktop 2048
        Write-SizedFile $curAuxExe 2048
        Write-SizedFile $oldDesktopStillOnDisk 2048
        Write-SizedFile $probeExe 2048

        $root1=Join-Path $Fixture 'caches\roaming\claude-code'
        $root2=Join-Path $Fixture 'caches\localcache\claude-code'
        $root3=Join-Path $Fixture 'caches\claudedata\claude-code'
        $curHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]::new(2048))).ToLowerInvariant()
        $oldHash='b4d854cb6e07653fc991876cd5af2fbf848ffdc2a6e1fea49672671a3c5af550'
        $curCodePaths=@(
            (Join-Path $root1 '2.1.341\e781a361fa48\claude.exe'),
            (Join-Path $root2 '2.1.341\e781a361fa48\claude.exe'),
            (Join-Path $root3 '2.1.341\e781a361fa48\claude.exe')
        )
        foreach($p in $curCodePaths){Write-SizedFile $p 4096}
        # Old code versions + old sibling hash + in-use running version
        $oldCache1=Join-Path $root1 '2.1.335\b4d854cb6e07\claude.exe'
        $oldCache2=Join-Path $root2 '2.1.335\b4d854cb6e07\claude.exe'
        $oldSibling=Join-Path $root1 '2.1.341\000000000000\claude.exe'
        $runningOld=Join-Path $root3 '2.1.330\9424831ad51c\claude.exe'
        Write-SizedFile $oldCache1 8192
        Write-SizedFile $oldCache2 8192
        Write-SizedFile $oldSibling 4096
        Write-SizedFile $runningOld 6144

        # Payloads in private/
        $curPayloadExe=Join-Path $priv ('code-'+$curHash+'.exe')
        $curPayloadZst=Join-Path $priv ('code-'+$curHash+'.zst')
        $oldPayloadExe=Join-Path $priv ('code-'+$oldHash+'.exe')
        $oldPayloadZst=Join-Path $priv ('code-'+$oldHash+'.zst')
        $legacyOfficial=Join-Path $priv 'official-code.exe'
        Write-SizedFile $curPayloadExe 4096
        Write-SizedFile $curPayloadZst 2048
        Write-SizedFile $oldPayloadExe 10240
        Write-SizedFile $oldPayloadZst 5120
        Write-SizedFile $legacyOfficial 3072

        # Packages in private/
        $pkgOldId='11111111111111111111111111111111'
        $pkgInstalledId='22222222222222222222222222222222'
        $pkgPendingId='33333333333333333333333333333333'
        $pkgOld=Join-Path $priv ('desktop-package-'+$pkgOldId+'.msix')
        $pkgInstalled=Join-Path $priv ('desktop-package-'+$pkgInstalledId+'.msix')
        $pkgPending=Join-Path $priv ('desktop-package-'+$pkgPendingId+'.msix')
        Write-SizedFile $pkgOld 12288
        Write-SizedFile $pkgInstalled 16384
        Write-SizedFile $pkgPending 20480

        # Active & old maintenance/update temp files + protected config/evidence files
        $keepOpId='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
        $oldOpId='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
        $keepStageId='cccccccccccccccccccccccccccccccc'
        $oldStageId='dddddddddddddddddddddddddddddddd'
        $keepResultFile=Join-Path $priv 'upgrade-result-eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.json'
        $oldResultFile=Join-Path $priv 'upgrade-result-ffffffffffffffffffffffffffffffff.json'
        $localEvidFile=Join-Path $priv 'upgrade-backup-1234567890abcdef1234567890abcdef.json'
        $oldBackupFile=Join-Path $priv 'upgrade-backup-fedcba0987654321fedcba0987654321.json'
        $oldTmpUpdate=Join-Path $priv 'active-desktop-update.json.70d1a55a25574eb8aa3a6c519e1c49b9.tmp'
        $configFile=Join-Path $priv 'proxy.json'
        Write-SizedFile (Join-Path $priv ('maintenance-operation-'+$keepOpId+'.json')) -Text ('{"ActionId":"'+$keepOpId+'","Status":"Completed","ResultFile":"'+($keepResultFile.Replace('\','\\'))+'"}')
        Write-SizedFile (Join-Path $priv ('maintenance-operation-'+$oldOpId+'.json')) -Text ('{"ActionId":"'+$oldOpId+'","Status":"Failed"}')
        Write-SizedFile (Join-Path $priv ('upgrade-stage-'+$keepStageId+'.json')) -Text '{"Id":"keep"}'
        Write-SizedFile (Join-Path $priv ('upgrade-stage-'+$oldStageId+'.json')) -Text '{"Id":"old"}'
        Write-SizedFile $keepResultFile -Text '{"Success":true}'
        Write-SizedFile $oldResultFile -Text '{"Success":false}'
        Write-SizedFile $localEvidFile -Text '{"proof":"ledger"}'
        Write-SizedFile $oldBackupFile -Text '{"backup":"old"}'
        Write-SizedFile $oldTmpUpdate 512
        Write-SizedFile $configFile -Text '{"proxy":"keep"}'
        Write-SizedFile (Join-Path $Fixture '.iteration-version.json') -Text ('{"history":[{"local_evidence":[{"path":"private/upgrade-backup-1234567890abcdef1234567890abcdef.json"}]}]}')

        $curCodeHash=(Get-GuardHash $curCodePaths[0]).ToLowerInvariant()
        $state=@{
            UserSid='S-1-5-21-1-2-3-1001'
            CodeCoverage='prepared'
            Desktop=@{Version='19.9903.0.0';Path=$curDesktop}
            AuxiliaryPaths=@($curAuxExe)
            CodePaths=$curCodePaths
            CodeGate=@{Schema=1;Roots=@($root1,$root2,$root3);Version='2.1.341';PayloadPath=$curPayloadExe;PayloadHash=$curCodeHash;CompressedHash=$curHash}
        }
        # Superseded candidate dir vs current candidate dir
        Write-SizedFile (Join-Path $priv 'candidate-v1.0.0\old.exe') 2048
        Write-SizedFile (Join-Path $priv 'candidate-v1.12.0\cur.exe') 2048
        Write-SizedFile (Join-Path $Fixture '.iteration-version.json') -Text ('{"current_version":"v1.12.0","history":[{"local_evidence":[{"path":"private/upgrade-backup-1234567890abcdef1234567890abcdef.json"}]}]}')
        Write-GuardJson (Join-Path $priv 'deployment.json') $state
        Write-GuardJson (Join-Path $priv 'active-desktop-update.json') @{Id=$pkgInstalledId;Status='Maintaining';TargetVersion='19.9903.0.0';PackageFile=$pkgInstalled;MaintenanceId=$keepOpId}
        Write-SizedFile (Join-Path $priv ('desktop-update-'+$pkgInstalledId+'.json')) -Text '{"Id":"active"}'
        Write-SizedFile (Join-Path $priv ('desktop-update-'+$pkgOldId+'.json')) -Text '{"Id":"old"}'

        # Mock process + firewall store
        $script:MockAdmin=$true
        $script:MockRunning=@([pscustomobject]@{ExecutablePath=$runningOld})
        function Test-GuardAdmin { $script:MockAdmin }
        function Get-CimInstance { param($ClassName,$ErrorAction) $script:MockRunning }

        function Make-FwRules([string]$Path,[string]$Group='ClaudeProGuard-v1') {
            $dn=Get-GuardRuleName $Path
            $suf=$dn.Substring('ClaudeProGuard-'.Length)
            @(
                [pscustomobject]@{Name=$dn;Group=$Group;Program=$Path},
                [pscustomobject]@{Name=('ClaudeProGuardProxy-TCP-'+$suf);Group=$Group;Program=$Path},
                [pscustomobject]@{Name=('ClaudeProGuardProxy-UDP-'+$suf);Group=$Group;Program=$Path}
            )
        }
        $script:MockFwStore=[Collections.Generic.List[object]]::new()
        foreach($p in @($curDesktop,$probeExe,$curAuxExe)+$curCodePaths){foreach($r in Make-FwRules $p){$script:MockFwStore.Add($r)}}
        foreach($r in Make-FwRules $oldDesktopMissing){$script:MockFwStore.Add($r)}
        foreach($r in Make-FwRules $oldCache1){$script:MockFwStore.Add($r)}
        foreach($r in Make-FwRules $oldDesktopStillOnDisk){$script:MockFwStore.Add($r)}
        $script:MockFwStore.Add([pscustomobject]@{Name='ClaudeProGuard-FOREIGN000000000000';Group='OtherGroup';Program=$oldDesktopMissing})

        $fwJsonRules=@($script:MockFwStore | Where-Object { $_.Group -eq 'ClaudeProGuard-v1' } | ForEach-Object { @{Name=$_.Name;Path=$_.Program} })
        Write-GuardJson (Join-Path $priv 'firewall.json') @{Rules=$fwJsonRules}

        function Get-NetFirewallRule { param($Name,$ErrorAction) @($script:MockFwStore.ToArray()) }
        function Get-NetFirewallApplicationFilter { process { [pscustomobject]@{Program=$_.Program} } }
        $script:RemovedNames=[Collections.Generic.List[string]]::new()
        function Remove-NetFirewallRule {
            process {
                $script:RemovedNames.Add($_.Name)
                $null=$script:MockFwStore.Remove($_)
            }
        }

        # Case 1: SafetyHold refuses cleanup
        Write-SizedFile (Join-Path $priv 'safety-hold.json') -Text '{"Reason":"hold"}'
        $holdErr=$null;try{$null=Invoke-GuardOldVersionCleanup -Root $Fixture}catch{$holdErr=$_.Exception.Message}
        Require ($holdErr -match 'SafetyHold') 'refuses-cleanup-during-safety-hold'
        Remove-Item -LiteralPath (Join-Path $priv 'safety-hold.json') -Force

        # Case 2: DryRun makes zero mutations (curPayloadExe is redundant when curPayloadZst exists -> 4 payloads)
        $dry=Invoke-GuardOldVersionCleanup -Root $Fixture -DryRun -KeepOperationIds @($keepOpId) -KeepStageIds @($keepStageId) -KeepResultFiles @($keepResultFile)
        Require ($dry.Success -and $dry.DryRun -and $dry.DeletedPackageCount -eq 3 -and $dry.DeletedPayloadCount -eq 4 -and $dry.DeletedCodeCacheCount -eq 3 -and $dry.HardlinkedCodeCacheCount -eq 2 -and $dry.DeletedCandidateDirCount -eq 1) 'dry-run-reports-exact-old-artifact-counts'
        Require ((Test-Path -LiteralPath $pkgOld) -and (Test-Path -LiteralPath $oldPayloadExe) -and (Test-Path -LiteralPath $oldCache1) -and $script:RemovedNames.Count -eq 0) 'dry-run-does-not-delete-files-or-firewall-rules'

        # Case 3: Pending newer-version Ready MSIX is preserved while old & installed packages are deleted
        Write-GuardJson (Join-Path $priv 'active-desktop-update.json') @{Id=$pkgPendingId;Status='Ready';TargetVersion='20.0.0.0';PackageFile=$pkgPending;MaintenanceId=$keepOpId}
        Write-SizedFile (Join-Path $priv ('desktop-update-'+$pkgPendingId+'.json')) -Text '{"Id":"pending"}'
        $dryPending=Invoke-GuardOldVersionCleanup -Root $Fixture -DryRun -KeepOperationIds @($keepOpId) -KeepStageIds @($keepStageId) -KeepResultFiles @($keepResultFile)
        Require ($dryPending.DeletedPackageCount -eq 2 -and ($pkgPending -notin @($dryPending.DeletedPackages | ForEach-Object { Join-Path $priv $_.Name }))) 'ready-newer-msix-is-preserved'

        # Restore Maintaining status (19.9903.0.0 already installed -> its MSIX should be deleted!)
        Write-GuardJson (Join-Path $priv 'active-desktop-update.json') @{Id=$pkgInstalledId;Status='Maintaining';TargetVersion='19.9903.0.0';PackageFile=$pkgInstalled;MaintenanceId=$keepOpId}

        # Case 4: Non-admin cleans files & caches safely and skips firewall with clear reason
        $script:MockAdmin=$false
        $nonAdminDry=Invoke-GuardOldVersionCleanup -Root $Fixture -DryRun -KeepOperationIds @($keepOpId) -KeepStageIds @($keepStageId) -KeepResultFiles @($keepResultFile)
        Require ($nonAdminDry.Success -and $nonAdminDry.FirewallCleanupSkippedReason -eq 'RequiresAdministrator' -and $nonAdminDry.RemovedFirewallRuleCount -eq 0) 'non-admin-skips-firewall-gracefully'
        $script:MockAdmin=$true

        Write-SizedFile $curPayloadZst 32
        $corrupt=Invoke-GuardOldVersionCleanup -Root $Fixture -DryRun
        Require ([IO.Path]::GetFileName($curPayloadExe) -notin $corrupt.DeletedPayloads.Name) 'corrupt-recovery-archive-preserves-current-binary'
        Write-SizedFile $curPayloadZst 2048
        foreach($path in @(($pkgOld+'.part'),($pkgInstalled+'.part'),($pkgPending+'.part'))){
            Write-SizedFile $path 128
        }
        foreach($path in @(($pkgOld+'.part'),($pkgInstalled+'.part'))){
            [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-4))
        }

        # Case 5: Real cleanup in isolated fixture
        $res=Invoke-GuardOldVersionCleanup -Root $Fixture -IncludeFirewall $true -KeepOperationIds @($keepOpId) -KeepStageIds @($keepStageId) -KeepResultFiles @($keepResultFile)
        Require ($res.Success -and -not $res.DryRun) 'real-fixture-cleanup-succeeds'
        Require (-not (Test-Path -LiteralPath ($pkgOld+'.part')) -and (Test-Path -LiteralPath ($pkgInstalled+'.part')) -and (Test-Path -LiteralPath ($pkgPending+'.part'))) 'only-stale-unreferenced-partials-removed'
        Require (-not (Test-Path -LiteralPath $pkgOld) -and -not (Test-Path -LiteralPath $pkgInstalled) -and -not (Test-Path -LiteralPath $pkgPending)) 'installed-and-old-msix-deleted'
        Require (-not (Test-Path -LiteralPath $oldPayloadExe) -and -not (Test-Path -LiteralPath $oldPayloadZst) -and -not (Test-Path -LiteralPath $legacyOfficial) -and -not (Test-Path -LiteralPath $curPayloadExe)) 'old-and-redundant-uncompressed-code-payloads-deleted'
        Require (Test-Path -LiteralPath $curPayloadZst) 'current-approved-code-zst-preserved'
        Require (-not (Test-Path -LiteralPath $oldCache1) -and -not (Test-Path -LiteralPath $oldCache2) -and -not (Test-Path -LiteralPath $oldSibling)) 'old-code-caches-and-old-sibling-hash-deleted'
        Require ((Test-Path -LiteralPath $curCodePaths[0]) -and (Test-Path -LiteralPath $curCodePaths[1]) -and (Test-Path -LiteralPath $curCodePaths[2])) 'current-approved-code-caches-preserved'
        $id0=Get-GuardCleanupFileIdentity $curCodePaths[0];$id1=Get-GuardCleanupFileIdentity $curCodePaths[1];$id2=Get-GuardCleanupFileIdentity $curCodePaths[2]
        Require ($res.HardlinkedCodeCacheCount -eq 2 -and $id0 -ceq $id1 -and $id0 -ceq $id2) 'approved-code-caches-deduplicated-via-ntfs-hardlinks'
        Require (-not (Test-Path -LiteralPath (Join-Path $priv 'candidate-v1.0.0')) -and (Test-Path -LiteralPath (Join-Path $priv 'candidate-v1.12.0'))) 'old-candidate-dir-cleaned-and-current-preserved'
        Require ((Test-Path -LiteralPath $runningOld) -and (@($res.Skipped | Where-Object { $_.Reason -eq 'ProcessRunning' }).Count -eq 1)) 'running-old-code-cache-is-skipped-not-killed'
        # Firewall: 3 oldDesktopMissing + 3 oldCache1 (just deleted!) = 6 removed; 18 active (incl. 3 auxiliary) + 3 oldDesktopStillOnDisk = 21 retained in firewall.json; foreign untouched
        Require ($res.RemovedFirewallRuleCount -eq 6 -and $script:RemovedNames.Count -eq 6) 'orphaned-firewall-rules-for-deleted-binaries-removed'
        Require ($res.PrunedFirewallJsonEntries -eq 6 -and $res.RetainedFirewallRuleCount -eq 21) 'firewall-json-pruned-to-active-auxiliary-plus-existing-binaries'
        $fwAfter=Read-GuardJson (Join-Path $priv 'firewall.json')
        Require (@($fwAfter.Rules).Count -eq 21 -and (@($script:MockFwStore | Where-Object { $_.Name -eq 'ClaudeProGuard-FOREIGN000000000000' }).Count -eq 1)) 'foreign-rule-and-existing-binary-rules-preserved'
        Require (@($res.Skipped | Where-Object { $_.Reason -eq 'TargetBinaryStillExists' }).Count -eq 3) 'still-on-disk-binary-rules-retained-for-zero-downgrade'
        # Temp artifacts vs preserved records
        Require (-not (Test-Path -LiteralPath (Join-Path $priv ('maintenance-operation-'+$oldOpId+'.json'))) -and -not (Test-Path -LiteralPath $oldResultFile) -and -not (Test-Path -LiteralPath $oldBackupFile) -and -not (Test-Path -LiteralPath $oldTmpUpdate)) 'superseded-temp-artifacts-deleted'
        Require ((Test-Path -LiteralPath (Join-Path $priv ('maintenance-operation-'+$keepOpId+'.json'))) -and (Test-Path -LiteralPath $keepResultFile) -and (Test-Path -LiteralPath (Join-Path $priv ('upgrade-stage-'+$keepStageId+'.json')))) 'active-and-completed-canonical-records-preserved'
        Require ((Test-Path -LiteralPath $localEvidFile) -and (Test-Path -LiteralPath $configFile) -and (Test-Path -LiteralPath (Join-Path $evid 'old-version-cleanup.json'))) 'local-evidence-config-and-cleanup-evidence-preserved'
    } $fixture $checks
    [pscustomobject]@{Passed=$true;FixtureOnly=$true;Count=$checks.Count;Checks=$checks.ToArray()} | ConvertTo-Json -Depth 4
}finally{
    $full=[IO.Path]::GetFullPath($fixture);$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    if(-not $full.StartsWith($temp,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -notmatch '^ClaudeCleanupTests-[a-f0-9]{32}$'){throw 'Unsafe cleanup fixture removal.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
