# GQuota

macOS 菜单栏上的本机 AI 订阅额度监控：读取本机 CLI/IDE 凭证，查询各提供商配额，以快照形式展示与告警。

## Language

**UsageProbe**:
一家提供商的用量探测能力：给出当前 `UsageSnapshot`。
_Avoid_: Provider client, fetcher, scraper

**UsageSnapshot**:
某一提供商在某一时刻的用量探测结果（窗口列表 + `ProbeState` + 抓取时间）。
_Avoid_: Status, report, quota response

**ProbeState**:
一次探测结果的可用性语义（正常、陈旧、需登录、限流、不可用），不是 HTTP 状态码本身。
_Avoid_: Error, status code

**PollSession**（轮询会话）:
常驻的应用层会话：在门控允许时按提供商节奏调度探测、并发拉取并合并缓存、合流刷新、维护展示用快照连续性，并推送快照更新与跨档危险告警语义。
_Avoid_: UsageCoordinator, PollScheduler（作为会话本体时）, AppModel loop

**Poll gate**（轮询门控）:
是否允许发起网络探测的条件（例如未睡眠且网络可用）。由环境 adapter 提供状态，由轮询会话消费。
_Avoid_: Network check, connectivity service

**Critical alert**（危险告警）:
某提供商用量从非危险档首次进入危险档时的一次告警语义。投递策略（系统通知冷却、用户开关）与投递渠道（系统通知、VoiceOver）不属于该概念本身。
_Avoid_: Notification, UNUserNotification

**SnapshotPresentation**（快照展示）:
把一组 `UsageSnapshot`（及提供商展示目录、参考时间）折成菜单栏片段、无障碍文案、面板内容态与各行展示模型的应用层展示语义；不负责绘制 SwiftUI/AppKit。
_Avoid_: ProviderRowPresentation（作为独立真相源时）, AppModel display helpers, view model service

**ProviderRegistry**（提供商注册表）:
已配置提供商的有序目录：展示名、轮询间隔与退避、以及构造 `UsageProbe` 的工厂；是 Session 与 Presentation 共用的 catalog 真相源。
_Avoid_: configuredProviders switch forest, AppModel probe list

**ProbePipeline**（探测管线）:
在 `UsageProbe` 背后编排凭证解析、可选刷新、一至多步认证请求与结果到 `UsageSnapshot` 的映射；各提供商只提供步骤与解析适配。
_Avoid_: AuthenticatedRequest（作为对外 seam 时）, per-probe HTTP status trees

**CredentialMaterial**（凭证材料）:
探测所需的访问令牌生命周期：access token、是否过期、可选刷新；不含提供商特有旁路字段。
_Avoid_: raw auth JSON, token string alone

**CredentialMaterialSource**（凭证材料源）:
解析出 `CredentialMaterial` 的 seam；file / Keychain / SQLite / env+CLI 等为 adapter。
_Avoid_: four unrelated *CredentialSource APIs as the external truth

**Snapshot store**（快照存储）:
展示用 `UsageSnapshot` 的内存与磁盘连续性：软失败保留窗口、冷启动一律标陈旧；不存 token。
_Avoid_: merge rules scattered in the poll loop
