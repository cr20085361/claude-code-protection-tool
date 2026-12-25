Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ExitLogRoot = $PSScriptRoot
$script:ExitLogMaxBytes = 524288
$script:SuppressTtlSeconds = 120

function Get-GuardExitLogPath([string]$Name, [string]$RootPath = $script:ExitLogRoot) {
    Join-Path $RootPath $Name
}

function Invoke-GuardExitLogRotate([string]$Path) {
    if ((Test-Path -LiteralPath $Path) -and (Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue).Length -gt $script:ExitLogMaxBytes) {
        [IO.File]::Move($Path, $Path + '.previous', $true)
    }
}

function Protect-GuardExitLogText([string]$Text, [int]$MaxLength = 320) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $clean = $Text -replace '[\r\n\t]+', ' '
    $clean = $clean -replace '\s{2,}', ' '
    $clean = $clean -replace '(?i)(sk-ant-[A-Za-z0-9_\-]{8,}|Bearer\s+[A-Za-z0-9\-_\.=]{8,}|sessionKey["'':=\s]+[^\s"'',;}]+)', '[REDACTED]'
    $clean = $clean.Trim()
    if ($clean.Length -gt $MaxLength) { $clean = $clean.Substring(0, $MaxLength - 3) + '...' }
    $clean
}

function ConvertTo-GuardExitCodeHex([Nullable[int]]$ExitCode) {
    if ($null -eq $ExitCode) { return $null }
    $unsigned = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$ExitCode), 0)
    '0x' + $unsigned.ToString('X8')
}

function Resolve-GuardExitCodeInfo([Nullable[int]]$ExitCode) {
    if ($null -eq $ExitCode) {
        return [pscustomobject]@{
            ExitCode = $null; Hex = $null; Kind = 'Unknown'
            Label = '未能读取退出码（进程句柄已回收或受限）'
        }
    }
    $code = [int]$ExitCode
    $hex = ConvertTo-GuardExitCodeHex $code
    switch ($hex) {
        '0x00000000' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Normal'; Label = '正常退出码 (0)' } }
        '0xC0000005' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '内存访问冲突崩溃 (ACCESS_VIOLATION, 0xC0000005)' } }
        '0xC0000409' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '栈缓冲安全检查失败崩溃 (STACK_BUFFER_OVERRUN, 0xC0000409)' } }
        '0xC00000FD' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '栈溢出崩溃 (STACK_OVERFLOW, 0xC00000FD)' } }
        '0xC000001D' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '非法指令崩溃 (ILLEGAL_INSTRUCTION, 0xC000001D)' } }
        '0xC0000017' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '内存不足崩溃 (NO_MEMORY, 0xC0000017)' } }
        '0xE0000008' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = 'Chromium/V8 内存耗尽崩溃 (OOM, 0xE0000008)' } }
        '0x80000003' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '断言或断点异常崩溃 (STATUS_BREAKPOINT, 0x80000003)' } }
        '0xC0000374' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Crash'; Label = '堆内存损坏崩溃 (STATUS_HEAP_CORRUPTION, 0xC0000374)' } }
        '0xC000013A' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'External'; Label = '收到外部中断/强制终止信号 (0xC000013A)' } }
        '0x40010004' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'External'; Label = '系统或会话关闭终止 (0x40010004)' } }
        '0xFFFFFFFF' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'External'; Label = '进程被强制结束或异常中断 (-1 / 0xFFFFFFFF)' } }
        '0x00000001' { return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = 'Abnormal'; Label = '非正常退出 (退出码 1，可能是内部致命错误或被强制终止)' } }
        default {
            $kind = if ($hex -like '0xC*' -or $hex -like '0x8*' -or $hex -like '0xE*') { 'Crash' } else { 'Abnormal' }
            return [pscustomobject]@{ ExitCode = $code; Hex = $hex; Kind = $kind; Label = ("异常退出码 {0} ({1})" -f $code, $hex) }
        }
    }
}

function Format-GuardExitDuration([Nullable[double]]$Seconds) {
    if ($null -eq $Seconds -or $Seconds -lt 0) { return '未知' }
    $ts = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    if ($ts.TotalHours -ge 1) { return ('{0}小时{1}分{2}秒' -f [int]$ts.TotalHours, $ts.Minutes, $ts.Seconds) }
    if ($ts.TotalMinutes -ge 1) { return ('{0}分{1}秒' -f $ts.Minutes, $ts.Seconds) }
    return ('{0}秒' -f $ts.Seconds)
}

function Get-GuardExitCategoryLabel([string]$Category) {
    switch ($Category) {
        'GuardTerminated'       { '保护守护终止' }
        'NetworkRiskTerminated' { '网络风控终止' }
        'LaunchFailed'          { '启动校验终止' }
        'Crash'                 { 'Claude 崩溃闪退' }
        'ExternalTerminated'    { '疑似外部强制终止' }
        'AbnormalExit'          { 'Claude 异常闪退' }
        'NormalExit'            { '正常退出' }
        default                 { '进程退出' }
    }
}

function ConvertTo-GuardUtcDateTime($Value) {
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Utc) { return $Value }
        if ($Value.Kind -eq [DateTimeKind]::Local) { return $Value.ToUniversalTime() }
        return [datetime]::SpecifyKind($Value, [DateTimeKind]::Utc)
    }
    $dto = [datetimeoffset]::MinValue
    if ([datetimeoffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, ([Globalization.DateTimeStyles]::RoundtripKind -bor [Globalization.DateTimeStyles]::AssumeUniversal), [ref]$dto)) {
        return $dto.UtcDateTime
    }
    $null
}

function Register-GuardSuppressedExitPids {
    [CmdletBinding()]
    param(
        [int[]]$Pids = @(),
        [string]$Category = 'GuardTerminated',
        [string]$Trigger = '',
        [string]$Reason = '',
        [string]$RootPath = $script:ExitLogRoot,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    $cleanPids = @($Pids | Where-Object { $_ -gt 0 } | Sort-Object -Unique)
    if (-not $cleanPids.Count) { return }
    $privateDir = Get-GuardExitLogPath 'private' $RootPath
    if (-not (Test-Path -LiteralPath $privateDir)) { New-Item -ItemType Directory -Path $privateDir -Force | Out-Null }
    $path = Join-Path $privateDir 'claude-exit-suppress.json'
    $entries = [Collections.Generic.List[object]]::new()
    if (Test-Path -LiteralPath $path) {
        try {
            $old = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json
            foreach ($item in @($old)) {
                $exp = if ($item -and $item.PSObject.Properties['ExpiresUtc']) { ConvertTo-GuardUtcDateTime $item.ExpiresUtc } else { $null }
                if ($null -ne $exp -and $exp -gt $NowUtc) {
                    $entries.Add([ordered]@{
                        Pid = [int]$item.Pid; Category = [string]$item.Category; Trigger = [string]$item.Trigger
                        Reason = [string]$item.Reason; ExpiresUtc = $exp.ToString('o')
                    })
                }
            }
        } catch {}
    }
    $expires = $NowUtc.AddSeconds($script:SuppressTtlSeconds).ToString('o')
    foreach ($p in $cleanPids) {
        $entries.Add([ordered]@{
            Pid = $p; Category = $Category; Trigger = $Trigger
            Reason = (Protect-GuardExitLogText $Reason 240); ExpiresUtc = $expires
        })
    }
    $tmp = $path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($entries) -Depth 6), [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Test-GuardSuppressedExitPid {
    [CmdletBinding()]
    param(
        [int]$ProcessId,
        [string]$RootPath = $script:ExitLogRoot,
        [datetime]$NowUtc = [datetime]::UtcNow
    )
    if ($ProcessId -le 0) { return $false }
    $path = Get-GuardExitLogPath 'private\claude-exit-suppress.json' $RootPath
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    try {
        $items = @(Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json)
        foreach ($item in $items) {
            if (-not $item -or [int]$item.Pid -ne $ProcessId) { continue }
            $exp = if ($item.PSObject.Properties['ExpiresUtc']) { ConvertTo-GuardUtcDateTime $item.ExpiresUtc } else { $null }
            if ($null -ne $exp -and $exp -gt $NowUtc) {
                return $true
            }
        }
    } catch {}
    $false
}

function Read-GuardTextTail([string]$Path, [int]$MaxBytes = 65536) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return @() }
    try {
        $stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $len = $stream.Length
            $start = if ($len -gt $MaxBytes) { $len - $MaxBytes } else { 0 }
            $null = $stream.Seek($start, [IO.SeekOrigin]::Begin)
            $buf = New-Object byte[] ($len - $start)
            $read = $stream.Read($buf, 0, $buf.Length)
            $text = [Text.Encoding]::UTF8.GetString($buf, 0, $read)
            $lines = @($text -split "`r?`n")
            if ($start -gt 0 -and $lines.Count -gt 1) { $lines = @($lines[1..($lines.Count - 1)]) }
            return $lines
        } finally { $stream.Dispose() }
    } catch { return @() }
}

function Get-GuardDesktopExitEvidence {
    [CmdletBinding()]
    param(
        [datetime]$ExitTimeUtc = [datetime]::UtcNow,
        [string]$RootPath = $script:ExitLogRoot,
        [string]$ClaudeMainLogPath = (Join-Path $env:LOCALAPPDATA 'Claude\logs\main.log'),
        [string]$CrashpadDir = (Join-Path $env:APPDATA 'Claude\Crashpad\reports'),
        [switch]$SkipWindowsEventLog
    )
    $evidence = [ordered]@{
        CrashDumps        = @()
        WindowsEvents     = @()
        MainLogSignals    = @()
        NormalQuitSignal  = $false
        LastMemorySummary = $null
        StderrHint        = $null
        SupervisorStatus  = $null
        SupervisorReason  = $null
    }

    # 1. Crashpad dump files generated around exit time (+/- 90s)
    if (-not [string]::IsNullOrWhiteSpace($CrashpadDir) -and (Test-Path -LiteralPath $CrashpadDir)) {
        try {
            $dumps = @(Get-ChildItem -LiteralPath $CrashpadDir -File -Filter '*.dmp' -ErrorAction SilentlyContinue | Where-Object {
                [Math]::Abs(($_.LastWriteTimeUtc - $ExitTimeUtc).TotalSeconds) -le 90
            } | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 3)
            $evidence.CrashDumps = @($dumps | ForEach-Object { '{0} ({1} KB, {2})' -f $_.Name, [Math]::Round($_.Length / 1KB, 1), $_.LastWriteTime.ToString('HH:mm:ss') })
        } catch {}
    }

    # 2. Claude Desktop main.log tail signals (last 64 KB)
    $tailLines = @(Read-GuardTextTail $ClaudeMainLogPath 65536 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($tailLines.Count -gt 0) {
        $recent = @(if ($tailLines.Count -gt 100) { $tailLines[($tailLines.Count - 100)..($tailLines.Count - 1)] } else { $tailLines })
        $memLine = @($recent | Where-Object { $_ -match '\[process-memory\]' } | Select-Object -Last 1)
        if ($memLine.Count -gt 0) {
            $m = [regex]::Match([string]$memLine[0], 'tree_rss_sum=([^\s]+).*?sys_free=([^\s]+)')
            if ($m.Success) {
                $evidence.LastMemorySummary = ('Claude进程树内存={0}, 系统可用内存={1}' -f $m.Groups[1].Value, $m.Groups[2].Value)
            }
        }
        $last20 = @(if ($recent.Count -gt 20) { $recent[($recent.Count - 20)..($recent.Count - 1)] } else { $recent })
        foreach ($line in $last20) {
            if ($line -match '(?i)\b(before-quit|will-quit|window-all-closed|app\.quit|graceful shutdown|quitting app)\b') {
                $evidence.NormalQuitSignal = $true
            }
        }
        $crashSignals = @($recent | Where-Object {
            $_ -match '(?i)(render-process-gone|gpu-process-gone|child-process-gone|out of memory|\boom\b|fatal|unhandled|uncaught|segfault|SIGSEGV|SIGABRT|exitCode|crash|\[error\])' -and
            $_ -notmatch 'CliBinaryHash|Failed to toggle remote control|Git command failed'
        } | Select-Object -Last 4 | ForEach-Object { Protect-GuardExitLogText $_ 200 })
        $evidence.MainLogSignals = $crashSignals
    }

    # 3. Protected launcher stderr log hint (only if modified within 120s of exit)
    $stderrPath = Get-GuardExitLogPath 'private\desktop.stderr.log' $RootPath
    if (Test-Path -LiteralPath $stderrPath) {
        try {
            $fi = Get-Item -LiteralPath $stderrPath -ErrorAction Stop
            if ($fi.Length -gt 0 -and [Math]::Abs(($fi.LastWriteTimeUtc - $ExitTimeUtc).TotalSeconds) -le 120) {
                $firstErr = @(Read-GuardTextTail $stderrPath 4096 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 2)
                if ($firstErr.Count -gt 0) { $evidence.StderrHint = Protect-GuardExitLogText ($firstErr -join ' | ') 220 }
            }
        } catch {}
    }

    # 4. Recent supervisor health snapshot
    $healthPath = Get-GuardExitLogPath 'private\supervisor-health.json' $RootPath
    if (Test-Path -LiteralPath $healthPath) {
        try {
            $h = Get-Content -LiteralPath $healthPath -Raw -ErrorAction Stop | ConvertFrom-Json
            $evidence.SupervisorStatus = [string]$h.Status
            if ($h.PSObject.Properties['Reason'] -and -not [string]::IsNullOrWhiteSpace([string]$h.Reason)) {
                $evidence.SupervisorReason = Protect-GuardExitLogText ([string]$h.Reason) 180
            }
        } catch {}
    }

    # 5. Windows Application Event Log (1000 Application Error / 1001 WER) around exit time
    if (-not $SkipWindowsEventLog) {
        try {
            $winEvents = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000, 1001; StartTime = $ExitTimeUtc.ToLocalTime().AddSeconds(-120) } -MaxEvents 12 -ErrorAction SilentlyContinue | Where-Object {
                $_.Message -match '(?i)Claude\.exe|claude-code|RADAR_PRE_LEAK.*Claude'
            } | Select-Object -First 2)
            $formatted = [Collections.Generic.List[string]]::new()
            foreach ($ev in $winEvents) {
                $msgLines = @($ev.Message -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 5)
                $summary = Protect-GuardExitLogText ($msgLines -join ' ; ') 220
                $formatted.Add(('[EventId={0} {1}] {2}' -f $ev.Id, $ev.TimeCreated.ToString('HH:mm:ss'), $summary))
            }
            $evidence.WindowsEvents = @($formatted)
        } catch {}
    }

    [pscustomobject]$evidence
}

function Write-GuardExitEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GuardTerminated','NetworkRiskTerminated','LaunchFailed','Crash','ExternalTerminated','AbnormalExit','NormalExit')][string]$Category,
        [Parameter(Mandatory)][string]$Source,
        [string]$Trigger = '',
        [Parameter(Mandatory)][string]$Reason,
        [int]$ProcessId = 0,
        [int[]]$AffectedPids = @(),
        [string]$ProcessStartedUtc = '',
        [Nullable[int]]$ExitCode = $null,
        [Nullable[double]]$DurationSeconds = $null,
        $Evidence = $null,
        [switch]$RegisterSuppress,
        [string]$RootPath = $script:ExitLogRoot,
        [datetime]$OccurredAtUtc = [datetime]::UtcNow
    )
    $privateDir = Get-GuardExitLogPath 'private' $RootPath
    if (-not (Test-Path -LiteralPath $privateDir)) { New-Item -ItemType Directory -Path $privateDir -Force | Out-Null }

    $localTime = [datetimeoffset]::new($OccurredAtUtc, [TimeSpan]::Zero).ToLocalTime()
    $codeInfo = Resolve-GuardExitCodeInfo $ExitCode
    $isUnexpected = ($Category -ne 'NormalExit')
    $cleanReason = Protect-GuardExitLogText $Reason 360
    $catLabel = Get-GuardExitCategoryLabel $Category
    $pidsList = @(@($ProcessId) + @($AffectedPids) | Where-Object { $_ -gt 0 } | Sort-Object -Unique)

    $record = [ordered]@{
        SchemaVersion   = 1
        Time            = $OccurredAtUtc.ToString('o')
        LocalTime       = $localTime.ToString('yyyy-MM-dd HH:mm:ss zzz')
        Category        = $Category
        CategoryLabel   = $catLabel
        IsUnexpected    = $isUnexpected
        Source          = $Source
        Trigger         = $Trigger
        Pid             = if ($ProcessId -gt 0) { $ProcessId } elseif ($pidsList.Count -gt 0) { $pidsList[0] } else { $null }
        AffectedPids    = $pidsList
        ProcessStarted  = if ([string]::IsNullOrWhiteSpace($ProcessStartedUtc)) { $null } else { $ProcessStartedUtc }
        DurationSeconds = if ($null -ne $DurationSeconds) { [Math]::Round([double]$DurationSeconds, 1) } else { $null }
        ExitCode        = $codeInfo.ExitCode
        ExitCodeHex     = $codeInfo.Hex
        ExitCodeLabel   = $codeInfo.Label
        Reason          = $cleanReason
        Evidence        = $Evidence
    }

    $jsonlPath = Join-Path $privateDir 'claude-exit-events.jsonl'
    $textPath  = Join-Path $privateDir 'claude-exit.log'
    Invoke-GuardExitLogRotate $jsonlPath
    Invoke-GuardExitLogRotate $textPath

    $jsonLine = ($record | ConvertTo-Json -Depth 8 -Compress) + [Environment]::NewLine
    [IO.File]::AppendAllText($jsonlPath, $jsonLine, [Text.UTF8Encoding]::new($false))

    $pidText = if ($pidsList.Count -gt 0) { 'PID=' + ($pidsList -join ',') } else { 'PID=未知' }
    $durText = if ($null -ne $DurationSeconds) { '运行=' + (Format-GuardExitDuration $DurationSeconds) } else { $null }
    $codeText = if ($null -ne $codeInfo.Hex) { ('退出码={0}({1})' -f $codeInfo.ExitCode, $codeInfo.Hex) } else { $null }
    $triggerText = if (-not [string]::IsNullOrWhiteSpace($Trigger)) { '触发=' + $Trigger } else { $null }
    $metaParts = @($pidText, $durText, $codeText, $triggerText) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $evNotes = [Collections.Generic.List[string]]::new()
    if ($Evidence) {
        if ($Evidence.PSObject.Properties['CrashDumps'] -and @($Evidence.CrashDumps).Count -gt 0) { $evNotes.Add('崩溃转储: ' + (@($Evidence.CrashDumps) -join '; ')) }
        if ($Evidence.PSObject.Properties['WindowsEvents'] -and @($Evidence.WindowsEvents).Count -gt 0) { $evNotes.Add('系统事件: ' + (@($Evidence.WindowsEvents) -join ' || ')) }
        if ($Evidence.PSObject.Properties['LastMemorySummary'] -and -not [string]::IsNullOrWhiteSpace([string]$Evidence.LastMemorySummary)) { $evNotes.Add([string]$Evidence.LastMemorySummary) }
        if ($Evidence.PSObject.Properties['StderrHint'] -and -not [string]::IsNullOrWhiteSpace([string]$Evidence.StderrHint)) { $evNotes.Add('stderr: ' + [string]$Evidence.StderrHint) }
        if ($Evidence.PSObject.Properties['MainLogSignals'] -and @($Evidence.MainLogSignals).Count -gt 0) { $evNotes.Add('日志线索: ' + (@($Evidence.MainLogSignals) -join ' || ')) }
        if ($Evidence.PSObject.Properties['Detail'] -and -not [string]::IsNullOrWhiteSpace([string]$Evidence.Detail)) { $evNotes.Add('详情: ' + (Protect-GuardExitLogText ([string]$Evidence.Detail) 240)) }
    }
    $textLine = "[{0}] 【{1}】 {2} | 原因：{3}" -f $record.LocalTime, $catLabel, ($metaParts -join ' · '), $cleanReason
    if ($evNotes.Count -gt 0) { $textLine += "`r`n    证据：" + ($evNotes -join ' | ') }
    [IO.File]::AppendAllText($textPath, $textLine + "`r`n", [Text.UTF8Encoding]::new($false))

    if ($RegisterSuppress -and $pidsList.Count -gt 0) {
        Register-GuardSuppressedExitPids -Pids $pidsList -Category $Category -Trigger $Trigger -Reason $cleanReason -RootPath $RootPath -NowUtc $OccurredAtUtc
    }

    [pscustomobject]$record
}

function Write-GuardObservedDesktopExit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$ProcessId,
        [datetime]$StartedUtc,
        [datetime]$ExitTimeUtc = [datetime]::UtcNow,
        [Nullable[int]]$ExitCode = $null,
        [string]$RootPath = $script:ExitLogRoot,
        [string]$ClaudeMainLogPath = (Join-Path $env:LOCALAPPDATA 'Claude\logs\main.log'),
        [string]$CrashpadDir = (Join-Path $env:APPDATA 'Claude\Crashpad\reports'),
        [switch]$SkipWindowsEventLog
    )
    if (Test-GuardSuppressedExitPid -ProcessId $ProcessId -RootPath $RootPath -NowUtc $ExitTimeUtc) {
        return $null
    }

    $duration = if ($StartedUtc -gt [datetime]::MinValue) { [Math]::Max(0.0, ($ExitTimeUtc - $StartedUtc).TotalSeconds) } else { $null }
    $codeInfo = Resolve-GuardExitCodeInfo $ExitCode
    $ev = Get-GuardDesktopExitEvidence -ExitTimeUtc $ExitTimeUtc -RootPath $RootPath -ClaudeMainLogPath $ClaudeMainLogPath -CrashpadDir $CrashpadDir -SkipWindowsEventLog:$SkipWindowsEventLog

    $hasCrashDump = (@($ev.CrashDumps).Count -gt 0)
    $hasWinCrash = (@($ev.WindowsEvents).Count -gt 0)
    $hasFatalMainSignal = (@($ev.MainLogSignals | Where-Object { $_ -match '(?i)render-process-gone|gpu-process-gone|child-process-gone|out of memory|\boom\b|fatal|SIGSEGV|SIGABRT|crash' }).Count -gt 0)

    $category = 'AbnormalExit'
    $reasons = [Collections.Generic.List[string]]::new()

    if ($hasCrashDump -or $hasWinCrash -or $codeInfo.Kind -eq 'Crash' -or $hasFatalMainSignal) {
        $category = 'Crash'
        if ($codeInfo.Kind -eq 'Crash') { $reasons.Add($codeInfo.Label) }
        if ($hasCrashDump) { $reasons.Add('产生 Crashpad 崩溃转储') }
        if ($hasWinCrash) { $reasons.Add('Windows 系统事件记录到应用崩溃') }
        if ($hasFatalMainSignal) { $reasons.Add('Claude 日志出现进程崩溃/内存错误线索') }
        if ($ev.LastMemorySummary) { $reasons.Add($ev.LastMemorySummary) }
    } elseif ($codeInfo.Kind -eq 'Normal' -and -not $ev.StderrHint) {
        $category = 'NormalExit'
        if ($ev.NormalQuitSignal) { $reasons.Add('用户或客户端正常关闭（退出码 0，日志含正常退出记录）') }
        else { $reasons.Add('主进程以退出码 0 结束（未检测到崩溃转储或系统异常）') }
    } elseif ($codeInfo.Kind -eq 'External') {
        $category = 'ExternalTerminated'
        $reasons.Add($codeInfo.Label + '，非本保护守护主动停止，疑似被系统/任务管理器/其他安全软件结束')
        if ($ev.LastMemorySummary) { $reasons.Add($ev.LastMemorySummary) }
    } else {
        $category = 'AbnormalExit'
        if ($null -ne $ExitCode) { $reasons.Add($codeInfo.Label) }
        else { $reasons.Add('主进程意外结束（未能读取退出码，且无正常退出记录）') }
        if ($ev.StderrHint) { $reasons.Add('stderr 有错误输出') }
        if ($ev.LastMemorySummary) { $reasons.Add($ev.LastMemorySummary) }
        if ($ev.SupervisorStatus -and $ev.SupervisorStatus -notin @('Healthy', 'ProbeDegraded', 'Checking')) {
            $reasons.Add(('退出时守护状态为 {0}' -f $ev.SupervisorStatus))
        }
    }

    $reasonText = ($reasons -join '；')
    Write-GuardExitEvent `
        -Category $category `
        -Source 'SupervisorProcessWatcher' `
        -Trigger 'DesktopProcessExited' `
        -Reason $reasonText `
        -ProcessId $ProcessId `
        -ProcessStartedUtc $(if ($StartedUtc -gt [datetime]::MinValue) { $StartedUtc.ToUniversalTime().ToString('o') } else { '' }) `
        -ExitCode $ExitCode `
        -DurationSeconds $duration `
        -Evidence $ev `
        -RootPath $RootPath `
        -OccurredAtUtc $ExitTimeUtc
}

function Get-GuardExitEvents {
    [CmdletBinding()]
    param(
        [int]$Limit = 30,
        [switch]$CrashesOnly,
        [string]$RootPath = $script:ExitLogRoot
    )
    $privateDir = Get-GuardExitLogPath 'private' $RootPath
    $files = @(
        (Join-Path $privateDir 'claude-exit-events.jsonl.previous'),
        (Join-Path $privateDir 'claude-exit-events.jsonl')
    ) | Where-Object { Test-Path -LiteralPath $_ }

    $items = [Collections.Generic.List[object]]::new()
    foreach ($f in $files) {
        try {
            foreach ($line in (Get-Content -LiteralPath $f -ErrorAction Stop)) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try {
                    $obj = $line | ConvertFrom-Json
                    if ($CrashesOnly -and $obj.PSObject.Properties['IsUnexpected'] -and -not [bool]$obj.IsUnexpected) { continue }
                    $items.Add($obj)
                } catch {}
            }
        } catch {}
    }

    $arr = @($items)
    [Array]::Reverse($arr)
    if ($Limit -gt 0 -and $arr.Count -gt $Limit) {
        return @($arr[0..($Limit - 1)])
    }
    @($arr)
}

Export-ModuleMember -Function @(
    'Get-GuardExitLogPath',
    'Resolve-GuardExitCodeInfo',
    'Format-GuardExitDuration',
    'Get-GuardExitCategoryLabel',
    'Register-GuardSuppressedExitPids',
    'Test-GuardSuppressedExitPid',
    'Get-GuardDesktopExitEvidence',
    'Write-GuardExitEvent',
    'Write-GuardObservedDesktopExit',
    'Get-GuardExitEvents'
)
