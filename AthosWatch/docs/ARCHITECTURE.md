# Athos 技术架构

> 适用代码基线：`main @ a5d3de3`
> 应用版本：`0807261219`
> 核对日期：2026-12-19
> 文档性质：当前实现说明
> 运行证据：见 [acceptance/0807261219/](acceptance/0807261219/) 与 [acceptance/REPORT.md](acceptance/REPORT.md)

本文所有路径相对 `AthosWatch/` 仓库根（即本目录的上一级）。标注约定：**当前实现**（`a5d3de3` 源码可定位）、**历史决策**（解释设计由来）、**未验证**（无对应环境证据）、**优化建议**（尚未批准）。本次文档整理未改动代码、未运行回归或设备验证；断言计数与设备结论引用既有验收材料。历史设计取舍见 [design/](design/) 与 [HANDOFF.md](HANDOFF.md)；页面与文案见 [INTERACTION.md](INTERACTION.md)；产品范围见 [PRODUCT.md](PRODUCT.md)。

配套图示（早期版本绘制，作直观辅助；消息通道与字段以 §10 为准）：[总体架构](diagrams/architecture.svg)、[录音交付](diagrams/audio-delivery.svg)、[内容流水线](diagrams/content-pipeline.svg)、[加入承诺事务](diagrams/commitment-create.svg)。

---

## 0. 基线、适用范围与架构不变量

**工程事实**（`project.yml`、`Shared/Domain/AppVersion.swift`）：双 Target — `AthosPhone`（iOS 17.0+）与 `AthosWatch`（watchOS 10.0+）；Swift 5.9；`MARKETING_VERSION = "0807261219"` 与 `AppVersion.current` 必须同串（`make promises` 断言）；`CURRENT_PROJECT_VERSION = "2"`。

五条不可破坏的架构不变量：

1. **正式承诺账本的真源在手表**：`Sources/Link/WatchLedger.swift` 持有 `CommitmentLedger` 与持久化 `ledger.json`；手机 `PromiseStore` 只消费权威 `LedgerSnapshot` 镜像，用于展示、提醒同步与回执处理。
2. **手机是内容生产与保存端**：原始录音经手机核验落盘后以 `Documents/Received/` 为主副本；手表原件的**自动清理**仅在回执核验通过且允许自动清理时执行（关闭自动清理/保护命中/清理失败时手表保留副本）；用户可在手表手动确认删除非写入中的原件（含待恢复文件），不要求回执。转写、话题整理、待办编辑、每日漫画、语音裁剪与文字稿导出都在手机完成。
3. **产物、用户修改与操作记录分层**：模型产物（转写、话题 digest、漫画）可重算；用户覆盖层（待办编辑/墓碑/手动新增/关联）不可重建；创建命令队列持久化并决定本机加入展示。任何「重新整理」不得覆盖用户资产。
4. **共享纯逻辑双端编译**：`Shared/Domain` 与 `Shared/Transport` 不依赖 SwiftUI / UIKit / AVFoundation，关键规则由命令行回归目标（如 `make promises`、`make topiccheck`、`make watchcheck`）离线验证；平台适配层与界面需 Xcode 构建、模拟器或真机验证。
5. **跨端只有 WatchConnectivity；页面路由只在本设备内存**：设备间业务一律经 `PhoneLink ↔ WatchLink` 与 `LinkProtocol`；`AppNavigation.route` 是手机会话内发布状态，不落盘；手表导航由 `WatchRoute` 枚举承担。

---

## 1. 系统上下文及双端职责

```mermaid
flowchart TD
    W[手表录音控制<br/>RecordingController] --> S[静音门控与切片写盘<br/>SonicGate / SegmentWriter]
    S --> WL[WatchLink]
    WL -->|音频 + 描述符| PL[PhoneLink]
    PL --> A[AudioLibrary<br/>Received 原件与转写记录]
    A --> T[转写与完整性审计<br/>LocalTranscriber]
    PL -->|落地回执 LandedReceipt| WL
    T -->|转写信封 TranscriptEnvelope| L[WatchLedger]
    T --> D[TopicStore 话题整理]
    D --> E[ActionEditStore 待办覆盖层]
    E --> O[CommandOutbox 创建命令队列]
    O -->|LinkCommand.create| L
    L -->|LedgerSnapshot 与 CommandReceipt| P[PromiseStore]
    O --> V[LocalCommitmentProjection 本机加入投影]
    P --> H[承诺页 PromiseHomeView]
    V --> H
    P --> R[ReminderSyncCoordinator → Apple 提醒事项]
    D --> C[DailyComicService 每日漫画]
    A --> X[TopicClipCoordinator / AudioClipExporter 语音裁剪]
    D --> X
    D --> TT[TopicTranscriptDocument 文字稿]
```

**手表侧**：录音会话与门控（`Sources/Session`、`Sources/Audio`）、本地录音管理（`Sources/UI/SegmentsView` 等）、正式承诺账本与同步（`Sources/Link`、`Sources/UI/PromisesView` 等）、每日漫画引导（`WeeklyReviewView`）。

**手机侧**：接收与转写（`Phone/Services/PhoneLink.swift`、`LocalTranscriber.swift`）、内容整理（`TopicStore`、`ActionEditStore`）、承诺命令与本机投影（`CommandOutbox`、`PromiseStore`、`LocalCommitmentProjection`）、语音/文字稿/漫画导出（`TopicClipCoordinator`、`AudioClipExporter`、`TopicClipCache`、`DailyComicService`）、提醒事项（`ReminderSyncCoordinator`、`ReminderSyncEngine`）、诊断（`ActiveIssueCoordinator`、`DiagnosticLog`、`LinkLog`）、界面（`Phone/UI`）。

---

## 2. 工程结构、Target 与运行环境

| 模块 | 关键源码 | 职责 | 修改后重点验证 |
|---|---|---|---|
| 手机会话与路由 | [AppNavigation.swift](../Phone/App/AppNavigation.swift)、[AthosPhoneApp.swift](../Phone/App/AthosPhoneApp.swift) | 4 Tab 根视图、跨 Tab 会话内路由、启动清理过期分享目录 | 编译 + 对应页面路由人工核对 |
| 手表入口与路由 | [RootView.swift](../Sources/App/RootView.swift)、[WatchRouter.swift](../Sources/App/WatchRouter.swift)、[AthosWatchApp.swift](../Sources/App/AthosWatchApp.swift) | 录音首页、导航、权限引导 | `make watchcheck` 仅覆盖 `WatchRouter`；`RootView`/`AthosWatchApp` 需 `make gen` 后 Xcode 构建与预览 |
| 手表录音控制 | [RecordingController.swift](../Sources/Session/RecordingController.swift) | 会话生命周期、授权、中断、保存结算 | `make enginecheck` 覆盖采集/门控/写盘；`RecordingController` 与后台会话需 Xcode 构建 + 真机验证 |
| 音频采集与门控 | [AudioCaptureEngine.swift](../Sources/Audio/AudioCaptureEngine.swift)、[SonicGate.swift](../Sources/Audio/SonicGate.swift)、[PowerLedger.swift](../Sources/Audio/PowerLedger.swift) | 采集、静音门控、功耗台账 | `make gate`、`make enginecheck` |
| 片段写盘与恢复 | [SegmentWriter.swift](../Sources/Audio/SegmentWriter.swift)、[MP4Compactor.swift](../Sources/Audio/MP4Compactor.swift)、[SegmentStore.swift](../Sources/Audio/SegmentStore.swift) | 写入队列、保护标记、恢复与清理 | `make segmentcheck` |
| 手表通信 | [WatchLink.swift](../Sources/Link/WatchLink.swift) | 音频交付、落地回执核验与清理、消息收发、快照推送 | 协议/策略由 `make commandcheck`、`make promises` 与 `make segmentcheck`（写盘/保护）间接覆盖；`WatchLink` 本体需 Xcode 构建与真机双端验证 |
| 手表账本 | [WatchLedger.swift](../Sources/Link/WatchLedger.swift) | 转写摄取、承诺变更、手动创建、回执、原子落盘 | 直接编译：`make watchcheck`、`make commandcheck`；策略回归：`make promises` |
| 手机通信 | [PhoneLink.swift](../Phone/Services/PhoneLink.swift) | 接收核验、落盘回执、转写调度、命令与转写回传、快照接收 | `make outboxcheck`（桩）、`make promises` |
| 手机录音库 | [AudioLibrary.swift](../Phone/Data/AudioLibrary.swift) | 原件索引、转写版本/失败/待删记录、排序 | `make feedcheck` |
| 转写执行 | [LocalTranscriber.swift](../Phone/Services/LocalTranscriber.swift)、[WhisperTranscription.swift](../Phone/Services/WhisperTranscription.swift)、[AudioNormalizer.swift](../Phone/Services/AudioNormalizer.swift) | 引擎选择、审计、补转、归一化 | 音视频真机/模拟器实测（无离线单测） |
| 话题整理 | [TopicStore.swift](../Phone/Data/TopicStore.swift)、[LocalTopicModelClient.swift](../Phone/Services/LocalTopicModelClient.swift)、[FoundationModelsTopicClient.swift](../Phone/Services/FoundationModelsTopicClient.swift) | 两阶段整理、断点、模型选择、快照失效 | `make topiccheck`、`make densitycheck` |
| 待办覆盖层 | [ActionEditStore.swift](../Phone/Data/ActionEditStore.swift)、[ActionEdit.swift](../Shared/Domain/ActionEdit.swift) | 编辑/墓碑/手动新增/关联、只读保护 | `make actioncheck` |
| 创建命令队列 | [CommandOutbox.swift](../Phone/Data/CommandOutbox.swift) | 持久命令、能力门控、重发、回执、换账本隔离 | 直接编译：`make outboxcheck`（真实 `CommandOutbox` + `ActionEditStore`，桩 `PhoneLink`）；协议对端：`make commandcheck` |
| 手机承诺 | [PromiseStore.swift](../Phone/Data/PromiseStore.swift) | 快照消费、乱序门控、完成/移除命令、游标 | `make promises`、`make commandcheck` |
| 本机投影 | [LocalCommitmentProjection.swift](../Shared/Domain/LocalCommitmentProjection.swift) | 状态映射、去重、补回待修复记录、统一计数 | `make projectioncheck` |
| 提醒事项 | [ReminderSyncCoordinator.swift](../Phone/Services/ReminderSyncCoordinator.swift)、[ReminderWriter.swift](../Phone/Services/ReminderWriter.swift)、[ReminderSyncPolicy.swift](../Shared/Domain/ReminderSyncPolicy.swift) | EventKit 适配、基线、指纹与策略 | `make promises`（策略纯逻辑） |
| 话题语音 | [TopicClipCoordinator.swift](../Phone/Services/TopicClipCoordinator.swift)、[AudioClipExporter.swift](../Phone/Services/AudioClipExporter.swift)、[TopicClipCache.swift](../Phone/Data/TopicClipCache.swift)、[TopicClip.swift](../Shared/Domain/TopicClip.swift)、[AudioClipPlan.swift](../Shared/Domain/AudioClipPlan.swift) | 切片计划、导出校验、缓存、串行预热 | `make clipcheck`、`make topicclipcheck`、`make coordinatorcheck`、`make mediacheck` |
| 每日漫画 | [DailyComic.swift](../Shared/Domain/DailyComic.swift)、[DailyComicService.swift](../Phone/Services/DailyComicService.swift)、[ComicCanvasView.swift](../Phone/UI/ComicCanvasView.swift)、[ComicRasterView.swift](../Phone/UI/ComicRasterView.swift) | 确定性分镜、指纹、渲染、缓存、位图展示 | `make comiccheck`、`make comicrender` |
| 诊断 | [ActiveIssueCoordinator.swift](../Phone/Services/ActiveIssueCoordinator.swift)、[DiagnosticLog.swift](../Shared/Domain/DiagnosticLog.swift)、[DiagnosticAck.swift](../Shared/Domain/DiagnosticAck.swift)、[DiagnosticAckStore.swift](../Phone/Data/DiagnosticAckStore.swift)、[LinkLog.swift](../Shared/Transport/LinkLog.swift) | 活跃问题推导、日志类告警查看/清空后消警、脱敏日志与保留策略 | `make issuecheck` |
| 传输契约 | [LinkProtocol.swift](../Shared/Transport/LinkProtocol.swift) | 消息结构、能力、快照与能力门控 | `make commandcheck`、`make outboxcheck`、`make promises` |

**「修改后重点验证」列读法**：注明「直接编译」或命令确已编入该模块源码的，属直接编译覆盖；注明「间接覆盖」「桩」「策略回归」的只是纯策略/契约验证，模块本体仍需 Xcode 构建或真机验证。例如 `make feedcheck` 只编共享分页测试入口、不直接编译 `AudioLibrary`；`make segmentcheck` 不直接编译 `SegmentStore`。

**依赖与配置**（`project.yml`）：WhisperKit（≥1.1.1）、mlx-swift-lm（≥3.33.0，产品 `MLXLLM`/`MLXLMCommon`/`MLXGuidedGeneration`）、swift-huggingface（≥0.9.0）、swift-transformers（≥1.3.0，`Tokenizers`）；仅手机 Target 链接模型依赖。手机 Bundle ID `com.kakaqiang.athos.phone`、仅竖屏；手表 `WKApplication = true`、`WKCompanionAppBundleIdentifier = com.kakaqiang.athos.phone`、`UIBackgroundModes = [audio]`、`WKBackgroundModes = [physical-therapy]`（后台会话 1 小时）。权限用途说明见 `Support/Info-Phone.plist` 与 `Info.plist`。`.xcodeproj` 由 `make gen`（XcodeGen）生成，不入库。

---

## 3. 核心领域模型与对象关系

| 对象 | 关键载体 | 身份与关系 |
|---|---|---|
| 录音片段 | `SegmentDescriptor`（共享）；`AudioLibrary.Item`（手机） | `segmentID` = 文件名；含 `startedAt/duration/bytes/digest` 与可选兼容字段 `sessionID/sequence/wallEndedAt/timelineSpans/timeZoneID/schemaVersion`；**媒体时间**用于转写与裁剪，**现实时间**用于展示与分天 |
| 转写 | `TranscriptChunk`、`TranscriptEnvelope`、`TranscriptSentence`（手机内部） | 句子 ID 绑定来源段与转写版本（含 `#r<revision>` 语义），用于证据引用、裁剪来源校验与版本失效 |
| 话题 | `TopicDisplayItem`、`TopicDaySnapshot`（[TopicTimeline.swift](../Shared/Domain/TopicTimeline.swift)）、digest | 话题引用句子 ID 列表 + 待办 + 证据；快照在来源/算法/会话完整性变化时 `isStale`，不展示半截旧话题 |
| 待办与覆盖层 | `ActionOverrideRecord`（[ActionEdit.swift](../Shared/Domain/ActionEdit.swift)）、`ResolvedActionItem` | `ActionOverrideRecord.id: UUID` 为覆盖记录持久化身份（`ActionEditStore` 方法参数 `localID` 指该 UUID）；`ResolvedActionItem.localID: UUID?` 是指向对应覆盖记录的真实字段（可空）；`ResolvedActionItem.id: String` 是**展示身份**——有覆盖记录时为 `record.id.uuidString`，否则为 `topicID#actionID`；`sourceActionID` 才是来源待办 ID（注意同名跨层不同义：`CommandOutbox.Record.sourceActionID`、`CreateCommitmentPayload.sourceActionID` 为覆盖记录 UUID，见 §9.3、§10.1）。含 `origin(generated/manual)`、`sourceTopicID/sourceActionID`、`originalText/editedText`、`due/dueCleared/deadlineText/deadlineEdited`、`isDeleted` 墓碑、`linkedCommitmentID`、`pendingCommandID`、`editVersion`、`evidenceSentenceIDs` |
| 承诺 | `Commitment`、`CommitmentLedger` | `id: UUID`（手动创建时由手机预分配为命令的 `commitmentID`）；含正文、截止时间、状态（active/done/dropped/superseded/needsConfirmation 等）、来源与原话证据 |
| 创建命令 | `CommandOutbox.Record`、`LinkCommand`、`CreateCommitmentPayload` | 一个待办同一时刻最多一条有效命令；重复点击复用同一 `commandID`/`commitmentID` 与冻结载荷 |
| 本机投影 | `LocalCommitmentSnapshot`、`LocalCommitmentProjection` | 只读派生视图，不落盘、不建第二份账本 |
| 提醒映射 | `ReminderSyncPolicy` 指纹 + 系统提醒 URL 标记；映射持久化在手机 | 仅用于同步决策，不是承诺真源 |
| 每日漫画 | `DailyComic`、`ComicPanel`、`ComicRenderResult` | 按 `dayKey + fingerprint` 缓存；输入由话题/摘要/待办/真实原话与来源签名组成 |

---

## 4. 数据所有权与持久化清单

| 数据 | 所属端与位置 | 写入者 | 性质与恢复 |
|---|---|---|---|
| 正式承诺账本 | 手表 `Documents/ledger.json`（`StoredLedger`：`snapshot`、`appliedRevisions`、`formatVersion`、`extractionIndex`、`ledgerSequence`、`processedSegments`、`ledgerID`、`manualSources`） | `WatchLedger` | **权威业务记录**（不可丢）；原子落盘，写失败回滚并回执；损坏先备份 `ledger.recovery-backup-*.json`，无法备份则只读保护 |
| 旧转写版本记录 | 手表 `Documents/transcriptRevisions.json` | `WatchLedger` 迁移/隔离 | 历史兼容；账本成为唯一权威后改名隔离为 `transcriptRevisions.<reason>-<stamp>-<suffix>.json` |
| 手表录音原件 | 手表 `Documents/Segments/*.m4a` + sidecar | `SegmentWriter`/`SegmentStore` | 交付前原件；受写入/恢复保护；自动清理仅在回执核验通过且自动清理开启时执行（关闭/保护命中/失败时保留）；用户可手动确认删除非写入中的原件（含待恢复文件） |
| 手机录音原件 | 手机 `Documents/Received/<段ID>.m4a` + sidecar | `PhoneLink`（`.part` 校验后原子 rename） | **不可重建的用户资产**（主副本；手表已清理时为唯一副本，未清理时手表可能留有副本）；删除需二次确认且影响关联功能 |
| 转写记录 | 手机 `Documents/transcripts.json` | `AudioLibrary` / 转写流程 | 可重转重建的派生数据，但保留版本、完整性与缺口；有恢复备份 `transcripts.recovery-backup-*.json` |
| 转写保护记录 | 手机 `Documents/failures.json`、`transcripts-pending-delete.json`、`transcripts-max-revisions.json` | `AudioLibrary` | 失败原因、删除墓碑（待删）与修订号下限（`revisionFloors`，防止删除/墓碑后版本倒退，不是保留上限）；`revisionFloors` 读取失败期间不写该文件 |
| 话题结果 | 手机 `Documents/conversation-topics-v2.json` | `TopicStore` | 可重新整理重算（与算法版本/校验器绑定）；损坏可重置重建（`resetCorruptStore`） |
| 整理断点 | 手机 `Documents/topic-organize-checkpoint-<dayKey>.json` | `TopicStore` | 可删续跑辅助；支持两阶段整理恢复 |
| 待办覆盖层 | 手机 `Documents/topic-action-overrides-v1.json` | `ActionEditStore` | **不可重建的用户资产**；读取/解码失败才进入只读保护，普通写盘失败回滚并保留 `lastError`；拒绝覆盖 |
| 创建命令队列 | 手机 `Documents/command-outbox-v1.json` | `CommandOutbox` | **持久用户操作记录与事务恢复依据**；损坏先备份，备份成功从空队列开始并提示，仅备份失败才只读；普通写盘失败回滚 |
| 手机承诺快照与游标 | 手机 `UserDefaults`：`athos.snapshot.ledger.v1`（最新快照缓存）与 `athos.snapshot.lastSequence` / `lastGeneratedAt` / `lastLedgerID` / `retiredLedgerIDs` / `legacySequence` / `legacyGeneratedAt` | `PromiseStore` | 快照缓存可由手表权威快照覆盖重建；游标单调防重启后倒退，旧账本记入退役集合防回退，不得手工清零 |
| 提醒事项映射与基线 | 手机 `UserDefaults`：`athos.reminderSync.mapping.v1`（承诺↔提醒映射与指纹）、`needsBaseline.v1`（基线标记）、`ledgerID.v1`（映射所属账本实例） | `ReminderSyncEngine` | 决定去重/更新/完成/移除与首次基线；丢失或换账本按基线策略避免批量补写；不是可随意清理的缓存 |
| 手表发送与清理偏好 | 手表 `UserDefaults`：`athos.link.sentSegments`（已发送集合）、`athos.link.sentAt`（发送时刻）、`athos.link.purgeLanded`（落地自动清理开关） | `WatchLink` | `WCSession` 已激活时，`syncPending()` 撤销缺发送时间戳或超过 180 秒的已发送记录并重新扫描本地文件，仅文件存在、未受写入/恢复保护、元数据有效且可编码才发送；发送集合丢失后合格文件也会重新发送（手机侧同目录原子接收幂等）；清理偏好缺失回落默认值 |
| 能力游标 | 手机 `UserDefaults`：`athos.outbox.capabilityLedgerID`、`athos.outbox.capabilityState.v2` | `CommandOutbox` | 账本实例、序号、能力与协议版本；冷启动恢复，避免把只读误判可写 |
| 设置偏好 | 手机 `UserDefaults`：`athos.settings.transcriptionMode`、`autoTranscribe`、`memoryRange`、`autoSyncCommitments`、`transcriptionGlossary` | `AppSettings` | 用户偏好；不改变业务真源 |
| 话题切片缓存 | 手机 `Library/Caches/TopicClips/v1/<opaque-key>/{audio.m4a, manifest.json}` | `TopicClipCache` | 可重建缓存；预算 256 MiB、单文件 32 MiB；写 staging 后校验字节与 SHA-256 |
| 漫画缓存 | 手机 `Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg` + `-thumb.jpg` | `DailyComicService`/`ComicCache` | 可重建缓存；100 MB 预算 LRU；仅清理当前指纹以外文件 |
| 分享/生成临时目录 | 手机 `tmp/AthosShare/<jobID>/`、`tmp/AthosComicStaging/<UUID>/` | `ShareFileStore` / `ComicCache` | 可淘汰临时文件；启动清理超过 24 小时的分享目录 |
| 外部数据 | Apple 提醒事项、系统照片图库 | 手机经 EventKit / PhotoKit | 用户资产；相册仅 `.addOnly`；提醒事项可被用户修改或删除 |

**分类原则**：① 不可重建的用户资产（录音原件、待办覆盖层、命令队列）；② 权威业务记录（手表账本、`manualSources`、能力游标）；③ 可重建的派生结果（转写、话题、漫画、切片缓存）；④ 临时文件。**不得**把命令队列、待办覆盖层或提醒映射当作普通缓存清理。`Subscription`/内存快照（如 `PromiseStore` 当前账本镜像）可由权威快照重新恢复。

**核心数据恢复速查**：

| 数据 | 真源 | 持久化位置 | 损坏/缺失时处理 | 可否重建 | 禁止操作 |
|---|---|---|---|---|---|
| 转写版本下限与删除墓碑 | 手机 `AudioLibrary` | `transcripts-max-revisions.json` / `transcripts-pending-delete.json` | 下限/墓碑写盘失败均取消删除、不删音频；删音频失败保留原件与 sidecar 并尽力撤销墓碑（写盘结果未复核）；删音频后正文/索引保存失败保留墓碑（音频已删、无法整体回滚），重启过滤旧记录并持续提示 | 仅可由现有录音重建，下限不可重算 | 手改下限或删墓碑导致版本倒退、已删录音复现 |
| 正式承诺账本 | 手表 `WatchLedger` | `Documents/ledger.json` | 损坏先备份 `ledger.recovery-backup-*.json`，无法备份则只读 | 不可从手机重建（手机只有快照镜像） | 用空账本覆盖、删除只读保护 |
| 手机录音原件 | 手机 `Received/` | `<段ID>.m4a` + sidecar | 校验失败不替换为空白；不可用提示无法播放 | 手表已清理后不可重建 | 覆盖/删除唯一副本 |
| 待办覆盖层 | 手机 `ActionEditStore` | `topic-action-overrides-v1.json` | 读/解码失败只读保护；写失败回滚内存 | 不可重建 | 只读时强行覆盖写 |
| 创建命令队列 | 手机 `CommandOutbox` | `command-outbox-v1.json` | 损坏先备份，备份成功从空队列开始；备份失败只读 | 未发送命令不可重建 | 不备份就用空队列覆盖 |
| 承诺快照与游标 | 手表快照 | `UserDefaults`（`athos.snapshot.*`） | 快照可重收；同账本游标存在时拒绝低序号/更旧快照；游标键缺失（如被清空）时 `lastSequence == nil`，快照按未绑定/无游标分支 `applyBusiness` 重新应用，可能回退业务状态 | 快照可重建，游标须持久单调 | 手改/清空游标或 `retiredLedgerIDs` 导致旧快照重新应用 |
| 提醒事项映射 | 手机 `ReminderSyncEngine` | `UserDefaults`（`athos.reminderSync.*`） | 映射缺失/损坏或换账本时清空映射并置 `needsBaseline` 重建基线，不批量补写历史、不删除系统提醒 | 可由账本与系统提醒重新建立 | 当普通缓存清理造成重复/漏同步 |
| 发送记录与清理偏好 | 手表 `WatchLink` | `UserDefaults`（`athos.link.*`） | 发送集合丢失后，符合发送条件的文件在下次 `syncPending()`（需 `WCSession` 已激活）重新发送（手机保留已有副本并补发回执）；偏好回落默认；保留本地原件的段仍留在发送集合，超时扫描将其发送记录撤销后重新扫描，仍须通过发送资格（`WCSession` 已激活、文件存在、未受写入/恢复保护、元数据有效且可编码）才重发 | 可重建 | 依赖其作为业务真源 |

---

## 5. 手表录音、切片与恢复

- **运行前提**：手表 App 作为 iPhone App 的伴随表 App 安装（`WKCompanionAppBundleIdentifier`），否则 `WCSession` 无法激活；后台持续录音使用 `WKExtendedRuntimeSession` + `WKBackgroundModes: [physical-therapy]`（后台会话上限 1 小时），同时声明 `UIBackgroundModes: [audio]`。真机长时间后台录音属**未验证**（本轮未执行）。
- **状态与门控**：`RecordingController` 管理监听会话（`GateState`、`levelDBFS`、`noiseFloorDBFS`、`recordedSeconds`、`sessionSeconds`、`isInterrupted`、`lastSessionSaveFailed` 等）。`SonicGate` 在语音能量持续超过噪声底时开门，静音不写盘；收场驻留默认 45 秒（`RecordingController.closeDwellSeconds`，避免把停顿切碎）；单片段上限 `maxSegmentSeconds = 600`；`PowerLedger` 仅做功耗估算，不参与业务真源。
- **切片写盘**：`SegmentWriter`/`SegmentStore` 写入 `Documents/Segments/*.m4a` 与 sidecar；写入中或待恢复文件由 `SegmentFilePolicy` 标记保护；`MP4Compactor` 处理封装收尾/损坏隔离。写盘失败在会话结算中置 `lastSessionSaveFailed`，界面不得显示「录音已保存」。
- **保护与清理**：`WatchLink` 发送前跳过写入中/待恢复文件；自动清理 `SegmentAutoPurge` 删除前再次核对写入/恢复保护（受保护 `.blocked`、删除失败 `.failed` 均保留原件）；用户手动删除走 `SegmentFileDeletion.delete`，只阻止写入中文件，待恢复文件可删；音频删除成功后尽力清除 sidecar 与 `.recovery`（`try?`，附属文件删除失败不改变主删除结果）。`ReceiptPolicy.verdict` 决定落地回执可否触发自动清理（见 §6）。
- **恢复**：异常中断的片段保留 `.recovery` 标记等待恢复或核验；待恢复文件不参与自动清理，但可由用户在二次确认后手动删除（`SegmentFileDeletion` 尽力清除 sidecar 与 `.recovery`）；手表端 `SegmentsView` 列出本地留存并可试听/删除。

关键源码：[RecordingController.swift](../Sources/Session/RecordingController.swift)、[SonicGate.swift](../Sources/Audio/SonicGate.swift)、[SegmentWriter.swift](../Sources/Audio/SegmentWriter.swift)、[WatchPolicy.swift](../Sources/UI/WatchPolicy.swift)。回归：`make gate`、`make enginecheck`、`make segmentcheck`、`make watchcheck`。

---

## 6. 音频跨端交付与删除授权

**交付路径（当前实现）**：

1. 手表仅当 `WCSession` 已激活时执行 `WatchLink.syncPending()`（未激活直接返回）：先 `reviveStaleSends(olderThan: 180)`（非定时器）撤销缺少 `sentAt` 时间戳或 `now - sentAt > 180` 的已发送记录；随后重新枚举本地 `.m4a`，仅符合发送条件（文件存在、未受写入或恢复保护、元数据可读且可编码）的文件才尝试发送（写入中/待恢复跳过，`readInfo` 无元数据或 `LinkPayload.envelope` 编码失败也跳过；因保护保留的原件在解除保护前继续跳过）。小段（≤ `LinkKey.smallPayloadLimit` = 56 000 字节）把音频放进 `userInfo[LinkKey.audio]` 经 `deliver` 发送：手机可达时 `sendMessage` 并要求回执 `ok == true`（仅 `ok == true` 才标记已发；手机明确拒收 `ok == false` 时**不标已发送也不转排队**，下次同步重试），仅通信错误或不可达才改 `transferUserInfo` 并标记已发；大段走 `transferFile(url, metadata:)`，描述符在 metadata 中（`LinkKey.payload` + `LinkKey.kind = "segment"`）。
2. 手机 `PhoneLink` 两条入口（字典音频 `handleIncoming` / 文件 `didReceive file`）汇合到同一接收逻辑：同目录先写 `.part-*`，校验文件存在、非空、可被 `AVAudioFile` 读取、字节数与时长符合描述符；已存在同一份可用原件时保留旧文件；校验通过后同目录原子 rename 到 `Documents/Received/<id>.m4a`，再 `accept(descriptor:at:)` 记录、调度转写。
3. 手机核验落盘后调用 `sendLanded(descriptor)`：发送前再次确认目标文件仍可用且仍是同一内容（`targetStillUsable` + `AudioIdentity`），回执字节数必须为正且等于描述符字节数，生成 `LandedReceipt(segmentID, at, bytes, digest)`（**没有 `outcome` 字段**）。可达时 `sendMessage` 并要求回执；手表明确拒绝（`ok == false`）只记录拒绝、保留原件、**不重新排队**；仅通信错误或不可达才在再次核验文件后 `transferUserInfo` 兜底。
4. 手表 `WatchLink.handle` 解码 `LandedReceipt` 后由 `ReceiptPolicy.verdict` 判定：
   - 字节数无效 / 与本地不符 / 摘要缺失或不符 → 保留原件并记为 `mismatch`；不删。
   - 本地原件仍在写入或待恢复保护中 → 保留原件记为 `keptLocal`。
   - 自动清理关闭 → 保留本地记为 `keptLocal`。
   - 允许清理 → `purge(segmentID)`；删除失败保留原件记为 `purgeFailed`，成功记为 `landed`。
5. 传输进度：`WatchLink` 通过 `applicationContext[LinkKey.transfer]` 推送 `TransferStatus`（`segmentID?`、`sentBytes`、`totalBytes`、`fraction`、`queued`、`phase(idle/queued/sending)`、`at`），手机 `PhoneLink.handle(context:)` 读取用于展示，**不承担业务真源**；与账本快照共用 context 时两个 key 一并保留。

**自动清理 vs 用户手动删除**（两套条件，不可混用）：

- **自动清理**（`ReceiptPolicy.verdict` + `SegmentAutoPurge.purge`）：手机已核验落盘 + 回执字节数与内容摘要与手表本地原件一致 + 本地不在写入/恢复保护 + 自动清理开启 + 删除成功，全部成立才移除原件；任一不满足保留原件并记录 `mismatch`/`keptLocal`/`purgeFailed`。系统传输完成或仅收到回执但未核验均不构成删除依据。重复回执对**本地文件清理结果**幂等（`purge` 对已不存在文件返回 `.missing` 并清掉 `sent`/`sentAt` 残渣；已删除文件再收回执按本地 size=0 判 `sizeMismatch`，不误删他物），但这不代表承诺回执或界面反馈状态幂等；`keptLocal`（自动清理关闭或受保护）不调用 `purge`，该段仍留在 `sent`/`sentAt` 中，后续 `syncPending()` 超时扫描会将其撤回并尝试重发（手机保留已有副本并补发回执）：撤回后仍须文件存在、未受写入或恢复保护且元数据有效才真正重发，复检时仍在保护中的原件继续跳过、解除保护前不会再发。
- **用户手动删除**（`SegmentFileDeletion.delete`，由详情页二次确认触发）：只阻止正在写入（`.writing`）的文件；不要求回执、字节或摘要，待恢复（`.recovery`）文件允许删除；音频删除成功后尽力移除 sidecar 与 `.recovery` 标记（`try?`，附属文件删除失败不改变主删除结果），音频删除失败保留原文件与 sidecar。

**即时通道拒绝与通信错误分支**（§10 共用）：

| 消息 | 即时通道明确拒绝（`ok == false`） | 通信错误 / 不可达 |
|---|---|---|
| 小音频（Watch → Phone） | 不标记已发送，下次 `syncPending` 重试；不转排队 | 改 `transferUserInfo` 并标记已发送 |
| `LandedReceipt`（Phone → Watch） | 只记录拒绝，保留原件，不重新排队 | 复核文件后 `transferUserInfo` 排队 |
| `TranscriptEnvelope`（Phone → Watch） | 改 `transferUserInfo` 排队 | 改 `transferUserInfo` 排队 |
| `LinkCommand`（Phone → Watch） | 仅 `transferUserInfo`，无即时确认分支 | — |

关键源码：[WatchLink.swift](../Sources/Link/WatchLink.swift)、[PhoneLink.swift](../Phone/Services/PhoneLink.swift)、[LinkProtocol.swift](../Shared/Transport/LinkProtocol.swift)。回归：`make segmentcheck`（真实文件与写入失败注入）、`make watchcheck`（回执/保护策略）、`make enginecheck`。

---

## 7. 转写、完整性审计与版本控制

```text
音频入库（Received）
→ 自动触发（AppSettings.autoTranscribe == true）或手动「重转」
→ AudioNormalizer 归一化
→ LocalTranscriber.transcribe 引擎选择（读 AppSettings.transcriptionMode）
→ TranscriptAudit 覆盖/缺口/置信度/时间审计，必要时缺口补转
→ 任务身份与来源复核（PhoneLink.taskIsCurrent）
→ 版本化写入 transcripts.json（失败原因 / 待删墓碑 / 修订号下限）
→ 回传 TranscriptEnvelope 给手表（WatchLedger.ingest 提取承诺）
→ 通知 TopicStore 重新整理 / 界面刷新
```

- **模式与路径**：`TranscriptionMode.local`（默认）优先 WhisperKit large-v3（端侧，首次下载约 620 MB；不走提示词，避免破坏词级时间戳），词级时间审计不完整时保留候选并尝试 Apple 端侧（iOS 26+ `SpeechAnalyzer`；低版本走系统 `SFSpeechRecognizer` 分窗且 `requiresOnDeviceRecognition = true`）；`SpeechAnalyzer` 仅在 `mode == .local && #available(iOS 26.0, *) && !forceServer` 尝试。`server` 路径是「系统转写」模式（由 Apple 系统语音服务处理，**可能联网上传音频，源码无法保证该模式下音频不离开设备**）及 DEBUG `-serverASR` 排查开关。分窗 `windowed` 中 `forcedServer = forceSystem || forceServerRequested`、`onDevice = !forcedServer`，输出 `engine = onDevice ? "on-device" : "server"`：本机转写走系统分窗兜底时 `onDevice = true` 标 `on-device`；系统转写与 `-serverASR` 强制 `server`（固定 `server` 标记）。本机模式若设备不支持端侧识别直接报错，不会静默改走联网识别。凡走 Apple 识别路径（本机兜底或系统转写）都需先通过 `requestAuthorization()`，未授权时保留已有 WhisperKit 候选（无候选则失败）；WhisperKit 全程端侧、不依赖该授权。术语表通过 `contextualStrings` 传入 Apple 识别请求（`SpeechAnalyzer` 与分窗 `SFSpeechURLRecognitionRequest` 均生效，系统转写同样生效）。`LocalLLMTopicClient`（文件 `LocalTopicModelClient.swift`，Qwen3-4B/MLX）属于话题整理模型，与 ASR 可用性无关。
- **审计与缺口**：`TranscriptAudit` 指标包括语音覆盖率、缺口数量/时长、低置信度比例、无效/乱序词级时间；缺口补转以分窗序列执行并记录失败/静默/成功数量；转写记录保存 `chunks`、`revision`、`complete`、`gaps`、`engine` 等，界面对「部分转写」与「识别了文字但未能核对全段」分别提示。
- **版本与旧任务保护**：每次转写/重转保存为修订并递增版本；`AudioLibrary` 的 `transcripts-max-revisions.json` 存 `revisionFloors`（每个 `segmentID` 已见的修订号下限，不是保留上限）。删除分阶段：① 先计算并保存下限 `saveRevisionFloors()`，失败（含 `revisionFloorsReadFailed`）直接取消删除、不删音频；② 写待删墓碑 `transcripts-pending-delete.json`，失败仅撤销内存标记并取消、不删音频；③ 删除音频与 sidecar，音频删除失败保留原件与 sidecar 并尽力撤销墓碑（`savePendingDeletes()` 结果未复核）；④ 音频删除成功后移除内存记录并取消导出、清分享临时目录、使相关日期漫画失效；`saveRecords()` 失败**无法回滚已删音频**，保留墓碑使重启后过滤旧记录并持续提示（结束时移除墓碑的 `savePendingDeletes()` 结果未复核）。下限与墓碑防止删除/墓碑后迟到转写把版本倒退或让已删录音复现。`PhoneLink.taskIsCurrent(descriptor:at:identity:token:)` 在异步转写各写入点前核对目标文件（路径、身份、大小/摘要或身份标识、token）仍是同一段；录音被删除或替换后旧任务结果不写回。
- **转写回传手表**：`PhoneLink.send(_ payload:for:)` 在手机可达时 `sendMessage` 并要求回执；手表回 `ok == false`（未可靠落盘）或通信错误（`errorHandler`）时改 `transferUserInfo` 排队，不可达时直接 `transferUserInfo`；手表 `WatchLink.handle` 先尝试解码 `TranscriptEnvelope`，再交给 `WatchLedger.ingest`（按 `revision` 版本门控、去重、保留已有承诺、记录来源与回执），`onTranscript` 结果决定回复 `ok`。
- **来源校验**：转写与录音文件的来源摘要（`sourceDigest`、`mediaDuration`、`verified`）决定能否按句裁剪与创建切片缓存；缺少可验证来源的旧转写可阅读但禁止按句裁剪。

关键源码：[LocalTranscriber.swift](../Phone/Services/LocalTranscriber.swift)、[WhisperTranscription.swift](../Phone/Services/WhisperTranscription.swift)、[AudioLibrary.swift](../Phone/Data/AudioLibrary.swift)、[PhoneLink.swift](../Phone/Services/PhoneLink.swift)、[WatchLedger.swift](../Sources/Link/WatchLedger.swift)。回归：转写引擎无离线单测；历史真机打通记录见 HANDOFF §13.7–13.8；本轮未复测。

---

## 8. 话题整理、待办覆盖层与来源追溯

- **整理流程**：`TopicStore` 读取当天转写、音频与设置，按天自动/手动整理。采用两阶段语义整理与断点续跑（`topic-organize-checkpoint-<dayKey>.json`，旧版单文件 `topic-organize-checkpoint.json` 为历史兼容）；模型提供者顺序为**本机 Qwen3-4B（MLX）**（`LocalLLMTopicClient`，文件 `LocalTopicModelClient.swift`，引导解码约束到 JSON Schema）→ 系统 `FoundationModels`（`FoundationModelsTopicClient`，可用时）→ 失败降级并提示；两者可用性分别判断。整理结果经 `TopicDigestValidator` 校验（证据句合法、待办证据可追溯等）后写入 `conversation-topics-v2.json`；算法版本常量 `algorithmVersion` 参与失效判断（当前为 v5：摘要逐项分号覆盖、跟进清单一项一条、单话题最多 15 条/摘要 280 字，`TopicEvidenceGuard.normalizedDateWords` 将「下个礼拜三/下个周三」归一为「下周三」，且 `semanticTokens` 不再把「下个礼拜三」拆出「下个」token）。
- **失效规则**：话题快照绑定来源句子、转写版本、会话完整性指纹与算法版本；任一变化（新增/删除/重转、缺片/重复片序/旧协议、算法升级）使旧 digest 失效：不展示旧摘要/待办，界面提示重新整理。缺失句子的损坏话题不拼接展示。
- **用户覆盖层**（[ActionEdit.swift](../Shared/Domain/ActionEdit.swift)）：`ActionEditStore`（`@MainActor`）维护 `topic-action-overrides-v1.json`。
  - `update` 仅改正文与截止时间，保留 `dueCleared` 等字段；`due == nil && dueCleared` 写 `true`，重新设置日期清空；`createManual` 支持 `dueCleared`；`delete` 写墓碑而非物理删除；`setPending`/`setLinked` 维护与命令/承诺的关联。
  - **三层身份规则**（写入路径不能套用宽松恢复规则）：① **身份字段区分**：`ActionOverrideRecord.id: UUID` 为持久化覆盖记录 UUID（`ActionEditStore` 参数 `localID` 同）；`ResolvedActionItem.localID: UUID?` 指向对应覆盖记录（可空）；`ResolvedActionItem.id: String` 是**展示身份**——有覆盖记录时为 `record.id.uuidString`，无覆盖记录时为 `topicID#actionID`；`sourceActionID` 才是来源待办 ID。展示身份不得用于来源追溯、覆盖记录查找或命令关联。**同名跨层差异**：`ActionOverrideRecord.sourceActionID`/`ResolvedActionItem.sourceActionID: String?` 为来源待办 ID；`CommandOutbox.Record.sourceActionID: UUID?` 与 `CreateCommitmentPayload.sourceActionID: UUID` 为覆盖记录 UUID（`submitCreate(sourceActionID:)` 由调用方传入 `record.id`，供 `ActionEditStore` 定位待办等待标记及手表侧去重）。② **精确匹配** `ActionOverlay.matches`：先要求 `sourceTopicID == topicID && sourceActionID == action.id`；随后若 `originalText` 存在且规范化后非空，规范化相同即匹配，否则要求记录与待办双方 `evidenceSentenceIDs` 均非空且有交集（无交集或缺证据不匹配）；**若 `originalText` 缺失或规范化为空，则来源双 ID 一致即匹配（直接返回 true）**。`ActionEditStore.ensureRecord` 接收 `TopicActionItem` 的重载只在当天 `dayKey` + `origin == .generated` 候选中用该规则：候选 >1 报冲突拒绝、唯一候选为墓碑报「已被删除」拒绝、0 候选才新建；接收 `ResolvedActionItem` 的重载先在 `records` 中按 `item.localID`（同 `dayKey` 且未删除）查找，手动待办（`isManual`）未命中直接返回 nil，非手动再按 `sourceActionID` 走上述重载（`ensureRecord` 没有单独按 UUID 的重载，按 UUID 查表只在该 `ResolvedActionItem` 重载内部进行）。③ `ActionOverlay.resolve` 先按精确匹配分配（多条命中视为歧义不分配），剩余记录才按当天规范化正文双向唯一匹配恢复；活动编辑与墓碑共同参与唯一性判定；歧义时不隐藏、不套用旧编辑，进入「待重新关联」（`ResolvedActionItem.needsRelink`）。
  - **加入承诺的截止时间**：`TopicTimelineView.submitJoin` 优先取 `record.due`；若为 nil、`dueCleared != true` 且 `deadlineText` 非空，则用 `ChineseDueParser().parse(deadline, reference: 所选录音日 12:00)` 得到 `due` 再入队；明确清除后不再回填。界面说明「只有你明确填写的时间才会写入承诺…」与此执行逻辑存在差异，属当前实现限制（见 PRODUCT §10）。
  - 受保护条件：`blocksSourceAction(id)` 在存在 `waiting/pending/needsRetry/needsLink` 命令时为真，禁止编辑/删除；`failed` 解除保护。覆盖层仅读取/解码失败进入只读保护（`storeReadOnly`），普通写盘失败回滚内存并保留 `lastError`，错误持续展示。
- **展示排序**：`TopicTimelineOrder.newestFirst`（`startAt` 降序、`endAt` 降序、`id` 降序）只作用于视图层；`TopicTimelineLayout.snapshot` 仍按时间正序生成快照。日期密度（`TopicDayDensity`/`TopicDensityRules`）仅按已整理内容数量分级，待整理/失败/过期不伪造数量。话题页与录音页瀑布流统一按天分组（`LazyVStack`，默认 `DayFeedPaging.defaultPageSize = 7`，滑到底 `nextLimit` 追加 7 天，定位用 `limitToInclude` 补齐；话题页 `visibleDayCount`/`feedDays`/`visibleFeedDays`，卡片圆角 16 + 轻阴影）；`WeekDensityStrip` 用 `DragGesture` 左右滑切周、`LongPressGesture` 展开月视图，`MonthDensitySheet` 用 `DragGesture` 左右滑切月。

关键源码：[TopicStore.swift](../Phone/Data/TopicStore.swift)、[ActionEditStore.swift](../Phone/Data/ActionEditStore.swift)、[ActionEdit.swift](../Shared/Domain/ActionEdit.swift)、[TopicDigest.swift](../Shared/Domain/TopicDigest.swift)。回归：`make topiccheck`、`make actioncheck`、`make densitycheck`、`make feedcheck`。

---

## 9. 承诺账本、命令队列与本地投影

### 9.1 手表账本（正式真源）

- `WatchLedger` 持有 `CommitmentLedger`、`ledgerID`、`ledgerSequence`、`processedSegments`、`extractionIndex`、`manualSources`；每次业务变更原子写 `ledger.json`（`StoredLedger` 同时携带 `snapshot`、`appliedRevisions`、`extractionIndex`、`ledgerSequence`、`processedSegments`、`ledgerID`、`manualSources`）。写盘失败回滚内存并返回/回执 `saveFailed`。
- `ingest(_ transcript:)`：按转写修订版本门控（旧/重复版本幂等），提取承诺、保留已处理标记与来源记录，再 `push()` 账本快照。
- `apply(_ command:)`：先记录 `lastHandledCommandID = command.commandID`；若账本不可写（`ledgerWritable == false`），有 `commandID` 时记 `readOnly` 回执、`push()` 后返回，不进入动作分支；`LinkCommand.Action` 为 `drop`、`complete`、`create`（`create` 进入 `applyCreate`）；旧版 `confirm` 仅兼容解码，收到时记 `rejected` 回执并 `push()`，当前手表不执行。
- `applyCreate` 校验顺序：`commandID` 与 `createPayload` 存在（缺失只记日志「忽略并回推快照」并 `push()` 回推当前快照，不产生回执）→ `protocolVersion == 2`（否则 `rejected/protocolUnsupported`）→ `targetLedgerID` 存在（`missingTargetLedger`）且等于当前 `ledgerInstanceID`（否则 `expired/ledgerChanged`）→ 正文非空且 ≤200 字（`invalidPayload`）→ `manualSources` 去重（同来源/命令且幂等指纹一致返回 `success` + 已有 `resolvedCommitmentID`；指纹包含覆盖记录 UUID（`payload.sourceActionID`，非来源待办 ID）、规范化正文、截止毫秒、来源日与编辑版本；指纹不同 `rejected/sourceConflict`）→ 同承诺 ID 已存在（同为本机手动且规范化正文一致才补来源返回 `success`，否则 `rejected/identityConflict`）→ `matchingOpenMine(action:due:)` 命中「本人 + 进行中 + 规范化正文相同 + 截止时间毫秒相同」的开放承诺时先持久化来源映射再返回 `alreadyHandled/similarExisting` + `resolvedCommitmentID`（不重复创建）→ `ledger.createManual` + `ledgerSequence + 1` + `persist()`（失败回滚并 `saveFailed`）→ `success`。

### 9.2 手机 `PromiseStore`（权威快照消费）

`PromiseStore` 只消费 `LedgerSnapshot`：用 `SnapshotCursor`（`lastSequence`、`lastGeneratedAt`、`lastLedgerID`、`retiredLedgerIDs`、旧协议 `legacyLastSequence`/`legacyLastGeneratedAt`）与 `SnapshotApplyGate.decide` 决定如何应用；业务应用、仅消费回执、初次恢复与忽略分离，避免只读回执或乱序快照误改业务状态。`hasLedger = hasRestoredLedger || hasReceivedSnapshot` 表示内存是否已有账本；`hasAck` 由 `pending` 与队列待回执命令（`extraCommandIDs`）对照快照的 `acknowledgedCommandID(S)`/`commandReceipts` 得出。

**现代协议快照（带 `ledgerID`）决策表**：

| 场景 | `decide` 结果 |
|---|---|
| 尚未绑定账本实例（`lastLedgerID == nil`，首份现代快照） | `applyBusiness(ledgerChanged: false)` |
| 同账本，带序号且 `lastSequence == nil`，或 `sequence > lastSequence` | `applyBusiness(ledgerChanged: false)` |
| 同账本，带序号 `sequence == lastSequence` 且 `!hasLedger` | `restoreInitial`（用快照恢复内存投影） |
| 同账本，带序号 `sequence == lastSequence` 且 `hasLedger`；或 `sequence < lastSequence` | `hasAck ? applyReceiptOnly : ignore` |
| 同账本，无序号且 `lastGeneratedAt == nil`，或 `generatedAt > lastGeneratedAt` | `applyBusiness(ledgerChanged: false)` |
| 同账本，无序号且 `generatedAt == lastGeneratedAt` 且 `!hasLedger` | `restoreInitial` |
| 同账本，无序号且同/更旧 `generatedAt`（同且 `hasLedger`，或 `generatedAt < lastGeneratedAt`） | `hasAck ? applyReceiptOnly : ignore` |
| 不同账本实例且 `ledgerID` 已退役 | `hasAck ? applyReceiptOnly : ignore` |
| 不同账本实例且未知（换表/重装） | `applyBusiness(ledgerChanged: true)`（退役旧实例、清空序号） |

**旧协议快照（无 `ledgerID`）决策表**：

| 场景 | `decide` 结果 |
|---|---|
| 已有现代账本游标（`cursor.lastLedgerID != nil`） | `hasAck ? applyReceiptOnly : ignore`（绝不覆盖现代账本） |
| 无 `lastLedgerID`，带 `ledgerSequence` 且 `legacyLastSequence == nil` | `applyBusiness(ledgerChanged: false)` |
| 无 `lastLedgerID`，带 `ledgerSequence` 且 `sequence > legacyLastSequence` | `applyBusiness(ledgerChanged: false)` |
| 无 `lastLedgerID`，带 `ledgerSequence`、`sequence == legacyLastSequence` 且 `!hasLedger` | `restoreInitial` |
| 无 `lastLedgerID`，带 `ledgerSequence` 且同序号但 `hasLedger` / `sequence < legacyLastSequence` | `hasAck ? applyReceiptOnly : ignore` |
| 无 `lastLedgerID`，无序号且 `legacyLastGeneratedAt == nil` | `applyBusiness(ledgerChanged: false)` |
| 无 `lastLedgerID`，无序号且 `generatedAt > legacyLastGeneratedAt` | `applyBusiness(ledgerChanged: false)` |
| 无 `lastLedgerID`，无序号且 `generatedAt <= legacyLastGeneratedAt`（**含时间相同且 `!hasLedger`**） | `hasAck ? applyReceiptOnly : ignore`（**不进入 `restoreInitial`**） |

`processReceipts` 消费 `commandReceipts`；完成/移除由 `relay(_:_:)` 构造 `LinkCommand` 经 `PhoneLink.send(_:)`（`transferUserInfo`）发送；游标持久化在 `UserDefaults`。**能力刷新门控的适用范围**：`SnapshotApplyGate.allowsCapabilityRefresh`（同账本、同序号/无序号规则匹配、生成时间不早于游标）只在 `.ignore`（为真时 `consume(updateCapabilities: true, acceptLedgerChange: false)`）与 `.applyReceiptOnly`（作为 `consume(updateCapabilities: ...)` 的参数）两个分支前置使用；`.restoreInitial`/`.applyBusiness` 正常业务应用与初次恢复分支**不经此门控**，写游标并替换账本后直接调用 `CommandOutbox.consume(snapshot:)`（默认 `updateCapabilities: true, acceptLedgerChange: true`），能力状态由队列独立持有的 `CapabilityCursor` + `CapabilityRefreshGate` 单调判定。

### 9.3 `CommandOutbox`（手工加入事务）

```mermaid
stateDiagram-v2
    [*] --> waiting: submitCreate 持久化并登记待办 pendingCommandID
    waiting --> waiting: hold（从未发送；隔离演示/能力或协议不足/只读/待绑定，不满足条件）
    waiting --> pending: attemptSend（来源标记匹配、能力满足、绑定当前账本）
    waiting --> [*]: cancel 成功移除记录（未发送）
    waiting --> failed: 来源缺失或标记不一致 / 换账本 / 收到 expired、rejected、notFound，或 alreadyHandled 缺 resolvedCommitmentID
    waiting --> needsRetry: readOnly / saveFailed 回执
    waiting --> needsLink: success/alreadyHandled 但本机关联或队列写盘失败，或 confirm 内当前账本未确认（防御分支）
    waiting --> [*]: 收到 success/alreadyHandled（含 resolved）并确认成功、移除记录
    pending --> failed: expired / rejected / notFound / alreadyHandled 缺 resolvedCommitmentID / 发送前换账本或来源不一致
    pending --> needsRetry: readOnly / saveFailed 回执
    pending --> needsLink: success/alreadyHandled 但本机关联或队列写盘失败，或 confirm 内当前账本未确认（防御分支）
    pending --> [*]: 确认成功（setLinked 与队列移除均成功）
    needsRetry --> pending: 冷却/恢复后重发同一 commandID
    needsRetry --> failed: 同 pending 的失败回执分支；发送前换账本或来源不一致
    needsRetry --> needsRetry: 同 pending 的 readOnly / saveFailed 回执
    needsRetry --> needsLink: 成功回执但关联/队列写盘失败，或 confirm 内当前账本未确认（防御分支）
    needsRetry --> [*]: 确认成功并移除记录
    needsLink --> [*]: 补写关联/确认成功并移除记录（含用本地已保存 resolved ID 核对 alreadyHandled）
    needsLink --> failed: 换账本 ledgerChanged / 来源待办不存在
    failed --> [*]: 终态（rejoin 追加新的 waiting 记录）
```

状态图为**主要路径与已枚举异常分支**；写盘失败降级、回执边界与起始条件以本节下文为准。

- **入队**：`submitCreate` 先经事务 `commit` 持久化 `waiting` 命令（冻结 `CreateCommitmentPayload`、预分配 `commitmentID`、绑定已知 `targetLedgerID`），再 `ActionEditStore.setPending` 登记待办等待标记；队列 `commit` 写盘失败即回滚内存不发送（不留记录）；`setPending` 失败按三种结果降级：① 回滚队列（移除新记录并恢复被替换的失败记录）写盘成功 → 新记录撤销；② 回滚写盘失败但终态写盘成功 → 记为 `.failed(localPendingFailed)` 防重启后自动发送；③ 回滚与终态写盘均失败 → 直接从内存移除该记录（磁盘残留的 `waiting` 记录下次启动由 `reconcileOnLoad` 按等待标记未登记终止）。同一待办重复点击复用同一命令。
- **发送前校验**：`attemptSend` 必须同时满足：命令非终态、`sourceActionID != nil`（`Record.sourceActionID` 为覆盖记录 UUID，非来源待办 ID）且 `ActionEditStore.activeRecord(forSourceAction:)?.pendingCommandID == commandID`、能力满足（`supportedCommandActions` 含 `create`、`commandProtocolVersion == LinkCapability.currentProtocolVersion`、`ledgerWritable`）；未绑定目标账本（`targetLedgerID == nil`）仅当 `manual == true`（首次点击/用户重试）且 `currentLedgerID != nil` 才绑定当前账本并先 `commit` 再发送，否则保持 `waiting`（「已加入 · 仅本机」）。发送不要求 `WCSession` 当前可达：落盘为 `pending` 后调 `PhoneLink.send(command)`（`transferUserInfo` 排队）。来源缺失或等待标记不一致立即置 `.failed(localPendingFailed)` 且不发送——**即使写盘失败也强制内存终态**，避免后续补发；发送前发现已绑定目标与当前账本不一致（`currentLedgerID != nil && target != current`）置 `.failed(ledgerChanged)`，**仅写盘成功才清待办等待标记**，写盘失败按普通事务回滚、保留原记录与等待标记，下次再校验（`pending`/`needsRetry` 每次重发前同样校验）；不向错误账本发送。
- **能力与游标**：队列用独立 `CapabilityCursor` + `CapabilityRefreshGate` 按（账本、序号、生成时间）单调推进并持久化（`UserDefaults` 两个 key），乱序旧快照不回退；快照分支传入的 `updateCapabilities` 按 §9.2 规定（仅 `.ignore`/`.applyReceiptOnly` 用 `allowsCapabilityRefresh` 前置门控，业务/恢复分支默认更新并由队列游标最终判定）；条件不满足时 `hold`：从未发送保持 `waiting`（可取消）；已发送的 `pending` 保持 `pending`、`needsRetry` 保持 `needsRetry`（**不互相降级**、也绝不退回可取消态），仅用内存 `retryNotBefore` 退避（`pending` 等 8 秒、`needsRetry` 等 3 秒）且不改 `lastSentAt`，能力恢复时立即重试。
- **超时重发**：`pending` 超过 `pendingResendTimeout`（默认 8 秒）由独立可取消调度任务重发**同一 `commandID` 与冻结载荷**，不依赖新快照；冷却 `retryCooldown`（默认 3 秒）用于只读/保存失败后的 `needsRetry` 重试。
- **回执处理**：`waiting`/`pending`/`needsRetry` 均进入同一回执处理（不是仅已发送状态）。只接受「命令目标账本 = 回执来源账本 = 当前有效账本」；`success` 走 `confirm(resolvedCommitmentID ?? commitmentID)`；`alreadyHandled` 有 `resolvedCommitmentID` 才走 `confirm`，缺 `resolvedCommitmentID` 时直接 `terminate` 为 `failed`（`sourceConflict` 提示「这条待办已经加入过，请刷新」，否则「操作未生效：这条待办已处理」）——该缺 resolved 终止规则**仅适用于普通等待及在途状态（`waiting`/`pending`/`needsRetry`）**；已处于 `needsLink` 的记录只接受与记录一致的 `success`/`alreadyHandled`（回执缺 `resolvedCommitmentID` 时用本地已保存的 `resolvedCommitmentID` 补足核对，一致即继续 `confirm`，不一致忽略且不回退）；`confirm` 中 `ActionEditStore.setLinked` 与移除队列记录均成功才结束（无来源待办时直接移除记录），`setLinked` 失败或队列移除写盘失败保留 `needsLink`（写盘失败时强制内存 `needsLink`，可重试补写关联、不重发命令）；`confirm` 内 `currentLedgerID == nil` 的防御分支保留 `needsLink`（正常 `consume` 回执入口已要求回执来源账本/目标账本/当前账本一致）；`confirm` 发现 `currentLedgerID != target` 时尝试写 `.failed(ledgerChanged)`，成功才清等待标记，写盘失败返回 false、保留记录与标记且不强制终态；`needsLink` 为业务成功吸收态，迟到/乱序的失败、只读、保存失败回执不回退；`readOnly`/`saveFailed` → `needsRetry` 并保持待办保护；`expired`（含 `ledgerChanged`）/`rejected`/`notFound` → `failed` 并保留原因码。`failed` 为吸收态，不再处理后续回执。回执滚动丢失时，仅当记录为 `.pending` 或 `.needsRetry`（`waiting` 不合成）、目标账本 = 快照账本 = 当前账本、同 `commitmentID` 的承诺已在快照中、`isManual` 且规范化正文一致时，`consume` 生成 `success(reasonCode: "reconciled", resolvedCommitmentID: existing.id)` 合成回执并按同一确认路径处理，不重发命令。
- **取消与重新加入**：`canCancel` 仅对从未发给手表（`lastSentAt == nil`）、仍为 `waiting`、待办存在且标记匹配、队列与覆盖层可写的命令开放；取消时先 `actionStore.setPending(localID: source, commandID: nil)`（失败保持原状），再从队列移除记录（**不是转 `failed`**）；若队列移除写盘失败，尝试用 `_ = actionStore.setPending(localID: source, commandID: commandID)` 回写等待标记，**该二次写盘结果未检查**——若再失败，待办等待标记丢失而队列记录仍在（下次发送前来源校验不通过会转 `failed`）。`rejoin(commandID:)` 在一个 `commit` 中移除旧失败记录并追加新 `waiting` 记录（新 `commandID`/`commitmentID`），登记新等待标记，写盘失败回滚；回滚失败时内存强制 `.failed`。
- **启动核对**：`reconcileOnLoad()` 对 `sourceActionID == nil` 置 `.failed(sourceMissing)`；对等待标记未登记当前命令（且非 `needsLink`）的已发送 `pending/needsRetry` 记录直接 `.failed(localPendingFailed)` 且**不补写**等待标记；对 `waiting` 只终止标记确实未登记或来源不存在/已删除的记录；`needsLink` 遇换账本转 `failed(ledgerChanged)`，遇来源待办不存在终止；核对后 `persist()` 失败回退时合并保留已判定 `.failed` 的内存状态。
- **写盘失败降级说明**：写盘失败不必然转 `failed`——普通状态迁移（`attemptSend` 写 `pending`、`hold`、`markNeedsRetry`、换账本转 `failed` 等）经 `commit` 写盘失败即回滚内存、保持原持久状态；例外：①发送前来源/标记校验失败写 `.failed` 失败时强制内存终态；**换账本写盘失败不强制终态**（发送前或 `confirm` 中发现 `target != current` 写 `.failed(ledgerChanged)` 失败时 `commit` 回滚内存、保留原记录与等待标记，`confirm` 直接返回失败且不写关联，留待下次校验）；②`submitCreate` 登记 `setPending` 失败且队列回滚失败时尝试写终态，若写终态也失败则直接从内存移除该记录；③`confirm` 的 `setLinked` 或队列移除写盘失败时强制内存 `needsLink`；④`reconcileOnLoad` 判定终态写盘失败时保留内存终态不回退为可发送状态。`needsLink` 以内存降级态防止重复发送，重启后由启动核对按持久标记恢复或终止；测试可用 `testWillFailPersist` 注入写盘失败。
- **不改结构的内容**：首版不开放对已有手动承诺的 `update` 正文修改；`WatchLedger.applyCreate` 中 `matchingOpenMine` 命中「同动作 + 同截止时间」的开放中承诺会复用并 `alreadyHandled`，界面需明确显示已关联。

### 9.4 本机加入投影（统一展示口径）

`LocalCommitmentProjectionBuilder.display(records:officialCommitmentIDs:)` 生成 `LocalCommitmentDisplay { active, attention, repairs; totalCount = active + attention + repairs; linkRepairCount = active 中 needsLocalLink + repairs }`：

- `make`：按 `commandID` 去重、跳过空正文；`resolvedCommitmentID` 已在官方承诺中则隐藏；`failed` 归 `attention`；同来源多命令去重（有效优先、同组取最新创建）。
- `pendingLinkRepairs`：遍历记录中 `state == .needsLink`、`commandID` 不在可见投影（`active + attention` 的 `commandID` 集合）、按 `commandID` 去重且正文（trim 后）非空的记录，补入 `repairs`（按 `createdAt` 倒序，相同按 `commandID` 排序）。**不是只限被正式承诺列表去重隐藏的记录**：凡未进入可见投影且正文有效的 `.needsLink`（包括被正式承诺 ID 命中隐藏、同来源去重淘汰等）都会进入 `repairs`。
- 状态映射：`waiting + 已绑定账本 → queued`（「已加入 · 待同步」）、`waiting + 未绑定 → needsBinding`（「已加入 · 仅本机」）、`pending → syncing`（「已加入 · 同步中」）、`needsRetry → retrying`（「已加入 · 同步暂未完成」）、`needsLink → needsLocalLink`（「已同步 · 本机记录待修复」）、`failed → failed`（「同步未完成，需要处理」）。
- **使用方与四种计数口径**（同一 `LocalCommitmentDisplay`，不是缺陷）：① 承诺页顶栏徽标 = `totalCount` = `active.count + attention.count + repairs.count`；② 问题中心「有 N 条加入承诺未同步」= `attention` 中 `syncState == .failed` 的数量（`failedCommitmentCount`）；③ 问题中心「有 N 条本机待办需要修复关联」= `linkRepairCount` = `active` 中 `.needsLocalLink` 数量 + `repairs.count`（`commitmentAttentionCount`）；④ 弹层「本机记录待修复」分区标题 = `repairs.count`（所有未进入可见投影、去重且正文非空的 `.needsLink`），故可小于 ③（③ 还包含活动区中直接展示的 `.needsLocalLink`）。弹层三分区（本机已加入 / 需要处理 / 本机记录待修复）与路由匹配都用同一 `display`。

关键源码：[WatchLedger.swift](../Sources/Link/WatchLedger.swift)、[PromiseStore.swift](../Phone/Data/PromiseStore.swift)、[CommandOutbox.swift](../Phone/Data/CommandOutbox.swift)、[LocalCommitmentProjection.swift](../Shared/Domain/LocalCommitmentProjection.swift)、[ActionEditStore.swift](../Phone/Data/ActionEditStore.swift)。回归：`make outboxcheck`、`make commandcheck`、`make projectioncheck`、`make actioncheck`。

---

## 10. WatchConnectivity 协议与兼容性

### 10.1 键与载荷

`LinkKey`：`payload = "athos.payload"`（`LinkPayload` 编码的主载荷）、`audio = "athos.audio"`（小段音频 `Data`）、`kind = "athos.kind"`、`segmentKind = "segment"`、`transfer = "athos.transfer"`（`TransferStatus`）、`smallPayloadLimit = 56_000`。`LinkPayload` 仅用 JSON 编解码（日期为毫秒时间戳，未实现压缩）；解码端按 `TranscriptEnvelope` → `LandedReceipt` → `LinkCommand` 依次尝试，未知消息忽略并记日志。

| 消息 | 方向 | 实际通道 | 关键字段 |
|---|---|---|---|
| 小音频片段 + `SegmentDescriptor` | Watch → Phone | 可达：`sendMessage`，`ok == true` 才标已发送；手机明确拒收 `ok == false` 不标已发送、不转排队；仅通信错误/不可达：`transferUserInfo` 并标已发送；`athos.audio` + `athos.payload` | 描述符：`id`、`startedAt`、`duration`、`bytes`、`digest?`、`sessionID?`、`sequence?`、`wallEndedAt?`、`timelineSpans?`、`timeZoneID?`、`schemaVersion?` |
| 大音频片段 + 描述符 | Watch → Phone | `transferFile(url, metadata:)`（描述符在 metadata） | 同上；文件本体走系统文件通道 |
| `LandedReceipt` | Phone → Watch | 可达：`sendMessage`；手表明确拒绝（`ok == false`）只记录、保留原件、不排队；仅通信错误/不可达：`transferUserInfo` | `segmentID`、`at`、`bytes`、`digest?` |
| `TranscriptEnvelope` | Phone → Watch | 可达：`sendMessage`（`ok == false` 改排队）；通信错误/不可达：`transferUserInfo` | `segmentID`、`startedAt`、`chunks[{start,duration,text}]`、`engine`、`finishedAt`、`revision?`、`complete?`、`gaps?` |
| `LinkCommand` | Phone → Watch | `transferUserInfo` | `action(confirm 仅兼容解码/drop/complete/create)`、`commitmentID`、`at`、`expectedUpdatedAt?`、`expectedBusinessVersion?`、`commandID?`、`targetLedgerID?`、`createPayload?`、`protocolVersion?` |
| `CreateCommitmentPayload`（内嵌 `LinkCommand`） | Phone → Watch | 随 `LinkCommand` | `sourceActionID`（UUID，覆盖记录 ID，非来源待办 ID）、`action`、`due?`、`sourceDay`、`sourceEditVersion`、`evidence?`（仅来源引用，不含音频） |
| `CommandReceipt`（随 `LedgerSnapshot`） | Watch → Phone | `applicationContext` | `commandID`、`commitmentID`、`outcome`、`resolvedCommitmentID?`、`reasonCode?` |
| `LedgerSnapshot` | Watch → Phone | `applicationContext` | `commitments`、`utterances`、`generatedAt`、`pendingSegments?`、`extractionPolicyVersion?`、`ledgerSequence?`、`ledgerID?`、`acknowledgedCommandID?`、`acknowledgedCommandIDs?`、`commandReceipts?`、`supportedCommandActions?`、`commandProtocolVersion?`、`ledgerWritable?` |
| `TransferStatus` | Watch → Phone | `applicationContext`（`athos.transfer`） | `segmentID?`、`sentBytes`、`totalBytes`、`fraction`、`queued`、`phase(idle/queued/sending)`、`at` |

`CommandReceipt.Outcome` 取值：`success`、`expired`、`alreadyHandled`、`notFound`、`readOnly`、`saveFailed`、`rejected`；`reasonCode` 示例：`ledgerChanged`、`missingTargetLedger`、`protocolUnsupported`、`sourceConflict`、`identityConflict`、`similarExisting`、`invalidPayload`、`createFailed`。`LinkCapability.currentProtocolVersion = 2`，手表支持动作 `[drop, complete, create]`。

### 10.2 可靠性规则

- 手表仅当 `WCSession` 已激活时执行 `syncPending()`（未激活直接返回）：先调用 `reviveStaleSends(olderThan: 180)` 撤销缺少 `sentAt` 时间戳或发送时间超过 180 秒的已发送记录（非定时触发），再重新枚举本地 `.m4a` 文件，仅符合发送条件（文件存在、未受写入或恢复保护、元数据可读且可编码）的文件才尝试发送；写入中/待恢复或元数据不可读/编码失败的文件跳过；自动清理关闭/保护命中而保留本地的段虽会被撤销发送记录，但保护仍在时继续跳过，解除保护后才会重发（手机保留已有副本并补发回执）；已删除文件再收回执按本地 size=0 判 `sizeMismatch`。即时通道的 `ok` 必须检查：小音频被拒收不标已发送（仅通信错误/不可达改排队），落地回执被明确拒绝只记录、保留原件、不重排队，转写回传 `ok == false` 或通信失败改 `transferUserInfo`（分支矩阵见 §6）。
- 手机接收的重复文件只在本地缺失/损坏时才替换，已有同一份可用原件保留；回执发送前二次核验文件未变。
- 快照应用由 `SnapshotApplyGate.decide` 产生 `applyBusiness(ledgerChanged:)` / `applyReceiptOnly` / `restoreInitial` / `ignore` 四种决策（现代协议与旧协议分表见 §9.2）；`restoreInitial` 仅用于「同账本同序号（或现代无序号同 `generatedAt`；旧协议有序号同 `legacyLastSequence`）且内存没有账本」的重启恢复；旧协议无 `ledgerID` 且无序号时即使生成时间相同也不会进入 `restoreInitial`；首次未绑定账本走 `applyBusiness`。业务应用与仅消费回执分离，避免只读回执或乱序快照误改业务状态；能力刷新前置门控 `allowsCapabilityRefresh` 仅用于 `ignore`/`applyReceiptOnly` 分支，业务/恢复分支直接 `consume` 并由独立 `CapabilityCursor` 判定。
- `PhoneLink.taskIsCurrent` 防止旧异步转写任务写回已删除/替换的录音；`SnapshotCursor` 持久化防重启后倒退。

### 10.3 兼容矩阵（证据均来自回归/源码核对，设备侧未验证）

| 组合 | 当前保证 | 证据类型 |
|---|---|---|
| 新手机 × 新手表（协议版本 2、能力含 `create` 且可写） | 允许创建；发送前核对来源与账本绑定 | 源码 + `commandcheck`/`outboxcheck`（协议推断） |
| 新手机 × 旧手表（无 `create` 能力） | 手机不发送创建命令；本机加入保持 `waiting`（可取消）或等能力/升级 | 源码 + `outboxcheck`（协议推断） |
| 旧手机 × 新手表 | 保留 `drop`/`complete` 等已有动作；新字段可选兼容；旧版 `confirm` 可解码但不执行 | 源码 + `commandcheck` 编解码（协议推断） |
| 换表 / 重装 / 账本实例变化 | `ledgerID` 隔离；旧目标命令不写入新账本（`expired/ledgerChanged` 或 `failed`）；`needsLink` 不得把旧账本承诺 ID 写入当前待办 | `outboxcheck`、`commandcheck`（回归） |
| 旧转写无来源校验 | 可阅读，禁止按句裁剪/导出（提示重新转写） | `clipcheck`、`topicclipcheck`（回归） |
| 旧编辑记录缺可选字段 | 按兼容默认解释；未知字段与缺省不破坏解码 | `actioncheck`（回归） |

---

## 11. 提醒事项、语音导出与每日漫画

### 11.1 提醒事项（可选）

`ReminderSyncPolicy`（纯逻辑）依据「承诺状态 + 是否本人 + 是否已有映射 + 用户是否删除 + 基线/历史标记 + 指纹」输出 `create/update/complete/remove/none`：仅处理本人承诺。**授权与拒绝**：自动同步授权入口为 `ReminderSyncCoordinator.enableFromUser()`（用户打开开关时直接 `EKEventStore.requestFullAccessToReminders()`，授权前先 `armForNewBaseline()`，`isRequestingAccess` 期间阻止启动同步轮次并只暂存最新快照，授权完成后以当前快照重新建立基线）；拒绝则关闭开关（`autoSyncCommitments = false`）、提示权限原因、`needsSettingsShortcut = true`、`canRetry = false`；`runPass` 见无 `fullAccess` 时同样 `setDisabled()` 并返回权限通知（`canRetry: false, needsSettingsShortcut: true`）。界面「重试」按钮仅在 `canRetry` 为真（无日历/具体写入失败等）时显示；权限拒绝只显示「前往设置」，重新打开开关会再次走同一授权入口。**基线、外部修改与映射**：首次快照、开启自动同步、换账本、映射缺失或解码失败（`restore()` 清空映射）时置 `needsBaseline = true`，基线轮只为本人承诺补 `state = .baseline` 映射（不写系统提醒），`.baseline` 条目永久作为 `isHistoricalBaseline` 返回 `.none`；用户已删除的提醒不重建；用户改动过的系统提醒（`userModified`，指纹不符或不归属 Athos）后续轮次跳过覆盖/删除，承诺卡片显示「提醒已修改」（设置页通知「系统提醒已修改，未自动移除」）；例外：`.complete` 分支若系统提醒已由用户自行勾选完成且仍归属 Athos（`current.isCompleted && owns(...)`），直接记状态「已完成」并跳过，不重复写入（该判断先于指纹校验）；`done/dropped/superseded` 仅在已有映射时对应 `complete/remove`，无映射（含已完成）不创建提醒——仅指这些终态不补建，新收到且有效的活动承诺无映射时仍可创建。**内容与指纹**：自动同步只写本人承诺的动作标题、截止时间与来源 URL 标记（`athos://promise/<id>`），不写原话；指纹覆盖标题、截止时间、备注、标记、完成态、所属列表、优先级、重复、地点、闹钟。`ReminderSyncCoordinator` 负责调度与提示状态，`ReminderWriter` 提供 `create/update/markCompleted/remove` 的 EventKit 写入适配。开关 `AppSettings.autoSyncCommitments` 默认关闭，关闭只停止后续同步不删除已有提醒。**第二条独立路径（手动写提醒）**：录音详情「提醒」调用 `AudioLibrary.reminderContent(for:)` → `ReminderWriter.write(title:notes:due:nil)`，标题「听 <M 月 d 日 HH:mm> 的录音」、备注为完整转写正文（或「（这段录音还没转写出文字）」）+「录音文件：<id>」，无截止时间，不经过同步策略/映射。`ReminderWriter.requestStore()` 在手动路径首次写入时同样触发 `requestFullAccessToReminders()`。真实 EventKit 行为属**未验证**。

### 11.2 文字稿与语音裁剪/分享

- **文字稿**：`TopicTranscriptDocument` 由当前话题/待办实时生成（不持久化旧稿）；`TranscriptTextQuality.normalizeDisplay` 只做保守展示清理（压缩空白、中英标点修正、补句末标点），不删数字/金额/否定词，`preservesKeyFacts` 校验失败时退回原文；「原始转写」模式逐字输出原句。导出 `.txt` 与分享走临时目录。
- **裁剪规则**：句子的音频位置只取转写给出的**媒体时间** `audioOffset/audioDuration`，不以 `wallTime - startedAt` 反推（门控压缩静音导致两者不同）。`AudioClipPlanner`/`AudioClipPlan`（[AudioClipPlan.swift](../Shared/Domain/AudioClipPlan.swift)）逐句校验：来源缺失/已替换/未验证摘要/版本不一致/非法区间/越界（容差 0.05s 并夹到媒体总时长）；严格模式任何问题阻止导出；显式确认「仅导出可用片段」时跳过问题句并标明缺失；同文件相邻/重叠区间合并，不连续选择不吞中间未选内容；按文件分组导出。
- **导出与冻结来源**：`AudioClipExporter.export` 在开始时为实际使用的每个录音段冻结 `SourceIdentity`（URL、摘要、版本、媒体时长），用 `AVMutableComposition` + `AVAssetExportPresetAppleM4A` 导出到 `tmp/AthosShare/<UUID>/Athos_yyyyMMdd_HHmm_片段.m4a`；完成前核对文件大小、导出时长（容差 `max(0.35s, 8%)`）并用最新来源与重算摘要对照冻结基准；各 `await` 后与完成前检查取消；失败/取消由 `defer` 清临时目录，原件不动；`revalidate` 供分享前复核。
- **话题缓存与协调**：`TopicClipRules` 定义缓存键（`SHA256(dayKey|topicID|排序后的来源身份与句子信息)`，不含标题/摘要）、`TopicClipManifest`（schema 1，含时长、字节、产物摘要、来源身份、句子 ID）与预算（256 MiB / 单文件 32 MiB）。`TopicClipCache` 写入 staging 校验字节+SHA-256 后替换 `Library/Caches/TopicClips/v1/<opaque-key>/`，读取时复核清单与当前来源及文件摘要。`TopicClipCoordinator` 单活动任务、命中直接 ready；`prewarm` 在非演示、非整理中且磁盘充足时预热；严格完整计划才可入长期缓存，`allowPartial` 仅本次分享；导出后与分享前复核 `manifestMatchesCurrentSources`。`TopicShareSheet` 默认整段话题语音，可切换逐句多选复用 `AudioShareSheet`；分享/存储前用冻结基准再次核对。AVAssetExportSession 进度粒度由系统决定（界面为不确定进度 + 取消）。

### 11.3 每日漫画 2.0

- **规划**：`DailyComicPlanner.plan(input)` 为确定性算法（`DailyComicService.plannedDay(for:)` 调用），`DailyComicPlanner.templateVersion = 3`，`maxPanels = 4`。输入 `DailyComicInput`：当天有效话题快照（可空）、真实原话句子、解析后的待办（含用户编辑/手动新增）、部分转写/完整性提示。无话题但有真实原话 → 原话简版并标 `isPendingOrganization`；有话题按评分选话题与格子（开场/摘要/原话/接下来）；多话题有行动项时最多 3 个话题 + 1 格整合行动清单。`ComicVisualPlanner.plan(index:kind:count:)` 决定每格 `pose/shot/composition/paletteID/propID`（6 姿态 / 4 景别 / 4 构图 / 4 配色 / 4 道具），`ComicPanel.sourceTopicIDs/sourceActionIDs` 保留来源。无可用输入不凭空生成。
- **指纹**：对模板版本、`dayKey`、待整理/部分转写标记、每格类型/场景/文本/来源 ID/用户记录，以及 `DailyComicSourceSignature.make` 计算的来源签名（真实原话、时间、说话人/时区、话题、待办编辑/手动/待关联/关联承诺/等待命令、完整性提示等）做 FNV-1a 64 指纹；任一字段变化即失效。
- **渲染与缓存**：`DailyComicService` 按 `TopicStore.stateRevision`、`ActionEditStore.revision` 缓存 `PlannedDay`；命中缓存直接使用；否则离屏生成用 `ImageRenderer(content: ComicPage(comic:))`（`ComicPage` 定义在 `ComicCanvasView.swift`，矢量页 1080×1440），JPEG 与缩略图在后台写 `tmp/AthosComicStaging/<UUID>/`，回主线程复核生成代数与指纹后提交到 `Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg` 与 `-thumb.jpg`（两文件分别原子写，非跨文件事务），并清理同目录其他指纹；每日期有生成代数，失效/删除推进代数并取消在途任务；在途请求只合并「同代数 + 同输入指纹 + 非强制重生成」；`ComicCachePolicy` 100 MB 预算按最近访问淘汰；无输入/失败清理对应缓存（仅在确有清理时递增 `cacheRevision`）。删除录音按 `DailyComicInvalidation.days` 与话题句子归属使跨午夜相关日期失效。
- **四条展示/生成路径**（优化时勿找错组件）：① 规划：`DailyComicPlanner.plan`（纯算法，无渲染）；② 离屏生成：`DailyComicService.produce` 用 `ImageRenderer(content: ComicPage(comic:))` 直接渲染完整漫画页；③ 复盘首页：`ReviewView` 用 `ComicRasterView(imageURL:comic:reloadToken:)` 显示缓存 JPEG（`ComicImageCache`：`NSCache` 6 张 / 72 MB，后台读取 → `UIImage(data:)` → `preparingForDisplay()` 后回主线程），失败显示「漫画图片加载失败」+ 重试；④ 放大查看器：`ComicViewerSheet` 用 `UIImage(contentsOfFile:)` 读取同一缓存文件，放入双向 `ScrollView([.horizontal, .vertical])`（固定宽 760）放大（不使用 `ComicCanvasView`/`ComicPage`）。`ComicPage`（`struct ComicPage: View`，定义在 `ComicCanvasView.swift`，固定 1080×1440）是完整 SwiftUI 漫画页，直接交给 `ImageRenderer` 出图；`ComicCanvasView` 按宽度等比缩放 `ComicPage`，是界面画布容器。保存到相册申请 `.addOnly`，分享走临时副本 + 系统面板；保存/分享前用 `ComicRequestPolicy.displayIsCurrent` 再次核验日期与当前指纹。手表只保留 `WeeklyReviewGuide` 引导。

关键源码：[ReminderSyncPolicy.swift](../Shared/Domain/ReminderSyncPolicy.swift)、[TopicTranscriptDocument.swift](../Shared/Domain/TopicTranscriptDocument.swift)、[TopicClipCoordinator.swift](../Phone/Services/TopicClipCoordinator.swift)、[DailyComic.swift](../Shared/Domain/DailyComic.swift)、[DailyComicService.swift](../Phone/Services/DailyComicService.swift)、[ReviewView.swift](../Phone/UI/ReviewView.swift)。回归：`make transcriptsharecheck`、`make clipcheck`、`make topicclipcheck`、`make coordinatorcheck`、`make mediacheck`、`make comiccheck`、`make comicrender`。

---

## 12. 导航、状态传播与缓存失效

**手机路由**（[AppNavigation.swift](../Phone/App/AppNavigation.swift)，`@MainActor ObservableObject`，仅会话内）：

| 方法 | 目标 Route |
|---|---|
| `openTopics(day:topicID:)` | `tab 0`（话题），可带日期与目标话题 |
| `openPromises(commitmentID:day:sourceActionID:showsLocalSheet:)` | `tab 1`（承诺），可定位承诺、日期、来源待办，`showsLocalSheet` 直接展开本机加入弹层（问题中心「查看承诺」用） |
| `openAudio(day:)` | `tab 2`（录音），可定位日期 |
| `openReview(day:)` | `tab 3`（复盘），可定位日期 |
| `openSettings()` | `tab 2` 并打开设置 sheet（常驻入口为录音页右上角齿轮；此方法供问题中心「打开设置」路由调用） |
| `consume(_ id:)` | 目标页处理完本路由后清除（匹配 `Route.id`）；`route` 不落盘，杀进程不恢复 |

**手表路由**（[WatchRouter.swift](../Sources/App/WatchRouter.swift)）：`WatchRoute` = `promises`、`review`、`sync`、`library`、`promiseDetail(UUID)`、`segmentDetail(URL)`；由 `RootView` 的 `NavigationStack` 推送。

**状态传播**：各业务 store 为 `ObservableObject`（`AudioLibrary`、`TopicStore`、`ActionEditStore`、`PromiseStore`、`CommandOutbox`、`TopicClipCoordinator`、`DailyComicService`、`AppSettings`、`PhoneLink`、`AppNavigation`）；视图通过 `@ObservedObject`/`@StateObject`/`@EnvironmentObject` 订阅。列表分组由 `DayFeedPaging.group` 计算结果缓存（录音页 `@State feedCache` 仅在条目变化时重建；承诺页 `FeedCache` 绑定筛选、账本承诺、记忆时段）；瀑布流用 `LazyVStack` 渲染可见日期组（`visibleDays(limit:)`），默认 `DayFeedPaging.defaultPageSize = 7`，滑到底 `nextLimit` 追加 7 天，路由/日历定位用 `limitToInclude` 补齐到目标日所在整页。同日排序：录音 `startedAt` 降序，承诺 `createdAt` 升序；话题由 `TopicTimelineOrder.newestFirst` 在视图层倒序。

**缓存失效**：转写变化通知 `TopicStore.refresh`，使相关日期 digest/快照失效并重算；话题、待办或缓存失效版本号变化驱动 `ReviewView.reloadToken` 重新加载/生成漫画；`DailyComicService.invalidate(days:)` 处理录音删除；`AudioLibrary` 删除录音同时取消导出任务、清空临时分享目录并按 `DailyComicInvalidation` 使漫画失效；`ComicImageCache.removeImage(for:)` 在写新图后清内存图。

---

## 13. 异常恢复、日志、隐私及数据隔离

- **存储只读与损坏恢复**：`ActionEditStore` 仅读取/解码失败进入只读保护（`storeReadOnly`），普通写盘失败回滚内存并保留 `lastError`；`CommandOutbox` 队列损坏先备份，备份成功从空队列开始并提示，仅备份失败才只读；`WatchLedger` 账本损坏先备份 `ledger.recovery-backup-*.json`，无法备份则只读；`AudioLibrary` 删除分阶段：下限写盘失败取消、墓碑写盘失败撤销内存标记并取消（均不删音频），删音频失败保留原件与 sidecar 并尽力撤销墓碑（未复核写盘结果），删音频后正文/索引 `saveRecords()` 失败保留墓碑（无法回滚已删音频，重启按墓碑过滤旧记录并持续提示）；转写索引有恢复备份；`TopicStore` 支持 `resetCorruptStore()` 重建派生话题（用户覆盖层与命令队列不受影响）。
- **活跃问题中心**：`ActiveIssueCoordinator.issues(for:now:)` 从 `IssueSnapshot`（存储只读/错误、当日整理失败/过期/整理中、转写待办/失败/部分、模型不可用及原因、覆盖层只读/错误、失败承诺数、待修复承诺数、当日提示）推导 `ActiveIssue`，经 `ActiveIssueList.normalize` 去重、严重度优先、时间倒序；动作 `organize/openAudio/openSettings/recoverStorage/openPromises/openLog`。失败承诺（`attention` 中 `.failed` 数）与待修复关联（`linkRepairCount` = 活动区 `.needsLocalLink` 数 + `repairs.count`）分别生成 `commitment-failed` / `commitment-attention` 两条告警，不能合并成单一计数。问题中心只表达**当前仍需处理**的问题；无问题时展示空态。日志类告警（`actionKind == .openLog`）由 `DiagnosticAckPolicy.visible` 过滤：`TopicTimelineView` 打开 `DiagnosticLogView`、或收到 `.diagnosticLogDidClear`（`LinkLog.clear()` 后由日志页广播）时调用 `DiagnosticAckStore.acknowledge` 把当前日志类问题按 `id + 标题 + 正文` 的 FNV-1a 键记为已读（最多 200 键，仅存 UserDefaults 短键、不存日志正文）；正文变化重新提醒；`recoverStorage`/`organize`/转写类告警永不被已读过滤，状态恢复后自然消失。
- **日志与脱敏**：`LinkLog.write` 写入前强制 `redact`，文件超过 64,000 字节时在写入路径调用 `pruneIfNeeded` → `DiagnosticLogRetention.prune`（7 天 / 2000 条 / 2 MiB，先到为准）；全部 `try?` 不阻断业务；`DiagnosticLogParser` 解析并分级分类，展示时脱敏路径、UUID、长十六进制与真实文件名；`WhisperTranscription` 已移除识别文本样本日志；`clear()` 只删 `link.log` 并广播 `Notification.Name.diagnosticLogDidClear`，话题页收到后重新记录日志类告警已读并刷新；脱敏为兜底式过滤，**未做真机日志审计**。
- **DEBUG 数据隔离与演示**：`-isolatedDemo` 下 `CommandOutbox` 构造阶段即切到 `Caches/AthosIsolatedDemo/command-outbox-v1.json`、不读写正式能力游标、不在 init 核对；`ActionEditStore.resolvedStoreURL` 指向 `Caches/AthosIsolatedDemo/topic-action-overrides-v1.json`；`CommandOutbox.attemptSend` 仅 `hold` 为 `waiting`；`PhoneLink.send(command)` 在 DEBUG 拦截隔离演示命令；`PromiseStore` 将隔离模式视为演示，不恢复正式快照、不激活真实传输；`-seedDemo` 等启动参数用于合成演示数据（实现见 `Phone/App/AthosPhoneApp.swift`、`IsolatedDemoAudio.swift`）。隔离演示**不连接真实手表**。
- **隐私**：原始音频与转写正文不写日志；Athos 无自建音频上传服务，默认本机转写走端侧模型/Apple 端侧识别，**用户选择「系统转写」时音频交给 Apple 系统语音服务处理、可能联网上传，源码无法保证该模式下音频不离开设备**；系统分享由用户选择目标 App；相册权限仅 `.addOnly`；提醒事项自动同步只写标题/截止时间/来源标记，录音详情手动「提醒」会把标题、转写正文（或未转写提示）与录音文件 ID 写入系统提醒事项（无音频）。文档与演示材料不得包含密钥、真实录音/转写样本、个人标识或设备唯一标识。

---

## 14. 构建、测试与验证入口

**工程事实**（`project.yml`）：`AthosPhone`（iOS 17.0+）、`AthosWatch`（watchOS 10.0+）、Swift 5.9、`MARKETING_VERSION = 2200261219`、`CURRENT_PROJECT_VERSION = 3`、`DEVELOPMENT_TEAM` 由 `tools/set-team.sh`/配置填写。版本号规则 `HHssyyMMdd`（`Shared/Domain/VersionStamp.swift`）：`HH` 小时、`ss` 该小时序号（00 起）、`yyMMdd` 日期；改代码后按规则递增 `AppVersion.current` 与 `project.yml` 两处并 `make gen`；`make promises` 断言一致。

**命令入口**（均在 `AthosWatch/` 执行；纯命令行回归不需要 Xcode 工程，媒体验证需 macOS + AVFoundation）：

| 范围 | 命令 | 产物/说明 |
|---|---|---|
| 承诺引擎与提醒策略 | `make promises` | `build-tools/promisecheck`，316 项 |
| 话题/时间线/校验 | `make topiccheck` | 183 项 |
| 待办覆盖层 | `make actioncheck` | 46 项（含隔离路径/`dueCleared`） |
| 加入命令队列 | `make outboxcheck` | 68 项（真实 `CommandOutbox` + `ActionEditStore`，写盘失败注入） |
| 协议与账本 | `make commandcheck` | 59 项 |
| 本机投影 | `make projectioncheck` | 38 项 |
| 问题中心/日志 | `make issuecheck` | 63 项 |
| 日期密度 | `make densitycheck` | 32 项 |
| 分页与排序 | `make feedcheck` | 24 项 |
| 语音剪辑计划 | `make clipcheck` | 36 项 |
| 话题切片缓存规则 | `make topicclipcheck` | 41 项 |
| 切片协调器（真实导出+缓存） | `make coordinatorcheck` | 21 项（macOS，AVFoundation） |
| 文字稿整理/分享 | `make transcriptsharecheck` | 55 项 |
| 真实媒体导出验证 | `make mediacheck` | 23 项（macOS，合成音导出+频谱校验） |
| 漫画逻辑 | `make comiccheck` | 108 项 |
| 漫画离屏成图 | `make comicrender` | 4 张 1–4 格成图；输出目录仍为历史 `docs/acceptance/screenshots/1103261218` |
| 手表逻辑/切片/引擎 | `make watchcheck`（202）、`make segmentcheck`（73）、`make enginecheck`（14） | 纯 Swift 编译到 `build-tools/` |
| 门控数值自检 | `make gate` | 静音门控与切片规则自检 |
| 工程与构建 | `make gen`（生成 `.xcodeproj`）、`make phone`/`make sim`/`make run`、`make device`（真机） | 依赖 Xcode、签名与设备；`make link` 为通信联调脚本 |

**回归覆盖边界**：`watchcheck` 编译 `WatchRouter`、`WatchCopy`、`WatchPolicy`、`AthosMarkMotionPolicy`、`WatchLedger`（**不含** `RootView`、`AthosWatchApp`、`WatchLink`、`RecordingController`）；`commandcheck` 编译 `WatchRouter`、`WatchCopy`、`WatchPolicy`、`WatchLedger`（不含 `AthosMarkMotionPolicy`）；`outboxcheck` 直接编译真实 `CommandOutbox` + `ActionEditStore`、以桩替代 `PhoneLink`；`feedcheck` 不直接编译 `AudioLibrary`、`segmentcheck` 不直接编译 `SegmentStore`；界面、系统权限、蓝牙双端与后台会话需模拟器/真机人工验证。

**验收口径（引用既有记录，本次文档整理未重跑）**：`0807261219` 最终 18 个计项目标全部 EXIT=0、合计 **1386 项**（316+176+36+46+108+68+59+38+54+32+24+41+21+55+23+202+73+14），`make gate` 与 `make comicrender` 通过；模拟器 `AthosPhone` Debug 构建成功并安装、隔离演示核对通过。明细见 [acceptance/regression-results.md](acceptance/regression-results.md) 与 [acceptance/0807261219/06-test-results.md](acceptance/0807261219/06-test-results.md)。

**验证边界**：纯逻辑/文件/协议回归可在 macOS 命令行覆盖；AVFoundation 导出在 macOS 真实媒体验证；界面与系统权限（相册、提醒事项、微信分享、蓝牙双端、后台会话）需要模拟器或真机人工验收；真机事实见 [DEVICE-CHECKLIST.md](DEVICE-CHECKLIST.md)。当前版本 `0807261219` 的真机与真表人工场景**未执行**。

---

## 15. 已知技术限制与优化切入点

以下为按风险排序的**优化建议**（尚未批准为开发范围），非当前缺陷清单：

| 优先级 | 优化方向 | 入口 | 验证重点 |
|---|---|---|---|
| P0 | 音频交付可靠性 | `PhoneLink`、`WatchLink`、`SegmentWriter` | 断连、重复回执、写入保护、删除失败、超时撤回 |
| P0 | 创建承诺事务可靠性 | `CommandOutbox`、`WatchLedger` | 重启、换表、写盘失败、重复发送、能力乱序 |
| P1 | 真实双端兼容性 | `LinkProtocol`、`SnapshotApplyGate` | 新旧包组合、账本更换、乱序快照 |
| P1 | 复盘性能 | `ReviewView`、`ComicRasterView`、`DailyComicService` | 首帧、缓存命中、连续切换、内存峰值（P50/P95） |
| P1 | 长期数据量增长 | `AudioLibrary`、`TopicStore`、`FeedPaging` | 分组成本、主线程耗时、缓存失效 |
| P1 | 识别质量与来源可信度 | `LocalTranscriber`、`TranscriptAudit` | 缺口、重转、原声时间映射、部分转写提示 |
| P2 | 辅助功能 | `Theme`、`AthosTheme`、各页面 | 动态字号、按钮可达性、VoiceOver |
| P2 | 日志结构化 | `LinkLog`、`DiagnosticLog` | 脱敏、错误分类、诊断可用性 |

**已知实现限制**：首版不开放 `update` 动作；切片边界依赖 ASR 句时间（可能带入少量相邻语音或吃掉尾音）；`AVAssetExportSession` 进度粒度由系统决定；漫画为确定性模板而非生成式剧情；手表不渲染漫画；提醒事项真实 EventKit 行为与去重边界需真机验证；`make comicrender` 输出目录未更新为当前版本；`docs/diagrams/*.svg` 为早期版本图，未随本轮重构更新。

---

## 16. 关联文档

- 产品范围与边界：[PRODUCT.md](PRODUCT.md)
- 页面、状态、文案与截图索引：[INTERACTION.md](INTERACTION.md)
- 接手入口与事实源层级：[README.md](README.md)
- 验收证据：[acceptance/REPORT.md](acceptance/REPORT.md)、[acceptance/0807261219/](acceptance/0807261219/)、[acceptance/compatibility-matrix.md](acceptance/compatibility-matrix.md)
- 历史决策与调查记录：[HANDOFF.md](HANDOFF.md)、[design/](design/)
