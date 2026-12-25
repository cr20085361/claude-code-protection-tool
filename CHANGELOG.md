# 更新记录

当前版本 **v1.17.0 · 第 52 次源码迭代**。

## v1.17.0 (2026-12-25)

- 修复因 `v1.12.0` 注入 `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` 与 `DISABLE_TELEMETRY=1` 导致 Claude Code 跳过 GrowthBook 远程特性开关、会话开启远程控制（Remote Control）始终报 `"Remote Control initialization failed"` 的根因问题；启动环境改为清除这两个阻断变量，同时完整保留 `DISABLE_AUTOUPDATER=1`、`DISABLE_ERROR_REPORTING=1`、`CLAUDE_CONFIG_DIR`、固定代理、防火墙、WebRTC/DNS 及 `TZ`/`LANG` 围栏，不降级任何网络隔离。
- 新增 Claude 闪退与异常退出诊断日志能力（`ClaudeGuard-ExitLog.psm1`、`Get-ClaudeExitLog.ps1` 及 `Test-ClaudeExitLog.ps1`）：覆盖保护守护终止（含运行时违规连接明细）、动态网络风控终止、启动核验失败回滚，以及后台守护对 `Claude.exe` 主进程崩溃/闪退的实时追踪，自动归因退出时间、持续时长、Windows/V8 退出码、Crashpad `.dmp` 转储、Windows Application 事件日志（1000/1001）与 `main.log` 内存/错误线索，脱敏写入 `private/claude-exit.log` 与 `private/claude-exit-events.jsonl`。
- 安全入口在「设备自检」页与系统托盘右键菜单新增「闪退日志」查看器（适配逐显示器高分屏 DPI），支持仅看闪退与异常、刷新及一键打开日志文件。

## v1.16.1 (2026-12-22)

- 修复本机自定义或带常用解释器参数的本地预览服务（如 `python -I -B -X utf8 ...`、`uvicorn`/`fastapi`/`flask`/`next` 及启动后清理自身环境变量的本地隔离应用）被误判 `EnvironmentMismatch` 导致 Claude 突然被守护终止并进入安全暂停的根因问题。
- 同步修复原生 C# PEB 读取器与隔离 Python 读取器的 Python/Node 解释器参数跳过逻辑（拒绝 `-c`/`-e`/`--eval` 等内联代码执行），扩展常见独立开发服务识别，新增「环境变量清理子进程沿存活同账号受管父进程继承核验」以及本机 `private/approved-local-previews.json` 精确可执行文件+脚本路径显式核准（拒绝代理/隧道工具名、拒绝无脚本裸解释器、默认限定纯回环监听、仍全程审计干净代理/TLS 环境与所有出站 TCP 连接）。
- 在 `private/runtime-safety.json` 的 `PreviewServiceChecks` 中新增进程文件名（不含路径）并区分 `ProxyEnvConflict` 与 `EnvironmentMismatch`；安全入口在发生 `UnverifiedLocalPreview` 安全暂停时直接显示被拒绝的回环端点、进程名/PID 与具体原因（如提示继承了其他代理变量需用 `Start-ClaudeLocalPreview.ps1`）。

## v1.16.0 (2026-12-16)

- 用量改为默认静默采集，可在「同步与提醒」按组织关闭。只有点击「同步信息」才允许一次主动读取。等待可取消，60 秒后失效，未读全时保留原数据和采样时间。
- 修复同进程 TCP 回环通信、接收本机测试回调和网页热重载期间已有连接可能导致的安全停机。新增同一连接的双端身份核验，继续逐条检查其他连接。区分本机预览待核验、网络路径异常和固定出口不符。
- 「版本与更新」标签新增带版本提示的「新」标记，覆盖有效官方结果和已核验待装包，安装及过期状态分别处理。

## v1.15.0 (2026-12-15)

- 在 Claude Desktop 前台空闲时自动读取 5 小时、全模型每周和 Fable 每周三项额度、重置时间及套餐。支持读取进度条数值和独立套餐标签。
- 自动核对使用情况页的赠送卡、到期时间、付费余额和付费开关。仅检查重置按钮的状态，保留已使用和已删除记录。
- 独立显示额度完整度和最近完整采样时间。最小化和输入期间延后采集，按需重试，保留已打开的用户窗口。

## v1.14.1 (2026-12-15)

- 重排「用量与会话」首页，突出 5 小时剩余额度和重置倒计时。两项周额度并排展示，重置卡和主额度按相同顺序显示北京、美西时间。
- 统一用剩余比例绘制圆环和进度条，区分已用尽、尚未同步和等待重置后更新。合并相同的采样时间，完整来源保留在详情页。
- 将「用量详情」分为额度明细、用量趋势、会话与套餐，修复趋势图底部刻度裁切和未同步字段重复显示。

## v1.14.0 (2026-12-15)

- 增加「用量与会话」默认页，显示北京和美西时钟、三类额度、重置倒计时、增幅与已核准会话概况。维护流程仍进入版本页。
- 从本机采样与当前可见用量控件获取数据，区分直接读取、时间推算、历史、截图确认和手动记录。新增本地截图识别及核对流程。
- 增加赠送重置卡管理、卡片适用范围提示、分阶段托盘通知及跨重启去重。不同组织的记录分开保存。

## v1.13.2 (2026-12-12)

- 修复高分屏上入口按 96 DPI 绘制后再被系统放大造成的文字发虚。主窗口、登录对话框和网络设置对话框按显示器 DPI 排版，切换缩放时从原始坐标重新计算尺寸。
- 修正不同缩放的显示器间切换时出现的标签裁切和字体重绘异常。改善核验中主按钮文字和页脚说明的对比度，页头盾牌使用更高清的图标资源。小屏幕保留滚动访问。
- 增加原生 DPI 和多档缩放回归检查，覆盖三个标签页、按钮文字、布局边界及缩放往返。

## v1.13.1 (2026-12-12)

- 修复 GitHub 新克隆因缺少本机部署记录而无法生成 Windows 入口的问题。构建可独立完成，实际启动仍需通过本机核准。
- 构建时逐帧校验 EXE 内的盾牌图标。桌面快捷方式绑定本机入口的内嵌图标，窗口和托盘直接加载对应大小的资源。
- 支持只更新入口或只修复快捷方式。新增图标检查脚本和新电脑部署步骤。

## v1.13.0 (2026-12-12)

- 重新设计主窗口和多尺寸图标，按操作分为版本与更新、网络防护和设备自检。关闭窗口后驻留系统托盘，单击或重复启动恢复原窗口。右键退出会等待受保护的会话和进行中的操作，允许取消等待。退出入口保留独立守护。
- 启动前核对部署账号和 PowerShell 身份。启动、检查、登录时比对辅助程序清单，覆盖不全时提示维护。新版入口通过匿名管道传递登录链接，避免生成临时链接文件。
- 对已完成的部署先检查本机依赖、防护覆盖、恢复包和守护。核验通过时跳过重复迁移，保留按住 Shift 完整维护和中断恢复路径。
- 延后启动时的版本读取，合并连续设置修改，隐藏时暂停版本轮询，空闲时减少后台检查。清理前核对恢复包 SHA-256，跳过权限不同的重复文件，保留正在下载和可重试的包，处理超过 48 小时的孤立下载片段。
- 新增托盘、会话等待、缩放布局和清理回归。更新原生窗口验收脚本以验证同一进程恢复。

## v1.12.1 (2026-12-11)

修复 `v1.12.0` 启动 Claude Desktop 时因命令行参数命中官方防篡改黑名单导致“未能确认 Claude 使用专用连接”的根因问题：

- **移除被官方 Desktop 19.x 明确拒启的 `--host-resolver-rules` 开关**（`ClaudeGuard.psm1`）：官方 `app.asar` 启动阶段会检查 `remote-debugging-port`、`ignore-certificate-errors`、`host-resolver-rules` 等调试/网络覆写开关，命中即向 `stderr` 输出 `Claude: refusing to start — a debugging or network-override switch is present on the command line.` 并以退出码 `1` 秒退。移除该开关后完整保留 `--proxy-server`（HTTP 代理端远程 DNS 解析）、`--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--lang=en-US`、进程级 `TZ`/`LANG`/静默遥测、客户端内置 `dnsPrefetchingEnabled=false` 以及全包 39 条 Windows 防火墙非回环出站阻断（零安全降级）。
- **新增启动秒退即时快败与官方禁用开关防回归守卫**（`ClaudeGuard.psm1`、`Test-ClaudeFenceAndSpeed.ps1`）：`Assert-GuardDesktopNetwork` 检测到主进程已退出时不再盲等 45 秒超时，立即附带 `private/desktop.stderr.log` 真实首行原因返回；`Test-ClaudeFenceAndSpeed.ps1` 新增断言拒绝 `Start-GuardDesktop` 传入任何官方黑名单调试/网络覆写开关。

## v1.12.0 (2026-12-11)

围绕运行围栏、运行速度、磁盘占用与无感交互四项核心目标完成全面升级：

- **更周全的防中国区/代理特征运行围栏**（`ClaudeGuard.psm1`、`ClaudeGuard-Runtime.psm1`、`ClaudeGuard-Supervisor-v2.ps1`、`Update-ClaudeGuard.ps1`）：
  - 新增 `Get-GuardDesktopAuxiliaryExecutables` 与 `Get-GuardAuxiliaryPaths`，在迁移准备、防火墙安装/校验、运行时进程监控、保护性停止与旧版清理全链路纳入 MSIX 包内辅助联网程序（`cowork-svc.exe`、`github-mcp-server.exe`、`claude-ssh-broker.exe`、`claude-ssh-proxy.exe`、`chrome-native-host.exe` 等），消除辅助进程直连或回退共享代理盲区。
  - `Start-GuardDesktop` 新增 Chromium 隔离参数 `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1, EXCLUDE localhost` 与 `--lang=en-US`；`New-GuardDesktopEnvironment` 按核准出口国家自动映射并注入进程级 `TZ`（默认 `America/Los_Angeles`，不修改 Windows 全局时区）、`LANG=en_US.UTF-8` 及 `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`、`DISABLE_TELEMETRY=1`、`DISABLE_ERROR_REPORTING=1`。
  - `New-GuardXrayNodePool` 为专用代理入口启用 `sniffing (http/tls, routeOnly=true)`，`Assert-GuardXrayNodePool` 同步校验 `routeOnly` 约束并向后兼容旧配置。
- **核心巡检与清理百倍提速**（`ClaudeGuard.psm1`、`ClaudeGuard-Runtime.psm1`、`ClaudeGuard-Cleanup.psm1`）：
  - 新增原生 Win32 `iphlpapi.dll::GetExtendedTcpTable` 实现 `Get-GuardTcpConnections`（`< 2 ms`），替换生产路径下耗时 ~6.7s/次的 CIM `Get-NetTCPConnection`，并在 `Assert-GuardCore` 以 `.NET NetworkInterface`（`< 5 ms`）替代 `Get-NetAdapter` CIM（自动识别并完整兼容隔离测试 mock）。
  - `ClaudeGuard-Cleanup.psm1` 改用单次 `Get-NetFirewallApplicationFilter` `InstanceID` 哈希表批量索引，消除清理几十条规则时的逐条 CIM 管道开销。
- **深度磁盘空间瘦身**（`ClaudeGuard.psm1`、`ClaudeGuard-Cleanup.psm1`、`Update-ClaudeGuard.ps1`、`ClaudeGuard-Supervisor-v2.ps1`）：
  - 新增 `Resolve-GuardCodePayloadSource`（优先读 `.exe`，缺失时按需校验并临时解压 `.zst` 后自动清理），使清理模块可在 `.zst` 有效时安全移除 290 MB 常驻未压缩 `code-*.exe`。
  - 新增 `Copy-GuardCodePayloadDeduplicated` 与 `ClaudeGuard-Cleanup.psm1` 同卷 NTFS 硬链接去重，使三处完全相同且 ACL 一致的 `claude.exe` 共享同一物理文件（额外释放 ~580 MB）；同步回收过期 `candidate-v*` 候选目录并将守护事件日志轮转阈值收敛至 512 KB。
- **更少弹窗与多余点击**（`ClaudeGuard-UiBridge.ps1`、`ClaudeGuardLauncher.cs`）：
  - `Action=Start` 在风控评分超门限时先自动静默执行 `Invoke-NetworkEnvAutoFix` 并即时复测，自愈通过则直接启动 Claude 无需用户二次点击；「登录链接」按钮检测剪贴板已有官方 `claude.ai` / `console.anthropic.com` 链接时一步直达隔离专用浏览器，免除模态确认框。

## v1.11.0 (2026-12-11)

新增新版本部署验收通过后的自动旧版本全量清理能力，释放历史安装包与旧缓存占用的数 GB 磁盘空间，并清除历史废弃防火墙规则以避免版本混淆及拖慢防火墙扫描：

- **自动旧版本清理模块与独立入口**（`ClaudeGuard-Cleanup.psm1`、`Invoke-ClaudeGuardCleanup.ps1`）：在 `SafetyHold` 不存在且当前版本覆盖已核准的前提下，按五类边界安全清理：(1) 已安装或过期的 `private/desktop-package-*.msix`（保留仍在 `Downloading`/`Installing`/`PreparingProtection` 或目标版本高于当前已核准版本的 `Ready` 包）；(2) 旧版 `code-*.exe`、`code-*.zst` 与遗留 `official-code.exe`（保留当前已核准 `.exe` 载荷与 `.zst` 离线包）；(3) 三处本地 Code 缓存根目录下的旧版本目录及同版本旧哈希子目录（校验无重解析点、跳过运行中进程占用目录、保留根目录执行门禁 ACL）；(4) 管理员上下文下移除已不在磁盘存在的旧版 `ClaudeProGuard-v1` 孤立防火墙规则并同步精简 `private/firewall.json`（凡磁盘仍存在的程序规则与非本工具组规则绝不删除，零安全降级）；(5) 清理已过期的历史升级/维护/缓存修复临时碎片（严格保留活跃指针、最新已完成维护规范记录、配置与日志及 `.iteration-version.json` `local_evidence` 引用），并将结果写入 `evidence/old-version-cleanup.json`。
- **接入版本迁移完成收尾阶段**（`Update-ClaudeGuard.ps1`、`Test-ClaudeMaintenance.ps1`）：在 `AwaitSupervisorReady` 全部核验通过且非 `-ContinueDesktopUpdate`（安装前预维护）时自动执行 `CleanupOldVersions` 阶段并将 `ClaudeGuard-Cleanup.psm1` 纳入 `ScriptHashes` 审查清单；清理异常仅记录诊断不回滚已核验的新版防护。
- **全边界隔离回归测试**（`Test-ClaudeOldVersionCleanup.ps1`、`Test-ClaudeMaintenance.ps1`）：新增 19 项清理模块隔离回归（含 `SafetyHold` 拒绝、`-DryRun` 零变更、待装新版 MSIX 保护、非管理员平滑跳过防火墙、运行中旧进程保护、现存二进制规则零降级保留及 `local_evidence` 保护），并在维护回归中新增清理时机与安装前跳过断言（66 PS + 10 C#）。

## v1.10.4 (2026-12-11)

从根源修复新版 Claude Desktop（如 `19.9903.0.0`）升级及点击“维护版本”在 `InstallFirewall` 阶段反复报错 `The property 'Count' cannot be found on this object.` 并回滚进入 `SafetyHold` 的问题：

- **修复 `Install-GuardFirewall` 在 `Set-StrictMode -Version Latest` 下的条件表达式数组解包缺陷**（`ClaudeGuard.psm1`、`ClaudeCodeGate.psm1`、`Update-ClaudeGuard.ps1`）：`v1.10.3` 引入规则哈希表预索引后，`$existingList=if($existingByName.ContainsKey($name)){@($existingByName[$name])}else{@()}` 与 `$proxyList=...` 在遇到尚未建立防火墙规则的新版 Desktop 路径时，PowerShell 管道会将 `else { @() }` 空数组解包为 `AutomationNull`/`$null`（且单元素分支会解包为标量），紧接着访问 `.Count` 立即在 `StrictMode` 下抛出 `The property 'Count' cannot be found on this object.` 并触发回滚和 `SafetyHold`。修复后改为 `@(if(...){...})` 强包裹保证恒为数组，并同步加固 `Repair-GuardDesktopCodeCache`、`Assert-CodePrepared` 与 `Update-ClaudeGuard.ps1` 中同模式规则数组传递。
- **补齐 `Install-GuardFirewall` 批量新建与混合升级回归测试**（`Test-ClaudeFirewallBatch.ps1`）：此前防火墙批量测试仅覆盖 `Assert-GuardFirewall` 而未覆盖 `Install-GuardFirewall`；现新增 7 项隔离回归（全量新建规则、新版 Desktop 首次建规叠加既有路径单规则更新、重复直连/代理规则拦截、直连/代理规则组名冲突拦截、以及 `Assert-CodePrepared` 传入空规则数组不回退二次全量枚举），共 17 项均在 `Set-StrictMode -Version Latest` 下验证通过。

## v1.10.3 (2026-12-10)

修复 Desktop 升级后维护超时及维护恢复陷入永久 `Interrupted` 死锁的三项根因问题：

- **消除防火墙规则重复全量枚举导致的升级超时与守护巡检慢**（`ClaudeGuard.psm1`、`ClaudeCodeGate.psm1`、`Update-ClaudeGuard.ps1`、`Test-ClaudeFirewallBatch.ps1`）：Windows CIM `Get-NetFirewallRule -PolicyStore ActiveStore` 单次查询耗时 7–10 秒；旧实现中 `Install-GuardFirewall` 执行约 25 次独立查询（耗时 ~227 秒）、`Repair-GuardDesktopCodeCache` 执行 16 次独立查询（耗时 ~127 秒）、`Assert-GuardFirewall` 在验证完后又经 `Assert-CodePrepared` 重复查询 3 次（耗时 35–49 秒），导致 `AdministratorCacheCheck` 在剩余 159 秒预算内于 `VerifyFirewall` 阶段超时失败，并加重日常守护 `healthy-safety-check-stale` 抖动。修复后全部改为同一轮次单次实时 `ActiveStore` 枚举复用（保持全部安全与精确规则核验语义不变，不跳过任何目标规则或执行门禁），并新增非 `-DesktopOnly` 批量校验回归断言。
- **修复维护回滚非幂等导致的永久恢复死锁**（`ClaudeGuard-Lifecycle.ps1`、`Update-ClaudeGuard.ps1`、`Test-ClaudeMaintenance.ps1`）：旧版 `Restore-GuardCodeMigrationPermissions` 仅检查候选路径是否存在于当前 `deployment.json` 的 `CodePaths`；当 `deployment.json` 已恢复为旧基线（例如首次回滚完成后再次触发恢复，或在写新基线前中断）时必然抛出 `Maintenance rollback candidate ACL path is not approved.`，且 `Restore-GuardMaintenanceBackup` 在校验前已先禁用计划任务，导致守护停摆且每次点击“维护版本”均反复失败。修复后在暂停守护前先校验 `StageFile`/`StageHash` 与 `CandidateCodePaths` 的合法性及缓存根目录边界，使回滚完全幂等且校验失败时不再提前禁用守护任务。
- **消除安装后维护已回滚时的重复二次回滚与错误原因丢失**（`ClaudeGuard-DesktopUpdate.psm1`、`Test-ClaudeDesktopUpdate.ps1`）：当 `Update-ClaudeGuard.ps1 -Install` 在安装后维护阶段失败且自身已干净完成回滚（`Status=Failed`、`RollbackRestored=true`、`RecoveryRequired=false`）时，`Invoke-ClaudeDesktopUpdateMaintenance` 完整透传原始失败原因，`Invoke-ClaudeDesktopUpdateInstallation` 识别已完成回滚而不再重复调用 `Restore-GuardMaintenanceBackup`（此前二次调用命中非幂等异常并被空 `catch{}` 吞掉，强行把状态覆写为 `Interrupted / RecoveryRequired=true`），若确需回滚且失败则保留真实回滚异常诊断。

## v1.10.2 (2026-12-04)

修复单节点 Xray `observatory` 30 秒自黑洞与后台守护 `UpstreamUnavailable` 连续 2 次失败终止叠加导致正在工作的 Claude 突然退出的根因问题：

- **消除单核准节点 Xray `observatory + block` 30 秒自黑洞**（`ClaudeGuard.psm1`、`Test-ClaudeNodePool.ps1`）：旧版 `New-GuardXrayNodePool` 在仅配置 1 条核准节点（`node-0`）时仍挂载每 30 秒探测 `gstatic.com/generate_204` 的 `observatory` 与 `fallbackTag="block"` 负载均衡；单次探测瞬时抖动即导致 `node-0` 被整轮拉黑 30 秒（全部请求命中 `[local -> block]` 返回 `curl exit=35`）。修复后单节点配置直接闭环路由 `tcp,udp -> node-0`（仍阻断 `::/0`、绑定专用网卡且无任何 `freedom`/直连出站），`Assert-GuardXrayNodePool` 兼容旧单节点负载均衡配置并继续严格校验多节点池 `approved-nodes + block` 不变量（多节点 `probeInterval` 收敛至 `15s`）。
- **上游瞬时不可达不再误杀活跃 Claude 会话并吸收微抖动**（`ClaudeGuard-Supervisor-v2.ps1`、`ClaudeGuard.psm1`、`Test-ClaudeSupervisorDecisions.ps1`）：当 Windows 防火墙出站/共享代理阻断规则、固定代理策略、闭环代理配置与运行时安全检查均完整生效时，`UpstreamUnavailable` 不存在直连或 IP 泄露路径；移除 `UpstreamUnavailable` 下对活跃 Claude Desktop / 本地 Code 的强制终止（保持新建启动门禁阻断，并在第 3 次连续失败时自动刷新专用代理 `ProxyRefreshRequested`），同时消除退避等待期间 5 秒周期 `Checking <-> UpstreamUnavailable` 状态抖动与原因丢失；`Test-GuardEgress` 仅在双探针均网络失败时增加一次 1.5 秒复测（`Fixed egress mismatch` 仍零重试立即进入 `SafetyHold` 并终止受保护会话）。

## v1.10.1 (2026-12-03)

- **修复 Desktop 18.x 分块托管策略识别导致“安装并维护”不可用**（`Read-DesktopCodeManifest.cjs`、`Test-ClaudeDesktopCodeManifest.ps1`）：官方 Desktop `18.19841.1` 将 `flatKey:"disableAutoUpdates"` 架构定义从主构建块拆分至同目录 `managedConfigSchemas.js` 并通过 `require("./managedConfigSchemas.js")` 加载；旧读取器仅在主块内查找该字段，导致 `desktopUpdatePolicySupported` 与 `codeAutomaticUpdatesControlled` 均误判为 `false`，使已下载官方包在核验阶段失败并禁用“安装并维护”。修复后仅接受主块自身或其显式相对 `require("./<sibling>.js")` 加载的打包构建块，拒绝未引用块、unpacked 块与路径穿越；输出新增 `desktopUpdatePolicyChunk` 审计字段，保留既有 `[CCD-autoupdate]` 企业策略提前返回守卫及全部签名/哈希门禁。

## v1.10.0 (2026-11-24)

从源头修复高负载下 Python 环境探测超时误报、断网后客户端停留报错不保护性退出，以及已打开客户端时点击“维护版本”覆盖维护完成指针导致持续提示“防护维护未完成”的三项根因问题：

- **守护调度优先级提权与进程内原生 PEB 环境读取**（`ClaudeSupervisorHost.cs`、`ClaudeGuard-Lifecycle.ps1`、`ClaudeGuard.psm1`、`ClaudeGuard-Runtime.psm1`）：修复计划任务默认 `Priority=7`（`BelowNormal` CPU + `VeryLow` I/O + `Low` 内存页优先级）在本地子代理高负载时造成防火墙复核拉长与外部 `python.exe` 冷启动超时的问题；任务定义设为 `Priority=4`，宿主、守护 worker 与专用代理启动/领养时统一提升至 `Normal` CPU/I/O/Page 优先级；同账号管理员上下文同步纳入当前账号 `HKCU` 与 `LOCALAPPDATA` 下的 64 位 CPython 3 发现路径，并在部署哈希匹配时启用进程内原生 PEB 环境读取器（亚毫秒级零子进程开销，异常自动回退隔离 Python 读取器）。
- **断连连续 2 次探测失败保护性退出与安全暂停会话清理**（`ClaudeGuard-Supervisor-v2.ps1`、`ClaudeGuard-Health.ps1`、`ClaudeGuardLauncher.cs`）：移除 v1.9.3 在读证超时时自行关停专用代理却保留 Claude 运行的缺陷分支；运行期间首次出口探测失败且存在受保护会话时缩短至 10 秒快速复测（避免单次瞬时抖动误杀），连续第 2 次出口失败或专用代理退避/绑定网卡断开时立即终止运行中的 Claude Desktop 与本地 Code（记录 `ProtectedSessionStopped` 事件且不写 `safety-hold.json`，网络恢复后可直接重开），仅出口漂移或策略/规则异常才进入 `SafetyHold` 并同步终止受保护进程。
- **非 TUN 风险分实时联动与历史维护完成记录消解**（`ClaudeGuard-NetworkEnv.psm1`、`ClaudeGuard-UiBridge.ps1`、`ClaudeGuardLauncher.cs`）：动态风险评分直接联动 `deployment.json` 专用代理监听状态（`10818` 缺失立扣 `+50` 分，不再因共享 `10808` 存活而继续报 `11/100 (A)`）及 `supervisor-health.json` 出口异常（立扣 `+20` 分突破门限）；`ClaudeGuard-UiBridge.ps1` 将客户端运行预检移至创建维护记录之前，且 `HasVerifiedLaterMaintenance` 在最新维护仅因未改基线预检失败时回溯校验规范 `maintenance-operation-*.json` 完成记录，消除“防护维护未完成”误报。

## v1.9.3 (2026-11-24)

- 运行证据纯超时时暂停专用代理并保留 Desktop 和本地 Code。复查期间禁止从入口启动，守护重启后继续复查，直到取得当次运行证据，再恢复代理和出口检查。
- 按进程记录取证超时与其他读证失败。已确认的环境或网络违规、非超时的证据异常以及无法隔离的专用代理，继续执行原有安全处置。

## v1.9.2 (2026-11-24)

- **修复巡检误关停。** 运行巡检直接启动隔离的环境读取器。读取器先核验 64 位 CPython 3，再读取目标进程。读取失败时在同一证据预算内尝试备用解释器及限时重试，每个待核验进程仍需提供当次证据。
- **诊断与处置。** 本机日志记录实际读取的进程编号、候选序号、轮次、耗时和错误码。持续无法核验、运行环境不符或越界连接仍触发安全暂停。

## v1.9.1 (2026-11-24)

- **限时重试。** 64 位 CPython 3 探测最多两轮，共用 8 秒预算，并受调用方的剩余预算约束。首轮每个候选最多等待 1.5 秒，先检查备用解释器。首轮都未通过且预算有余时，短暂等待后重试一轮，第二轮每个候选最多等待 2.25 秒。
- **安全暂停。** 任一候选通过后，守护继续核验当次 Claude 和本地 Code 的运行环境。重试成功时，解释器探测失败不会触发关停。耗尽重试或预算后仍无法确认解释器可用时，执行原有的安全暂停。
- **失败诊断。** 本机 `private/supervisor-events.jsonl` 中的 `RuntimeReaderProbeFailed` 事件记录候选序号、轮次、耗时、失败类型（如启动失败、超时、非零退出），以及可用的进程退出码或系统错误码。`Recovered` 标明同一轮巡检是否找到了可运行的解释器。最近的探测失败也保存在 `private/runtime-safety.json` 的 `PythonProbeFailures` 字段。入口会提示探测失败及其对防护的影响。

## v1.9.0 (2026-11-23)

内置浏览器支持不同端口的离线开发服务，包括同时供手机访问的监听和独立的本机 API。守护核对 Windows 已建立连接的两端、接受方向、服务进程身份和出站路径。新增普通终端启动其他开发框架的专用环境入口。

## v1.8.0 (2026-11-15)

每轮从 ActiveStore 一次读取防护规则，逐条核对关联过滤器。下一轮安全检查按本轮开始时间调度，健康证据仍在完整核验成功后签发，有效期仍为 120 秒。网络风险评分显示采样的本地时间。

## v1.7.4 (2026-11-15)

修复正常缓存核验超过旧 90 秒等待及 120 秒计划任务上限时被误判超时的问题。管理员和桌面上下文均使用本次独立 worker，每轮最多 300 秒，统一受调用方 deadline 和 15 秒取消预算约束；安装阶段上限为 1200 秒，并为后续核验与失败恢复保留时间。保留全部签名、哈希、权限、双上下文和防火墙检查，新增阶段耗时、最终结果身份与时区校验、提前退出及取消证据；进度写入失败不能阻断实际回滚。只取消本次拥有的缓存任务或进程，保留共享代理运行。

首轮守护恢复另设最多 180 秒完整健康等待，随后仍执行原有代理和健康复核；末段预留 300 秒，避免缓存成功后被旧的 90 秒首次就绪等待提前回滚。后续维护已规范完成且当前版本、Code 和真实健康契约均匹配时，入口正确显示历史安装失败已由后续维护解决，保留原失败记录；健康或版本变化时撤销该完成提示。窗口错过新维护的运行阶段或仍记着旧维护编号时，也只在最新规范结果与当前健康核验通过后接续完成、恢复按钮，避免遗留“维护中”。

## v1.7.3 (2026-11-15)

修复安全入口的状态提示冲突：风险评分通过只表示评分门槛通过；防护暂停、维护进行或守护尚未就绪时，底部同步显示当前限制。暂停提示不再未经核验断言专用网络已关闭，并明确显示缓存修复超时。客户端已安装但后续防护维护失败时，引导点击“维护版本”，避免要求点击已禁用的同版本安装按钮。本轮仅更新入口显示与隔离回归，不执行真实维护，不更改代理、守护和部署核准状态。

## v1.7.2 (2026-11-14)

修复维护完成后客户端刚打开即被守护关闭的问题。启动、维护准备、守护和现场诊断统一发现并试运行本机 64 位 Python 3。入口核对本次客户端的进程身份和运行环境后才报告成功。持久化防护暂停显示具体原因和恢复操作，真实维护期间继续显示进度。重复打开入口会切回已有窗口。

## v1.7.1 (2026-11-14)

后台宿主升级现可通过 `Update-ClaudeSupervisorHost.ps1` 执行。脚本在旧部署健康时编译候选、备份 EXE 和部署清单、导出任务定义，在任务暂停期间检查静态配置，恢复后核对进程身份、策略、防火墙、受保护文件及两轮守护检查。失败自动回滚，意外中断可按事务 ID 接续恢复。

## v1.7.0 (2026-11-14)

针对启动前风险评分通过后、运行期间因共享代理掉线、系统代理/PAC 被劫持、CLI 代理环境变量被清空、浏览器防泄露策略被覆盖或网络切换导致非 TUN 风险分动态升高的场景，新增**运行期动态网络风险巡检、静默自愈与分级阻断**能力：

- **动态风险巡检与可修复项静默自愈**（`ClaudeGuard-NetworkEnv.psm1`、`Get-ClaudeNetworkEnv.ps1`、`ClaudeGuard-UiBridge.ps1`）：新增 `Save-NetworkEnvRuntimeBaseline`、`Repair-NetworkEnvSilentItems`、`Get-NetworkEnvActiveProtectedProcesses`、`Stop-NetworkEnvProtectedProcesses` 与 `Invoke-NetworkEnvRuntimeWatch`（持久化基线与漂移状态至 `private\network-env-runtime-state.json`）；巡检发现系统代理关闭/PAC 冲突、CLI 环境变量缺失或可写注册表下的 Chrome/Edge 防泄露策略丢失时，在不弹出 UAC 打断会话的前提下自动静默恢复并重算风险分。
- **分级运行期风控策略与 UI 实时联动**（`ClaudeGuardLauncher.cs` `v1.7.0` / `1.7.0.0`）：扩展 `network-env-config.json`（Schema v2）与主界面门禁卡片，新增运行期策略切换器（`动态:自愈+告警`、`动态:超限停Claude`、`动态:仅预警`、`动态:关闭`）与后台定时巡检器（默认 25s 周期，且在检测到 Claude 启动瞬间立即复核）；当静默自愈后风险分仍超出门限时，按所选策略实时高亮告警或立即终止受保护的 Claude / 本地 Code 进程以阻断暴露会话，并在网络优化弹窗新增「立即动态巡检」动作。

## v1.6.2 (2026-11-14)

修复点击「安装并维护」或「维护版本」暂停后台守护期间因 WMI 进程退出竞态报错 `找不到 `，以及桌面更新内嵌维护回滚时 `Set-CodeAccessOnlyAcl` 作用域缺失导致中断的问题：

- **守护进程退出 WMI 竞态收敛**（`ClaudeGuard-Lifecycle.ps1`、`Test-ClaudeLifecycle.ps1`）：`Get-GuardSupervisorProcessIdentities`、`Test-GuardSupervisorProcessIdentity` 与 `Stop-GuardSupervisorProcessIdentity` 在调用 `Invoke-CimMethod GetOwnerSid` 及读取 `StartTime` 时增加退出态复核与短暂退出等待（300ms），避免 `Stop-ScheduledTask` 终止 `ClaudeSupervisorHost.exe` 与作业树期间 WMI 对已退出进程抛出 `WBEM_E_NOT_FOUND`（中文系统报错 `找不到 `）。
- **维护回滚权限模块自举导入与恢复后包复用**（`ClaudeGuard-Lifecycle.ps1`、`Invoke-ClaudeDesktopUpdate.ps1`、`ClaudeGuard-DesktopUpdate.psm1`）：`Restore-GuardCodeMigrationPermissions` 在 `ClaudeGuard` 模块作用域内按需导入 `ClaudeCodeGate.psm1`，同时在 `Invoke-ClaudeDesktopUpdate.ps1` 顶层导入 `ClaudeCodeGate.psm1`，彻底消除「安装并维护」回滚时 `Set-CodeAccessOnlyAcl` 未识别异常；`New-ClaudeDesktopUpdateRequest` 允许 `MaintenanceRecovered` 状态的已核验官方安装包直接接续重试安装，无需重复下载。

## v1.6.1 (2026-11-14)

修复标准用户运行「一键防泄露修复」或「仅写浏览器策略」时因 Windows `HKCU\Software\Policies` 受系统 ACL 保护而报错 `Access denied` 的问题：

- **注册表可写性预检与 UAC 自动提权写入**（`ClaudeGuard-NetworkEnv.psm1`、`Set-ClaudeWebRtcPolicy.ps1`、`ClaudeGuard-UiBridge.ps1`）：新增 `Test-NetworkEnvPolicyRegistryWritable` 与 `Invoke-NetworkEnvElevatedBrowserPolicy`；检测到 `HKCU\Software\Policies` 无写权限时通过 Windows 原生 UAC 请求同账号管理员授权并按 `-TargetUserSid` 精确写入对应用户注册表配置，取消授权时给出清晰提示。
- **CLI 先行补齐与弹窗细节打磨**（`ClaudeGuardLauncher.cs` `v1.6.1` / `1.6.1.0`）：一键修复优先写入无需提权的 CLI 代理环境变量，将桥接等待超时提升至 120s 适配 UAC 交互，并加宽网络优化弹窗的检测 URL 输入框与明细说明列宽。

## v1.6.0 (2026-11-14)

在 `v1.5.0` 非 TUN 网络环境优化能力之上，新增**启动前网络环境风险评分门禁**并完成安全入口 UI 的**简约现代优雅重构**：

- **网络环境风险评分引擎与门禁配置**（`ClaudeGuard-NetworkEnv.psm1`、`Get-ClaudeNetworkEnv.ps1`）：新增 `Get-NetworkEnvRiskConfig` / `Set-NetworkEnvRiskConfig`（配置落盘于 `private\network-env-config.json`，默认启用门禁且门限 `MaxRiskScore = 20`）、`Get-NetworkEnvRiskScore`（`0–100` 分、`A+`/`A`/`B`/`C`/`D` 级，覆盖节点基准、本地代理端口、WebRTC/DoH 防泄露、SOCKS5 UDP、系统代理/PAC、出口连通性、时区指纹、IPv6 暴露与 CLI 代理变量）及 `Assert-NetworkEnvRiskGate`。
- **启动前门禁强制拦截**（`ClaudeGuard-UiBridge.ps1`、`Start-ClaudePro.ps1`）：在 `Start` 启动 Claude 前自动评分校验，超过设定门限立即阻止启动并返回具体扣分原因；新增 `NetworkEnvScore`、`NetworkEnvSetGate`、`NetworkEnvAutoFix` 桥接动作。
- **简约现代卡片式 UI 重构**（`ClaudeGuardLauncher.cs` `v1.6.0` / `1.6.0.0`）：引入 GDI+ 双缓冲圆角纯白卡片与动态状态顶条、扁平色彩按钮层级、右上角风险评分胶囊徽章，以及内嵌门限调节器、`一键防泄露修复`、`重测评分` 与重构后的分项评分优化弹窗，同时严格兼容既有高 DPI 与 UIA/反射测试契约。

## v1.5.0 (2026-11-14)

在保留现有核心安全模块哈希、后台守护及桌面/Code 防护边界不变的前提下，原生集成非 TUN 网络环境优化能力（新增独立模块 `ClaudeGuard-NetworkEnv.psm1` 及配套命令行与入口面板）：

- **基线诊断与 SOCKS5/UDP 实测探针**（`Get-ClaudeNetworkEnv.ps1`）：自动检查系统代理、本地常用代理端口（`10818`/`10808` 等）SOCKS5 握手与 `UDP ASSOCIATE` 支持状态、Chrome/Edge 防泄露策略、CLI 代理环境变量、本机时区与 IPv6 状态，并支持无账号出口与 Anthropic/OpenAI API TLS 握手探测。
- **浏览器防 WebRTC / DoH 泄露策略**（`Set-ClaudeWebRtcPolicy.ps1`）：写入当前用户级 Chrome/Edge 策略（`WebRtcIPHandling=disable_non_proxied_udp`、`DnsOverHttpsMode=off`、`BuiltInDnsClientEnabled=0`），启用前自动备份原配置至 `private\network-env-policy-backup.json`，支持一键无损还原。
- **安全隔离检测浏览器**（`Start-ClaudeSafeBrowser.ps1`）：使用显式 `socks5://` 远程 DNS 解析、`--disable-quic`、`--lang=en-US` 与独立 `browser-safe-profile/` 启动 Chrome/Edge；`Start-ClaudeLoginBrowser.ps1` 保持原安全契约并新增可选 `-UseSocks5` 与策略提醒。
- **独立 Agent CLI 代理适配**（`Set-ClaudeCliProxy.ps1`）：支持为 `claude` / `codex` 等独立终端 CLI 提供会话级拉起包装、PowerShell 环境片段导出及可回滚的用户级环境变量写入/清除。
- **入口 UI 集成与配置模板**：`ClaudeGuardLauncher.cs`（`v1.5.0` / `1.5.0.0`）新增「网络优化」交互面板；新增 `configs/vps_optimize.sh`、`xray_no_tun_template.json`、`mihomo_no_tun.yaml`、`singbox_no_tun.json` 与 `browser_isolation_guide.md`。

## v1.4.9 (2026-11-11)

合并 GitHub v1.4.8 的 Desktop 5.x 与哈希读取修复，保留本机生命周期夹具修复和独立迭代历史。上游迭代与本机编号独立，原始台账分别保存。

v1.3.4、v1.3.5、v1.4.0、v1.4.1 于 2026-10-31 按既有成功证据补登记；这些历史部署当时实际显示 v1.3.3。补登记保留完成时间、登记时间及证据哈希，不代表当时曾编译或发布这些追溯分配的版本。

## v1.4.8 (2026-11-11)

将 v1.4.6 哈希读取优化、v1.4.7 Desktop 5.x 更新兼容修复及相应隔离回归同步为公开源码存档。部署与脱敏副本分别登记精确指纹，保留此前 19 条迭代原文、首次公开快照和 Git 原始字节；本机 Python 路径改为公开默认值，配置、程序、下载包和原始证据不发布。补正首次初始化文档，说明已有的本机 bootstrap 配置要求。

本轮入口为 v1.4.8（1.4.8.0），仅换版入口以核验源码、实际程序与窗口一致。代理、防火墙、部署核准状态和守护身份保持；不执行客户端升级或生产故障注入。公开验证摘要见 `docs/ARCHIVE-CHECKS-2026-11-11.json`。

## v1.4.7 (2026-11-11)

修复 Desktop 5.1231.2 官方包因不再包含旧版“MSIX 安装禁用 Code 自动更新”标记而被兼容性检查拒绝的问题。读取器识别新版配套 Code 在 `disableAutoUpdates` 企业策略下提前返回的代码结构，区分旧版 MSIX 禁用、新版企业策略和未核验机制；下载、安装后维护及首次 Code 准备同步使用该契约。官方签名、包身份、校验值和实际托管策略仍须通过核验。

新增 70 项元数据和三个消费入口的隔离检查，覆盖新旧机制、压缩变量名及格式变化、缺失返回、反向策略、仅日志或离线标记、元数据来源及校验值等反例。实际包与配套 Code 缓存完成核验后恢复安装就绪状态；入口升级为 v1.4.7（1.4.7.0），保留当前客户端、代理及守护。实际客户端升级由用户退出会话后执行。

## v1.4.6 (2026-10-31)

修复大型 Desktop/Code 文件哈希读取过慢导致检查超过健康有效期及守护超时恢复的问题。每次仍完整计算 SHA-256，采用 1 MiB 顺序缓冲读取，不缓存历史哈希、不延长 120 秒健康期限；读取期间拒绝并发写入，异常仍拒绝通过。增加缓冲边界、文件变更、缺失及并发写入回归。

## v1.4.5 (2026-10-31)

补齐 GitHub 公开存档的版本校验：同一次新迭代分别记录部署源码和脱敏公开副本的完整指纹，保留既有历史和部署指纹。未登记脱敏、混合副本和任何后续源码改动仍拒绝；Git 保留原始字节，避免换行转换使检出后的指纹失效。新增五项相关反例，总计 27 项版本回归。

本轮不修改网络检查或代理逻辑；仅更新入口版本为 v1.4.5（1.4.5.0）。公开存档排除本机配置、程序、日志及原始截图，保留可审阅的源码、测试、版本台账与验证摘要。

## v1.4.4 (2026-10-31)

修复航图实时刷新时临时绑定端口被误认成对外监听，导致 Claude 被守护终止的问题。监听来源改为 Windows 原生 IPv4/IPv6 监听专表，保留真实非回环监听拒绝；网关工作进程的回环服务分别核验身份和安全环境。新增候选拒绝原因及监听证据，对跨快照的本地连接异常做一次有界复查，持续未知连接和共享代理仍拒绝。

增加原生 bind/listen IPv4/IPv6 对照、真实航图 HTTP/SSE 持续刷新及网关工作进程回归；保留既有外部直连、共享代理、身份、环境和证据超时限制。入口版本 v1.4.4 / 文件版本 1.4.4.0。现场验收结果见验证记录。

## v1.4.3 (2026-10-31)

修复 roadmap 等本地网页预览在临时父进程退出后，被守护误认未知网络路径并结束 Claude 的问题。仅对 Claude 实际连接、只监听回环地址的服务补充核验：原生进程映像、启动时间、同账号、专用配置与代理环境全部匹配才接纳；不按端口号直接放行。连接期间检查服务及存活子进程的出站，区分监听端点上的入站连接；继续拦截外部 IPv4/IPv6 直连、共享代理和未核验的本机服务。进程证据读取仍受总预算约束。

新增本地预览隔离回归与原生进程身份反例，保留既有守护决策和健康契约检查。入口版本统一为 v1.4.3 / 文件版本 1.4.3.0；现场部署、恢复及验收结果见验证记录。

## v1.4.2 (2026-10-31)

恢复 iteration-versioning 技能，并以项目 AGENTS.md 固化每次已验证实现迭代的版本收尾。新增版本一致性检查和构建前门槛，核对历史链、语义递增、唯一 ID、补登记证据、源码指纹、当前文档、界面常量、程序集元数据和实际 EXE；源码变化却未登记时拒绝构建。新增 22 项隔离回归。

入口版本统一为 v1.4.2 / 文件版本 1.4.2.0；本次仅替换入口，保留代理、守护及配置。候选及实际部署验收见验证记录，未创建 Git 标签或 Release。

## v1.4.1 (2026-10-31，补登记)

修复本机 TCP 枚举将正在接受连接的端点轮流报告为未知、Closed、FinWait1 等状态时，守护误认专用代理未启动并重复启动的问题。监听识别改为核对无远端端点及真实本机连接，再严格检查代理路径、完整配置参数和进程启动身份；枚举失败不作为可以启动新代理的依据。

陈旧进程记录可接管经核验的现有代理，新建进程只有启动核验通过后才提交记录；失败仅清理本次创建的进程，保留原记录。退避提示改为“启动重试过于频繁”。入口新增仅观察状态的 `--status` 启动参数，便于更新入口后显示真实状态而不自动启动 Desktop。

本机通过维护协议更换守护并恢复 Healthy，专用及共享代理 PID、启动时间、配置和防火墙文件保持不变。新增监听与跟踪隔离回归，并覆盖现有代理在历史重试退避期间的恢复；现场探测结果及验收边界见验证记录。

## v1.4.0 (2026-10-26，补登记)

专用代理增加 Xray VLESS Reality 节点池，兼容本机已配置的两条节点；按连通检测选择节点，出口须属于核准列表，全部不可用时使用拒绝出口。保留旧 sing-box 单节点部署兼容性，并使版本维护和回滚保留节点池边界。入口在已确认的失败退避期间及时返回，红色显示具体原因和重试时间。

修复入口仍按旧单出口判断而误报的问题：重新编译并部署包含节点池契约的入口，增加 `Test-ClaudeSupervisorHealth.ps1 -LauncherAssembly`，直接验证实际 EXE。另修复从大小写不同的路径启动时，更新包路径比较误判为无效的问题。本机窗口已确认绿色健康提示及 Claude 正常启动；现场证据与未执行边界见验证记录。

## v1.3.5 (2026-10-21，补登记)

统一 Code 缓存路径发现，覆盖 Desktop 3.x 的 `%LOCALAPPDATA%\Claude-Data\<package-family>\claude-code`，并保留两个旧缓存的门禁。准备、迁移、缓存修复和运行检测使用同一路径列表；迁移先安装防火墙，再对签名和哈希已核准的引擎设置执行许可，已存在但仍继承拒绝执行的载荷也会修复。新增路径保留权限回滚快照，启动前核对路径覆盖和执行权限。新增离线启动/拒绝执行回归。

190 项隔离检查和实际缓存引擎 warmup、运行隔离与代理连接验证通过；未宣称完整模型回复已验证。详见当天验证记录。

## v1.3.4 (2026-10-21，补登记)

修复后台守护将未建立的未知本机连接（`SynSent`）直接判为异常并结束 Claude 的问题。这类尝试保存在 `UnconfirmedLoopbackConnections`，继续观察；已建立的未知本机连接、外部直连及共享代理仍触发保护，共享代理即使有子进程监听也不能豁免。新增原始 `127.0.0.1:8771` 场景及新版通知不中断会话的隔离回归。

已在本机通过管理员授权应用，守护恢复 Healthy，专用代理身份和防护配置保持一致。真实新版查询返回 Available，运行中的 Claude 主进程保持原启动身份，未产生 SafetyStop；未升级 Claude。

## v1.3.3 (2026-10-20)

主窗口标题、页面右上角和维护窗口标题显示实际编译版本 v1.3.3；程序文件版本为 1.3.3.0，便于与 GitHub 标签及本机部署对应。

修复 Code 缓存目录缺失时更新前维护无法启动：已有官方压缩载荷时离线生成并核验维护候选，避免等待正需要修复的守护；暂停守护后重建缺失缓存和执行门禁，先收紧未核准旧引擎再完整验收。安全暂停后代理停止时仍可通过配置核验进入维护，安装前保持完整就绪检查；已有门禁异常、核心配置变化及路径重解析仍拒绝。维护 44 项 PowerShell + 10 项 C#、更新 94 项及缓存修复 5 项隔离回归通过。现场结果见验证记录。

现场接续测试另发现状态文件原子替换偶发 Windows 1175，使守护在健康确认后退出。将该错误纳入原有两秒有限重试，保留原状态与临时文件清理行为；不重试可能移动目标的 1176/1177。12 项状态文件测试和 22 项配对健康契约通过。

## v1.3.2 (2026-10-09)

将安装前必要的防护维护、MSIX 安装及安装后核验串联为一次“安装并维护”操作，统一管理员 worker 和操作身份。安装前维护成功不提前发布最终完成；维护失败、包/脚本变化或恢复失败时停止安装。已核验的失败包可直接发起恢复和安装。

修复退出 Claude 后入口仍显示“Claude 已打开”：每两秒按包内真实进程刷新按钮与旧成功提示，安装期间显示“更新进行中”。92 项更新、79 项原生窗口与实际进程、40 项维护 PowerShell + 10 项 C#、7 项维护窗口、11 项版本窗口及 22 项健康契约回归通过。已热更新本机入口并保留当前 Claude/Code 会话；合并安装前维护链仍为隔离验收，当前已无更高版本可进行完整 MSIX 复测。

## v1.3.1 (2026-10-09)

修复 Windows MSIX `0x80073D02` 安装失败：关闭目标 Claude 包后台活动，授权后再次检查客户端退出；只有旧程序身份、哈希和防护基线确认未变且恢复成功时，保留官方包开放安装重试。旧失败记录在新维护成功后重新核验复用，保留 Windows ActivityId 和完整错误供诊断。

67 项更新隔离回归、66 项窗口、37 项维护 PowerShell + 9 项 C#、28 项生命周期及 22 项健康契约通过；本机官方包和配套 Code 缓存重新核验通过。现场维护收到 Windows 管理员授权取消，真实更高版本安装及后续会话验收未执行。

## v1.3.0 (2026-10-08)

修复主按钮上沿遮挡，新增官方 Desktop 及配套 Code 下载核验、同账号安装与维护接续、关闭重开和异常恢复

## v1.2.0 (2026-10-08)

新增安装和实际运行版本显示、官方新版自动检查及手动查询；保持维护和守护安全门禁

## v1.1.2 (2026-10-08)

修复维护状态与结果反馈：操作关联、授权取消识别、持续观察、关闭重开接续、中断恢复及完成结果同步

## v1.1.1 (2026-10-07)

修复守护过期与恢复缺口：无控制台宿主、当次健康确认、持久退避及维护后的旧安全暂停记录识别，兼容维护回滚

## v1.1.0 (2026-10-02)

修复夜间更新导致的规则失效和真实桌面缓存门禁；新增受控版本维护、IPv4专用守护、有限恢复、运行环境检查及健康证据

## v1.0.1 (2026-10-01)

修复普通桌面入口缺失的固定代理策略和已核准Code缓存；安装在桌面用户上下文执行并回读
