# 04 涉及文件（0807261219）

## 本轮新增

| 文件 | 说明 |
|---|---|
| `Shared/Domain/FeedPaging.swift` | `DayFeedGroups` / `DayFeedPaging`（按天分组、7 天分页、追加、定位补齐） |
| `Phone/UI/ComicRasterView.swift` | 复盘页位图漫画视图 + `ComicImageCache` 异步解码缓存 |
| `Tests/feed/main.swift` | 分页纯逻辑回归（24 项，`make feedcheck`） |

## 本轮修改

| 文件 | 改动 |
|---|---|
| `Shared/Domain/AppVersion.swift`、`project.yml` | 版本 `0807261219` |
| `Makefile` | 新增 `feedcheck` 目标；补齐各 `check` 目标的 help 注释 |
| `Phone/Services/DailyComicService.swift` | `PlannedDay` + `plannedDay(for:)`，`planFingerprint`/`load` 复用规划结果 |
| `Phone/UI/ReviewView.swift` | 位图漫画替换矢量页、`availableDays` 单次计算、`actionRow` 不再每次 body 复核 |
| `Phone/UI/ComicCanvasView.swift` | 可访问文本抽为 `ComicAccessibilityText` |
| `Phone/Data/AudioLibrary.swift` | `items(on:)` 按 `startedAt` 降序 |
| `Phone/UI/AudioLibraryView.swift` | 瀑布流分页、日期条折叠/展开日历、页脚加载与到底提示、详情 2 行折叠 + 图形操作按钮、`-scrollFeedToEnd` 钩子 |
| `Phone/UI/PromiseHomeView.swift` | 按天瀑布流分页、筛选 Menu、右上角手表图标+徽标、`LocalCommitmentsSheet`、`-showLocalSheet` 钩子 |
| `Shared/Domain/TopicTimeline.swift` | `TopicTimelineOrder.newestFirst` |
| `Phone/UI/TopicTimelineView.swift` | 话题最新到最早、告警图标常显（黄三角/绿勾）、DEBUG 钩子按 newestFirst |
| `Phone/UI/IssueCenterView.swift` | 空态绿色对勾 |
| `Phone/UI/TopicActionEditorSheet.swift` | 日期框按钮 + `DueDatePickerSheet`（日期+时间 wheel）、`-showDatePicker` 钩子；复核 R05：编辑器初始化恢复 `dueCleared`、手动新增透传 `dueCleared` |
| `Phone/Data/ActionEditStore.swift` | 复核 R01：构造阶段解析隔离路径 `resolvedStoreURL`（`-isolatedDemo` 不读正式 Documents）；R05：`update` 只改正文保留 `dueCleared`、`createManual` 支持持久化 |
| `Phone/Data/CommandOutbox.swift` | 复核 R07：`rejoin` 回滚失败且标记写盘再失败时内存强制终态；`attemptSend` 发送前核对来源（缺失/不匹配一律终态不发）；`reconcileOnLoad` 终止无来源记录；测试写盘故障注入 `testWillFailPersist` |
| `Shared/Domain/LocalCommitmentProjection.swift` | 复核 R13：新增 `LocalCommitmentRepairItem` / `pendingLinkRepairs` 与统一展示口径 `LocalCommitmentDisplay` / `display`，补回被正式承诺去重隐藏的 `.needsLink` |
| `Phone/UI/PromiseHomeView.swift` | 复核 R13：本机弹层新增「本机记录待修复」区（重试/查看来源），空态判断纳入待修复列表 |
| `Phone/UI/TopicTimelineView.swift` | 复核 R13：问题中心 `needsLink` 计数改用 `projectionSnapshots()` 与弹层同源 |
| `Tests/action/main.swift`、`Tests/outbox/main.swift`、`Tests/projection/main.swift` | 复核新增 28 项回归（action 46 / outbox 68 / projection 38） |
| `AthosWatch.xcodeproj` | `make gen` 重新生成（纳入新文件） |

## 工作区中上一轮（1103261218，未提交）遗留改动

`TopicClipCoordinator.swift`、`TopicShareSheet.swift`、`TopicClip.swift`、`TopicDayDensity.swift`（`TopicDaySelectionPolicy`）、`TopicStore.swift`（`TranscriptionPresence` 索引、`isolatedDemoWritable`）、`TopicTranscriptPreview.swift`、`TopicTranscriptDocument.swift`、`CommandOutbox.swift`、`ActionEditStore.swift`、`IssueCenterView.swift`、`ActiveIssueCoordinator.swift`、`DiagnosticLog.swift`、`TopicDigest.swift`、`DailyComic.swift`、`IsolatedDemoAudio.swift`、`AudioClipExporter.swift`、`AthosPhoneApp.swift`、`PromiseStore.swift`、`RecordingController.swift`、`LinkLog.swift`、`LocalTranscriber.swift`、`LocalTopicModelClient.swift`、`PhoneLink.swift`、`WhisperTranscription.swift`、`SettingsView.swift`、`Commitment*.swift`、`LinkProtocol.swift`、`Sources/...` 日志脱敏与口径调整、`Tests/*` 扩展、`docs/HANDOFF.md`、`docs/ARCHITECTURE.md`、`docs/acceptance/1103261218/*`、`.workbuddy/memory/2026-12-18.md` 等。

> 工作区全部改动尚未提交；本表仅区分「本轮新增/修改」与「上一轮遗留」。
