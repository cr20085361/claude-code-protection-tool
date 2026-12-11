# 验证记录与边界

## v1.12.1 移除官方拒启开关并恢复实机 Claude Desktop 启动验收（2026-12-11）

- 根因：官方 Claude Desktop `19.9903.0.0`（`app.asar`）内置启动防篡改黑名单（含 `host-resolver-rules`、`host-rules`、`remote-debugging-port`、`ignore-certificate-errors`、`disable-web-security` 等），`v1.12.0` 新增的 `--host-resolver-rules` 命中后导致客户端打印 `Claude: refusing to start — a debugging or network-override switch is present on the command line.` 并以退出码 1 秒退，进而使 `Assert-GuardDesktopNetwork` 等待 45 秒超时并报 `DesktopProxyUnverified`（“未能确认 Claude 使用专用连接”）。并非代理冗余度不足。
- 修复：从 `Start-GuardDesktop` 移除 `--host-resolver-rules`（保留 `--proxy-server`、`--proxy-bypass-list`、`--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--lang=en-US` 与进程级 `TZ`/`LANG`/遥测静默及全包 39 条防火墙阻断），`Assert-GuardDesktopNetwork` 增加主进程早退即时快败与 `stderr` 首行诊断透传，`Test-ClaudeFenceAndSpeed.ps1` 新增官方禁用开关黑名单防回归断言（13 项）。
- 现场核验：第 43 次源码迭代，完成 `v1.12.1` 回归、EXE `1.12.1.0` 编译部署、本机受控迁移与**真实启动 Claude Desktop `19.9903.0.0` 全链路实测**（`ExpectedProxyObserved=true`、`RuntimeVerified=true`、`UnexpectedConnections=0`、守护持续 `Healthy`）。

## v1.12.0 运行围栏加固、百倍提速、深度空间瘦身与无感交互（2026-12-11）

- 第 42 次源码迭代（衔接 `v1.10.3` 防火墙批量枚举与幂等回滚、`v1.10.4` 新版建规 StrictMode 数组解包根因修复与 `v1.11.0` 部署后自动旧版本清理）。
- 运行围栏加固：自动发现 MSIX 同包内 8 个辅助程序（`cowork-svc.exe`、`github-mcp-server.exe`、`claude-ssh-broker.exe`、`claude-ssh-proxy.exe`、`chrome-native-host.exe`、`claude-make-data-folder.exe`、`claude-ssh-askpass.exe`、`OpenConsole.exe`）并统一纳入防火墙出站/共享代理阻断规则（现行 13 个程序共 39 条有效规则，0 条孤立旧规则）与运行时进程连接巡检；受保护 Desktop 启动参数新增 `--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1, EXCLUDE localhost` 与 `--lang=en-US`；进程级环境按出口国家注入 `TZ`（默认 `America/Los_Angeles`，不改 Windows 全局时区）、`LANG=en_US.UTF-8` 及遥测静音变量；专用 Xray 入口启用 `sniffing (http/tls, routeOnly=true)`。
- 速度与空间本机实测：原生 Win32 `GetExtendedTcpTable` 将全系统 TCP 读取压至 `1 ms`，`Get-GuardListener` 从 `6,738 ms` 降至 `26 ms`（259×），`Assert-GuardCore` 从 `6,259 ms` 降至 `1,864 ms`（3.4×），后台守护每轮 `Policy` 阶段从 `18–19 s` 降至 `3 s`，首轮就绪从 `93.85 s` 降至 `45 s`；`.zst` 单存 + 三缓存 NTFS 硬链接去重 + 历史旧包/旧缓存/72 条旧防火墙规则自动清理两轮累计释放 `5,047.93 MB`（约 `4.93 GB`），`private/` 从 `3,012.64 MB` 降至 `137.73 MB`（减少 `95.4%`）。
- 隔离回归与交付核验：15 套隔离回归全通过（`Test-ClaudeFenceAndSpeed.ps1` 11 项、`Test-ClaudeOldVersionCleanup.ps1` 21 项、`Test-ClaudeFirewallBatch.ps1` 17 项、`Test-ClaudeNodePool.ps1` 18 项、`Test-ClaudeProxyTracking.ps1` 26 项、`Test-ClaudeHashRead.ps1`、`Test-ClaudeCodePaths.ps1` 7 项、`Test-ClaudeCodeCacheRepair.ps1` 5 项、`Test-ClaudeCacheRepairBudget.ps1` 37 项、`Test-ClaudeCacheRepairContext.ps1` 21 项、`Test-ClaudeMaintenance.ps1` 66 PS + 10 C#、`Test-ClaudeDesktopUpdate.ps1` 96 项、`Test-ClaudeDesktopUpdateWindow.ps1` 79 项、`Test-ClaudeLifecycle.ps1` 31 项、`Test-ClaudeSupervisorDecisions.ps1`）及 84 份 PowerShell 语法检查通过；候选与已安装 EXE（x64 `1.12.0.0`）通过版本台账、13 项原生窗口及 26 项双端健康契约；本机 Desktop `19.9903.0.0` / Code `2.1.341` 受控迁移完成，守护 `Healthy` 且共享代理全程连续。原始本机证据保留于 `private/`，不随公开仓库同步。

## v1.10.2 消除单节点自黑洞与上游瞬时不可达保留活跃会话（2026-12-04）

- 根因：单核准节点部署下，`New-GuardXrayNodePool` 仍为唯一节点 `node-0` 挂载了每 30 秒探测 `gstatic.com/generate_204` 的 `observatory` 与 `fallbackTag="block"` 负载均衡；单次探测瞬时抖动即导致 `node-0` 被整轮拉黑 30 秒（所有请求命中 `[local -> block]` 返回 `curl exit=35`）。与此同时，`ClaudeGuard-Supervisor-v2.ps1` 在首次出口探测失败后 10 秒内快速复测，必然再次落入同一 30 秒黑洞窗口，并在连续第 2 次 `UpstreamUnavailable` 时直接调用 `Stop-SupervisorActiveSessions` 强杀正在工作的 Claude Desktop 与本地 Code，即使本地防火墙、固定代理策略、闭环代理配置与运行安全均完整生效且无任何直连/泄露路径。
- 修复：`New-GuardXrayNodePool` 在单核准节点场景下取消 `observatory + block` 负载均衡，直接闭环路由 `tcp,udp -> node-0`（保留 `::/0 -> block` IPv6 拒绝、专用网卡绑定、`UseIPv4` 且无任何 `freedom`/直连出站），多节点池保留 `approved-nodes + block` 闭环策略并将 `probeInterval` 收敛至 `15s`；`Assert-GuardXrayNodePool` 兼容旧单节点负载均衡配置并继续拒绝越界出站与非 `node-0` 路由；`Test-GuardEgress` 仅在双探针均网络失败时增加一次 1.5 秒复测（`Fixed egress mismatch` 仍零重试即时阻断）；`ClaudeGuard-Supervisor-v2.ps1` 移除 `UpstreamUnavailable` 下对活跃会话的强制终止（保留新建启动阻断，连续第 3 次失败自动触发 `ProxyRefreshRequested` 刷新专用代理，并消除退避期间 5 秒 `Checking <-> UpstreamUnavailable` 状态抖动），固定出口漂移、运行违规、TLS 禁用、规则/策略篡改、未核准升级、绑定网卡断开与代理退避仍保持原强度即时终止。
- 隔离回归：`Test-ClaudeNodePool.ps1` 17 项、`Test-ClaudeSupervisorDecisions.ps1` 48 项、`Test-ClaudeNetworkEnv.ps1` 13 项、`Test-ClaudeIterationVersion.ps1`（含基线与实际 EXE）、候选及已部署 EXE 的 `Test-ClaudeSupervisorHealth.ps1` 各 26 项 PS/C# 及 `Test-ClaudeVersionWindow.ps1` 13 项原生窗口检查全部通过。
- 现场核验与部署：第 38 次源码迭代，重建本机单节点 `private/proxy.json` 并通过 `xray -test` 与 `Assert-GuardXrayNodePool` 校验，原子更新 `deployment.json` 受保护哈希与 `runtime/ClaudeProGuard.exe`（x64 `1.10.2.0`），守护重启后恢复 `Healthy` 且双探针固定出口均验证通过；共享代理进程全程保持连续运行未受影响。原始部署备份与基线仅保存在本机 `private/`，不随公开源码发布。

## v1.10.1 Desktop 18.x 分块策略元数据兼容（2026-12-03）

- 根因：官方 Desktop `18.19841.1`（配套 Code `2.1.334`）将托管配置架构定义 `flatKey:"disableAutoUpdates"` 从主构建块 `index.chunk-*.js` 拆分至同目录 `managedConfigSchemas.js`，由主构建块通过 `require("./managedConfigSchemas.js")` 显式加载；Desktop 更新器与 `[CCD-autoupdate]` 轮询守卫均仍检查 `autoUpdate.disabled` 并在策略启用时提前返回，Windows 注册表策略路径（`HKCU/HKLM\SOFTWARE\Policies\Claude`）与 Code 缓存布局保持不变。旧 `Read-DesktopCodeManifest.cjs` 仅在主构建块内搜索 `flatKey:"disableAutoUpdates"`，导致 `desktopUpdatePolicySupported` 与 `codeAutomaticUpdatesControlled` 误报为 `false`，进而使下载后核验失败并禁用“安装并维护”。
- 修复：`Read-DesktopCodeManifest.cjs` 保留对主块内联架构的兼容，并在未内联时仅检查主块通过相对 `require("./<sibling>.js")` 显式加载的同目录已打包 `.js` 块（优先核对 `managedConfigSchemas.js`），新增 `desktopUpdatePolicyChunk` 审计字段；未引用块、unpacked 块、路径穿越及缺少 `[CCD-autoupdate]` 企业策略提前返回守卫仍严格拒绝。
- 隔离回归：110 项元数据及三消费入口检查（含 6 组 split-schema 正/反例）、94 项更新流程、60 项 PowerShell + 10 项 C# 维护、79 项更新窗口、13 项版本窗口、27 项迭代版本夹具、JS 语法检查及候选/安装 EXE 各 26 项 PS/C# 健康契约全部通过。
- 现场核验：保留的 318,658,467 字节官方 Desktop `18.19841.1.0` MSIX 的 Anthropic 签名、包身份、x64 架构、版本及分块策略元数据通过；配套 Code `2.1.334` 压缩校验值、解压后签名及本地缓存通过；原下载记录已恢复为 `Ready`（无需重新下载）。
- 入口部署与连续性：第 37 次源码迭代，仅热替换 `runtime/ClaudeProGuard.exe`（x64 `1.10.1.0`），窗口标题/页头/页脚均为 `v1.10.1`、“安装并维护”按钮已启用且守护健康。专用代理、共享代理、守护宿主/worker PID 与启动时间、RunId 及 12 个受保护文件哈希全部保持不变。实际 Desktop 18.x 升级安装、升级后新 Code 会话及长期运行未在本轮执行，由用户点击“安装并维护”自行触发。原始证据仅保存在本机 `private/desktop-18-policy-fix-20261203`。

## v1.4.8 公开源码同步存档（2026-11-11）

- 第 20 次迭代：同步 v1.4.6 哈希读取优化及 v1.4.7 Desktop 5.x 更新兼容修复，公开副本在 5 个文件共 6 处使用标准 Python 默认安装路径。部署与公开源码分别登记精确指纹；此前 19 条迭代原文与首次公开快照保持。
- 公开副本通过 70 项元数据/消费入口、94 项更新、46 项 PowerShell 与 10 项 C# 维护、8 种哈希尺寸及变更/并发写入/缺失拒绝检查，以及 27 项版本回归；预览 33 项、守护决策 35 项、原生 IPv4/IPv6 监听 8 种情况各 5 次通过。65 个 PowerShell 源文件及 Python/JavaScript 语法、公开入口/宿主编译通过。
- 候选与安装入口的 PowerShell/C# 健康契约各 26 项、13 项版本窗口及 79 项更新窗口通过；实际 EXE/程序集 1.4.8.0，窗口标题/页头/页脚均为 v1.4.8，守护健康且安装按钮可用。
- 仅替换入口。专用/共享代理及守护宿主/worker 的 PID、启动时间、RunId、18 个受保护文件哈希和部署核准状态保持，原有 18 个客户端进程全部保留。未执行客户端升级、生产故障注入或新的模型任务。
- Git 按原始字节存档，检出副本须通过公开指纹与版本检查。公开文件边界检查排除节点、账号、本机路径、程序包及原始材料；公开摘要见 `docs/ARCHIVE-CHECKS-2026-11-11.json`，原始证据仅保存在本机 `private/github-archive-20261111`。

## v1.4.7 Desktop 5.x 更新策略兼容（2026-11-11）

- 根因：官方 Desktop 5.1231.2.0 不再对所有 MSIX 禁用配套 Code 自动更新；新版在线 MSIX 使用托管 `disableAutoUpdates` 策略控制轮询。旧读取器仅查找旧版 MSIX 禁用日志，导致包已下载却被标记为更新策略待核对。已核实新版策略禁用分支在更新检查前返回，并与现有托管策略对应。
- 读取器输出明确的控制机制，下载核验、安装后维护及首次 Code 准备共同使用新契约。缺少控制分支、缺少返回、反向策略、仅有日志或离线 MSIX 标记仍拒绝；未放宽签名、版本、包身份、下载源、校验值和实际策略要求。
- 隔离回归：70 项元数据及三个消费入口检查、94 项更新流程、46 项 PowerShell 与 10 项 C# 维护、79 项更新窗口、13 项版本窗口、27 项迭代版本检查通过。候选及实际安装 EXE 的 PowerShell/C# 健康契约各 26 项通过；本轮涉及的 PowerShell、JavaScript 语法检查通过。
- 现场已有 297627772 字节官方包的 Anthropic 签名、包身份、x64 架构及版本通过；配套 Code 2.1.321 的官方压缩载荷校验值、解压后签名及缓存回读通过。复用已下载包恢复 Ready，无需重新下载 Desktop；真实“安装并维护”按钮可用。当前客户端仍在运行时，正确提示退出 Claude 和本地 Code。
- 入口 EXE/程序集为 1.4.7.0，实际窗口标题、页头、页脚均为 v1.4.7；第 19 次迭代，既有 18 条台账原文保持。仅替换入口，专用/共享代理 PID 与启动时间、守护宿主/worker、RunId、18 个受保护文件哈希及托管策略保持；当前 Healthy、两个出口检测通过，原有 17 个客户端进程保留。
- 实际 Desktop 5.x 安装、安装后的新 Code 会话及长期运行未在本轮执行；用户退出当前会话后可继续安装。原始包、代码片段、缓存核验、进程身份和窗口截图只保存在本机 `private/desktop-update-policy-fix-20261111`。

## v1.4.5 公开源码存档校验（2026-10-31）

- 第 17 次迭代：公开副本用标准 Python 安装路径替代本机适配；台账分别保存部署与公开源码的完整精确指纹，Git 保留原始字节。原 16 条历史和首次公开快照不变。
- 27 项版本回归通过，含公开副本改动、未登记脱敏、混合副本及文档错版拒绝；公开副本通过预览 33 项、守护决策 35 项、原生监听 8 种情况各 5 次，以及 PowerShell/Python/JavaScript 语法检查和入口/宿主编译。
- 候选和安装入口的 PS/C# 健康契约各 26 项、原生版本窗口 13 项通过。安装 EXE 为 1.4.5.0，实际窗口显示 v1.4.5 和守护健康状态。
- 只原子替换入口，Claude、专用/共享代理、守护宿主/worker、RunId、原航图网关和 7 个受保护文件哈希保持。原航图工作进程在入口替换前已换为新子进程；存档未操作该服务，不将其计为连续不变。
- 原始配置、日志、进程身份及截图只保存在本机 private；公开结果见 `docs/ARCHIVE-CHECKS-2026-10-31.json`。本次未追加长期运行或模型回复验收。

## v1.4.4 航图持续刷新误停修复（2026-10-31）

- 修复临时绑定端口被误认非回环监听：使用 Windows IPv4/IPv6 监听专表；网关工作进程逐项核验身份/安全环境；保留外部直连、共享代理、真实非回环监听和未核验本机服务拒绝。日志记录候选拒绝原因，本地跨快照异常仅有界复查一次。
- 隔离回归：本地预览 33 项、既有守护决策 35 项；原生 IPv4/IPv6 的通配/回环 bind/listen 8 种情况各 5 次。真实仅绑定套接字：旧规则拒绝，新规则通过；同一进程真正监听仍按地址限制处理。
- 原服务真实 HTTP/SSE 替身：160 次安全检查全部通过，页面加载 71 次、SSE 133 次、错误 0。
- 实际 Claude 内置浏览器：打开原会话的真实航图页面、手动重载并保持实时刷新，观察 385.0 秒；114 次额外只读检查、5 次生产守护预览检查、5 次出口检查通过，0 次新 SafetyStop。Claude、专用/共享代理、当前守护及原航图网关/工作进程在观察窗口内身份不变。页面的历史执行事件告警保留，非本次网络修复范围。
- 实际入口 EXE 与窗口为 v1.4.4（1.4.4.0）；候选及安装 EXE 的 PS/C# 健康契约各 26 项、版本窗口 13 项通过。台账第 16 次迭代，既有 15 条历史不变。
- 配置、防火墙 84 条规则和受保护文件保持；部署清单只有 Reliability.RuntimeHash 变化。开始时专用代理已经停止，恢复时产生新代理和守护身份；共享代理及原航图服务连续运行。
- 首次部署失败后自动回滚，第二次部署通过；两次记录均保留在本机。原始日志、进程身份、截图与验收材料只保存在 private，不公开。
- 验收边界：未新发 Claude 模型任务；未执行睡眠、重新登录或 24–72 小时运行。此前的“open-live.cmd 缺失”未作改动。


## 本地预览误停修复 (2026-10-31，v1.4.3)

台北时间 15:17，Claude 预览连接本机 roadmap 服务时，原守护因临时父进程退出而无法沿存活进程树识别监听者，将已建立的回环连接判为 `UnexpectedRuntimeNetworkPath`，结束 Desktop/Code 并暂停专用代理。进程环境、此前固定出口检查正常，Windows 未发现对应的应用崩溃事件。

修复只对 Claude 实际连接、仅监听回环地址的独立服务增加身份核验：原生映像（解析路径别名）、精确启动时间、进程令牌同账号、专用配置和代理环境均须通过。连接期间纳入服务及存活子进程出站，按本地监听端点区分入站连接。外部 IPv4/IPv6 直连、共享代理、未知本机服务、通配地址监听、身份变化和读取失败保持拒绝；没有按 8765 或任意预览端口放行。

- **26 项**预览回归通过，含原生同账号/映像/启动身份核验及默认路径拒绝、错误启动时间、错误映像、错误账号四个原生反例。
- **35 项**既有守护决策通过，包含出口漂移、运行异常、共享代理、外部直连、环境证据预算和 reader watchdog。
- 候选及实际安装 EXE 的 PowerShell/C# 健康契约各 **26 项**通过；原生版本窗口 **13 项**通过；版本、次数、根源码指纹及实际 EXE 检查通过。
- 真实 TCP 对照使用独立 surrogate 客户端连接事故中的原 roadmap 服务：旧模块返回不安全，新模块返回安全，并核验到原监听进程。该测试没有把 surrogate 当作真实 Claude 浏览器会话验收。

15:32 通过已有维护标记协议停止守护并载入修复，仅更新部署记录中的 RuntimeHash 和 EnvironmentReaderHash；保留代理配置、防火墙、宿主程序、核准 Desktop/Code 和节点池边界。事故中已停止的专用代理按原配置重新启动，守护产生新的 RunId，当前健康状态恢复 Healthy。共享代理及原 roadmap 进程保留启动身份。实际入口文件/程序集为 **1.4.3.0**，前台窗口标题、页头和页脚为 **v1.4.3**，绿色提示确认已核准节点池出口检查通过。Claude Desktop 已重新打开，原会话可加载，实际 Code **2.1.309** 进程已核准；后续多个安全与出口周期未出现新的 SafetyStop。

本轮为 **v1.4.3 / 第 15 次迭代**。基线、备份、26 项预览回归、原生 TCP 对照、部署结果、真实窗口及最终连续性证据保存在本机受限 `private/local-preview-fix-*`，未公开本机原始材料。既有 14 条台账历史的 ID、内容和顺序保持不变。未新发模型任务，未宣称完整模型回复、真实浏览器预览操作、睡眠唤醒或长期运行已验收；未升级 Claude、创建 Release 或标签。

## 迭代版本恢复与入口同步 (2026-10-31，v1.4.2)

原台账停在 v1.3.3 / 第 9 次迭代。依据本机成功部署、实际窗口和连续性证据，补登记以下四次已经完成的工作；原 9 条历史记录的内容、ID 和顺序保持不变。

| 迭代 | 追溯分配版本 | 历史工作与完成证据 | 当时实际入口版本 |
|---|---|---|---|
| 10 | v1.3.4 | 10/21 本机 SynSent 误停修复、管理员部署及官方新版查询连续性验证 | v1.3.3 |
| 11 | v1.3.5 | 10/21 新 Code 缓存路径迁移、190 项检查及实际引擎 warmup/连接验证 | v1.3.3 |
| 12 | v1.4.0 | 10/26 新增 Xray 双节点池、实际 EXE 契约及绿色原生窗口确认 | v1.3.3 |
| 13 | v1.4.1 | 10/31 监听识别/进程跟踪修复、后续健康周期及原代理身份保留 | v1.3.3 |

四条补登记分别保存历史完成时间、本次登记时间、`backfilled=true`、当时实际版本及本机证据 SHA256。它们是追溯分配，不代表当时曾编译、发布对应版本；原始证据文件没有被改写来匹配新版本。节点池新增产品能力使用 minor，其余兼容修复使用 patch。

本轮为 **v1.4.2 / 第 14 次迭代**：安装自动匹配的 `iteration-versioning` 技能，以项目 `AGENTS.md` 固化收尾规则，新增版本检查及构建前门槛。检查覆盖版本历史链、语义递增、唯一 ID、时区、补登记证据哈希、根目录源码和 AGENTS 指纹、当前文档、UI 常量、程序集元数据和实际 EXE。隔离回归 **22 项 PASS**，包括实际构建入口在未登记源码变化时先拒绝、不会继续加载运行组件；原生版本窗口 **13 项 PASS**；实际安装 EXE 的 PowerShell/C# 健康契约各 **26 项 PASS**。

台北时间 **11:02:24** 完成入口替换：真实 EXE 文件/程序集版本为 **1.4.2.0**，实际窗口标题、页头及页脚均显示 **v1.4.2**，健康提示保持绿色。只关闭和重开入口，未运行宿主构建或停止代理；应用前后两个代理的 **4/4** 次 TCP/HTTPS 探测通过。专用 PID 27544、共享 PID 41644、启动时间、守护 RunId/宿主/worker 身份及受保护配置哈希保持不变，既有 Desktop 进程也保留原身份。

技能、版本门槛、原生窗口及部署证据保存在本机 `evidence/iteration-version-gate-cases-20261031.json`、`evidence/iteration-version-window-cases-20261031.json`、`evidence/iteration-version-health-contract-20261031.json`、`evidence/iteration-version-deployment-20261031.json`、`evidence/iteration-version-native-ui-20261031.json` 和同名 PNG。备份及候选位于受限 `private/iteration-recovery-*`。本轮未运行生产故障注入、产品升级、睡眠/长期运行或新的模型任务验收，未创建 Release 或 Git 标签。

## 监听识别及进程跟踪误报修复 (2026-10-31)

现场 Windows 11 build 26300 上，同一个正常接受连接的 10818 端点被 TCP 枚举轮流报告为 Listen、未知状态、Closed、FinWait1。旧实现按 `-State Listen` 查询，因而漏掉正在工作的 Xray；重复启动失败又覆盖 `proxy-process.json`，三次启动尝试后进入退避。现场原代理 PID 27544 持续存在，并非该进程反复退出。

监听识别改为查询端口的无远端端点并验证实际接受本机连接，不再依赖异常状态值；仍要求唯一 127.0.0.1 端点、核准的二进制和配置哈希、完整配置启动参数及进程身份。启动器在发现同配置进程运行但监听未核准时拒绝重复创建；新进程通过核验才提交记录，失败保留原记录且仅清理新建进程。守护可恢复经完整核验的现有代理记录，历史退避不阻止接管正常监听。

隔离回归通过：监听与跟踪 **26 项**、守护决策与运行检查 **35 项**、PowerShell/C# 健康契约各 **26 项**、节点池与退避 **13 项**。健康契约另直接验证重新编译的实际入口 EXE。回归覆盖错误路径/配置占用、PID 时间不匹配、未知或错误状态、无接受连接的绑定、枚举异常、失败启动保留记录，以及历史退避期间已有代理的恢复。

台北时间 **10:33:42** 新守护完成安全及两个出口核验，恢复 Healthy；**10:34:55** 后续周期检查再次通过。应用通过宿主已有维护协议只结束 worker；事前确认两个代理都不属于 worker 任务组。专用 PID 27544、共享 PID 41644 及其启动时间保持不变，代理核心、节点配置和防火墙文件哈希未变。实际入口窗口已确认绿色健康提示，红色退避文案消失；以 `--status` 重开入口，未启动 Desktop 或 Code。

应用期间 **12/12** 次外网探测成功；整个观察共 **68 次**，10:34:29 的一次专用代理 HTTPS 请求超过 6 秒限时，随后探测恢复，全部样本的代理进程身份均未变化。这不能证明所有外网请求零延迟或长期无中断。未执行生产代理故障注入、真实 Desktop/Code 模型会话及睡眠恢复测试。

本机证据：`evidence/proxy-tracking-regression.json`、`evidence/supervisor-decision-regression.json`、`evidence/supervisor-health-regression.json`、`evidence/proxy-listener-fix-deployment-20261031.json`、`evidence/proxy-listener-fix-continuity-20261031.json`、`evidence/proxy-listener-fix-ui-20261031.json` 和同名 PNG。修改前源码、部署状态、候选及维护脚本保存在本机受限 `private/proxy-listener-fix-*` 目录，未发布私有配置。

## 双节点兼容及入口误报修复 (2026-10-26)

现场旧专用节点 TCP 超时；另一条节点经 v2rayN/Xray 可用，但原 sing-box 对该 Reality 节点握手失败。专用代理改为本机已有 Xray 核心和两条核准节点的独立配置，监听仍为本机 10818。单独测试和生产守护均通过两个出口检测站验证；IPv6 字面量请求在代理内被拒绝。核准列表之外的出口仍拒绝，节点池无直连回退。

隔离回归通过：节点池与退避 13 项、PowerShell/C# 健康契约各 26 项、维护 PowerShell 46 项 + C# 10 项、生命周期 28 项，以及守护决策/运行检查。正式部署于台北时间 23:14 恢复 Healthy。第一条节点本次仍不可达，当前连接选择第二条；这不代表两条都已恢复。

首次部署后的入口仍误报旧固定出口：实际 EXE 没有节点池字段，先前仅测试源代码生成的库，未核验该 EXE。改用绝对源路径重新编译，并增加 `Test-ClaudeSupervisorHealth.ps1 -LauncherAssembly`，对实际安装文件运行全部 26 项 C# 契约。另验证以小写项目路径启动时仍能读取已完成的更新记录。

23:22 原生窗口确认：Claude 已打开，健康提示为绿色“已核准节点池（2 条）出口检查通过”，旧出口红字及更新记录误报消失。入口调用身份与成功结果一致。证据保存在本机 `evidence/node-pool-deployment.json`、`evidence/supervisor-health-regression.json`、`evidence/launcher-node-pool-ui-fix.json`；测试代理进程已清理。

未执行：双节点同时失效的额外原生故障注入被自动审批拒绝；长期运行、睡眠/重登录、新节点导入及真实 Code 回答未在本次验收。节点池当前覆盖用户指定的两条 VLESS Reality 节点，未来节点须单独导入并核准出口。

## Desktop 3.x Code 缓存路径适配 (2026-10-21)

现场原因为实际引擎迁到 `%LOCALAPPDATA%\Claude-Data\claude_pzs8sxrjxfjjc\claude-code`，原部署只核准两个旧缓存路径。实际 2.1.304 引擎存在且 Anthropic 签名有效，但继承了当前用户的执行拒绝，桌面会话反复 `spawn EPERM`。

新增统一路径发现，准备、迁移、缓存修复和发现诊断覆盖新旧三处缓存；已有且哈希正确的载荷也重新设置受保护的执行许可，先核验防火墙及共享代理阻断。路径变更纳入权限快照和失败回滚，启动检查同时验证路径完整性、当前用户执行权和三处门禁测试证据。

隔离检查通过：新路径/真实离线执行权限 7 项、维护 PowerShell 46 项 + C# 10 项、缓存 worker 5 项、生命周期 28 项、更新链 94 项，共 190 项。离线执行测试复现继承执行拒绝，修复后相同文件可启动；未核准邻接程序仍被拒绝，修改哈希会停止修复。

本机 23:07 的首次应用受到另一个安装器自动重开客户端干扰，按进程检查停止并成功回滚，实际新路径恢复为拒绝执行。重试于 **23:11:39（台北时间）完成**，核准 Desktop 3.1623.0.0 / Code 2.1.304，三处路径均安装防火墙并核验门禁；守护恢复 Healthy，两项固定出口探测通过，维护标记与 SafetyHold 清理。

实际新路径执行 `--version` 返回 `2.1.304 (Claude Code)`。通过受保护入口重开桌面后，23:17:24 打开原失败会话，日志记录 **`warmed successfully in 123ms`**；引擎 PID 37812 的父进程为 Desktop PID 37288，路径为新 `Claude-Data` 缓存。重开后未再发现 `spawn EPERM`。没有向原项目发送新任务或改写其草稿。独立 headless 模型响应检查返回未登录，不作为桌面启动验收；本次证明桌面引擎初始化成功，不宣称验证完整模型回复及所有 MCP 功能。

运行快照另确认 2 个新路径 Code 进程、隔离环境核验通过、Code 专用代理连接通过，异常连接数为 0。用户随后按 Esc 停止桌面操作；未继续控制界面。临时夹具目录清理被自动审批拦截，保留现场文件。

本机证据：`evidence/code-path-fixture-tests.json`、`evidence/maintenance-fixture-tests.json`、`evidence/version-migration.json`、`evidence/code-execution-gate-test.json`，以及本次汇总 `evidence/code-path-adaptation-live.json`。任务补丁与修改前备份分别保存在本机 `evidence/code-path-adaptation.patch` 和受限 `private/path-adaptation-before-*`，未上传凭据或原始运行环境。

## 本机连接误触发退出排查 (2026-10-21)

13:09:43（台北时间）的官方新版查询记录与 13:47:55 的停止事件分属两条路径。后者记录 `SafetyStop`，原因是 `Runtime safety mismatch: UnexpectedRuntimeNetworkPath`；现场运行快照中只有两条 `127.0.0.1:8771 / SynSent` 被列为异常。旧守护会立即调用 `Stop-GuardUnsafeRuntime`，随后停止专用代理并进入安全暂停。现存证据没有确认该端口当时的服务用途，不能据此认定是官方更新器退出或客户端崩溃。

修复将未建立且不属于已知共享代理的未知本机连接单独记录，避免仅凭该快照结束会话；连接若在后续检查中建立但仍无法对应受保护子进程监听服务，继续按异常处理。未新增 8771 端口白名单。

隔离守护回归 **34 项 PASS**，包含原始本机 SynSent、IPv6、本机未知已建立连接、两种共享代理、共享代理伪装成自有监听、外部直连、专用代理、自有本机服务和“已发现新版本但停止调用为零”。版本观察回归 **33 项 PASS**。证据为本机 `evidence/supervisor-decision-regression.json` 与 `evidence/version-info-regression.json`。这些用例不操作生产 Claude；真实账户会话、端口原始服务和长期运行观察不属于此次隔离验收。

补丁已通过带备份、哈希核对和失败回滚的受控维护应用到本机。首次 UAC 取消后，用户明确要求再次授权；14:49:51 管理员应用成功，生产 runtime 和部署哈希匹配，新的守护为 **Healthy / Ready=true**，两项固定出口探测通过。原专用代理进程及防护配置保持一致，维护标记已清理。未执行 Claude 升级。

真实连续性验证通过：受保护入口启动 Desktop 后，14:50:38–14:50:42 强制查询官方新版，返回 **Checked / Available**（已安装 2.42304.2.0，查询到 3.1623.0）；主进程 PID 75364 及启动时间保持一致，守护 RunId 和代理进程身份不变，期间 **SafetyStop=0**。至 14:51:14，查询后的下一轮运行安全及出口检查均已完成，守护仍 **Healthy / Ready=true**；10 个 Desktop 进程的运行快照 Safe=true，客户端主进程身份保持一致，回读确认 AutoUpdaterDisabled=true，维护标记和安全暂停均不存在。这是实际客户端进程及查询验证，没有提交账户消息或真实 Code 工作任务；不代表长期运行、睡眠唤醒或所有未来退出原因均已验收。

排查、部署与现场查询证据分别为本机 `evidence/claude-exit-investigation-20261021.json`、`evidence/runtime-exit-fix-deployment-20261021.json` 和 `evidence/version-check-live-continuity-20261021.json`。历史补丁保留为 `evidence/claude-exit-fix.patch`，应用前 `git apply --check` 通过。备份和回滚文件保留在受限 `private` 目录。

## v1.3.3 版本显示与同步存档 (2026-10-20)

主窗口标题、右上角及维护窗口标题显示编译版本 v1.3.3；文件版本为 1.3.3.0。13 项原生版本窗口检查通过，并已渲染检查标题与标签无重叠；本机入口已替换并以维护查看模式打开，未重建或暂停守护。

独立公开检出目录重新通过更新 94 项、维护 44 项 PowerShell + 10 项 C#、缓存 worker 5 项、状态发布 12 项及版本窗口 13 项。公开源码保留示例初始化路径，未同步本机初始化参数、Python 路径适配、账号目录、部署状态或安装包。

## 本机更新前维护修复 (2026-10-20)

现场失败发生在 MSIX 安装之前：包内 Code 缓存目录缺失使守护报 `ProtectionError`，而维护准备先等待守护健康；后续完整缓存验收又先于旧引擎权限修复执行。回滚后的代理停止状态也阻止了组合维护入口。

修复后，已缓存官方载荷可离线生成候选并重新核验；同账号管理员暂停守护后重建缺失目录及门禁，先收紧未核准旧引擎的执行权限，再完整核验。仅维护准备允许不要求代理监听，核心文件、配置、固定出站和网卡仍须核验；正式安装仍要求完整防护就绪。

| 项目 | 结果 | 范围 |
|---|---|---|
| 更新链隔离逻辑 | PASS，94 项 | 保留原更新/回滚约束，新增停止代理可进入维护及核心配置变化拒绝 |
| 维护流程 | PASS，44 项 PowerShell + 10 项 C# | 缺失缓存恢复、暂停后设置门禁、已有门禁异常拒绝、缓存准备避免等待故障守护 |
| 缓存权限修复 worker | PASS，5 项 | 运行真实 worker 分支，验证先拒绝旧引擎、保留核准文件权限、备份原 ACL、拒绝核准文件哈希变化 |
| 核心配置检查 | PASS，3 项 | 隔离运行真实核心检查：准备无需监听；完整检查仍拒绝缺少监听；配置哈希变化仍拒绝 |
| 状态文件原子发布 | PASS，12 项 | 注入 1175 验证重试和超时、1176/1177 不重试；真实 Windows 文件共享占用及释放后恢复、保留有效旧状态与清理临时文件 |
| 守护健康契约 | PASS，22 项 PowerShell/C# 配对场景 | 当前运行身份、检查时效、安全暂停及退避判断一致 |
| 现场官方安装与守护核验 | PASS | Windows 回读 Desktop 2.42304.2.0，Code 2.1.299；19:02:40 更新及后维护均 Completed，守护 Healthy，RecoveryRequired=false |
| 实际缓存执行门禁 | PASS | 两处缓存均通过未核准嵌套程序的执行拒绝测试；管理员及桌面上下文修复成功 |
| 入口复核及后续守护周期 | PASS | 入口 Check 返回成功；至 19:04 同一宿主/worker 保持 Healthy，安全检查与出口检查时间均推进，安全暂停已清除 |

Windows 1175 的源和目标保留原名，可在原两秒预算内重试；1176/1177 可能改变目标文件位置，不纳入重试。参见 [Microsoft ReplaceFile 文档](https://learn.microsoft.com/zh-cn/windows/desktop/api/WinBase/nf-winbase-replacefilea)。本机观察到守护反复因 1175 退出；具体触发占用的进程尚未确定，不据此断言为杀毒软件或入口读取所致。

隔离测试证据保存在本机 `evidence/desktop-update-regression.json`、`evidence/maintenance-fixture-tests.json`、`evidence/code-cache-repair-fixture-tests.json` 和 `evidence/json-state-fixture-tests.json`。现场汇总为 `evidence/update-repair-20261020.json`。本次未执行账户请求、睡眠唤醒、重新登录或长时间运行验收。

## v1.3.2 合并更新操作及客户端状态 (2026-10-09)

| 项目 | 结果 | 范围 |
|---|---|---|
| 更新链隔离逻辑 | PASS，92 项 | 必要的前维护、安装、后维护顺序；前维护不提前发布完成；失败/未就绪/包变化停止安装；保留前维护回滚失败的恢复要求 |
| 更新原生窗口与真实夹具进程 | PASS，79 项 | 已核验失败包可一次重试；安全暂停不强迫另点维护；真实隔离 Claude.exe 启动/关闭后按钮变化；安装期间与关闭重开状态 |
| 维护/窗口/健康 | PASS | 40 项维护 PowerShell + 10 项 C#；7 项维护原生窗口；11 项版本窗口；22 项健康契约 |
| 本机旧流程的真实升级结果 | PASS | 12:04 完成 Desktop 2.31226.0.0 / Code 2.1.293 安装和后维护，当前守护就绪 |
| 新入口热更新 | PASS | 独立编译 x64 入口，正常关闭旧入口后替换，保留现有 Claude/Code 进程；未重建或暂停守护 |
| 新合并流程的真实更高版本安装 | NOT_RUN | 当前已安装最新下载版本；新前维护链由隔离回归验证，不执行同版本重装或降级 |

本机证据见 `evidence/desktop-combined-update-validation.json`。原始维护、包与会话记录属于本机状态，未上传仓库。

## v1.3.1 安装修复 (2026-10-09)

Windows 部署日志确认 `0x80073D02`：旧 Claude 包仍有活动服务，当前仅按 `claude.exe` 检查退出无法覆盖所有包活动。旧安装代码未使用目标包关闭选项，并在安装前标记基线变化，导致安装未成功仍留下安全暂停。

| 项目 | 结果 | 范围 |
|---|---|---|
| 更新链隔离逻辑 | PASS，67 项 | 目标包关闭参数、占用错误/HRESULT/ActivityId、未变基线恢复、直接重试、迟到会话、回滚失败、旧失败记录重新核验 |
| 更新窗口 | PASS，66 项 | 原有窗口与缩放回归 |
| 维护、生命周期、健康 | PASS | 37 项维护 PowerShell + 9 项 C#；28 项生命周期；22 项配对健康契约 |
| 本机官方包及 Code 缓存 | PASS | 294299510 字节 Desktop 2.31226.0.0，官方签名及缓存核验通过；该包配套 Code 仍为 2.1.293 |
| PowerShell 语法、差异空白检查 | PASS | 修改模块及测试脚本 |
| 系统代理及专用程序 | PASS | 系统代理、专用代理配置、两个网络程序、入口/守护程序、批准 Shell 路径共 6 项文件哈希未变 |
| 现场防护恢复 | ADMINISTRATOR_CANCELLED | Windows 返回管理员授权取消，未执行维护安装 |
| 真实更高版本安装 | NOT_RUN | 尚需完成同账号管理员授权；不能据隔离测试宣称现场安装成功 |

修复源码已在本机部署目录生效，入口通过独立 PowerShell 调用加载该模块。原失败包保留，完成新的版本维护后可复用。原始日志和本机验证记录保存在本机 `evidence/desktop-update-fix-validation.json`，未提交账号或部署状态。

以下为 2026-10-08 的 v1.3.0 历史验收及公开源码副本检查。原始证据包含本机状态，保留在作者机器，没有上传到仓库。

## 作者本机 v1.3.0 验收

| 项目 | 结果 | 范围 |
|---|---|---|
| 更新链隔离逻辑 | PASS，49 项 | 官方来源、签名/包身份、缓存、重复/迟到结果、明确授权取消、安装/迁移/回滚异常；原生安装为夹具 |
| 更新原生窗口 | PASS，66 项 | 100%、125%、150%、200% 等效控件缩放及更新状态、重开行为 |
| 维护及回滚 | PASS，37 项 PowerShell + 9 项 C# | 任务状态备份、暂停后的准备路径、超时分类及恢复 |
| 原生维护/版本窗口 | PASS，7 / 11 项 | 分别核对维护状态和版本显示 |
| 健康契约 | PASS，22 项 | PowerShell 与 C# 判断一致 |
| 生命周期 | PASS，28 项 | 操作关联、任务和进程身份、成功/失败分支 |
| 实际桌面入口 | PASS | 启动、检查、关闭重开 |
| 实际官方包下载 | PASS | 下载中关闭重开仍接续，同一操作完成，现有 Desktop 保留 |
| 实际包及配套 Code 核验 | PASS | 293331146 字节 MSIX、有效官方签名、包身份及配套 Code 缓存 |
| 当前版本禁止重装 | PASS | 验收时官方与安装版本均为 Desktop 2.26454.2.0，配套 Code 2.1.293 |
| 布局修复 | PASS | 原先状态区遮挡主按钮；本机实际 200% 缩放下修复后间距 16 像素 |
| 受保护状态 | PASS | 10 项保护哈希、核心守护/运行程序和系统代理不变 |

下载包的本地 SHA256：`563E8E1D7CD340E65F89C6B336C2ED0F52CCBA07E60301DBD1C664F4ED3A6937`。该值用于本机下载后的一致性检测，不宣称为官方另行公布的校验值。以上版本号属于验收时点，不代表将来的最新发布。

## 未执行项目

| 项目 | 状态 | 原因或边界 |
|---|---|---|
| 真实更高版本 MSIX 安装及对应 UAC | NOT_RUN | 当时官方与本机版本一致，没有执行重装或降级 |
| 升级后的新本地 Code 会话、请求 TCP | NOT_RUN | 更新链和版本显示验收不能代替真实会话 |
| 睡眠、重新登录、24–72 小时运行 | NOT_RUN | 短时健康检查不能替代持续使用 |
| 跨机器部署、真实不同系统 DPI | NOT_RUN | 等效缩放夹具不等于跨机器原生验收 |

## 本次公开源码副本

公开副本将初始化段的两处固定 IP 和四处本机目录替换为示例；所有其他源码文件保持字节一致。同步前在公开副本进行 PowerShell/JavaScript/Python 语法检查、C# 编译及隔离回归，结果写入 [PUBLICATION-CHECKS.json](PUBLICATION-CHECKS.json)。这些检查没有对示例节点执行联网初始化，也没有把示例参数标为可部署。

`Test-ClaudeMaintenanceUiFixture.ps1` 需要本机选择的 `private/launcher-paths.txt`，并运行临时原生窗口；其他现场/故障注入测试应先阅读脚本，确认对正在使用的专用组件的影响。不要批量执行所有 `Test-*`。

## v1.4.6 哈希读取与健康恢复（2026-10-31）

完整 SHA-256 改为 1 MiB 顺序缓冲读取，保留 120 秒健康期限。缓冲边界、文件变更、缺失、并发写入回归通过；26 项双端健康契约和 13 项窗口回归通过。已安装 EXE 与实际窗口为 v1.4.6，后台恢复健康；代理与 Claude 进程连续，守护经受控重载后采用新 RunId。本机原始证据位于 private/health-latency-20261031，不公开。长期压力和睡眠唤醒不计入本次验证。
