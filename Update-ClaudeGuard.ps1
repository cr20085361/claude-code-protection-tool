[CmdletBinding()]
param([switch]$Install,[string]$StageFile,[string]$StageHash,[string]$ResultFile,[string]$OperationId,[string]$RecoverOperationId,[switch]$ContinueDesktopUpdate)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeCodeGate.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Cleanup.psm1') -Force
function Assert-PrivateFile([string]$Path,[string]$Pattern) {
    $full=[IO.Path]::GetFullPath($Path)
    if([IO.Path]::GetDirectoryName($full) -ne (Get-GuardPath 'private') -or [IO.Path]::GetFileName($full) -notmatch $Pattern){throw 'Invalid maintenance artifact path.'}
    $full
}
function Assert-AnthropicSignature([string]$Path) {
    $s=Get-AuthenticodeSignature -LiteralPath $Path
    if($s.Status.ToString() -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O="?Anthropic, PBC"?[, ]'){throw 'Official Anthropic signature verification failed.'}
}
function Install-SupervisorTask($Candidate,$PreviousState) {
    Register-GuardSupervisorTask -State $Candidate -PreviousState $PreviousState -AllowCreate
}
$d=Get-GuardState
if($ContinueDesktopUpdate -and (-not $Install -or -not $OperationId -or $RecoverOperationId)){throw 'Continuation requires a reviewed desktop-update maintenance stage.'}
if([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $d.UserSid){throw 'Maintenance requires the original Windows account.'}
if($RecoverOperationId) {
    if(-not (Test-GuardAdmin)){throw 'Same-account administrator recovery is required.'}
    $op=Read-GuardMaintenanceOperation $RecoverOperationId
    if(-not $op -or $op.Status -eq 'Completed' -or (Get-GuardMaintenanceAssessment $op).Active){throw 'Maintenance recovery refused for a live or completed operation.'}
    $installer=Get-GuardMaintenanceLock 'Install';$held=$false
    try {
        try{$held=$installer.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
        if(-not $held){throw 'MaintenanceBusy: another installer is running.'}
        $self=[Diagnostics.Process]::GetCurrentProcess()
        $op=Set-GuardMaintenanceOperation $RecoverOperationId @{Status='Running';Phase='Recovering';WorkerPid=$PID;WorkerStarted=$self.StartTime.ToUniversalTime().ToString('o');WorkerPath=$self.MainModule.FileName} -Recovery
        Restore-GuardMaintenanceBackup $op
        $null=Set-GuardMaintenanceOperation $RecoverOperationId @{Status='Failed';Phase='Failed';RecoveryRequired=$false;RollbackRestored=$true;FailureKind='MaintenanceRecovered';Reason='维护中断已恢复。请点击“维护版本”重新核验，完成后再打开 Claude。'}
        $null=Sync-GuardMaintenanceUiResult $RecoverOperationId
    }catch{
        $null=Set-GuardMaintenanceOperation $RecoverOperationId @{Status='Interrupted';Phase='Interrupted';RecoveryRequired=$true;FailureKind='MaintenanceInterrupted';Reason=('维护恢复失败：'+$_.Exception.Message)} -Recovery
        $null=Sync-GuardMaintenanceUiResult $RecoverOperationId
        throw
    }finally{if($held){$installer.ReleaseMutex()};$installer.Dispose()}
    exit 0
}
if($Install) {
    if(-not (Test-GuardAdmin)){throw 'Administrator rights are required for reviewed version migration.'}
    $StageFile=Assert-PrivateFile $StageFile '^upgrade-stage-[0-9a-f]{32}\.json$'
    $ResultFile=Assert-PrivateFile $ResultFile '^upgrade-result-[0-9a-f]{32}\.json$'
    $result=[ordered]@{Time=(Get-Date -Format o);StartedAt=[datetime]::UtcNow.ToString('o');CompletedAt=$null;ActionId=$OperationId;StageId=$null;Success=$false;Reason=$null;DesktopVersion=$null;CodeVersion=$null;SupervisorInstalled=$false;UpdatePolicyInstalled=$false;RollbackRestored=$false;RollbackError=$null;BudgetSeconds=1200;RecoveryReserveSeconds=120;CurrentPhase=$null;Phases=@();CacheRepairResults=@();ProgressWriteErrors=@()}
    $budgetEnd=[datetime]::UtcNow.AddSeconds(1200)
    $migrationClock=[Diagnostics.Stopwatch]::StartNew()
    $result['DeadlineUtc']=$budgetEnd.ToString('o')
    $installer=Get-GuardMaintenanceLock 'Install';$installerHeld=$false;$operationClaimed=$false
    function Assert-MigrationBudget {
        if([datetime]::UtcNow -ge $budgetEnd.AddSeconds(-120) -or $migrationClock.Elapsed.TotalSeconds -ge 1080){throw 'MaintenanceTimeout: 管理员安装阶段已达到工作预算，为失败恢复保留 120 秒。'}
    }
    function Set-MigrationPhase([string]$Name,[switch]$Recovery) {
        if(-not $Recovery){Assert-MigrationBudget}
        if($result.Phases.Count){$result.Phases[-1].CompletedAt=[datetime]::UtcNow.ToString('o');$result.Phases[-1].ElapsedMilliseconds=$migrationClock.ElapsedMilliseconds-$result.Phases[-1].StartedElapsedMilliseconds}
        $result.CurrentPhase=$Name
        $result.Phases+=@([ordered]@{Phase=$Name;StartedAt=[datetime]::UtcNow.ToString('o');StartedElapsedMilliseconds=$migrationClock.ElapsedMilliseconds;CompletedAt=$null;ElapsedMilliseconds=$null})
        # 进度仅用于诊断；写入失败不得跳过真实恢复或改变安全检查结果。
        try{Write-GuardJson ($ResultFile+'.progress.json') @{SchemaVersion=1;ActionId=$OperationId;StageId=$result.StageId;Phase=$Name;Reason=$result.Reason;Time=[datetime]::UtcNow.ToString('o');ElapsedMilliseconds=$migrationClock.ElapsedMilliseconds;DeadlineUtc=$budgetEnd.ToString('o')}}catch{$result.ProgressWriteErrors+=@($_.Exception.Message)}
    }
    $oldState=$d
    $baselineChanged=$false;$priorTaskXml=$null;$priorTaskSnapshot=$null;$configBackup=$null;$candidate=$null
    try {
        try{$installerHeld=$installer.WaitOne(0)}catch [Threading.AbandonedMutexException]{$installerHeld=$true}
        if(-not $installerHeld){throw 'MaintenanceBusy: another installer is running.'}
        if((Get-GuardHash $StageFile) -ne $StageHash){throw 'Reviewed maintenance stage changed.'}
        $stage=Read-GuardJson $StageFile
        $result.StageId=$stage.Id
        if($OperationId){
            $op=Read-GuardMaintenanceOperation $OperationId
            $active=Read-GuardMaintenanceOperation
            if(-not $op -or $op.Status -ne 'Running' -or $op.StageId -ne $stage.Id -or $op.StageHash -ne $StageHash -or $op.StageFile -ne $StageFile -or $op.ResultFile -ne $ResultFile -or -not $active -or $active.ActionId -ne $OperationId){throw 'Maintenance operation does not match the reviewed stage.'}
            if($ContinueDesktopUpdate -and -not (Get-GuardLifecycleValue $op 'DesktopDownloadId')){throw 'Continuation must belong to a desktop update.'}
            $operationClaimed=$true
            $self=[Diagnostics.Process]::GetCurrentProcess()
            $null=Set-GuardMaintenanceOperation $OperationId @{Phase='Migrating';WorkerPid=$PID;WorkerStarted=$self.StartTime.ToUniversalTime().ToString('o');WorkerPath=$self.MainModule.FileName}
        }
        Set-MigrationPhase 'ValidateReviewedStage'
        if([datetimeoffset]::UtcNow -gt ([datetimeoffset]$stage.Created).AddHours(2)){throw 'Maintenance stage expired.'}
        foreach($file in $stage.ScriptHashes){if((Get-GuardHash (Get-GuardPath $file.Name)) -ne $file.Hash){throw 'Reviewed maintenance script changed.'}}
        if((Get-GuardHash (Get-GuardPath 'private\deployment.json')) -ne $stage.PreviousStateHash){throw 'Deployment changed after review.'}
        $candidate=$stage.Candidate
        if($candidate.UserSid -ne $d.UserSid -or $candidate.ProxyUrl -ne $d.ProxyUrl -or $candidate.ExpectedIp -ne $d.ExpectedIp -or $candidate.ConfigDir -ne $d.ConfigDir -or $candidate.CoreHash -ne $d.CoreHash){throw 'Migration escaped approved network boundaries.'}
        if((Get-GuardLifecycleValue $candidate 'ProxyEngine' 'sing-box') -ne (Get-GuardLifecycleValue $d 'ProxyEngine' 'sing-box') -or ((Get-GuardExpectedIps $candidate|Sort-Object) -join ',') -ne ((Get-GuardExpectedIps $d|Sort-Object) -join ',')){throw 'Migration changed the approved node pool.'}
        $configStage=Assert-PrivateFile $stage.ConfigStage '^proxy-stage-[0-9a-f]{32}\.json$'
        if((Get-GuardHash (Get-GuardPath 'private\proxy.json')) -ne $d.ProxyConfigHash -or (Get-GuardHash $configStage) -ne $candidate.ProxyConfigHash){throw 'Reviewed proxy configuration changed.'}
        $expectedConfig=New-GuardIPv4Config (Read-GuardJson (Get-GuardPath 'private\proxy.json'))
        if(($expectedConfig|ConvertTo-Json -Depth 40 -Compress) -ne ((Read-GuardJson $configStage)|ConvertTo-Json -Depth 40 -Compress)){throw 'Proxy change escaped IPv4-only hardening.'}
        $current=Get-GuardDesktop
        if($current.Path -ne $candidate.Desktop.Path -or $current.Hash -ne $candidate.Desktop.Hash -or $current.Family -ne $d.Desktop.Family){throw 'Desktop changed after review.'}
        Assert-AnthropicSignature $current.Path
        if(@(Get-GuardDesktopProcesses).Count -or @(Get-CimInstance Win32_Process|Where-Object {$_.ExecutablePath -eq $current.Path -or $_.ExecutablePath -in @($d.CodePaths)}).Count){throw 'Exit Claude and local Code before migration.'}
        if((Get-GuardHash $candidate.CodeGate.ArchivePath) -ne $candidate.CodeGate.ArchiveHash){throw 'Engine metadata changed after review.'}
        if((Get-GuardHash $stage.PayloadPath).ToLowerInvariant() -ne $candidate.CodeGate.PayloadHash.ToLowerInvariant()){throw 'Reviewed Code payload changed.'}
        Assert-AnthropicSignature $stage.PayloadPath
        $expectedRoots=@(Get-GuardCodeCacheRoots $current)
        if(@(Compare-Object @($expectedRoots|Sort-Object) @($candidate.CodeGate.Roots|Sort-Object)).Count){throw 'Unexpected Code cache roots.'}
        $expectedPaths=@($expectedRoots|ForEach-Object {Join-Path $_ ($candidate.CodeGate.Version+'\'+$candidate.CodeGate.CompressedHash.Substring(0,12)+'\claude.exe')})
        if(@(Compare-Object @($expectedPaths|Sort-Object) @($candidate.CodePaths|Sort-Object)).Count){throw 'Unexpected Code binary paths.'}
        foreach($root in $expectedRoots){
            # MSIX/客户端清理可能移除整个缓存；已有门禁仍必须核验，缺失门禁在暂停守护后重建。
            $ancestor=$root
            while($ancestor){
                if((Test-Path -LiteralPath $ancestor) -and ((Get-Item -LiteralPath $ancestor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Code cache reparse point requires separate review.'}
                $ancestor=Split-Path $ancestor -Parent
            }
            if(Test-Path -LiteralPath $root){Assert-CodeCacheGate $root}
        }
        foreach($path in $expectedPaths){if((Test-Path $path) -and (Get-GuardHash $path).ToLowerInvariant() -ne $candidate.CodeGate.PayloadHash.ToLowerInvariant()){throw 'Existing new Code cache differs from reviewed payload.'}}
        if(-not $candidate.PSObject.Properties['UpdatePolicyBackup']) {
            $policyKey=Get-Item 'HKCU:\SOFTWARE\Policies\Claude'
            $value=$policyKey.GetValue('disableAutoUpdates',$null)
            $candidate|Add-Member -NotePropertyName UpdatePolicyBackup -NotePropertyValue @{Value=$value;Kind=if($null -ne $value){$policyKey.GetValueKind('disableAutoUpdates').ToString()}else{$null}}
        }
        Assert-MigrationBudget
        Set-MigrationPhase 'SuspendDedicatedProtection'
        Write-GuardJson (Get-GuardPath 'private\maintenance.json') @{Until=$budgetEnd.AddSeconds(120).ToString('o');Reason='reviewed-version-migration';ActionId=$OperationId;StageId=$stage.Id}
        $priorRules=Read-GuardJson (Get-GuardPath 'private\firewall.json')
        # 更新链已在 MSIX 安装前暂停守护；回滚必须恢复暂停前的任务状态。
        $desktopTaskRestore=if($OperationId){Get-GuardLifecycleValue (Read-GuardMaintenanceOperation $OperationId) 'DesktopTaskSnapshot'}else{$null}
        $backupEnabled=$false
        $backupRunning=$false
        if($d.PSObject.Properties['Reliability']){
            $existingTask=Get-ScheduledTask -TaskName $d.Reliability.TaskName -ErrorAction Stop
            Assert-GuardSupervisorTask $existingTask $d
            $backupEnabled=[bool]$existingTask.Settings.Enabled
            $backupRunning=($existingTask.State.ToString() -eq 'Running')
        }
        if($desktopTaskRestore){
            $originalTask=Assert-PrivateFile $desktopTaskRestore.Path '^upgrade-task-[0-9a-f]{32}\.xml$'
            if((Get-GuardHash $originalTask) -ne $desktopTaskRestore.Hash -or $desktopTaskRestore.WasEnabled -isnot [bool] -or $desktopTaskRestore.WasRunning -isnot [bool]){throw 'Original desktop-update task snapshot changed.'}
            $backupEnabled=$desktopTaskRestore.WasEnabled;$backupRunning=$desktopTaskRestore.WasRunning
        }
        $rollback=Get-GuardPath ('private\upgrade-backup-'+$stage.Id+'.json')
        $aclPaths=@(@($d.CodePaths)+@($expectedPaths)|Sort-Object -Unique)
        Write-GuardJson $rollback @{Deployment=$d;Firewall=$priorRules;WasEnabled=$backupEnabled;WasRunning=$backupRunning;CodeAcls=@($aclPaths|Where-Object {Test-Path -LiteralPath $_}|ForEach-Object { @{Path=$_;Sddl=(Get-Acl -LiteralPath $_).Sddl} });CandidateCodePaths=$expectedPaths;GateBackup=(Read-GuardJson (Get-GuardPath 'private\code-gate-backup.json'));StageHash=$StageHash}
        $configBackup=Get-GuardPath ('private\proxy-before-'+$stage.Id+'.json')
        Copy-Item -LiteralPath (Get-GuardPath 'private\proxy.json') -Destination $configBackup
        if($OperationId){$null=Set-GuardMaintenanceOperation $OperationId @{BackupFile=$rollback;BackupHash=(Get-GuardHash $rollback);ProxyBackup=$configBackup;ProxyBackupHash=(Get-GuardHash $configBackup)}}
        if($d.PSObject.Properties['Reliability']){
            $priorTask=Get-ScheduledTask -TaskName $d.Reliability.TaskName
            Assert-GuardSupervisorTask $priorTask $d
            $priorTaskXml=if($desktopTaskRestore){Get-Content -LiteralPath $originalTask -Raw}else{Export-ScheduledTask -TaskName $d.Reliability.TaskName}
            $taskBackup=Get-GuardPath ('private\upgrade-task-'+$stage.Id+'.xml')
            [IO.File]::WriteAllText($taskBackup,$priorTaskXml,[Text.UTF8Encoding]::new($false))
            if($OperationId){$null=Set-GuardMaintenanceOperation $OperationId @{TaskBackup=$taskBackup;TaskBackupHash=(Get-GuardHash $taskBackup);SupervisorSuspended=$true}}
            $priorTaskSnapshot=Suspend-GuardSupervisorTask -State $d -TimeoutSeconds 30
            if($desktopTaskRestore){$priorTaskSnapshot.WasEnabled=$backupEnabled;$priorTaskSnapshot.WasRunning=$backupRunning}
        }
        Assert-MigrationBudget
        Stop-GuardProxy
        Copy-Item -LiteralPath $configStage -Destination (Get-GuardPath 'private\proxy.json')
        # 最终核准前先写入 prepared 状态；异常时恢复旧基线并保持拒绝启动。
        $candidate.Reliability.Installed=Get-Date -Format o
        if($OperationId){$null=Set-GuardMaintenanceOperation $OperationId @{BaselineChanged=$true}}
        $baselineChanged=$true;Write-GuardJson (Get-GuardPath 'private\deployment.json') $candidate
        Set-MigrationPhase 'InstallFirewall'
        $installedFirewall=@{}
        Install-GuardFirewall -RuleSnapshot $installedFirewall
        $fresh=Read-GuardJson (Get-GuardPath 'private\firewall.json')
        $fresh.Rules=@($fresh.Rules)+@($priorRules.Rules|Where-Object {$_.Name -notin @($fresh.Rules.Name)})
        Write-GuardJson (Get-GuardPath 'private\firewall.json') $fresh
        $installedActiveRules=$null;if($installedFirewall.ContainsKey('Rules')){$installedActiveRules=@($installedFirewall['Rules'])}
        Set-MigrationPhase 'PrepareCodeCaches'
        # Preserve the pre-migration ACL of newly covered cache roots for removal/rollback.
        $gateBackupPath=Get-GuardPath 'private\code-gate-backup.json'
        $gateBackup=Read-GuardJson $gateBackupPath
        foreach($root in $expectedRoots){
            if($root -notin @($gateBackup.Roots.Path)){
                $existed=Test-Path -LiteralPath $root
                $gateBackup.Roots+=@([pscustomobject]@{Path=$root;Existed=$existed;Sddl=$(if($existed){(Get-Acl -LiteralPath $root).Sddl}else{$null})})
            }
        }
        Write-GuardJson $gateBackupPath $gateBackup
        foreach($root in $expectedRoots){
            if(-not (Test-Path -LiteralPath $root)){
                New-Item -ItemType Directory -Path $root -Force|Out-Null
                Set-CodeCacheGate $root
            }
            Assert-CodeCacheGate $root
        }
        foreach($path in $d.CodePaths) {
            if(Test-Path $path){$acl=[Security.AccessControl.FileSecurity]::new();$acl.SetAccessRuleProtection($false,$false);Set-CodeAccessOnlyAcl $path $acl}
        }
        $primaryCodePath=$null
        foreach($path in $expectedPaths) {
            $folder=Split-Path $path -Parent;New-Item -ItemType Directory -Path $folder -Force|Out-Null
            if(-not (Test-Path $path)){
                $null=Copy-GuardCodePayloadDeduplicated -SourcePath $stage.PayloadPath -DestinationPath $path -ExistingVerifiedPath $primaryCodePath
            }
            if(-not $primaryCodePath){$primaryCodePath=$path}
            [IO.File]::WriteAllText((Join-Path $folder '.verified'),$candidate.CodeGate.CompressedHash,[Text.UTF8Encoding]::new($false))
            Write-GuardJson (Join-Path $folder '.payload') @{sha256=$candidate.CodeGate.PayloadHash;size=(Get-Item $path).Length}
            if($null -ne $installedActiveRules){Protect-CodeBinary $path $installedActiveRules $fresh}else{Protect-CodeBinary $path}
        }
        New-ItemProperty -Path 'HKCU:\SOFTWARE\Policies\Claude' -Name disableAutoUpdates -PropertyType DWord -Value 1 -Force|Out-Null
        Assert-MigrationBudget
        Set-MigrationPhase 'InstallDesktopPolicy'
        Install-GuardDesktopUserPolicy
        # 管理员真实缓存与交互式桌面缓存均须核验，避免一侧旧引擎遗漏执行拒绝。
        $cacheWorker=Join-Path $PSScriptRoot 'Repair-ClaudeCodeContext-Admin.ps1'
        # 两次核验各最多 300 秒；为最终安全核验、恢复及首轮守护就绪留 300 秒，另留恢复预算。
        Set-MigrationPhase 'AdministratorCacheCheck'
        $adminCache=& $cacheWorker -AdministratorContext -DeadlineUtc $budgetEnd.AddSeconds(-720)
        if($LASTEXITCODE -and $LASTEXITCODE -ne 0){throw 'Administrator cache permissions repair failed.'}
        $result.CacheRepairResults+=@($adminCache)
        Set-MigrationPhase 'DesktopCacheCheck'
        $desktopCache=& $cacheWorker -DeadlineUtc $budgetEnd.AddSeconds(-420)
        if($LASTEXITCODE -and $LASTEXITCODE -ne 0){throw 'Desktop cache permissions repair failed.'}
        $result.CacheRepairResults+=@($desktopCache)
        Set-MigrationPhase 'FinalSafetyVerification'
        Assert-GuardPolicy
        Test-CodeCacheGate
        Assert-GuardFirewall
        Set-MigrationPhase 'RestoreSupervisor'
        Install-SupervisorTask $candidate $d
        $supervisorTaskInstalled=$true
        $result.SupervisorInstalled=$true;$result.UpdatePolicyInstalled=$true
        Remove-Item -LiteralPath (Get-GuardPath 'private\maintenance.json') -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Get-GuardPath 'private\safety-hold.json') -ErrorAction SilentlyContinue
        if($OperationId){$null=Set-GuardMaintenanceOperation $OperationId @{Phase='Restarting'}}
        Assert-MigrationBudget
        Resume-GuardSupervisorTask -State $candidate
        # 首轮完整策略、防火墙、运行环境及出口核验可能超过通用入口的 90 秒等待。
        # 先等待同一完整就绪契约，再保留 Start-GuardProxy 的任务、配置与进程身份核验。
        Set-MigrationPhase 'AwaitInitialSupervisorReady'
        $null=Wait-GuardSupervisorReady -TimeoutSeconds 180 -DeadlineUtc $budgetEnd.AddSeconds(-120)
        Set-MigrationPhase 'VerifyRestoredProxy'
        Start-GuardProxy -DeadlineUtc $budgetEnd.AddSeconds(-120)
        if($OperationId){$null=Set-GuardMaintenanceOperation $OperationId @{Phase='Verifying'}}
        Set-MigrationPhase 'VerifyEgress'
        $result['Egress']=Test-GuardEgress
        Set-MigrationPhase 'AwaitSupervisorReady'
        $health=Wait-GuardSupervisorReady -TimeoutSeconds 90 -DeadlineUtc $budgetEnd.AddSeconds(-120)
        Assert-MigrationBudget
        if(-not $ContinueDesktopUpdate){
            # 新版本全部核验与守护就绪通过后再清理旧版本包、旧缓存、孤立旧防火墙规则与历史临时工件；
            # 清理异常仅记录诊断，不影响已核验通过的新版本防护状态。
            Set-MigrationPhase 'CleanupOldVersions'
            try{
                $result['OldVersionCleanup']=Invoke-GuardOldVersionCleanup -Root ([IO.Path]::GetFullPath((Get-GuardPath '.'))) -IncludeFirewall $true -KeepOperationIds @(if($OperationId){$OperationId}) -KeepStageIds @($stage.Id) -KeepResultFiles @($ResultFile)
            }catch{
                $result['OldVersionCleanup']=[pscustomobject]@{Success=$false;Error=$_.Exception.Message}
            }
        }
        Set-MigrationPhase 'Completed'
        $result['DesktopSupervisorVerified']=$true
        $result.DesktopVersion=$candidate.Desktop.Version;$result.CodeVersion=$candidate.CodeGate.Version;$result.Success=$true
        $result.CompletedAt=[datetime]::UtcNow.ToString('o')
        Write-GuardJson (Get-GuardPath 'evidence\version-migration.json') $result
    } catch {
        $result.Reason=$_.Exception.Message
        Set-MigrationPhase 'Rollback' -Recovery
        try {
            if($OperationId -and $operationClaimed){
                $op=Read-GuardMaintenanceOperation $OperationId
                if($op.BackupFile){Restore-GuardMaintenanceBackup $op}
            } elseif($priorTaskXml) {
                # 保留无入口 OperationId 的命令行维护兼容；精确停止后恢复旧任务。
                $null=Suspend-GuardSupervisorTask -State (Get-GuardState) -TimeoutSeconds 30
                if($baselineChanged){
                    Restore-GuardCodeMigrationPermissions (Read-GuardJson $rollback) @($stage.Candidate.CodePaths)
                    Write-GuardJson (Get-GuardPath 'private\deployment.json') $oldState;Stop-GuardProxyEmergency;Write-GuardJson (Get-GuardPath 'private\safety-hold.json') @{Time=(Get-Date -Format o);Reason='Reviewed maintenance failed; reviewed migration required.'}
                }
                if($configBackup){Copy-Item -LiteralPath $configBackup -Destination (Get-GuardPath 'private\proxy.json')}
                $null=Register-ScheduledTask -TaskName $d.Reliability.TaskName -Xml $priorTaskXml -Force
                if($priorTaskSnapshot.WasEnabled){$null=Enable-ScheduledTask -TaskName $d.Reliability.TaskName;if($priorTaskSnapshot.WasRunning){Start-ScheduledTask -TaskName $d.Reliability.TaskName}}
            }
            $result.RollbackRestored=$true
        }catch{$result.RollbackError=$_.Exception.Message;$result.Reason+='; rollback failed: '+$result.RollbackError}
        # 新增阻断规则及尚未核准的缓存留在受保护状态，保留失败证据和恢复路径。
    } finally {
        $result.CompletedAt=[datetime]::UtcNow.ToString('o')
        $result['ElapsedMilliseconds']=$migrationClock.ElapsedMilliseconds
        if($result.Phases.Count){$result.Phases[-1].CompletedAt=$result.CompletedAt;$result.Phases[-1].ElapsedMilliseconds=$migrationClock.ElapsedMilliseconds-$result.Phases[-1].StartedElapsedMilliseconds}
        Write-GuardJson $ResultFile $result
        if($OperationId -and $operationClaimed){
            $phase=if($result.Success -and $ContinueDesktopUpdate){'PreparingInstall'}elseif($result.Success){'Completed'}else{'Failed'}
            $kind=if($result.Success){$null}elseif($result.Reason -match 'Exit Claude'){'UnprotectedInstance'}else{'MaintenanceFailed'}
            $message=if($kind -eq 'UnprotectedInstance'){'请完全退出 Claude 和本地 Code 后再点击“维护版本”。'}elseif($result.Reason){'版本维护失败：'+$result.Reason}else{$null}
            $null=Set-GuardMaintenanceOperation $OperationId @{Status=$(if($result.Success -and $ContinueDesktopUpdate){'Running'}else{$phase});Phase=$phase;Reason=$message;FailureKind=$kind;RecoveryRequired=[bool]$result.RollbackError;RollbackRestored=$result.RollbackRestored}
        }
        $marker=Get-GuardPath 'private\maintenance.json'
        if(Test-Path -LiteralPath $marker){$m=Read-GuardJson $marker;if((Get-GuardLifecycleValue $m 'StageId') -eq $result.StageId -and -not $result.RollbackError){Remove-Item -LiteralPath $marker}}
        if($installerHeld){$installer.ReleaseMutex()};$installer.Dispose()
    }
    if(-not $result.Success){exit 1}
    exit 0
}
if($StageFile -or $StageHash -or $ResultFile){throw 'Install arguments require Install mode.'}
$prepareEnd=[datetime]::UtcNow.AddSeconds(660)
function Assert-PreparationBudget {if([datetime]::UtcNow -ge $prepareEnd){throw 'MaintenanceTimeout: 维护准备超过 660 秒，请查看进度。'}}
if($OperationId){$op=Read-GuardMaintenanceOperation $OperationId;if(-not $op -or $op.Phase -ne 'Preparing' -or $op.CoordinatorPid -ne $PID){throw 'Maintenance preparation owner changed.'}}
Assert-PreparationBudget
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard-Runtime.psm1')
$null=Resolve-GuardReaderPython
Assert-GuardPolicy
$current=Get-GuardDesktop
if($current.Family -ne $d.Desktop.Family){throw 'Installed package identity changed.'}
Assert-AnthropicSignature $current.Path
$archive=Join-Path (Split-Path $current.Path) 'resources\app.asar'
$manifest=& node (Join-Path $PSScriptRoot 'Read-DesktopCodeManifest.cjs') $archive
if($LASTEXITCODE -ne 0){throw 'New Code manifest could not be verified.'}
$m=$manifest|ConvertFrom-Json
if(-not $m.codeAutomaticUpdatesControlled -or -not $m.desktopUpdatePolicySupported){throw 'This Desktop update mechanism requires additional review.'}
$compressed=Get-GuardPath ('private\code-'+$m.platform.checksum+'.zst')
# 已缓存的官方载荷仍在下方完整核验；准备离线候选不依赖正等待本次维护修复的守护。
if(-not (Test-Path (Get-GuardPath 'private\safety-hold.json')) -and -not (Test-Path -LiteralPath $compressed)){
    if($OperationId -and (Get-GuardLifecycleValue $op 'SupervisorSuspended' $false) -and (Get-GuardLifecycleValue $op 'DesktopTaskSnapshot')){Start-GuardProxy -SupervisorWorker}else{Start-GuardProxy}
    $null=Test-GuardEgress
}
$id=[guid]::NewGuid().ToString('N')
$payload=Get-GuardPath ('private\code-'+$m.platform.checksum+'.exe')
if(-not (Test-Path $compressed)) {
    if(Test-Path (Get-GuardPath 'private\safety-hold.json')){throw 'SafetyHold: uncached official payload needs separate network review.'}
    & (Get-GuardPath 'runtime\network-probe.exe') --silent --show-error --fail --connect-timeout 10 --max-time 600 --proxy $d.ProxyUrl --noproxy '' --output $compressed ($m.baseUrl+'/'+$m.desktopCodeVersion+'/win32-x64/'+$m.platform.binary)
    if($LASTEXITCODE -ne 0){throw 'Official Code download failed.'}
}
if((Get-GuardHash $compressed).ToLowerInvariant() -ne $m.platform.checksum){throw 'Official compressed Code checksum mismatch.'}
if(-not (Test-Path $payload)) {
    $meta=& node (Join-Path $PSScriptRoot 'Expand-VerifiedCode.cjs') $compressed $payload $m.platform.checksum
    if($LASTEXITCODE -ne 0){throw 'Verified Code decompression failed.'}
}
Assert-AnthropicSignature $payload
Assert-PreparationBudget
$roots=@(Get-GuardCodeCacheRoots $current)
$candidate=$d|ConvertTo-Json -Depth 30|ConvertFrom-Json
$candidate.Desktop=$current
$candidate|Add-Member -NotePropertyName AuxiliaryPaths -NotePropertyValue @(Get-GuardDesktopAuxiliaryExecutables $current.Path) -Force
$candidate.CodePaths=@($roots|ForEach-Object {Join-Path $_ ($m.desktopCodeVersion+'\'+$m.platform.checksum.Substring(0,12)+'\claude.exe')})
$candidate.CodeGate=@{Schema=1;Roots=$roots;Version=$m.desktopCodeVersion;PayloadHash=(Get-GuardHash $payload).ToLowerInvariant();PayloadPath=$payload;ArchivePath=$archive;ArchiveHash=(Get-GuardHash $archive);CompressedHash=$m.platform.checksum}
$sameVersion=($current.Hash -eq $d.Desktop.Hash -and $candidate.CodeGate.PayloadHash -eq $d.CodeGate.PayloadHash)
if(-not $sameVersion){
    $candidate.CodeCoverage='prepared'
    if($candidate.PSObject.Properties['LocalCodeAcceptance']){$candidate|Add-Member -NotePropertyName HistoricalCodeAcceptance -NotePropertyValue $candidate.LocalCodeAcceptance -Force;$candidate.PSObject.Properties.Remove('LocalCodeAcceptance')}
}
$candidate|Add-Member -NotePropertyName Reliability -NotePropertyValue (New-GuardReliability $d.Reliability) -Force
$configStage=Get-GuardPath ('private\proxy-stage-'+$id+'.json')
Write-GuardJson $configStage (New-GuardIPv4Config (Read-GuardJson (Get-GuardPath 'private\proxy.json')))
Test-GuardProxyConfiguration $configStage $d
$candidate.ProxyConfigHash=Get-GuardHash $configStage
$files=@('ClaudeGuard.psm1','ClaudeGuard-ExitLog.psm1','Get-ClaudeExitLog.ps1','ClaudeGuard-Lifecycle.ps1','ClaudeGuard-Health.ps1','ClaudeSupervisorHost.cs','runtime\ClaudeSupervisorHost.exe','runtime\ClaudeProGuard.exe','private\launcher-paths.txt','ClaudeCodeGate.psm1','ClaudeGuard-Cleanup.psm1','ClaudeGuard-Supervisor-v2.ps1','ClaudeGuard-Runtime.psm1','Read-ClaudeProcessEnvironment.py','ClaudeGuard-UiBridge.ps1','Update-ClaudeGuard.ps1','Repair-ClaudeCodeContext-Admin.ps1','ClaudeGuard-CacheRepair.psm1','Install-ClaudeGuard.ps1','Read-DesktopCodeManifest.cjs','Expand-VerifiedCode.cjs','ClaudeGuard-VersionInfo.psm1','Get-ClaudeVersionInfo.ps1','ClaudeGuard-DesktopUpdate.psm1','Invoke-ClaudeDesktopUpdate.ps1')
$stage=[ordered]@{Id=$id;Created=(Get-Date -Format o);PreviousStateHash=(Get-GuardHash (Get-GuardPath 'private\deployment.json'));Candidate=$candidate;PayloadPath=$payload;Manifest=$m;ConfigStage=$configStage;ScriptHashes=@($files|ForEach-Object { @{Name=$_;Hash=(Get-GuardHash (Get-GuardPath $_))} })}
$stagePath=Get-GuardPath ('private\upgrade-stage-'+$id+'.json')
Write-GuardJson $stagePath $stage
Assert-PreparationBudget
Write-GuardJson (Get-GuardPath 'private\latest-upgrade-stage.json') @{Path=$stagePath;Hash=(Get-GuardHash $stagePath);Id=$id}
[pscustomobject]@{StageFile=$stagePath;StageHash=(Get-GuardHash $stagePath);DesktopVersion=$current.Version;CodeVersion=$m.desktopCodeVersion;PayloadSignature='Valid';CodeHash=$candidate.CodeGate.PayloadHash}|ConvertTo-Json
