# Athos 架构说明（2026-12-18 · 版本 1103261218）

> 本文档梳理 iPhone App、Apple Watch App 的模块边界、存储布局与 WatchConnectivity 通讯协议，并说明本轮（每日漫画 / 语音裁剪分享 / 待办编辑与一键加入承诺 / 交互精简）的设计取舍。
>
> 配套图示（可直接在 Xcode / 浏览器 / GitHub 打开）：
> - [总体架构图](diagrams/architecture.svg)
> - [录音交付时序](diagrams/audio-delivery.svg)
> - [内容处理流水线](diagrams/content-pipeline.svg)
> - [待办加入承诺事务](diagrams/commitment-create.svg)

---

## 1. 总体原则

1. **承诺账本的真源在手表**：`Sources/Link/WatchLedger.swift` 持有 `CommitmentLedger`，负责判断「谁答应了什么、改期/完成/移除」。手机端 `PromiseStore` 只保存最近一份 `LedgerSnapshot` 镜像，用于展示、提醒同步与回执。
2. **手机负责内容生产与消费**：录音副本只存在手机（`Documents/Received`）；转写、话题整理、待办编辑、每日漫画、语音裁剪与分享都在手机完成。
3. **原始数据与用户修改分离**：
   - 转写 → `transcripts.json`；话题 → `conversation-topics-v2.json`（模型产物，可重算）；
   - 用户对待办的编辑 / 删除 / 手动新增 / 关联 → `topic-action-overrides-v1.json`（永不回写模型产物）；
   - 手动加入承诺的待发命令 → `command-outbox-v1.json`（持久队列，重启可续）。
4. **共享纯逻辑双端编译**：`Shared/Domain` 与 `Shared/Transport` 同时编入两个 Target，不依赖 UIKit / SwiftUI / AVFoundation；关键规则由 `make *_check` 离线回归覆盖。
5. **跨端只有 WatchConnectivity 一条通道**：`PhoneLink`（手机）↔ `WatchLink`（手表）通过 `WCSession` 的 `applicationContext`、`transferUserInfo`、`sendMessage`、`transferFile` 交互；消息体均为 `LinkPayload`（JSON + 可选压缩）并带 `athos.payload` 键。

### 图 1 · 总体架构

![Athos 双端架构总览](diagrams/architecture.svg)

---

## 2. 手机端（Target `AthosPhone`）

### 2.1 交互层 `Phone/UI`、`Phone/App`

| 文件 | 职责 |
|---|---|
| `App/AthosPhoneApp.swift` | `@main`；`RootTabView` 四个 Tab：话题 / 承诺 / 录音 / 复盘；通过 `AppNavigation.shared.route` 跨 Tab 路由；启动时清理过期分享临时目录 |
| `App/AppNavigation.swift` | 轻量跨 Tab 路由：`route`（`openTopics(day:)`、`openPromises(commitmentID:day:)`），持久化待消费路由，各页按需消费 |
| `UI/TopicTimelineView.swift` | 首页话题时间线：卡片折叠态提供「回听话题」「分享语音」；展开后逐句回听、长按/多选分享；待办直接可见，支持编辑、删除、新增、一键「加入承诺」、等待同步状态、「已加入 · 查看承诺」 |
| `UI/TopicActionEditorSheet.swift` | 待办编辑表单：正文、截止日期（切换开关 + DatePicker）、保存、保存并加入承诺、删除 |
| `UI/AudioShareSheet.swift` | 语音片段导出面板：多选句子、试听、缺失/替换/越界提示、「仅导出可用的 N 句」、系统分享、存储到文件、生成后试听 |
| `UI/PromiseHomeView.swift` | 「答应了什么」：按天有效承诺；筛选 进行中 / 已完成 / 全部记忆；等待同步区；手动加入标记；全部记忆按月归档并保留原话展开；消费 `AppNavigation.route` 定位并展开承诺（跨日目标临时置顶） |
| `UI/AudioLibraryView.swift` | 原件管理中心：同步/转写卡、月历、当日录音；详情支持播放、查看对应话题、整段分享、重新转写、写成提醒事项、删除前提示、折叠技术信息 |
| `UI/ReviewView.swift` | 「每日漫画」：最近有内容的一天起展示，前后切换、日期条、缓存结果、保存到相册、系统分享、重新生成；空态不虚构 |
| `UI/ComicCanvasView.swift` | 原创矢量四格漫画页面（`ComicPage` / `ComicPanelView` / `SceneIllustration` / `ComicPerson`），固定 1080×1440 设计尺寸，`ImageRenderer` 离屏渲染 |

### 2.2 应用服务层 `Phone/Services`、`Phone/Data`

| 文件 | 职责 |
|---|---|
| `Services/PhoneLink.swift` | `WCSession` 激活与收发；接收音频文件落地核验（`.part` → 原子改名 `Documents/Received`，字节 + 摘要）；处理 `LedgerSnapshot`、`LandedReceipt`、`TransferStatus`；发送 `LinkCommand`（`transferUserInfo`）与 `LandedReceipt` |
| `Data/AudioLibrary.swift` | 扫描 `Received` 与 sidecar；缓存元数据（`CachedFileMeta`）避免切 Tab 重扫；维护 `transcripts.json`、失败记录、待删/版本上限；提供 `AudioClipSource` 所需字段 |
| `Services/LocalTranscriber.swift` / `WhisperTranscription.swift` / `AudioNormalizer.swift` | 本机转写（WhisperKit / Apple Speech / 服务端可选）与审计合并 |
| `Data/TopicStore.swift` | 驱动 Digest 整理（本地 Qwen3-4B / Apple Foundation Models / 失败降级），保存 `conversation-topics-v2.json` 与断点续跑文件；`snapshot(for:)`、`sentences(on:)`、`availableDays()`、`hasPartialTranscription(on:)` |
| `Services/FoundationModelsTopicClient.swift` / `LocalTopicModelClient.swift` | 两套话题整理客户端与可用性判断 |
| `Data/PromiseStore.swift` | 应用权威快照（序号/账本实例防乱序），处理 `CommandReceipt`（完成/移除/创建），驱动 `ReminderSyncCoordinator`；恢复离线缓存 |
| `Data/ActionEditStore.swift` | 待办用户覆盖层读写：`update` / `createManual` / `delete`（墓碑）/ `setPending` / `setLinked`；读取或解码失败进入只读保护 |
| `Data/CommandOutbox.swift` | 创建承诺持久命令队列：冻结载荷、能力协商（独立 `CapabilityCursor` 并持久化）、已发送不可取消判断、自动/手动重试、回执消费与 `needsLink` 吸收、换表/旧账本隔离、启动核对恢复 |
| `Services/AudioClipExporter.swift` | `ShareFileStore`（`tmp/AthosShare` 任务目录、24h 清扫）与 `AudioClipExporter`（`AVMutableComposition` + `AVAssetExportSession` 苹果 M4A 导出、进度、取消、时长校验） |
| `Services/DailyComicService.swift` | `ComicCache`（`Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg` + `-thumb.jpg`，100MB LRU）与 `DailyComicService`（汇总当天输入、调用规划器、`ImageRenderer` 渲染、缓存读写） |
| `Data/AppSettings.swift` 等 | 设置（记忆时间范围、自动转写、自动提醒等） |

### 2.3 本轮交互精简要点

- 保留四个 Tab；设置入口只在话题页右上角；复盘页不再包含任何周统计、完成率、百分比、排名。
- 话题卡片：折叠时「回听话题」「分享语音」；展开后可逐句回听、多选分享、单句长按导出；待办分区始终可见并可编辑。
- 承诺页：标题「答应了什么」；筛选 进行中 / 已完成 / 全部记忆；「等待同步」区单独展示未落账的手动加入项（不进入正式承诺与提醒）；手动来源用「手动加入」标签，没有原话时显示「手动记录」。
- 录音页：定位为原件管理中心，删除前明确告知原件已在手表清理、回听/导出能力将失效；技术信息（引擎、版本、大小、摘要、文件名）收进可折叠详情。
- 复盘页：改为每日一张漫画，日期切换与历史缩略/天条；无可用输入时显示真实空态。

---

## 3. 手表端（Target `AthosWatch`）

| 目录/文件 | 职责 |
|---|---|
| `Sources/App/AthosWatchApp.swift`、`RootView.swift`、`WatchRouter.swift` | 启动、权限引导、页面路由（录音控制 / 答应了什么 / 录音列表 / 每日漫画引导） |
| `Sources/Session/RecordingController.swift` | 录音会话状态机：麦克风权限、开始/停止、会话 token 隔离、低亮度/中断处理 |
| `Sources/Audio/AudioCaptureEngine.swift`、`SonicGate.swift`、`ClockText.swift`、`PowerLedger.swift` | 采集、人声门控、媒体/墙上时间映射、功耗台账 |
| `Sources/Audio/SegmentWriter.swift`、`MP4Compactor.swift`、`SegmentStore.swift` | 分段写入队列、占位保护、真实文件系统写盘、损坏隔离、清理 |
| `Sources/Link/WatchLink.swift` | `WCSession` 手表侧：待发片段队列、文件传输与进度、接收转写与命令、回推快照 |
| `Sources/Link/WatchLedger.swift` | 承诺真源：转写版本门控、承诺解析/合并/改期/完成/移除、手动创建 `applyCreate`、持久来源索引、回执记录、原子写 `ledger.json` |
| `Sources/UI/PromisesView.swift`、`PromiseRowView.swift`、`PromiseDetailView.swift` | 「答应了什么」列表/详情；完成、移除、只读提示；手动加入标签 |
| `Sources/UI/SegmentsView.swift`、`SegmentDetailView.swift`、`SyncStatusView.swift` | 手表本地录音列表、详情试听/删除、同步状态 |
| `Sources/UI/WeeklyReviewView.swift` | 每日漫画引导页（`WeeklyReviewGuide`）；已移除全部统计展示 |
| `Sources/UI/WatchPresentation.swift`、`WatchPolicy.swift`、`WatchCopy.swift` | 纯展示模型派生、动作校验、统一中文文案 |
| `Sources/Debug/WatchPreviewScenario.swift` | 预览场景（含每日漫画引导页） |

---

## 4. 共享领域层与协议层（`Shared`）

- 承诺引擎：`Commitment`、`CommitmentLedger`（本轮新增 `createManual`、`matchingOpenMine`、`normalizedManualAction`）、`CommitmentMerger`、`PromiseParser`、`PromiseDayEmptyStatePolicy`、`WeeklyReview`（领域逻辑与旧测试保留，界面已不再展示统计）。
- 话题与句子：`TopicDigest`（含 `TopicDisplayItem`、`TopicActionItem`、校验器）、`TopicTimeline`、`ParagraphGrouper`、`ConversationTimeline`、`ChineseDueParser`、`EventCategory`、`Timeline`、`TranscriptAudit`、`TranscriptPolicies`。
- **本轮新增纯逻辑**：
  - `AudioClipPlan.swift`：`AudioClipSource`、`AudioClipIssue`（缺失/已替换/版本不一致/非法区间/越界）、`AudioClipRange`、`AudioClipPlan`、`AudioClipPlanner.makePlan` 与 `defaultFileName`。
  - `ActionEdit.swift`：`ActionOverrideRecord`、`ResolvedActionItem`、`ActionDayResolution`、`ActionOverlay.resolve` / `normalize`。
  - `DailyComic.swift`：`ComicScene`、`ComicPanelKind`、`ComicPanel`、`DailyComic`、`DailyComicInput`、`DailyComicPlanner`（分镜/指纹/场景）、`ComicCacheEntry`、`ComicCachePolicy`。
- 协议：`Shared/Transport/LinkProtocol.swift`（本轮扩展 `LinkCommand.Action.create`、`CreateCommitmentPayload`、`CommandReceipt.resolvedCommitmentID/reasonCode`、`LedgerSnapshot.supportedCommandActions/commandProtocolVersion/ledgerWritable`、`LinkCapability`）。

---

## 5. 存储清单

### 5.1 iPhone（App 沙盒）

| 路径 | 内容 | 真源/可重建 | 备注 |
|---|---|---|---|
| `Documents/Received/<段ID>.m4a` + sidecar | 录音唯一原件与元数据 | 原件不可重建（手表同步成功后删除本地） | 删除前提示回听/导出失效 |
| `Documents/transcripts.json` | 转写记录（chunks、revision、complete、gaps、engine 等） | 可重新转写重建 | 读失败有备份与恢复保护 |
| `Documents/failures.json`、`transcripts-pending-delete.json`、`transcripts-max-revisions.json` | 失败原因、待删记录、版本上限 | 辅助 | |
| `Documents/conversation-topics-v2.json` | 按天保存的话题 digest | 可重新整理重建 | 与校验器版本绑定 |
| `Documents/topic-organize-checkpoint-<dayKey>.json` | 两阶段整理的断点 | 可删/重建 | 支持续跑 |
| `Documents/topic-action-overrides-v1.json` | 待办编辑、删除墓碑、手动新增、关联承诺、等待命令 ID | **用户数据（不可重建）** | 读取/解码失败转只读保护 |
| `Documents/command-outbox-v1.json` | 创建承诺命令（冻结载荷、状态、回执结果） | 用户操作记录 | 重启续跑；同一待办复用命令 ID |
| `Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg` 与 `-thumb.jpg` | 每日漫画成图与缩略图 | 可重建 | 100MB 预算，LRU 淘汰；指纹变化自动清理旧图 |
| `tmp/AthosShare/<jobID>/` | 裁剪语音/漫画的分享临时副本 | 可重建 | 每次导出独立目录；启动清扫 >24h |
| `UserDefaults` | 设置、账本快照缓存、命令队列能力状态 `athos.outbox.capabilityState.v2`（账本/序号/生成时间/可写/能力/协议版本）等 | 辅助（能力状态随快照持久化，冷启动恢复） | 快照缓存不足以作为真源 |
| 系统照片图库 | 用户主动「保存到相册」的漫画 | 用户资产 | 仅 `.addOnly` 权限；不写元数据路径/ID/引擎 |

### 5.2 Apple Watch

| 路径 | 内容 | 备注 |
|---|---|---|
| `Documents/ledger.json` | `StoredLedger`：账本快照、业务版本/修订历史、`appliedRevisions`、`processedSegments`、`extractionIndex`、`ledgerSequence`、`ledgerID`、`manualSources` | 单文件原子写；写失败回滚并回执 `saveFailed`；损坏先备份，无法备份则只读保护 |
| `Documents/Segments/*.m4a` | 录音原件（写中占位保护） | 手机确认核验落盘后清理 |
| `Documents/transcriptRevisions.json` | 旧版版本记录（兼容迁移） | 迁移后与 ledger 合并 |
| `UserDefaults` 等系统状态 | 会话/预览辅助 | 不存业务真源 |

---

## 6. 通讯协议（WatchConnectivity）

### 6.1 传输通道

| 通道 | 方向 | 用途 |
|---|---|---|
| `transferFile` + `transferUserInfo(SegmentDescriptor)` | 手表 → 手机 | 录音文件本体 + 描述符（ID、时间、时长、大小等） |
| `transferUserInfo` | 手机 → 手表 | `LandedReceipt`（音频落地回执）、`TranscriptEnvelope`（转写结果）、`LinkCommand`（兼容通道） |
| `sendMessage`（可达时）/ `transferUserInfo`（不可达回退） | 手机 ↔ 手表 | 交互式消息（如立即回推快照/命令） |
| `applicationContext` | 手表 → 手机 | `LedgerSnapshot`（最新权威快照 + 最近回执 + 能力字段）与 `TransferStatus`（传输进度，仅展示） |

所有载荷包在 `LinkPayload`（JSON 编码，较大内容可选压缩），键 `athos.payload`。手机/手表解码时按顺序识别信封类型（先 `TranscriptEnvelope`，再其他），未知消息忽略并记 `link.log`。

### 6.2 消息表

| 消息 | 方向 | 关键字段 | 说明 |
|---|---|---|---|
| `SegmentDescriptor` | 手表 → 手机 | `id`、`startedAt`、`duration`、`bytes`、`digest`（若有） | 伴随音频段；手机据此核对文件 |
| `TransferStatus` | 手表 → 手机 | `phase`、`fraction`、`pendingCount` | 传输进度，不承担真源 |
| `LandedReceipt` | 手机 → 手表 | `segmentID`、`at`、`bytes`、`digest`、`outcome`（landed/keptLocal/mismatch/purgeFailed） | 手机已核验落盘后手表才能删本地原件 |
| `TranscriptEnvelope` | 手机 → 手表 | `segmentID`、`startedAt`、`chunks`、`engine`、`finishedAt`、可选 `revision`/`complete`/`gaps` | 转写结果；手表按版本门控，只接受更新版本 |
| `LinkCommand` | 手机 → 手表 | `action`（`drop`/`complete`/`create`）、`commitmentID`、`at`、可选 `expectedUpdatedAt`/`expectedBusinessVersion`/`commandID`/`targetLedgerID`/`createPayload`/`protocolVersion` | 承诺动作；`confirm` 仅兼容解码不安全执行 |
| `CreateCommitmentPayload` | 内嵌于 `LinkCommand` | `sourceActionID`、`action`、`due`、`sourceDay`、`sourceEditVersion`、可选 `evidence`（仅来源引用，不含音频） | 用户确认后的创建内容 |
| `CommandReceipt` | 手表 → 手机（随快照） | `commandID`、`commitmentID`、`outcome`（success/expired/alreadyHandled/notFound/readOnly/saveFailed/rejected）、`resolvedCommitmentID`、`reasonCode` | 创建命令的结果与原因（如 `ledgerChanged`/`sourceConflict`/`identityConflict`/`similarExisting`/`invalidPayload`） |
| `LedgerSnapshot` | 手表 → 手机 | `commitments`、`utterances`、`generatedAt`、`pendingSegments`、`extractionPolicyVersion`、`ledgerSequence`、`ledgerID`、`acknowledgedCommandID(s)`、`commandReceipts`、`supportedCommandActions`、`commandProtocolVersion`、`ledgerWritable` | 手机展示与提醒的唯一权威依据 |

### 6.3 图 2 · 录音交付时序

![录音交付时序](diagrams/audio-delivery.svg)

### 6.4 图 3 · 内容处理流水线

![内容处理流水线](diagrams/content-pipeline.svg)

### 6.5 图 4 · 加入承诺事务

![加入承诺事务](diagrams/commitment-create.svg)

---

## 7. 本轮新增功能的关键设计

### 7.1 按话题段落裁剪语音并分享

- 句子在音频中的位置**只能**用媒体时间 `audioOffset/audioDuration`（来自 `TranscriptSentence`），禁止以 `wallTime - startedAt` 反推；因为 `SonicGate` 压缩静音后，现实时间跨度与媒体时间不一致。
- `AudioClipPlanner.makePlan` 先逐句校验：区间非法、来源缺失、原件已替换（`recordReplaced`）、历史转写无来源摘要无法证明与当前文件同源（`transcriptSourceVerified == false`，保留阅读但禁止按句子裁剪，提示重新转写）、转写版本变化（句子 ID 中的 `#r<revision>` 与来源版本不一致）、越界（容差 0.05s 并夹到媒体总时长）。
  - 严格模式（默认）任何问题都阻止导出；
  - 用户显式选择「仅导出可用片段」时，跳过有问题的句子，只输出可用区间，并在界面标明缺失项。
- 合并规则：保持句子顺序；仅同文件且相邻/重叠（间隔 ≤0.02s）的连续区间合并；不连续选择绝不吞掉中间未选内容。
- 导出：`AudioClipPlanner` 按文件分组、只合并真正重叠/相接（≤0.5ms 舍入）的区间，交错/乱序输入不重复也不吞正间隙；`AudioClipExporter` 在导出开始时为计划实际使用的每个录音段冻结来源身份 `SourceIdentity{url,digest,revision,mediaDuration}`——对已校验来源即使 `AudioClipSource.sourceDigest` 未填也计算实际文件摘要并冻结（`freezeSources`），未校验来源（历史无摘要转写）在规划与冻结两处都被拒绝（`unverifiedTranscript`）——再用 `AVMutableComposition` + `AVAssetExportPresetAppleM4A` 输出到 `tmp/AthosShare/<UUID>/Athos_yyyyMMdd_HHmm_片段.m4a`；每个 `await` 后及完成前检查取消，校验文件大小、导出时长（偏差 ≤ max(0.35s, 8%)），并用当前来源描述 + 重新计算的文件摘要对照冻结基准（`verifyFrozen`）。失败/取消/未交付由 `export` 自身 `defer` 清临时目录，原件不动。
- 分享：`AudioShareSheet` 分阶段：生成片段 → 试听/核对 → 「分享到其他 App」（系统 `UIActivityViewController`）或「存储到文件」（`UIDocumentPickerViewController(forExporting:asCopy:)`）；异步导出返回后再检查面板可见性/任务取消，面板已关闭则丢弃结果并删除目录；分享/存储前用冻结基准重新核对当前来源与导出文件；日期范围按最终选中句子的最早 `wallTime` 与最晚 `endWallTime` 计算（跨午夜单句可识别）。整段录音分享结束以 `ShareSheet` 完成回调删除临时副本；删除录音会取消导出、清空临时分享目录并按跨日范围 + 话题句子归属失效漫画。
- 回听：话题连续回听（`AudioPlayback.playSequence`）使用 `AVPlayer` + `AVPlayerItem.forwardPlaybackEndTime` 精确停在每个裁剪区间末尾，进度由周期时间观察更新，结束通知/时间观察/`AVAudioPlayer` 代理均校验播放器或序列代身份，不靠轮询检查越界。

### 7.2 待办编辑与一键加入承诺

- 覆盖层 `topic-action-overrides-v1.json` 保存 `ActionOverrideRecord`：`origin`（generated/manual）、`sourceTopicID`、`sourceActionID`、`originalText`、`editedText`、`due`、`deadlineText`、`isDeleted` 墓碑、`linkedCommitmentID`、`pendingCommandID`、`editVersion`、`updatedAt`。
- `ActionOverlay.resolve` 匹配规则（第二轮整改）：精确来源 ID 必须原文一致或证据句重叠；否则按原文规范化在当天唯一待办 + 未分配记录中唯一才恢复关联；**有效编辑记录与删除墓碑共同参与唯一性判断**，同一条待办命中多条记录时视为歧义——不隐藏、不套用旧编辑，编辑记录进入「待重新关联」。`ActionEditStore.ensureRecord` 复用同一身份规则（`ActionOverlay.matches`）并统计活动编辑 + 墓碑的全部候选：存在歧义或唯一记录已删除时返回 `nil` 并给出原因，模型把旧 ID 复用到不同正文时不会取回旧编辑记录。
- 新增待办 / 编辑 / 删除：`TopicActionEditorSheet`；删除保留墓碑避免重新整理后再次冒出；删除/修改是否允许以持久命令队列有效状态（`CommandOutbox.blocksSourceAction`）统一决定：waiting/pending/needsRetry/needsLink 期间均保持保护，failed 终态解除保护。取消仅对**从未交给手表**（`lastSentAt == nil`）且等待标记已登记、待办存在、两个存储均可写的 waiting 命令开放（`CommandOutbox.canCancel`，UI 与 `cancel` 共用；取消写盘失败给出提示并保持原队列与标记）。
- 加入承诺（方案 A：手表正式落账）：
  1. 手机 `CommandOutbox.submitCreate` 先经事务化 `commit` 落盘命令（`waiting`）并给待办打上 `pendingCommandID`；写盘失败回滚内存/不发送，`setPending` 失败回滚队列，回滚再失败则终止为 `failed` 防止重启后自动发送；入队即绑定已知目标账本，未知账本的命令在首次发送前需用户明确重试确认；
  2. 仅在权威快照声明 `supportedCommandActions` 包含 `create`、`commandProtocolVersion == LinkCapability.currentProtocolVersion` 且 `ledgerWritable` 时才发送；换表/账本变化时旧命令标记为失效（`targetLedgerID` 不匹配），不自动写入新账本；归属旧实例/低序号/旧协议的回执快照只消费回执且禁止换账本刷新能力；同账本同序号能力刷新先经业务前置门控（`SnapshotApplyGate.allowsCapabilityRefresh`），最终由队列持有的独立 `CapabilityCursor` + `CapabilityRefreshGate` 按（账本、序号、生成时间）单调判定并持久化，同序号乱序旧快照一律拒绝、冷启动恢复持久能力状态；从未发送的只读等待保持 `waiting`（可取消），已发送记录在能力缺失/协议不符/只读时保持 `pending` 或 `needsRetry`、绝不再回到可取消状态（用内存退避避免空转，能力刷新成功后立即重试）；
  3. 同序号快照门控纳入队列等待中的命令 ID，`success / alreadyHandled / readOnly / saveFailed / rejected / expired` 回执均能进入消费；回执应用前校验 **命令目标账本 = 回执来源账本 = 当前有效账本**，终态 `failed` 为吸收态不再因 `lastOutcome` 不同重新应用；`readOnly/saveFailed` 进入 `needsRetry` 且保持待办等待保护；`pending` 超时（默认 8s）由独立可取消调度任务重发同一 `commandID`/冻结载荷（不依赖新快照，前台恢复与能力刷新也会触发）；未绑定账本命令不会自动发送；已落账但回执滚动丢失时按预分配承诺 ID + 手动来源核对恢复；
  4. 手表 `WatchLedger.applyCreate` 依次校验：协议版本与目标账本实例（缺失/不匹配拒绝）→ 正文非空且 ≤200 字 → 持久 `manualSources` 去重（同来源同指纹幂等成功；同来源不同指纹拒绝）→ 同承诺 ID 冲突检查 → `matchingOpenMine` 同时比较规范化动作与截止时间（命中时先持久化来源映射再返回 `alreadyHandled`，不重复创建）→ `createManual` 落账 + `ledgerSequence + 1` + 原子写盘（失败回滚并回执 `saveFailed`）；
  5. 快照回执回到手机后：`CommandOutbox` 消费（校验账本来源）→ `ActionEditStore.setLinked` 成功后才移除队列记录；本地关联写盘失败进入 `needsLink` 可重试（不重发创建命令），目标待办不存在/写盘失败返回 false 并保留队列与保护 → 待办显示「已加入 · 查看承诺」；正式承诺与提醒事项只消费权威快照。`confirm` 统一校验目标账本 == 当前账本：换表后 `needsLink` 重试不得把旧账本承诺 ID 写入当前待办，直接以 `ledgerChanged` 终止并解除等待标记；`needsLink` 是业务成功吸收态，迟到/乱序的只读、保存失败、拒绝回执不再回退。队列文件损坏先备份，备份失败进入只读保护，绝不用空队列覆盖。启动时核对队列与覆盖层：只终止「等待标记确实未登记」的未发送 `waiting`，已正确登记的正常等待保留；`needsLink` 遇换表转 `ledgerChanged`；已关联/已删除待办的残留记录终止或移除；孤立等待标记清理。**写盘失败降级说明**：正常发送/回执状态迁移经 `commit` 写盘失败即回滚内存；仅 `needsLink` 在本地关联成功（或回执确认）但队列落盘失败时保留内存降级状态以防重复发送，重启后由启动核对按持久记录的 pending 标记/关联状态恢复或终止。
- 首版不支持对手动承诺做正文修改（`update` 动作未开放），避免扩大账本修改面；完成/移除可删除手动承诺，若仍要完成可再「加入承诺」重建（正文相同会被 `matchingOpenMine` 命中为 `alreadyHandled`，此时若原承诺仍开启则无需重复创建；如原承诺已完成，则会创建一条新的）。

### 7.3 每日漫画

- 输入端 `DailyComicInput`：当天有效的 `TopicDisplayItem` 快照（可空）、当天真实 `TranscriptSentence`、解析后的待办（含用户修改/手动新增）、是否部分转写与完整性提示。
- `DailyComicPlanner.plan`（确定性规则，不新增模型推理）：
  - 无话题但有真实原话 → 只排原话简版，`isPendingOrganization = true`，notes 加「待整理 · 先看今天的真实原话」；
  - 单话题 → 开场（话题标题）+（摘要与标题不同时）聊到 + 真实原话 + 接下来（待办，最多 3 条，超出标注条数）；上限 4 格；
  - 多话题 → 最多 4 格，按分散采样保留首尾话题；最后一格有待办时为「接下来」；
  - 场景 `ComicScene` 只按时段（05–11 早晨、11–17 白天、17–22 傍晚、其余夜间），不暗示未证实的人物/地点；原话只来自 `TranscriptSentence.text`。
  - 指纹：`FNV-1a 64` 对 dayKey、模板版本（当前 2）、待整理/部分转写标记、标题、每格类型/场景/标题/摘要/原话/待办/句子 ID/是否用户记录，以及纯逻辑 `DailyComicSourceSignature.make` 计算出的 `sourceSignature`（覆盖真实原话正文/段/偏移/时长、`wallTime`/`wallEndTime`/估算标记、发言人/时区、话题标题/摘要/顺序/起止/说话人/句子归属顺序/待办、解析后待办的编辑/手动/待重新关联/关联承诺/等待命令/原文/证据，以及完整性提示与部分转写标记）计算；证据句 ID 先稳定顺序去重，不依赖 Set 遍历顺序；逐字段回归验证任一字段变化都会改变签名与指纹。
- 渲染与缓存：`DailyComicService` 汇总输入 → 规划 → 命中缓存直接用（校验缩略图存在并更新最近访问时间），否则主线程 `ImageRenderer` 1080×1440 渲染 `ComicPage`；JPEG 编码与缩略图在后台任务写入独立临时目录（`AthosComicStaging/<UUID>`），回到主线程后复核生成代数与重新计算的来源指纹，一致才提交正式缓存并发布结果。正式缓存提交为全量/缩略图**两个文件分别原子写入**（各自 `Data.write(options: .atomic)`）后清理同目录其他指纹，并非跨两文件的单一事务。每个日期有生成代数：失效/删除推进代数、取消并移除运行中任务；旧任务完成后因代数不匹配不能写回、失败分支也只清自己代数内的结果。在途请求只合并「同代数 + 同输入指纹 + 非强制重生成」（`ComicRequestPolicy.shouldJoinInFlight`），输入变化或强制重生成会取代旧任务重新生成；后台期间指纹变化时清理该日旧结果与磁盘缓存。`ComicCachePolicy` 在 100MB 预算内按最近访问时间淘汰，不淘汰当前保留文件。无有效输入/生成失败清理对应日结果与磁盘缓存，清理幂等且仅在确有结果/磁盘被清除时递增 `cacheRevision`（避免无输入空态循环刷新）。删除录音按 `DailyComicInvalidation.days`（开始到实际结束/时长，跨午夜多天）加话题句子归属补齐失效全部相关日期。
- 展示与输出：`ReviewView`（选中可用日期，默认最近一天有内容的日子；`reloadToken` 绑定日期/话题版本/待办版本/缓存失效版本）→ `ComicCanvasView`；切换日期/来源变化立即作废旧图并关闭保存、分享、放大入口；保存与分享前用 `ComicRequestPolicy.displayIsCurrent` 再次核验日期、当前输入指纹与成图/缩略图文件；保存到相册首次申请 `.addOnly` 权限，分享走临时副本 + 系统分享；空态明确说明「没有可用录音或转写，不会凭空生成」。
- 手表端：`WeeklyReviewView` 只保留引导页，提示在 iPhone 查看每日漫画；双端均无周统计/完成率/排名展示。

---

## 8. 回归与验证

| 命令 | 覆盖 | 当前结果 |
|---|---|---|
| `make promises` | 承诺引擎、手动创建/修订/回执、周复盘领域 | 316 项全过 |
| `make topiccheck` | 时间映射、会话拼接、话题校验、待办证据 | 176 项全过 |
| `make watchcheck` | 手表端文案、动作校验、空态/同步反馈、账本修订 | 202 项全过 |
| `make segmentcheck` | 音频文件、回执、写盘失败注入、删除保护 | 73 项全过 |
| `make enginecheck` | 采集引擎会话隔离与保存失败 | 14 项全过 |
| `make gate` | 静音门控与切片规则 | 全部通过 |
| `make clipcheck`（新增） | 媒体区间、合并/不连续、缺失/替换/未校验来源/版本/越界、文件名、跨午夜日期范围 | 36 项全过 |
| `make actioncheck`（新增） | 待办精确匹配、原文重关联、墓碑、手动新增、未关联保留、真实 `ActionEditStore` 身份复用/冲突写入拒绝/失败返回 | 38 项全过 |
| `make comiccheck`（新增） | 确定性分镜、真实来源、待到整理、部分转写、指纹失效、场景、缓存预算、来源签名逐字段、跨日失效、在途合并与旧图展示校验 | 81 项全过 |
| `make commandcheck`（新增） | 创建协议编解码、能力字段兼容、账本创建/去重/冲突/换表/恢复/只读、同序号回执门控、能力刷新业务门控与独立游标乱序规则 | 59 项全过 |
| `make outboxcheck`（新增） | 真实 `CommandOutbox` + `ActionEditStore`（桩 `PhoneLink`）：提交/协议/回执账本/终态/保护/独立超时重发/needsLink 换表与吸收/已发送不可取消/正常 waiting 冷启动/能力独立游标与冷启动恢复/启动核对/取消 | 45 项全过 |
| `make projectioncheck`（1103261218 新增） | 本地承诺投影状态映射/非阻塞文案/官方接替/重复点击 10 次去重/同来源多命令防御/resolved 让位 | 30 项全过 |
| `make issuecheck`（1103261218 新增） | 活跃问题推导/严重度排序/日志解析脱敏/保留策略 7 天·2000 条·2MiB/真实文件名脱敏 | 42 项全过 |
| `make densitycheck`（1103261218 新增） | 日期密度 0–5 分级/状态不伪造数量/周与月范围/闰年跨年/时区 | 28 项全过 |
| `make topicclipcheck`（1103261218 新增） | 切片缓存键/清单一致性/SHA-256/预算淘汰 | 28 项全过 |
| `make transcriptsharecheck`（1103261218 新增） | 整理稿与原始转写/32 组语料/10 组长文本/重叠去重与强调保留 | 47 项全过 |
| `make mediacheck`（1103261218 新增，macOS） | 合成 440/660/880Hz → 真实 AVFoundation 导出 → PCM 频谱验证 + 来源冻结/替换/未校验拦截 | 23 项全过 |
| `make comicrender`（1103261218 新增） | 真实规划器 + `ComicPage` 离屏输出 1/2/3/4 格成图 | 4 张成图 |

模拟器构建（iPhone 17e，Debug）通过；截图检查了话题、承诺、录音、复盘（空态/演示）与每日漫画离屏成图样例。

---

## 9. 风险 / 边界与后续

1. **分享到微信**：不接入微信 SDK，依赖系统分享面板；需要真机人工确认微信的分享扩展是否接收 `.m4a` 文件（模拟器无微信）。
2. **裁剪边界依赖转写时间**：`audioOffset/audioDuration` 来自 ASR 词/句时间，句首尾可能带入少量相邻语音或吃掉尾音；这是转写质量问题，不是裁剪逻辑问题，后续可结合静音检测精修。
3. **`AVAssetExportSession` 进度回调粒度**：系统不保证频繁上报，界面用不确定进度指示器 + 可取消导出；导出后做时长校验兜底。
4. **创建承诺首版不支持修改正文**：只支持创建/完成/移除；后续若要开放 `update`，需要扩展账本修订记录、冲突校验与回执协议版本。
5. **手动承诺的相似去重**：`matchingOpenMine` 规范化正文相同且进行中时会返回 `alreadyHandled` 并关联已有承诺，可能让用户以为「没创建成功」；界面需通过回执文案说明「已在承诺里 · 查看承诺」。当前实现已带 `resolvedCommitmentID` 关联。
6. **漫画为确定性模板**：首版复用已有摘要/原话/待办，不生成新文案；人物/场景为原创矢量图形，表达力有限但可追溯、可离线。
7. **手表端漫画**：手表屏幕不适合展示 1080×1440 漫画，故仅保留引导页；后续若要在手表查看缩略图，需要新增快照同步漫画缩略图（尚未实现）。
8. **演示数据播种**：`-seedTopicDemo` 的演示摘要需通过严格 `TopicDigestValidator` 校验（含证据词元规则）；如演示种子与校验规则演进不同步可能得到空态（本轮未修改该演示逻辑）。


---

## 10. 1103261218 增量模块与数据流

本轮在原有「手表为承诺真源 / 手机负责内容生产」架构上新增以下模块，未改变 `LinkProtocol`、承诺账本与队列持久化格式。

### 10.1 话题页信息架构与路由

- 4 Tab 不变（话题 / 承诺 / 录音 / 复盘）；设置入口只保留在录音页右上角齿轮。
- `AppNavigation.Route { id, tab, day?, commitmentID?, sourceActionID?, topicID?, opensSettings }` 跨 Tab 传递目标日/话题/待办/承诺；`consume(id)` 防止重复处理。`openSettings()` 路由到录音页并打开 `SettingsView` sheet，兼容旧 `-showSettings` / `-openSettings`。

### 10.2 本地优先承诺投影

- 数据源仍只有 `CommandOutbox` 持久队列与 `PromiseStore` 权威账本镜像，**不建第二份本地账本**。
- `LocalCommitmentProjectionBuilder.make(records:officialCommitmentIDs:)`：按 `commandID` 去重、空白跳过、`resolvedCommitmentID ∈ 官方列表` 让位（`needsLink` 且 `resolved ?? proposed ∈ 官方` 也隐藏）、失败进 `attention`、同来源残留多命令防御去重（有效优先、最新优先）。
- 状态映射：`waiting+bound→queued`、`waiting+unbound→needsBinding`、`pending→syncing`、`needsRetry→retrying`、`needsLink→needsLocalLink`、`failed→failed`；文案统一「已加入 · …」，不出现阻塞性「等待连接手表」。
- 展示：`PromiseHomeView` 顶部「本机已加入 / 需要处理」区；`TopicTimelineView.actionRow` 显示状态与「查看/重试/取消」；正式承诺到达后投影自动让位。

### 10.3 告警中心与运行日志

- `ActiveIssueCoordinator.issues(for: IssueSnapshot, now:)`：由存储只读/读取失败、整理失败/过期、转写待办/失败/部分、承诺失败/关注项、模型不可用、待办覆盖层错误、当日整理补充提示实时推导 `ActiveIssue`，经 `ActiveIssueList.normalize` 去重、严重度优先、时间倒序。
- 话题页顶栏仅一个告警图标（无问题隐藏）；点开 `IssueCenterView`（摘要、问题卡、动作按钮 `organize/openAudio/openSettings/recoverStorage/openPromises/openLog`）。底部/问题卡可进 `DiagnosticLogView`。
- `DiagnosticLogParser`：解析 `ISO8601(带/不带小数秒) + 两空格 + 消息`，分级（错误/提醒/信息）与分类（录音/同步/转写/话题/承诺/模型/语音切片/漫画/存储/其他），展示脱敏路径/UUID/长 hex/真实文件名。
- `LinkLog.write`：写入前强制 `redact`，超过 64KB 触发 `DiagnosticLogRetention.prune`（7 天 / 2000 条 / 2MiB，先到为准）；全部 `try?` 失败不阻断业务；`clear()` 仅删 `link.log`。`WhisperTranscription` 诊断日志已移除识别文本样本。

### 10.4 话题语音切片与缓存

- 纯规则 `Shared/Domain/TopicClip.swift`：缓存键 `SHA256(dayKey|topicID|排序后的来源身份[句ID/偏移/时长/source.revision/sourceDigest/mediaDuration/verified])`，不含标题/摘要；`TopicClipManifest`（schema 1）记录时长、字节数、产物摘要与来源；`TopicClipCachePolicy` LRU 淘汰。
- `TopicClipCache`（`@MainActor`）：根目录 `Library/Caches/TopicClips/v1/<opaque-key>/{audio.m4a,manifest.json}`；预算 256MiB、单文件 32MiB；`storeClip` 写 `.staging-UUID` 校验字节数与 SHA-256 后替换目录并淘汰；`cachedClip` 每次复核清单与当前来源一致性、文件大小与文件 SHA-256，失败即失效。
- `TopicClipCoordinator`（`@MainActor ObservableObject`）：单活动任务（取消旧任务再启动）；`prepare` 命中缓存直接 ready；`prewarm` 在非演示、非整理中、磁盘 ≥500MiB 时后台预热首个未缓存话题；严格模式仅完整计划可入长期缓存，否则走 `allowPartial` 且仅本次分享；导出后重新读取最新录音库核对 `cacheKey` 与 `sentenceIDs`，并校验 `manifestMatchesCurrentSources`。
- `AudioClipExporter.export`：导出开始冻结来源身份（文件摘要/版本/时长），组成 `AVMutableComposition` 导出 M4A，完成前调用 `latestSources()` 复核冻结基准；`revalidate` 供分享前再次核对。
- UI：`TopicShareSheet`（状态卡/进度/试听/分享/存文件/重新生成/按句子挑选旧 `AudioShareSheet`）、`TopicTranscriptPreview`。

### 10.5 话题文字稿

- `TopicTranscriptDocument`：标题、日期时间行、摘要、逐句段落（来源句 ID、原文 `sourceText`、展示 `displayText`、时间标签、估算标记）、生成待办（后续事项）、手工补充（我的补充）、提示 notes。
- `TranscriptTextQuality.normalizeDisplay`：仅压缩多余空白、移除中文与中文/中文标点间空格、合并连续重复标点与常见中英标点重复、补句末标点；不改英文/数字内部空格、不删数字/金额/否定词。`preservesKeyFacts` 校验数字/否定词/货币金额；校验失败退回原文。
- 原始转写模式逐字输出原句，不加载摘要/待办；整理稿由当前话题与动作实时计算，不持久化旧稿。
- `TopicTranscriptPreview`：整理稿/原始转写切换、复制、系统分享、存 UTF-8 `.txt`（临时 job 目录）。

### 10.6 日期密度

- `TopicDayDensity` / `TopicDensityRules`：阈值 0/1–2→1/3–5→2/6–9→3/10–15→4/≥16→5；待整理/失败/过期不显示数量；`countText` 超过 99 显示 `99+`；`dayRange` 最多 3700 天、`weekDays` 周一起始。
- `TopicStore.density(for:)` 读当前快照/状态；`WeekDensityStrip` 连续 7 天柱高+数量/状态；`MonthDensitySheet` 月历热力 0–5 级（颜色+数字）与「回到今天」。

### 10.7 每日漫画 2.0

- `DailyComic` `templateVersion = 3`；`DailyComicPlanner` 评分（决策词/行动证据/编辑或手动待办/链接承诺/长度/引用可用/单句扣分）选话题，最多 4 格；无动作多话题按首/尾/中段分布；有动作则最多 3 个话题 + 1 格整合行动清单；单话题按开场/摘要/原话/接下来逐步组合，不强行补满；无话题用 `quoteOnlyPanels` 真实原话简版并标「待整理」。
- `ComicVisualPlanner.plan(index:kind:count:)` 生成确定性 `ComicVisualPlan { pose, shot, composition, paletteID, propID }`（6 姿态/4 景别/4 构图/4 配色/4 道具），`ComicPanel.sourceTopicIDs/sourceActionIDs` 保留来源。
- `ComicCanvasView`：奇偶格左右交替插画区、五套柔和背景色与斜纹、角色 6 姿态 + 5 表情、动作线、道具按景别缩放；文字区与插画区分栏不重叠。

### 10.8 设置页

- `SettingsView`（sheet，仅录音页齿轮进入）分组：录音与转写、识别优化（术语表）、本机语义模型（Qwen3-4B 本机方案）、记忆与承诺、提醒事项（「自动写入提醒事项」仅控 Apple 提醒事项，不影响手机→手表同步）、设备与兼容性、数据与诊断（话题切片缓存字节与清除、运行日志、清理临时分享文件）、关于（版本号与本机处理说明）。原持久设置键不变。

### 10.9 列表瀑布流分页与展示优化（0807261219）

- `Shared/Domain/FeedPaging.swift`：`DayFeedGroups<Item>` 把任意带日期的条目按本地日分组（`DayFeedPaging.group(_:calendar:date:sorted:)`，天按日期降序），`visibleDays(limit:)` 截取前 N 天、`hasMore(after:)`、`index(of:calendar:)`；`DayFeedPaging.defaultPageSize = 7`、`nextLimit(current:totalDays:pageSize:)` 每次追加一页、`limitToInclude(day:in:calendar:minimum:pageSize:)` 在跨天跳转时把已加载天数补到包含目标日的整页（不存在返回 nil）。纯函数无持久化。
- 录音页 `AudioLibraryView`：顶部日期条默认折叠为单行胶囊（日历图标 + 日期摘要 + 选择日期/收起），`showCalendar` 为真时才展开 `MonthCalendar`；`feed` 为 `DayFeedGroups<AudioLibrary.Item>`（`startedAt` 降序），`feedSection` 用 `LazyVStack` 只画 `visibleDays(limit: visibleDayCount)`；`feedFooter` 在 `visibleDayCount < totalDays` 时露出即触发 `visibleDayCount = nextLimit(...)`，到底显示「没有更早的录音了 · 已显示全部 N 天」；空数据显示空态卡 + 「暂无录音数据」；跨 Tab 路由 `focusDay` 用 `limitToInclude` 补齐后 `scrollTo`，无录音日显示提示条。
- 承诺页 `PromiseHomeView`：同一 `DayFeedPaging` 按 `createdAt` 分组（天新→旧，天内时间正序），筛选收进右上角 `Menu`（进行中/已完成/全部记忆），切换重置 `visibleDayCount = 7`；顶部未绑定手表信息收敛为右上角 `applewatch` 图标胶囊，`localProjectionCount = active + attention` 以 `Theme.pending` 徽标显示，点击弹 `LocalCommitmentsSheet`（本机已加入 / 需要处理）。
- 音频库内部排序：`AudioLibrary.items` 与 `items(on:)` 均按 `startedAt` 降序（最新到最早）。
- 话题页 `TopicTimelineOrder.newestFirst`：视图层按 `startAt` 降序、`endAt` 降序、`id` 降序排列快照话题，不改快照存储顺序。顶栏图标常显：`hasIssues` → 黄色三角（`Theme.pending`），否则绿色对勾（`Color.green`）；`IssueCenterView` 空态绿色对勾。编辑待办截止时间：日期框按钮 → `DueDatePickerSheet`（wheel `DatePicker`，`displayedComponents: [.date, .hourAndMinute]`，取消/确定）。
- 复盘页位图渲染：`ComicRasterView(imageURL:comic:)` 直接显示 `DailyComicService` 缓存 JPEG；`ComicImageCache`（`NSCache` 6 张 / 72MB 成本上限）命中即用，否则 `Task.detached` 读取文件 → `UIImage(data:)` → `preparingForDisplay()` 后缓存并回主线程；矢量 `ComicCanvasView` 保留用于查看器/离屏成图，两者共用 `ComicAccessibilityText.make(for:)`。`DailyComicService.plannedDay(for:)` 把「构造输入 + 规划」合并为一次，`planFingerprint` 与 `load` 复用同一 `PlannedDay`，缓存命中与失效语义不变。

### 10.10 审查整改补充（0807261219）

- 隔离演示边界：`CommandOutbox.init` 在构造阶段识别 `-isolatedDemo`（目录直接指向 `Caches/AthosIsolatedDemo/command-outbox-v1.json`、不读正式 `UserDefaults` 能力游标、不在 init 执行 `reconcileOnLoad`），由 `activateIsolatedDemo` 在两个存储都切换后统一核对；`PromiseStore` 将隔离模式视为演示（不恢复正式快照/不激活 `PhoneLink`）；`CommandOutbox.attemptSend` 在隔离模式仅 `hold` 为 `waiting`；`PhoneLink.send(command)` DEBUG 下拦截所有隔离演示命令。
- 命令队列事务（R07）：`rejoin` 与 `submitCreate` 替换失败记录时在同一 `commit` 中移除旧记录并追加新记录，`setPending` 失败时回滚恢复旧记录，写盘失败保留原记录。
- 截止时间清除（R05）：`ActionOverrideRecord.dueCleared: Bool?` 可选持久化字段；`ActionEditStore.update(... dueCleared:)` 在 `due == nil && dueCleared` 写 `true`，重新设置日期清 nil；`TopicTimelineView.submitJoin` 对 `dueCleared == true` 不再从 `deadlineText` 回填。
- 日期滚轮（R04）：`DueDatePickerSheet` 内部 `@State draft`，仅「确定」写回 binding；`ScrollView` + `.presentationDetents([.medium, .large])`。
- 承诺页同款日期交互（R03/R10/R12）：`PromiseHomeView` 增加折叠日期条与 `MonthCalendar`（`onSelect` 回调直接 `focusDay`，重复选同一天也触发）、空日提示；全部记忆下历史状态使用 `MemoryArchiveRow` 并显示状态徽标；路由承诺 ID 优先，日期在当前筛选不存在时回落「全部记忆」仍无则提示。
- 漫画位图（R08/R09）：`ComicRasterView` 失败态/重试与 `reloadToken` 重新解码；`DailyComicService` 按 `TopicStore.stateRevision|ActionEditStore.revision` 缓存 `plannedDay`，写新图后调用 `ComicImageCache.removeImage(for:)`。
- 问题中心（R13）：`attentionCommitments = max(投影中 needsLocalLink 数, 队列中 state == needsLink 数)`；告警三角使用 `Theme.warningYellow`；`AppNavigation.Route.opensLocalCommitments` 支持从问题中心直达承诺页本机弹层。
- 列表性能（R11）：录音页/承诺页用 `@State` 缓存 `DayFeedGroups`（仅在数据源/筛选变化时重建），天内 `LazyVStack`。
- 无障碍（R14）：告警与手表图标点击区 44×44；`MonthCalendar` 日格提供完整年月日/有录音/今天/已选中辅助标签与 selected trait。
