# Claude Code Protection Tool

面向 **Windows x64、Claude Desktop 及其本地 Code 会话**的桌面安全入口。项目提供专用代理、防火墙与执行门禁核验、后台守护、版本显示，以及官方 Desktop 和配套 Code 的受控更新。

当前源码为 **v1.17.0 · 第 52 次源码迭代**。采用 [MIT 许可证](LICENSE)。本工具与 Anthropic 无隶属关系，不保证账号不受限制，也不改变服务的支持地区或使用政策。

入口窗口按所在显示器的缩放比例绘制文字和控件。使用高分屏时可保留 Windows 推荐的缩放设置。

### 用量与会话

首页先看 5 小时额度的剩余百分比、重置倒计时和北京、美西两地的重置时间。下方并排显示每周全部模型和 Fable 的剩余额度。圆环和进度条都表示剩余比例，虚线表示尚未取得用量。重置卡区域显示可用或待核实的张数，以及最近的到期时间。点击「用量详情」可查看已用和剩余比例、采样时间、来源、趋势及会话信息，也可手动补录。

- 默认静默同步。入口只读取本机采样与 Claude 已显示的用量控件，驻留托盘期间也不会自动展开面板。暂时读不到的字段保留上次采样及时间。可在「同步与提醒」关闭当前组织的静默同步，独立设置到期提醒。
- 需要完整数据时点击「同步信息」，在 60 秒内切回同一个 Claude 窗口，停止输入约 3 秒。入口会尝试展开一次套餐限额，并从官方用量页读取重置卡、余额及付费开关。再次点击可取消等待。已有弹窗、切换账号、窗口变更、超时或读取不完整不会引发后台反复弹窗。首页的「额度 3/3」表示三项比例和重置时间均已读到。
- 北京时间在前，美西时间在后。标有「预计」的重置时间来自不含时区或日期的窗口文字与启动时区记录。过期后等新数据确认。百分比缺失、未读到卡片或余额，均不代表为零。
- 近 1 小时和近 24 小时的增幅累计相邻采样中 5 小时已用比例的正增量，回落不计入增幅。跨越多个周期时总和可超过 100 个百分点。模型和活动信息来自已确认归属的本地 Code 会话。
- 「重置卡管理」支持登记、核实、标记已用、删除。重置卡独立于自然重置和付费用量余额。截图预填卡仅在客户端提供同类型、同到期时间且可用的官方记录时自动核实。已标记使用或删除的卡不会自动恢复。入口不会自动点击重置、购买或更改计费设置。
- 仅对已确认可用且有期限的卡片发出 24 小时、3 小时、30 分钟提醒。可在「同步与提醒」关闭托盘通知。休眠恢复只补发最紧迫的一档，退出入口后不提醒。具体适用范围与实际可用状态请以 Claude 的用量页为准。

### 查看新版

「版本与更新」旁的「新」表示有已确认的 Desktop 新版，悬停可查看版本。仅查看页面不会清除提示。安装时隐藏，完成后按实际安装版本重新判断。过期或失败的目录检查不会单独点亮标记，已核验的更新包仍会提示待安装。

### 从 GitHub 源码生成 Windows 入口

在目标电脑上使用当前桌面账号和 PowerShell 7.4+。将仓库放到计划长期使用的本地目录，在新克隆的仓库根目录运行以下命令。

```powershell
pwsh -NoProfile -File .\Build-ClaudeShortcut.ps1
pwsh -NoProfile -File .\Test-ClaudeIconDeployment.ps1
```

第一步编译入口和守护宿主，在系统桌面创建“Claude Pro（安全入口）”。第二步核对 EXE、桌面快捷方式、窗口与任务栏、托盘和恢复后的图标。检查时会短暂出现测试托盘图标。两步均不会启动 Claude 或初始化系统策略。首次使用还要按[部署说明](docs/DEPLOYMENT.md)核准本机环境。

从 v1.15.0 升级到 v1.16.0 时，运行模块也有变更。请先把新版放入独立目录核验，等 Claude、Code 和入口退出后再进行受控维护。备份原部署，确认守护进入维护状态后，配套更新运行模块和部署清单，恢复并核验守护与固定出口。请勿向正在运行的守护目录直接拉取或覆盖源码。仅更新入口时才使用 `Build-ClaudeShortcut.ps1 -LauncherOnly`，随后运行图标检查。仅修复本版本的快捷方式可用 `-ShortcutOnly`，无需退出入口。仅编译的 `-CompileOnly` 不创建快捷方式。

### 使用新版入口

- 在主窗口查看守护状态，按需切换“版本与更新”“网络防护”和“设备自检”。换电脑后请按[部署说明](docs/DEPLOYMENT.md)在该机初始化，再运行自检。
- 点击 × 隐藏到系统托盘。单击图标或再次双击快捷方式，即可恢复同一窗口。右键选择“退出入口”结束驻留。若 Claude、受保护的本地 Code 或维护操作仍在运行，入口会等待结束，右键可取消等待。独立后台守护继续运行。
- 点击“维护版本”先核对已完成的部署。各项检查通过时可省去安装和管理员授权。需要完整维护时，退出客户端后按住 Shift 点击“维护版本”。
- 入口在启动、检查和登录前核对 Desktop 辅助程序清单。托盘空闲时暂停版本轮询，受保护会话运行时保留巡检。

### 历史版本说明

v1.17.0 恢复本地会话远程控制（Remote Control）能力，并新增 Claude 闪退与异常退出诊断日志体系：(1) **恢复远程控制**：[`ClaudeGuard.psm1`](ClaudeGuard.psm1) 的 `New-GuardDesktopEnvironment` 移除对 `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` 与 `DISABLE_TELEMETRY` 的注入（并清除外部父进程可能带入的同名变量），消除 Claude Code 跳过远程特性开关（GrowthBook）导致会话开启 Remote Control 立即报 `"Remote Control initialization failed"` 的根因；仍完整保留 `DISABLE_AUTOUPDATER=1`、`DISABLE_ERROR_REPORTING=1`、`CLAUDE_CONFIG_DIR`、固定代理、全包防火墙、WebRTC/DNS 与 `TZ`/`LANG` 围栏，不降级任何网络隔离；(2) **闪退时间与原因诊断日志**：新增 `ClaudeGuard-ExitLog.psm1` 与 `Get-ClaudeExitLog.ps1`，在后台守护中持续追踪 `Claude.exe` 主进程退出状态，统一记录保护守护主动终止（含 `SafetyHold` / 运行时安全违规连接明细 / 网卡或代理异常）、动态网络风控终止、启动校验回滚失败，以及 Claude 自身崩溃/异常闪退的精确本地时间、持续时长、退出码（解析 `0xC0000005` / `0xE0000008` OOM / `0xC0000409` 等常见异常）、Crashpad 崩溃转储、Windows 应用程序事件日志（Event 1000/1001）与 `main.log` 内存/错误线索，分别写入可读的 `private/claude-exit.log` 与结构化 `private/claude-exit-events.jsonl`（自动脱敏与 512 KB 轮转）；安全入口在「设备自检」页与托盘右键菜单新增「闪退日志」窗口，支持按闪退过滤、刷新与一键打开日志文件。

v1.12.1 修复 `v1.12.0` 启动 Claude Desktop 时触发官方命令行防篡改拒启导致“未能确认 Claude 使用专用连接”的根因问题：官方 Desktop `19.x` 明确禁止 `--host-resolver-rules` 等调试/网络覆写开关（触发 `Claude: refusing to start — a debugging or network-override switch is present on the command line.` 并秒退）；移除 `--host-resolver-rules`（保留 `--proxy-server` 代理端解析、`--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--lang=en-US`、进程级 `TZ`/`LANG`/静默遥测与全包 39 条防火墙阻断，不降级任何网络隔离），同时在 `Assert-GuardDesktopNetwork` 增加主进程提前退出秒级快败与 `stderr` 诊断透传，并在 `Test-ClaudeFenceAndSpeed.ps1` 加入官方禁用开关防回归检查。

v1.12.0 围绕「更周全防检测围栏、更快速度、更小空间、更少弹窗」实施全面工程升级：(1) **运行围栏加固**：自动发现并把 MSIX 包内全部联网辅助程序（`cowork-svc.exe`、`github-mcp-server.exe`、`claude-ssh-broker.exe`、`claude-ssh-proxy.exe`、`chrome-native-host.exe` 等）纳入防火墙出站/共享代理阻断规则与运行时连接巡检；受保护 Desktop 启动注入 `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1, EXCLUDE localhost` 与 `--lang=en-US`，并按核准出口国家为进程树注入 `TZ`、`LANG=en_US.UTF-8` 及 `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` / `DISABLE_TELEMETRY=1` / `DISABLE_ERROR_REPORTING=1`（不改动 Windows 全局时区）；专用 Xray 入口启用 `sniffing (http/tls, routeOnly)`；(2) **核心巡检百倍提速**：使用原生 Win32 `iphlpapi.dll::GetExtendedTcpTable`（`< 2 ms`）替代耗时 `~6.7s` 的 `Get-NetTCPConnection`，使用 `.NET NetworkInterface`（`< 5 ms`）替代 `Get-NetAdapter` CIM，清理模块改用单轮 `Get-NetFirewallApplicationFilter` 哈希表批量索引，守护每轮 `Policy`/`Runtime` 从 `18–25s` 压缩至亚秒级；(3) **深度空间瘦身**：清理阶段保留 `.zst` 离线压缩包并移除 290 MB 常驻未压缩 `.exe`（缓存修复按需校验解压），三处同卷 `claude.exe` 缓存通过 NTFS 硬链接共享物理存储（再省 ~580 MB），并压缩日志轮转至 512 KB 与回收旧候选目录；(4) **无感交互**：启动前遇可修复网络风控扣分项自动静默自愈并复测通过即直接打开 Claude，「登录链接」检测剪贴板官方链接一步直达专用浏览器免二次确认框。

v1.11.0 新增新版本部署验收通过后的**自动旧版本全量清理**能力（`ClaudeGuard-Cleanup.psm1`、`Invoke-ClaudeGuardCleanup.ps1`、`Update-ClaudeGuard.ps1`）：当新版本 Desktop / 配套 Code 完成全部安全校验、守护恢复与双探针出口就绪（非安装前续跑且无 `SafetyHold`）后，自动清理已安装或过期的 `private/desktop-package-*.msix`、旧版 `code-*.exe/.zst` 离线载荷、三处本地 Code 缓存中的旧版本子目录（保持根目录执行门禁 ACL 与运行中进程保护）、目标文件已不存在的旧版 `ClaudeProGuard-v1` 孤立防火墙规则（并同步瘦身 `private/firewall.json`，现存文件规则绝不误删），以及已过期的历史升级/维护临时文件（严格保留当前已核准版本载荷、活跃更新/维护规范记录、最近一次已完成维护证据与 `.iteration-version.json` `local_evidence` 引用）；同步提供独立可预览的 `Invoke-ClaudeGuardCleanup.ps1`（支持 `-DryRun` / `-SkipFirewall`）随时释放空间并减少规则枚举开销。

v1.10.4 修复新版 Claude Desktop 首次升级或新增程序路径在 `InstallFirewall` 阶段因 PowerShell `StrictMode` 下 `if (...) { ... } else { @() }` 空数组/单元素解包导致 `The property 'Count' cannot be found on this object.` 持续失败并回滚安全暂停的根因问题：`ClaudeGuard.psm1` 的 `Install-GuardFirewall`（及 `Repair-GuardDesktopCodeCache`）、`ClaudeCodeGate.psm1` 的 `Assert-CodePrepared` 与 `Update-ClaudeGuard.ps1` 统一将条件数组结果包裹于 `@(...)` 或显式赋值，彻底消除新版本建规及单规则匹配下的 StrictMode 异常；`Test-ClaudeFirewallBatch.ps1` 新增 7 项 `Install-GuardFirewall`（含全量新建、新版 Desktop 混合升级、重复规则及组名冲突）与 `Assert-CodePrepared` 空规则批次回归用例。

v1.10.3 从根因修复升级与版本维护持续超时失败及回滚后永久中断死锁的三项连锁问题：`Install-GuardFirewall`、`Repair-GuardDesktopCodeCache`、`Assert-GuardFirewall` 与 `Assert-CodePrepared` 改为单轮 `ActiveStore` 批量实时枚举复用（消除每次升级与巡检重复 16–25 次全量扫描 Windows 防火墙存储造成的 226s/127s 超时与守护看门狗压力）；`Restore-GuardMaintenanceBackup` / `Restore-GuardCodeMigrationPermissions` 在暂停守护任务前即基于 `StageHash` 校验已审查候选路径并支持基线已恢复后的幂等重试（彻底消除 `Maintenance rollback candidate ACL path is not approved.` 恢复死锁）；`Invoke-ClaudeDesktopUpdateInstallation` 在安装后维护自身已完成回滚时不再重复触发二次回滚且完整保留原始维护失败原因。

v1.10.2 修复专用代理单节点 `observatory` 30 秒自黑洞与守护过激终止叠加导致工作中的 Claude 意外退出的问题：`New-GuardXrayNodePool` 在单核准节点部署下取消 `gstatic.com` `observatory + block` 30 秒黑洞窗口并直接闭环路由至 `node-0`（保留 IPv6 拒绝、专用网卡绑定且无直连出站），多节点池保持 `approved-nodes` 闭环负载均衡并将探测间隔收敛至 15 秒；`Test-GuardEgress` 仅在双探针均网络失败时增加一次 1.5 秒短复测（出口 IP 漂移仍零重试即刻阻断）；`ClaudeGuard-Supervisor-v2.ps1` 在本地防火墙、策略与运行安全均完整生效的前提下，不再因瞬时 `UpstreamUnavailable` 终止运行中的 Claude 会话，并在连续第 3 次失败时自动刷新专用代理，出口漂移/运行违规/策略篡改/未核准升级/网卡断开仍即时拦截终止。

v1.10.1 修复 Desktop 18.x（如 `18.19841.1`）将托管策略架构 `flatKey:"disableAutoUpdates"` 拆分至 `managedConfigSchemas.js` 后更新核验误报“尚未确认配套 Code 和 Desktop 的自动更新控制机制”导致“安装并维护”按钮禁用的问题：`Read-DesktopCodeManifest.cjs` 现同步核验主 chunk 通过相对 `require("./...")` 显式加载的同目录构建 chunk（优先检查 `managedConfigSchemas.js`），拒绝未引用、unpacked 或路径穿越文件，同时保持原有企业策略拦截守卫与签名/校验门禁不降级。

v1.10.0 从根因修复守护低优先级饥饿、同账号管理员 Python 发现盲区、断连未保护性退出及历史维护提示误报：守护宿主、工作进程与专用代理统一运行于 Normal 调度优先级并支持进程内原生 PEB 环境读取；固定节点连续 2 次探测不可达或专用代理/网卡异常时立即保护性终止 Claude 与本地 Code（不写安全暂停锁，恢复后可直接重开），仅出口漂移或规则篡改进入安全暂停。

本机测试可以使用动态端口。守护按进程和 TCP 两端的归属核验同进程回环通信及本机回调。热重载先关闭监听时，已核验且连接身份未变的 WebSocket 等存量连接可在短时间内结束。未核准服务、共享代理和外部直连仍会触发保护。

让 Claude 启动项目的开发服务，然后在 Claude 内置浏览器打开它给出的回环地址，例如 `http://127.0.0.1:5173/?page=buy`。端口和页面路径由项目决定。服务可同时监听局域网供手机测试，Claude 使用回环地址；守护同时核验页面连接到的本机 API、进程身份和实际出站连接。

从普通终端独立启动且未配置其他代理变量的 Vite、Next.js、Webpack Dev Server、Astro、Nuxt、`http-server`/`serve`/`live-server`、Python `-m http.server`、`manage.py runserver`、Uvicorn、FastAPI、Flask、Streamlit、Hypercorn 与 Waitress 均支持本机预览（完整兼容 Python `-I/-B/-X` 及 Node 安全运行参数）。其他自定义开发脚本或终端已有自定义代理时，可在项目目录通过 `Start-ClaudeLocalPreview.ps1` 运行原开发命令（支持清理自身环境变量的隔离型子进程沿存活同账号父进程继承核验），或在本机 `private/approved-local-previews.json` 中按精确可执行文件与脚本路径显式登记（仅限本机，仍全程审计进程身份、干净代理/TLS 环境与实况出站）。例如，在 PowerShell 7 中将 `$GuardRoot` 设为 ClaudeGuard 的安装目录，然后执行 `& "$GuardRoot\Start-ClaudeLocalPreview.ps1" -FilePath npm.cmd -ArgumentList @('run','dev')`。该命令为本次服务及其子进程设置专用环境。

现有部署升级后台宿主时，在同账号管理员 PowerShell 运行 `./Update-ClaudeSupervisorHost.ps1`。它保存旧宿主、部署和任务备份，在新守护完成连续两轮检查后返回结果。预检及中断恢复见 [部署说明](docs/DEPLOYMENT.md#升级已部署的后台宿主)。

## 能力

- 启动前核对当前安装版本、签名、程序哈希、代理策略、防火墙及当次守护就绪状态。
- 为 Desktop 和其指定版本的本地 Code 使用独立配置与专用代理；检测异常时暂停受保护启动，保留可核查的原因。
- 独立后台宿主托管守护，提供有限恢复、异常退避、固定出口检查及日志脱敏。关闭入口不等于退出 Desktop/Code。
- 支持经核准的 Xray VLESS Reality 节点池，按连接检测选择可用节点，并核对出口白名单；保留旧 sing-box 单节点配置兼容性。节点须单独导入并核验，不会自动信任共享代理中的所有节点。
- 显示已安装 Desktop、该包配套 Code、已核准 Code，以及实际观察到的本地 Code 运行版本。
- 查询官方 Windows x64 MSIX 当前发布，下载并核验官方包及配套 Code；更高版本才允许安装，安装后接续防护迁移和守护核验。
- 保存维护操作身份和最终结果，支持入口关闭重开接续，区分等待、明确授权取消、中断、失败和完成。
- v1.5.0 集成非 TUN 网络环境优化能力：提供本地代理 SOCKS5 / UDP Associate 探测、Chrome/Edge 用户级防 WebRTC UDP 与 DoH 泄露策略（可备份还原）、显式 `socks5://` 英文隔离检测浏览器、面向 `claude` / `codex` 等独立终端 CLI 的代理环境变量注入与连通性自检，以及入口「网络优化」交互面板。
- v1.6.0 新增启动前网络环境风险评分与门禁拦截，并采用简约现代卡片式重构安全入口 UI：内置 `0–100` 风险评分模型（`A+`–`D` 级）与可配置门限（默认 `≤ 20`），高于门限时在启动 Claude 前拦截并引导一键防泄露修复；入口与网络优化弹窗支持风险分实时刷新、门限开关/数值调节及扣分明细可视化，同时保留全部守护、更新与无障碍契约。
- v1.7.0 新增运行期动态网络风险巡检、静默自愈与分级阻断能力：针对启动 Claude 后共享代理掉线、系统代理/PAC 被第三方工具改写、CLI 代理环境变量丢失、浏览器防泄露策略被清除或网络切换导致风险分动态升高等场景，内置后台周期巡检（默认 25s）、可修复项静默自愈（自动重绑系统代理/PAC、恢复 CLI 环境变量与可写浏览器策略）以及四种运行期风控模式（`动态:自愈+告警`、`动态:超限停Claude`、`动态:仅预警`、`动态:关闭`）。

v1.3.2 将必要的安装前维护、官方包安装和安装后防护核验接入同一次“安装并维护”操作，无需先手动维护再回来安装；健康状态下直接安装。入口按实际进程刷新“Claude 已打开 / 打开 Claude”，安装期间显示“更新进行中”。资源占用失败仍保留已核验包供重试。

这里管理的是 **Desktop 内嵌元数据指定版本的本地 Code**。独立 CLI、SSH、WSL、云端会话及其他设备不属于当前观察和保护范围。

## 仓库边界

这是经过公开边界整理的源码仓库。账号凭据、节点配置、浏览器数据、部署状态、安装包、编译程序和原始验收记录均在本机保留，不随 GitHub 源码同步发布。

`ClaudeGuard.psm1` 初始化从本机 `private/bootstrap-local.json` 读取 `SourceConfig`、`CorePath`、`ExpectedIp` 和 `GuiConfig`。该文件由部署者单独准备。安全入口从 Windows 的 PythonCore 安装登记和当前普通用户的标准安装目录识别 64 位 CPython 3。启动和维护前会验证解释器可运行，启动后会核验本次客户端进程的实际运行环境。[PUBLICATION.json](PUBLICATION.json) 保留首次公开快照，历史测试见[验证记录](docs/VALIDATION.md)。

本仓库目前提供源码及开发者说明，**不是已经验收的通用一键安装包**。首次在其他机器部署，需要审查初始化参数、现有代理/策略、Code 缓存和防火墙，按 [部署说明](docs/DEPLOYMENT.md) 分阶段验收。不要把另一台机器的 `private` 目录复制过来使用。

## 环境与源码检查

需要 Windows x64、PowerShell 7.4 或更新版本、Node.js、Windows 64 位 CPython 3，以及 Windows 自带 .NET Framework C# 编译器。正式部署还需要官方 Claude Desktop、经本机核验的代理程序和同账号管理员授权。

克隆仓库后，在 PowerShell 7 中运行只使用隔离夹具的检查：

```powershell
git clone https://github.com/cr20085361/claude-code-protection-tool.git
Set-Location claude-code-protection-tool
New-Item -ItemType Directory -Path evidence,private -Force | Out-Null
pwsh -NoProfile -File .\Test-ClaudeDesktopCodeManifest.ps1
pwsh -NoProfile -File .\Test-ClaudeDesktopUpdate.ps1
pwsh -NoProfile -File .\Test-ClaudeMaintenance.ps1
pwsh -NoProfile -File .\Test-ClaudeSupervisorHealth.ps1
pwsh -NoProfile -File .\Test-ClaudeLifecycle.ps1
pwsh -NoProfile -File .\Test-ClaudeSupervisorHostUpgrade.ps1
pwsh -NoProfile -File .\Test-ClaudeVersionInfo.ps1
pwsh -NoProfile -File .\Test-ClaudeNodePool.ps1
pwsh -NoProfile -File .\Test-ClaudeProxyTracking.ps1
pwsh -NoProfile -File .\Test-ClaudeFirewallBatch.ps1
pwsh -NoProfile -File .\Test-ClaudeOldVersionCleanup.ps1
pwsh -NoProfile -File .\Test-ClaudeFenceAndSpeed.ps1
pwsh -NoProfile -File .\Test-ClaudeIterationVersionFixtures.ps1
pwsh -NoProfile -File .\Test-ClaudeNetworkEnv.ps1
pwsh -NoProfile -File .\Test-ClaudeIterationVersion.ps1
```

上述检查运行临时夹具和编译测试程序，不执行真实 MSIX 安装或生产防火墙迁移。原生窗口夹具和真实桌面、网络、管理员测试另见 [验证记录与边界](docs/VALIDATION.md)。其他 `Test-*Native*`、恢复和故障注入脚本可能操作已部署的专用组件，不应批量运行全部测试脚本。

迭代收尾规则见 [AGENTS.md](AGENTS.md)。构建前会检查版本台账、源码指纹、当前文档和界面常量；部署后还需以 `Test-ClaudeIterationVersion.ps1 -LauncherAssembly <实际 EXE>` 核对交付产物。历史补登记明确区分追溯版本和当时实际 EXE 版本。

## 主要模块

| 模块 | 职责 |
|---|---|
| `ClaudeDashboard.cs`、`ClaudeUsage.cs` | 用量首页、双时区重置时间、趋势和赠送重置卡 |
| `ClaudeUsageReader.cs`、`ClaudeUsageAutomation.cs` | 静默读取本机及可见额度，按用户请求核对卡片与付费状态 |
| `ClaudeGuardLauncher.cs`、`ClaudeGuard-UiBridge.ps1` | Windows Forms 入口、启动与检查、维护进度、网络优化面板 |
| `ClaudeGuard-NetworkEnv.psm1`、`Get-ClaudeNetworkEnv.ps1`、`Set-ClaudeWebRtcPolicy.ps1`、`Start-ClaudeSafeBrowser.ps1`、`Set-ClaudeCliProxy.ps1` | 非 TUN 网络环境基线诊断、SOCKS5/UDP 探测、浏览器防泄露策略、安全隔离浏览器与 CLI 代理适配 |
| `ClaudeGuard.psm1`、`ClaudeCodeGate.psm1` | 部署状态、代理策略、防火墙和 Code 执行门禁 |
| `ClaudeGuard-Lifecycle.ps1`、`ClaudeGuard-Health.ps1` | 操作关联、任务生命周期及当次守护就绪契约 |
| `ClaudeSupervisorHost.cs`、`ClaudeGuard-Supervisor-v2.ps1` | 独立宿主、守护、有限恢复及持久退避 |
| `ClaudeGuard-Runtime.psm1`、`Read-ClaudeProcessEnvironment.py` | 受保护进程身份、环境比较及连接核验 |
| `ClaudeGuard-VersionInfo.psm1`、`Get-ClaudeVersionInfo.ps1` | 安装和运行版本观察、官方发布查询 |
| `ClaudeGuard-DesktopUpdate.psm1`、`Invoke-ClaudeDesktopUpdate.ps1` | 官方包和配套 Code 下载核验、安装及维护接续 |
| `Update-ClaudeGuard.ps1`、`Repair-ClaudeCodeContext-Admin.ps1`、`ClaudeGuard-CacheRepair.psm1` | 版本防护迁移、双上下文缓存检查、有限预算与阶段证据、备份及回滚恢复 |
| `ClaudeGuard-Cleanup.psm1`、`Invoke-ClaudeGuardCleanup.ps1` | 新版本部署验收通过后的旧包/旧载荷/旧缓存/孤立防火墙规则自动清理与三缓存 NTFS 硬链接去重 |
| `ClaudeGuard-ExitLog.psm1`、`Get-ClaudeExitLog.ps1` | Claude 闪退/崩溃/保护终止的时间与多源原因归因日志及命令行查询工具 |
| `Read-DesktopCodeManifest.cjs`、`Expand-VerifiedCode.cjs` | 读取官方包内元数据、验证并解压配套 Code |

入口与后台宿主的 Windows x64 离线程序包及 SHA256 校验文件见 [GitHub Releases](https://github.com/cr20085361/claude-code-protection-tool/releases)。安装文件后，按[部署说明](docs/DEPLOYMENT.md)完成当前机器的防护配置和验收。版本沿革见 [CHANGELOG.md](CHANGELOG.md) 和 [.iteration-version.json](.iteration-version.json)。[PUBLICATION.json](PUBLICATION.json) 保留首次 v1.3.0 公开同步的历史校验值。

## 反馈与贡献

提交问题时请说明 Windows、Desktop/Code 和工具版本、操作步骤及脱敏后的状态提示。不要上传 `private`、浏览器用户目录、OAuth 链接、验证码、原始进程环境、节点订阅或含账号信息的日志。

修改核心安全门禁、生命周期、更新或回滚逻辑时，请提供对应隔离回归；真实桌面和跨机器结果分别报告，未运行的项目保留 `NOT_RUN`。

公开存档与本机部署源码各有精确指纹，登记在同一次迭代的 `public_source_fingerprint` 和 `source_fingerprint`。版本检查会报告匹配的副本；两种副本的未登记改动或混用均不通过。`.gitattributes` 保留原始字节。公开副本不含本机原始证据，`-VerifyLocalEvidence` 仅供持有这些本机材料的部署使用。

## 架构与运行流程

```mermaid
flowchart LR
  A["ClaudeGuard v1.17.0 安全入口"] --> B["健康与生命周期契约"]
  A --> U["用量与会话首页"]
  L["本机用量历史与会话摘要"] --> U
  N["Claude Desktop 额度面板和使用情况页"] --> R["读取进度条、重置时间与赠送卡"]
  R --> U
  U --> Z["北京与美西时间、用量趋势及到期提醒"]
  A --> T["系统托盘与单实例窗口"]
  A --> M["按显示器 DPI 绘制文字、控件和窗口边框"]
  A --> V["版本与更新、网络防护、设备自检"]
  V --> P["本机依赖、程序清单与防火墙覆盖核验"]
  B --> C["后台宿主与守护 (Win32 TCP / .NET NIC)"]
  C --> D["专用 Xray 代理 (routeOnly 嗅探 / 固定出口)"]
  C --> E["防火墙覆盖 Desktop、已核准的辅助程序和本地 Code"]
  A --> F["官方更新、缓存维护与自动旧版清理"]
  F --> H["空间瘦身 (.zst 单存 + NTFS 硬链接)"]
  C --> G["本机预览服务与独立 API"]
```

```mermaid
flowchart TD
  A["打开安全入口"] --> S{"已有入口进程"}
  S -->|"有"| R["恢复原窗口"]
  S -->|"无"| B["核对本机部署、辅助程序清单和当次守护"]
  R -->|"点击打开 Claude"| B
  B --> C{"风控与守护检查"}
  C -->|"可修复风控超限"| K["静默自动防泄露修复并即时复测"]
  K -->|"复测通过"| D["注入 TZ/LANG/WebRTC/DNS 围栏并启动"]
  K -->|"仍超限"| E["显示原因与恢复操作"]
  C -->|"直接通过"| D
  C -->|"待核验或失败"| E
  D --> F["周期安全检查与双站出口核验"]
  D --> Q{"静默同步已开启"}
  Q -->|"是"| Q1["读取本机采样和已显示的用量，保持面板原状"]
  Q -->|"否"| Q2["保留上次数据与采样时间"]
  Q1 --> Q4["显示用量与采样时间"]
  Q2 --> Q4
  D -->|"点击同步信息"| Q5{"60 秒内同一账号和窗口回到前台且空闲"}
  Q5 -->|"满足"| Q3["尝试展开一次，核对额度、重置时间和重置卡"]
  Q5 -->|"取消、超时或切换窗口"| Q2
  Q3 --> Q4
  D --> G["核对主进程、辅助程序与本机预览连接"]
  G --> F
  F --> H{"本轮核验结果"}
  H -->|"通过"| F
  H -->|"上游瞬时不可达"| J["保留活跃会话并阻断新建启动，连续 3 次自动刷新代理"]
  J --> F
  H -->|"网卡断开、代理退避或未核准升级"| I["保护性退出 Claude、辅助程序与 Code"]
  H -->|"出口漂移、环境违规或规则篡改"| E
  T["关闭窗口"] --> U["隐藏到托盘"]
  U -->|"单击图标"| R
  U -->|"右键退出入口"| W{"受保护会话或操作仍在运行"}
  W -->|"是"| X["等待结束，或在托盘取消等待"]
  X -->|"继续等待"| W
  X -->|"取消等待"| U
  W -->|"否"| Y["结束入口，保留独立后台守护"]
```

```mermaid
flowchart LR
  A["v1.8.0 缓存维护修复与评分时间"] --> B["v1.9.0 动态端口与本机预览"]
  B --> C["v1.10.0 Normal 调度与原生 PEB 读取"]
  C --> D["v1.10.1 Desktop 18.x 分块策略兼容"]
  D --> E["v1.10.2 消除单节点自黑洞"]
  E --> F["v1.10.3 防火墙批量枚举与幂等回滚"]
  F --> G["v1.10.4 修复新版建规 StrictMode 解包缺陷"]
  G --> H["v1.11.0 部署后自动全量清理旧版本"]
  H --> I["v1.12.0 全包辅助围栏、百倍提速与硬链接瘦身"]
  I --> J["v1.12.1 移除官方拒启开关并增加启动秒退快败诊断"]
  J --> K["v1.13.0 托盘驻留、设备自检和维护预检"]
  K --> L["v1.13.1 从源码构建和核验 Windows 图标"]
  L --> M["v1.13.2 高分屏文字清晰度与跨屏重绘修复"]
  M --> N["v1.14.0 用量与会话首页、双时区和重置卡"]
  N --> O["v1.14.1 突出剩余额度、倒计时和趋势"]
  O --> P["v1.15.0 空闲时自动读取额度与重置卡"]
  P --> Q["v1.16.0 静默用量、新版提示和本机测试连接核验"]
  Q --> R["v1.16.1 本机预览参数解析、多框架/隔离脚本核验与拒绝明细诊断"]
  R --> S["v1.17.0 恢复远程控制与 Claude 闪退时间/原因诊断日志"]
```
