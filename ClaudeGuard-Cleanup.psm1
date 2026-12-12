Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'ClaudeGuard.psm1')

function Test-GuardCleanupReparseAncestor([string]$Path) {
    $cursor=[IO.Path]::GetFullPath($Path)
    while($cursor){
        if((Test-Path -LiteralPath $cursor) -and ((Get-Item -LiteralPath $cursor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){return $true}
        $parent=Split-Path $cursor -Parent
        if(-not $parent -or $parent -eq $cursor){break}
        $cursor=$parent
    }
    $false
}

function Get-GuardCleanupVersionSafe([string]$Value) {
    if([string]::IsNullOrWhiteSpace($Value)){return $null}
    $parsed=$null
    if([version]::TryParse($Value.Trim(),[ref]$parsed)){return $parsed}
    $null
}

function Get-GuardCleanupActiveRuleNames([string]$Root,$State) {
    $probePath=Join-Path ([IO.Path]::GetFullPath($Root)) 'runtime\network-probe.exe'
    $auxPaths=if(Get-Command Get-GuardAuxiliaryPaths -ErrorAction SilentlyContinue){@(Get-GuardAuxiliaryPaths $State)}elseif($State.PSObject.Properties['AuxiliaryPaths']){@($State.AuxiliaryPaths)}else{@()}
    $paths=@($State.Desktop.Path,$probePath)+@($State.CodePaths)+$auxPaths
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($path in $paths){
        if([string]::IsNullOrWhiteSpace($path)){continue}
        $direct=Get-GuardRuleName $path
        $suffix=$direct.Substring('ClaudeProGuard-'.Length)
        [void]$names.Add($direct)
        [void]$names.Add('ClaudeProGuardProxy-TCP-'+$suffix)
        [void]$names.Add('ClaudeProGuardProxy-UDP-'+$suffix)
    }
    $names
}

function Add-GuardCleanupPreservePath([Collections.Generic.HashSet[string]]$Set,[string]$Path) {
    if([string]::IsNullOrWhiteSpace($Path)){return}
    try{[void]$Set.Add([IO.Path]::GetFullPath($Path))}catch{}
}

function Get-GuardCleanupPreservedPaths(
    [string]$Root,
    $State,
    [string[]]$KeepOperationIds=@(),
    [string[]]$KeepStageIds=@(),
    [string[]]$KeepResultFiles=@()
) {
    $rootFull=[IO.Path]::GetFullPath($Root)
    $privateDir=Join-Path $rootFull 'private'
    $preserved=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    # 1. 当前已核准版本的 Code 离线压缩包（.zst 存在且有效时不再常驻 290MB 未压缩 .exe，修复时按需从 .zst 校验解压）
    $payloadPath=if($State.CodeGate.PSObject.Properties['PayloadPath'] -and -not [string]::IsNullOrWhiteSpace([string]$State.CodeGate.PayloadPath)){[string]$State.CodeGate.PayloadPath}else{Join-Path $privateDir 'official-code.exe'}
    $zstPath=$null
    if($State.CodeGate.PSObject.Properties['CompressedHash'] -and -not [string]::IsNullOrWhiteSpace([string]$State.CodeGate.CompressedHash)){
        $compressedHash=[string]$State.CodeGate.CompressedHash
        $zstPath=Join-Path $privateDir ('code-'+$compressedHash+'.zst')
        Add-GuardCleanupPreservePath $preserved $zstPath
    }
    $hasValidZst=$false
    if($zstPath -and $compressedHash -match '^[0-9a-f]{64}$' -and (Test-Path -LiteralPath $zstPath -PathType Leaf)){
        $hasValidZst=((Get-GuardHash $zstPath) -eq $compressedHash)
    }
    if(-not $hasValidZst){
        Add-GuardCleanupPreservePath $preserved $payloadPath
        if($State.CodeGate.PSObject.Properties['CompressedHash'] -and -not [string]::IsNullOrWhiteSpace([string]$State.CodeGate.CompressedHash)){
            Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('code-'+$State.CodeGate.CompressedHash+'.exe'))
        }
    }

    # 2. 活跃维护记录及关联阶段/结果文件
    $activeMaintPath=Join-Path $privateDir 'active-version-maintenance.json'
    if(Test-Path -LiteralPath $activeMaintPath){
        try{
            $am=Read-GuardJson $activeMaintPath
            if($am -and $am.PSObject.Properties['ActionId'] -and [string]$am.ActionId -match '^[0-9a-f]{32}$'){
                Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('maintenance-operation-'+$am.ActionId+'.json'))
            }
            foreach($prop in @('StageFile','ResultFile','BackupFile','TaskBackup','ProxyBackup','PreparationResultFile')){
                if($am -and $am.PSObject.Properties[$prop] -and -not [string]::IsNullOrWhiteSpace([string]$am.$prop)){
                    $val=[string]$am.$prop
                    Add-GuardCleanupPreservePath $preserved $val
                    if($prop -eq 'ResultFile'){Add-GuardCleanupPreservePath $preserved ($val+'.progress.json')}
                }
            }
            if($am -and $am.PSObject.Properties['DesktopTaskSnapshot'] -and $am.DesktopTaskSnapshot -and $am.DesktopTaskSnapshot.PSObject.Properties['Path']){
                Add-GuardCleanupPreservePath $preserved ([string]$am.DesktopTaskSnapshot.Path)
            }
        }catch{}
    }

    # 3. 活跃桌面更新记录：仅当处于下载中/安装中/高于当前已核准版本的待安装状态时保留其 MSIX 包
    $activeUpdatePath=Join-Path $privateDir 'active-desktop-update.json'
    if(Test-Path -LiteralPath $activeUpdatePath){
        try{
            $au=Read-GuardJson $activeUpdatePath
            if($au -and $au.PSObject.Properties['Id'] -and [string]$au.Id -match '^[0-9a-f]{32}$'){
                Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('desktop-update-'+$au.Id+'.json'))
            }
            if($au -and $au.PSObject.Properties['MaintenanceId'] -and [string]$au.MaintenanceId -match '^[0-9a-f]{32}$'){
                Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('maintenance-operation-'+$au.MaintenanceId+'.json'))
            }
            $auStatus=if($au -and $au.PSObject.Properties['Status']){[string]$au.Status}else{''}
            $auPkg=if($au -and $au.PSObject.Properties['PackageFile']){[string]$au.PackageFile}else{''}
            $auTarget=if($au -and $au.PSObject.Properties['TargetVersion']){Get-GuardCleanupVersionSafe ([string]$au.TargetVersion)}else{$null}
            $approvedVer=Get-GuardCleanupVersionSafe ([string]$State.Desktop.Version)
            $keepPkg=($auStatus -in @('Downloading','Verifying','PreparingInstall','AwaitingAuthorization','PreparingProtection','Installing')) -or
                ($auStatus -in @('Ready','Failed','Interrupted') -and $null -ne $auTarget -and $null -ne $approvedVer -and $auTarget -gt $approvedVer)
            if($auPkg){
                Add-GuardCleanupPreservePath $preserved ($auPkg+'.part')
                Add-GuardCleanupPreservePath $preserved ($auPkg+'.headers')
            }
            if($keepPkg -and -not [string]::IsNullOrWhiteSpace($auPkg)){
                Add-GuardCleanupPreservePath $preserved $auPkg
                Add-GuardCleanupPreservePath $preserved ($auPkg+'.tmp')
            }
        }catch{throw 'Cannot verify active Desktop download. Cleanup deferred.'}
    }

    # 4. 最新阶段指针
    $latestStagePath=Join-Path $privateDir 'latest-upgrade-stage.json'
    if(Test-Path -LiteralPath $latestStagePath){
        try{
            $ls=Read-GuardJson $latestStagePath
            if($ls -and $ls.PSObject.Properties['Path']){Add-GuardCleanupPreservePath $preserved ([string]$ls.Path)}
        }catch{}
    }

    # 5. 显式保留的本次操作/阶段/结果文件
    foreach($opId in @($KeepOperationIds)){
        if(-not [string]::IsNullOrWhiteSpace($opId) -and $opId -match '^[0-9a-f]{32}$'){
            Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('maintenance-operation-'+$opId+'.json'))
        }
    }
    foreach($stId in @($KeepStageIds)){
        if(-not [string]::IsNullOrWhiteSpace($stId) -and $stId -match '^[0-9a-f]{32}$'){
            Add-GuardCleanupPreservePath $preserved (Join-Path $privateDir ('upgrade-stage-'+$stId+'.json'))
        }
    }
    foreach($rf in @($KeepResultFiles)){
        if(-not [string]::IsNullOrWhiteSpace($rf)){
            Add-GuardCleanupPreservePath $preserved $rf
            Add-GuardCleanupPreservePath $preserved ($rf+'.progress.json')
        }
    }

    # 6. 最近一条已完成的规范维护记录及其结果文件（保证 UI HasVerifiedLaterMaintenance 可随时回溯核验）
    if(Test-Path -LiteralPath $privateDir){
        $completedOps=@(Get-ChildItem -LiteralPath $privateDir -File -Filter 'maintenance-operation-*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
        foreach($f in $completedOps){
            try{
                $op=Read-GuardJson $f.FullName
                if($op -and $op.PSObject.Properties['Status'] -and $op.Status -eq 'Completed'){
                    Add-GuardCleanupPreservePath $preserved $f.FullName
                    if($op.PSObject.Properties['ResultFile'] -and -not [string]::IsNullOrWhiteSpace([string]$op.ResultFile)){
                        Add-GuardCleanupPreservePath $preserved ([string]$op.ResultFile)
                        Add-GuardCleanupPreservePath $preserved (([string]$op.ResultFile)+'.progress.json')
                    }
                    if($op.PSObject.Properties['StageFile'] -and -not [string]::IsNullOrWhiteSpace([string]$op.StageFile)){
                        Add-GuardCleanupPreservePath $preserved ([string]$op.StageFile)
                    }
                    break
                }
            }catch{}
        }
    }

    # 7. .iteration-version.json 中 local_evidence 引用的任何路径
    $ledgerPath=Join-Path $rootFull '.iteration-version.json'
    if(Test-Path -LiteralPath $ledgerPath){
        try{
            $ledger=Read-GuardJson $ledgerPath
            foreach($entry in @($ledger.history)){
                if($entry.PSObject.Properties['local_evidence']){
                    foreach($proof in @($entry.local_evidence)){
                        if($proof -and $proof.PSObject.Properties['path'] -and -not [string]::IsNullOrWhiteSpace([string]$proof.path)){
                            Add-GuardCleanupPreservePath $preserved (Join-Path $rootFull ([string]$proof.path))
                        }
                    }
                }
            }
        }catch{}
    }

    $preserved
}

function Get-GuardCleanupDirectorySize([string]$Path) {
    $sum=[int64]0
    foreach($item in @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force -ErrorAction SilentlyContinue)){
        $sum+=[int64]$item.Length
    }
    $sum
}

function Remove-GuardCleanupDirectorySafe([string]$Path,[switch]$DryRun) {
    if($DryRun){return}
    foreach($item in @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue)){
        if($item.Attributes -band [IO.FileAttributes]::ReadOnly){
            $item.Attributes=($item.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly))
        }
    }
    $dirItem=Get-Item -LiteralPath $Path -Force
    if($dirItem.Attributes -band [IO.FileAttributes]::ReadOnly){
        $dirItem.Attributes=($dirItem.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly))
    }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
}

function Get-GuardCleanupFileIdentity([string]$Path) {
    if(-not ('ClaudeGuardFileId' -as [type])){
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class ClaudeGuardFileId {
    [StructLayout(LayoutKind.Sequential)]
    struct BY_HANDLE_FILE_INFORMATION {
        public uint FileAttributes;
        public long CreationTime;
        public long LastAccessTime;
        public long LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }
    [DllImport("kernel32.dll", SetLastError=true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION info);
    public static string Read(string path) {
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
            BY_HANDLE_FILE_INFORMATION info;
            if (!GetFileInformationByHandle(fs.SafeFileHandle, out info)) return null;
            return info.VolumeSerialNumber.ToString("X8") + ":" + info.FileIndexHigh.ToString("X8") + ":" + info.FileIndexLow.ToString("X8");
        }
    }
}
'@
    }
    [ClaudeGuardFileId]::Read($Path)
}

function Invoke-GuardOldVersionCleanup {
    [CmdletBinding()]
    param(
        [string]$Root=$PSScriptRoot,
        [bool]$IncludeFirewall=$true,
        [switch]$DryRun,
        [string[]]$KeepOperationIds=@(),
        [string[]]$KeepStageIds=@(),
        [string[]]$KeepResultFiles=@()
    )

    $rootFull=[IO.Path]::GetFullPath($Root)
    $privateDir=Join-Path $rootFull 'private'
    $evidenceDir=Join-Path $rootFull 'evidence'
    $deployPath=Join-Path $privateDir 'deployment.json'
    if(-not (Test-Path -LiteralPath $deployPath)){throw 'Deployment state is missing; refusing old-version cleanup.'}
    if(Test-Path -LiteralPath (Join-Path $privateDir 'safety-hold.json')){throw 'SafetyHold is active; refusing old-version cleanup until reviewed maintenance completes.'}
    if(Test-GuardCleanupReparseAncestor $privateDir){throw 'Private directory contains a reparse point; refusing cleanup.'}

    $state=Read-GuardJson $deployPath
    if(-not $state.PSObject.Properties['CodeCoverage'] -or $state.CodeCoverage -notin @('prepared','verified')){
        throw 'Code coverage is not approved; refusing old-version cleanup.'
    }

    $preserved=Get-GuardCleanupPreservedPaths -Root $rootFull -State $state -KeepOperationIds $KeepOperationIds -KeepStageIds $KeepStageIds -KeepResultFiles $KeepResultFiles

    $deletedPackages=[Collections.Generic.List[object]]::new()
    $deletedPayloads=[Collections.Generic.List[object]]::new()
    $deletedCodeCaches=[Collections.Generic.List[object]]::new()
    $hardlinkedCodeCaches=[Collections.Generic.List[object]]::new()
    $deletedCandidateDirs=[Collections.Generic.List[object]]::new()
    $removedFirewallRules=[Collections.Generic.List[string]]::new()
    $deletedTempArtifacts=[Collections.Generic.List[object]]::new()
    $skipped=[Collections.Generic.List[object]]::new()
    $errors=[Collections.Generic.List[string]]::new()
    $freedBytes=[int64]0
    $prunedFirewallJsonEntries=0
    $retainedFirewallRuleCount=0
    $firewallSkippedReason=$null

    # 1 & 2 & 5: 清理 private\ 根目录下的旧版 MSIX、旧版 Code 载荷与历史临时工件（绝不触碰子目录、配置、日志及保留项）
    $privateFiles=@(Get-ChildItem -LiteralPath $privateDir -File -Force -ErrorAction Stop)
    foreach($file in $privateFiles){
        $full=[IO.Path]::GetFullPath($file.FullName)
        if($preserved.Contains($full)){continue}
        if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){
            $skipped.Add([ordered]@{Category='PrivateFile';Path=$full;Reason='ReparsePoint'})
            continue
        }
        $category=$null
        if($file.Name -match '^desktop-package-[0-9a-f]{32}\.msix\.(part|headers)$'){
            # Interrupted downloads use a new operation ID on retry. Allow for
            # delayed writers and keep the active operation even after a reboot.
            if($file.LastWriteTimeUtc -ge [datetime]::UtcNow.AddDays(-2)){continue}
            $category='TempArtifact'
        }elseif($file.Name -match '^desktop-package-[0-9a-f]{32}\.msix(\..*\.tmp|\.tmp)?$'){
            $category='Package'
        }elseif($file.Name -match '^(code-[0-9a-f]{64}\.(exe|zst)|official-code\.exe)$'){
            $category='Payload'
        }elseif($file.Name -match '^(upgrade-(backup|stage|result)-[0-9a-f]{32}\.json(\.progress\.json)?|upgrade-task-[0-9a-f]{32}\.xml|proxy-(stage|before)-[0-9a-f]{32}\.json|cache-repair-[0-9a-f]{32}\.json(\.(progress|wait|cleanup|acl-backup)\.json)?|ui-result-[0-9a-f]{32}\.json|desktop-install-[0-9a-f]{32}\.json|maintenance-operation-[0-9a-f]{32}\.json|desktop-update-[0-9a-f]{32}\.json|active-desktop-update\.json\.[0-9a-f]{32}\.tmp)$'){
            $category='TempArtifact'
        }else{
            continue
        }

        $len=[int64]$file.Length
        try{
            if(-not $DryRun){
                if($file.Attributes -band [IO.FileAttributes]::ReadOnly){$file.Attributes=($file.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly))}
                Remove-Item -LiteralPath $full -Force -ErrorAction Stop
            }
            $freedBytes+=$len
            $entry=[ordered]@{Name=$file.Name;Bytes=$len;SizeMB=[Math]::Round($len/1MB,2)}
            switch($category){
                'Package'      { $deletedPackages.Add($entry) }
                'Payload'      { $deletedPayloads.Add($entry) }
                'TempArtifact' { $deletedTempArtifacts.Add($entry) }
            }
        }catch{
            $errors.Add("Remove $full failed: $($_.Exception.Message)")
            $skipped.Add([ordered]@{Category=$category;Path=$full;Reason=$_.Exception.Message})
        }
    }

    # 3. 清理三处本地 Code 缓存根目录下的旧版本引擎目录（保留当前已核准版本子目录与根目录门禁 ACL）
    $runningPaths=@(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_.ExecutablePath) } | ForEach-Object { [IO.Path]::GetFullPath($_.ExecutablePath) })
    $approvedCodeFull=@($state.CodePaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { [IO.Path]::GetFullPath($_) })
    foreach($cacheRootRaw in @($state.CodeGate.Roots)){
        if([string]::IsNullOrWhiteSpace($cacheRootRaw)){continue}
        $cacheRoot=[IO.Path]::GetFullPath($cacheRootRaw)
        if(-not (Test-Path -LiteralPath $cacheRoot)){continue}
        if(Test-GuardCleanupReparseAncestor $cacheRoot){
            $skipped.Add([ordered]@{Category='CodeCache';Path=$cacheRoot;Reason='ReparsePoint'})
            continue
        }
        $rootPrefix=$cacheRoot.TrimEnd('\')+'\'
        $approvedInRoot=@($approvedCodeFull | Where-Object { $_.StartsWith($rootPrefix,[StringComparison]::OrdinalIgnoreCase) })
        if(-not $approvedInRoot.Count){
            $skipped.Add([ordered]@{Category='CodeCache';Path=$cacheRoot;Reason='NoApprovedPathUnderRoot'})
            continue
        }

        $approvedTopDirs=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $approvedLeafDirs=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach($ap in $approvedInRoot){
            $rel=$ap.Substring($rootPrefix.Length)
            $topSeg=($rel -split '\\')[0]
            if(-not [string]::IsNullOrWhiteSpace($topSeg)){[void]$approvedTopDirs.Add((Join-Path $cacheRoot $topSeg))}
            [void]$approvedLeafDirs.Add([IO.Path]::GetFullPath((Split-Path $ap -Parent)))
        }

        $candidatesToDelete=[Collections.Generic.List[string]]::new()
        foreach($childDir in @(Get-ChildItem -LiteralPath $cacheRoot -Directory -Force -ErrorAction SilentlyContinue)){
            $childFull=[IO.Path]::GetFullPath($childDir.FullName)
            if(-not $approvedTopDirs.Contains($childFull)){
                $candidatesToDelete.Add($childFull)
            }else{
                # 同一版本目录下若存在旧哈希子目录，也一并清理
                foreach($subDir in @(Get-ChildItem -LiteralPath $childFull -Directory -Force -ErrorAction SilentlyContinue)){
                    $subFull=[IO.Path]::GetFullPath($subDir.FullName)
                    $isApprovedOrAncestor=$false
                    foreach($leaf in $approvedLeafDirs){
                        if($leaf.Equals($subFull,[StringComparison]::OrdinalIgnoreCase) -or $leaf.StartsWith(($subFull.TrimEnd('\')+'\'),[StringComparison]::OrdinalIgnoreCase)){
                            $isApprovedOrAncestor=$true;break
                        }
                    }
                    if(-not $isApprovedOrAncestor){$candidatesToDelete.Add($subFull)}
                }
            }
        }

        foreach($dirPath in $candidatesToDelete){
            $dirPrefix=$dirPath.TrimEnd('\')+'\'
            $hasReparse=((Get-Item -LiteralPath $dirPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or (@(Get-ChildItem -LiteralPath $dirPath -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count -gt 0)
            if($hasReparse){
                $skipped.Add([ordered]@{Category='CodeCache';Path=$dirPath;Reason='ReparsePoint'})
                continue
            }
            $inUse=@($runningPaths | Where-Object { $_.StartsWith($dirPrefix,[StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
            if($inUse){
                $skipped.Add([ordered]@{Category='CodeCache';Path=$dirPath;Reason='ProcessRunning'})
                continue
            }
            $size=Get-GuardCleanupDirectorySize $dirPath
            try{
                Remove-GuardCleanupDirectorySafe -Path $dirPath -DryRun:$DryRun
                $freedBytes+=$size
                $deletedCodeCaches.Add([ordered]@{Path=$dirPath;Bytes=$size;SizeMB=[Math]::Round($size/1MB,2)})
            }catch{
                $errors.Add("Remove old Code cache $dirPath failed: $($_.Exception.Message)")
                $skipped.Add([ordered]@{Category='CodeCache';Path=$dirPath;Reason=$_.Exception.Message})
            }
        }
    }

    # 3b. 同卷三处已核准 claude.exe 缓存做 NTFS 硬链接去重（零安全降级，再省 ~580 MB）
    $existingApproved=@($approvedCodeFull | Where-Object { Test-Path -LiteralPath $_ })
    if($existingApproved.Count -ge 2){
        $primary=$existingApproved[0]
        $primaryItem=Get-Item -LiteralPath $primary -Force
        $primaryId=Get-GuardCleanupFileIdentity $primary
        $primaryInUse=@($runningPaths | Where-Object { $_.Equals($primary,[StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
        if(-not $primaryInUse -and $null -ne $primaryId -and -not ($primaryItem.Attributes -band [IO.FileAttributes]::ReparsePoint)){
            $expectedHash=if($state.CodeGate.PSObject.Properties['PayloadHash'] -and -not [string]::IsNullOrWhiteSpace([string]$state.CodeGate.PayloadHash)){([string]$state.CodeGate.PayloadHash).ToLowerInvariant()}else{$null}
            $primaryHash=$null
            for($i=1;$i -lt $existingApproved.Count;$i++){
                $dup=$existingApproved[$i]
                $dupItem=Get-Item -LiteralPath $dup -Force
                if($dupItem.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
                if([IO.Path]::GetPathRoot($dup) -ine [IO.Path]::GetPathRoot($primary)){continue}
                if($dupItem.Length -ne $primaryItem.Length){continue}
                $dupId=Get-GuardCleanupFileIdentity $dup
                if($null -ne $dupId -and $dupId -ceq $primaryId){continue}
                $dupInUse=@($runningPaths | Where-Object { $_.Equals($dup,[StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
                if($dupInUse){
                    $skipped.Add([ordered]@{Category='HardlinkDedup';Path=$dup;Reason='ProcessRunning'})
                    continue
                }
                if($null -eq $primaryHash){
                    $primaryHash=(Get-GuardHash $primary).ToLowerInvariant()
                    if($expectedHash -and $primaryHash -cne $expectedHash){break}
                }
                if((Get-GuardHash $dup).ToLowerInvariant() -cne $primaryHash){continue}
                if((Get-Acl -LiteralPath $dup).Sddl -cne (Get-Acl -LiteralPath $primary).Sddl){
                    $skipped.Add([ordered]@{Category='HardlinkDedup';Path=$dup;Reason='DifferentPermissions'})
                    continue
                }
                $dupLen=[int64]$dupItem.Length
                try{
                    if(-not $DryRun){
                        $tempLink=$dup+'.hl.'+[guid]::NewGuid().ToString('N')
                        $made=Copy-GuardCodePayloadDeduplicated -SourcePath $primary -DestinationPath $tempLink -ExistingVerifiedPath $primary
                        if($made){
                            try{
                                Remove-Item -LiteralPath $dup -Force -ErrorAction Stop
                                Move-Item -LiteralPath $tempLink -Destination $dup -Force -ErrorAction Stop
                            }catch{
                                if(-not (Test-Path -LiteralPath $dup) -and (Test-Path -LiteralPath $tempLink)){Move-Item -LiteralPath $tempLink -Destination $dup -Force -ErrorAction SilentlyContinue}
                                elseif(Test-Path -LiteralPath $tempLink){Remove-Item -LiteralPath $tempLink -Force -ErrorAction SilentlyContinue}
                                throw
                            }
                        }else{
                            if(Test-Path -LiteralPath $tempLink){Remove-Item -LiteralPath $tempLink -Force -ErrorAction SilentlyContinue}
                            continue
                        }
                    }
                    $freedBytes+=$dupLen
                    $hardlinkedCodeCaches.Add([ordered]@{Path=$dup;Target=$primary;Bytes=$dupLen;SizeMB=[Math]::Round($dupLen/1MB,2)})
                }catch{
                    $skipped.Add([ordered]@{Category='HardlinkDedup';Path=$dup;Reason=$_.Exception.Message})
                }
            }
        }
    }

    # 3c. 清理 private\ 下非 local_evidence 的过期 candidate-v* 编译候选目录
    $curVerDir=$null
    $ledgerFile=Join-Path $rootFull '.iteration-version.json'
    if(Test-Path -LiteralPath $ledgerFile){
        try{$curVer='candidate-'+(Read-GuardJson $ledgerFile).current_version;$curVerDir=[IO.Path]::GetFullPath((Join-Path $privateDir $curVer))}catch{}
    }
    foreach($candDir in @(Get-ChildItem -LiteralPath $privateDir -Directory -Filter 'candidate-v*' -Force -ErrorAction SilentlyContinue)){
        $candFull=[IO.Path]::GetFullPath($candDir.FullName)
        if($curVerDir -and $candFull.Equals($curVerDir,[StringComparison]::OrdinalIgnoreCase)){continue}
        $candPrefix=$candFull.TrimEnd('\')+'\'
        $hasPreservedChild=$false
        foreach($pp in $preserved){
            if($pp.Equals($candFull,[StringComparison]::OrdinalIgnoreCase) -or $pp.StartsWith($candPrefix,[StringComparison]::OrdinalIgnoreCase)){$hasPreservedChild=$true;break}
        }
        if($hasPreservedChild){continue}
        if($candDir.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
        $sz=Get-GuardCleanupDirectorySize $candFull
        try{
            Remove-GuardCleanupDirectorySafe -Path $candFull -DryRun:$DryRun
            $freedBytes+=$sz
            $deletedCandidateDirs.Add([ordered]@{Name=$candDir.Name;Bytes=$sz;SizeMB=[Math]::Round($sz/1MB,2)})
        }catch{
            $skipped.Add([ordered]@{Category='CandidateDir';Path=$candFull;Reason=$_.Exception.Message})
        }
    }

    # 4. 清理已失效的旧版 Windows 防火墙规则（单轮批量索引 ApplicationFilter，仅移除磁盘已不存在的孤立规则，零安全降级）
    if($IncludeFirewall){
        if(-not (Test-GuardAdmin)){
            $firewallSkippedReason='RequiresAdministrator'
        }else{
            $activeRuleNames=Get-GuardCleanupActiveRuleNames -Root $rootFull -State $state
            $existingRules=@(Get-NetFirewallRule -Name 'ClaudeProGuard*' -ErrorAction SilentlyContinue)
            $rulesToRemove=[Collections.Generic.List[object]]::new()
            $retainedRuleNames=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach($name in $activeRuleNames){[void]$retainedRuleNames.Add($name)}

            $nonActiveOwned=@($existingRules | Where-Object { -not $activeRuleNames.Contains([string]$_.Name) -and [string]$_.Group -eq 'ClaudeProGuard-v1' })
            $appFilterById=@{}
            if($nonActiveOwned.Count -gt 0){
                # 真实 Windows CIM 环境下单次全量读取 ApplicationFilter 按 InstanceID 建索引，避免 72 次逐条管道查询耗时 88s；
                # 隔离单测 mock 无 InstanceID 时自动回退逐条管道读取。
                $appCmd=Get-Command Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue
                if($appCmd -and $appCmd.ModuleName -eq 'NetSecurity'){
                    foreach($af in @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue)){
                        if($af.PSObject.Properties['InstanceID'] -and -not [string]::IsNullOrWhiteSpace([string]$af.InstanceID)){
                            $appFilterById[[string]$af.InstanceID]=[string]$af.Program
                        }
                    }
                }
            }

            foreach($rule in $existingRules){
                $rName=[string]$rule.Name
                if($activeRuleNames.Contains($rName)){continue}
                if([string]$rule.Group -ne 'ClaudeProGuard-v1'){
                    $skipped.Add([ordered]@{Category='FirewallRule';Path=$rName;Reason='ForeignRuleGroup'})
                    continue
                }
                $prog=''
                if($appFilterById.Count -gt 0 -and $rule.PSObject.Properties['InstanceID'] -and $appFilterById.ContainsKey([string]$rule.InstanceID)){
                    $prog=$appFilterById[[string]$rule.InstanceID]
                }else{
                    $app=$rule | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue
                    $prog=if($app -and $app.PSObject.Properties['Program']){[string]$app.Program}else{''}
                }
                if([string]::IsNullOrWhiteSpace($prog)){
                    [void]$retainedRuleNames.Add($rName)
                    $skipped.Add([ordered]@{Category='FirewallRule';Path=$rName;Reason='MissingProgramFilter'})
                    continue
                }
                if(Test-Path -LiteralPath $prog){
                    # 旧可执行文件仍在磁盘上，保留其阻断规则以确保零未防护窗口
                    [void]$retainedRuleNames.Add($rName)
                    $skipped.Add([ordered]@{Category='FirewallRule';Path=$rName;Program=$prog;Reason='TargetBinaryStillExists'})
                    continue
                }
                $rulesToRemove.Add($rule)
                $removedFirewallRules.Add($rName)
            }

            if(-not $DryRun -and $rulesToRemove.Count -gt 0){
                try{
                    $rulesToRemove.ToArray() | Remove-NetFirewallRule -ErrorAction Stop
                }catch{
                    $errors.Add("Remove-NetFirewallRule failed: $($_.Exception.Message)")
                    $removedFirewallRules.Clear()
                    foreach($r in $rulesToRemove){[void]$retainedRuleNames.Add([string]$r.Name)}
                }
            }

            $fwJsonPath=Join-Path $privateDir 'firewall.json'
            if(Test-Path -LiteralPath $fwJsonPath){
                try{
                    $fwSnap=Read-GuardJson $fwJsonPath
                    $origRules=@($fwSnap.Rules)
                    $keptEntries=@($origRules | Where-Object { $retainedRuleNames.Contains([string]$_.Name) })
                    $prunedFirewallJsonEntries=$origRules.Count-$keptEntries.Count
                    $retainedFirewallRuleCount=$keptEntries.Count
                    if(-not $DryRun -and $prunedFirewallJsonEntries -gt 0){
                        $fwSnap.Rules=$keptEntries
                        Write-GuardJson $fwJsonPath $fwSnap
                    }
                }catch{
                    $errors.Add("Prune firewall.json failed: $($_.Exception.Message)")
                }
            }else{
                $retainedFirewallRuleCount=$retainedRuleNames.Count
            }
        }
    }else{
        $firewallSkippedReason='SkippedByOption'
    }

    $summary=[ordered]@{
        Time=(Get-Date -Format o)
        Success=($errors.Count -eq 0)
        DryRun=[bool]$DryRun
        ApprovedDesktopVersion=[string]$state.Desktop.Version
        ApprovedCodeVersion=[string]$state.CodeGate.Version
        DeletedPackageCount=$deletedPackages.Count
        DeletedPackages=@($deletedPackages)
        DeletedPayloadCount=$deletedPayloads.Count
        DeletedPayloads=@($deletedPayloads)
        DeletedCodeCacheCount=$deletedCodeCaches.Count
        DeletedCodeCaches=@($deletedCodeCaches)
        HardlinkedCodeCacheCount=$hardlinkedCodeCaches.Count
        HardlinkedCodeCaches=@($hardlinkedCodeCaches)
        DeletedCandidateDirCount=$deletedCandidateDirs.Count
        DeletedCandidateDirs=@($deletedCandidateDirs)
        RemovedFirewallRuleCount=$removedFirewallRules.Count
        RemovedFirewallRules=@($removedFirewallRules)
        PrunedFirewallJsonEntries=$prunedFirewallJsonEntries
        RetainedFirewallRuleCount=$retainedFirewallRuleCount
        FirewallCleanupSkippedReason=$firewallSkippedReason
        DeletedTempArtifactCount=$deletedTempArtifacts.Count
        DeletedTempArtifacts=@($deletedTempArtifacts)
        FreedBytes=$freedBytes
        FreedMB=[Math]::Round($freedBytes/1MB,2)
        Skipped=@($skipped)
        Errors=@($errors)
    }

    if(-not $DryRun -and (Test-Path -LiteralPath $evidenceDir)){
        try{Write-GuardJson (Join-Path $evidenceDir 'old-version-cleanup.json') $summary}catch{}
    }
    [pscustomobject]$summary
}

Export-ModuleMember -Function Get-GuardCleanupActiveRuleNames,Get-GuardCleanupPreservedPaths,Get-GuardCleanupFileIdentity,Invoke-GuardOldVersionCleanup
