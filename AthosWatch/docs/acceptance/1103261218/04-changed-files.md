# 04 变更文件清单（基线 `a0649cd` → 工作区 `1103261218`）

> 说明：工作区同时包含上一轮 `1102261218` 的未提交改动；下表按来源分组。所有路径相对 `AthosWatch/`。

## A. 本轮新增（19 个源码/测试 + 验收材料）

| 文件 | 作用 |
|---|---|
| `Shared/Domain/LocalCommitmentProjection.swift` | 本机已加入承诺投影、状态映射、同来源去重 |
| `Shared/Domain/DiagnosticLog.swift` | 日志解析/脱敏/分级分类、保留策略 `DiagnosticLogRetention`、活跃问题模型 |
| `Shared/Domain/TopicDayDensity.swift` | 日期密度分级、周/月日期范围 |
| `Shared/Domain/TopicClip.swift` | 话题语音切片缓存键、清单一致性、预算淘汰 |
| `Shared/Domain/TopicTranscriptDocument.swift` | 整理稿/原始转写文档、保守文本清理与事实保护 |
| `Phone/Services/ActiveIssueCoordinator.swift` | 由业务快照推导活跃问题与可执行动作 |
| `Phone/Services/TopicClipCoordinator.swift` | 话题切片准备/预热/取消/失效/落缓存 |
| `Phone/Data/TopicClipCache.swift` | 切片长期缓存（256MiB / 32MiB / SHA-256 校验） |
| `Phone/UI/DiagnosticLogView.swift` | 运行日志页（筛选、按天分组、清空确认） |
| `Phone/UI/IssueCenterView.swift` | 问题中心（严重度、动作按钮、跳转日志） |
| `Phone/UI/TopicShareSheet.swift` | 话题语音切片分享面板（试听/分享/存文件/逐句挑选） |
| `Phone/UI/TopicTranscriptPreview.swift` | 文字稿预览（整理稿/原始转写切换、复制/分享/存 txt） |
| `Phone/UI/TopicDateDensityViews.swift` | 周密度条 `WeekDensityStrip` 与月历热力 `MonthDensitySheet` |
| `Tests/projection/main.swift` | 投影回归（30 项） |
| `Tests/issue/main.swift` | 问题中心/日志保留/脱敏回归（42 项） |
| `Tests/density/main.swift` | 日期密度回归（28 项） |
| `Tests/topicclip/main.swift` | 切片规则与缓存预算回归（28 项） |
| `Tests/transcriptshare/main.swift` | 文字稿整理与分享回归（47 项，含 32 组语料 + 10 组长文本对照） |
| `Tests/media/MediaCheck.swift` | 真实 AVFoundation 合成音频导出与频谱验证（23 项，macOS 命令行） |
| `Tests/comicrender/ComicRender.swift` | 漫画 1/2/3/4 格离屏成图工具（真实规划器 + ComicPage） |
| `docs/acceptance/1103261218/*` | 本轮验收材料（8 份 + 引用截图） |

## B. 本轮修改（含上轮新增文件的本轮迭代）

| 文件 | 本轮变更 |
|---|---|
| `Makefile` | 新增 `projectioncheck` / `issuecheck` / `densitycheck` / `topicclipcheck` / `transcriptsharecheck` / `mediacheck` / `comicrender` |
| `project.yml` | `MARKETING_VERSION: 1103261218`，并 `make gen` 重新生成工程 |
| `Shared/Domain/AppVersion.swift` | `current = "1103261218"` |
| `Shared/Domain/DailyComic.swift` | 漫画 2.0：视觉计划、评分选话题、单/多话题/无话题分镜整合、templateVersion 3 |
| `Shared/Transport/LinkLog.swift` | 写入前脱敏、64KB 触发保留策略裁剪、`clear()` |
| `Phone/App/AthosPhoneApp.swift` | 初始 Tab 兼容 `-showSettings/-openSettings` 等 DEBUG 路由 |
| `Phone/App/AppNavigation.swift`（上轮新增） | 路由支持 `day/topicID/sourceActionID/opensSettings`，openPromises/openTopics/openAudio/openReview/openSettings |
| `Phone/Data/ActionEditStore.swift`（上轮新增） | 已加入/同步中待办的保护文案 |
| `Phone/Data/CommandOutbox.swift`（上轮新增） | 非阻塞状态文案、投影快照、已知账本 ID |
| `Phone/Data/TopicStore.swift` | `density(for:)` / `densities(from:through:)` |
| `Phone/Services/AudioClipExporter.swift`（上轮新增） | `export` 支持 `latestSources`，完成前复核最新来源 |
| `Phone/Services/WhisperTranscription.swift` | 诊断日志移除识别文字/token 文本样本（隐私收敛） |
| `Phone/UI/AudioLibraryView.swift` | 新增设置齿轮入口与路由处理，保留刷新按钮 |
| `Phone/UI/AudioShareSheet.swift`（上轮新增） | 导出传入 `latestSources` 回调 |
| `Phone/UI/ComicCanvasView.swift`（上轮新增） | 漫画 2.0 视觉重绘（姿态/表情/景别/配色/构图/动作线） |
| `Phone/UI/PromiseHomeView.swift` | 「本机已加入 / 需要处理」投影区、来源路由、重试/取消 |
| `Phone/UI/ReviewView.swift` | 支持显式日期路由，切日不覆盖显式选择 |
| `Phone/UI/SettingsView.swift` | 设置分组重写（录音与转写/识别优化/本机语义模型/记忆与承诺/提醒事项/设备与兼容性/数据与诊断/关于），新增缓存清理、运行日志、临时文件清理 |
| `Phone/UI/TopicTimelineView.swift` | 单告警图标、周密度条、话题三入口（回听/分享语音/分享文字稿）、非阻塞加入承诺、移除设置入口、DEBUG 场景参数 |
| `Tests/comic/main.swift` | templateVersion 3 断言 + 漫画 2.0 补充 7 项（共 90 项） |
| `docs/acceptance/REPORT.md`、`regression-results.md`、`compatibility-matrix.md`、`docs/ARCHITECTURE.md`、`docs/HANDOFF.md` | 本轮更新 |
| `.workbuddy/memory/2026-12-18.md` | 本轮记忆更新 |

## C. 沿用上一轮 `1102261218` 的未提交改动（本轮未再改）

- `Phone/Data/AudioLibrary.swift`、`Phone/Data/PromiseStore.swift`
- `Shared/Domain/ActionEdit.swift`、`AudioClipPlan.swift`、`Commitment.swift`、`CommitmentLedger.swift`、`CommitmentMerger.swift`
- `Shared/Transport/LinkProtocol.swift`
- `Sources/Debug/WatchPreviewScenario.swift`、`Sources/Link/WatchLedger.swift`、`WatchLink.swift`
- `Sources/UI/PromiseDetailView.swift`、`PromiseRowView.swift`、`WatchCopy.swift`、`WatchPresentation.swift`、`WeeklyReviewView.swift`
- `Support/Info-Phone.plist`
- `Tests/action/main.swift`、`Tests/clip/main.swift`、`Tests/command/main.swift`、`Tests/outbox/main.swift`
- `docs/diagrams/architecture.svg`、`audio-delivery.svg`、`commitment-create.svg`、`content-pipeline.svg`
- `docs/acceptance/screenshots/1102261218/*`、`设计 AthosWatch APP.miora`

## D. 本轮新增截图/成图（`docs/acceptance/screenshots/1103261218/`）

`01-topic-home`、`02-topic-expanded`、`03-promises`、`04-audio-library`、`05-review-comic`、`06-settings`、`07-issue-center`、`08-log`、`09-month-calendar`、`10-topic-share`、`11-transcript-preview`、`12-edit-action`、`14-topic-home-dark`、`15-comic-dark`、`16-topic-home-large-text`（均为 iPhone 17e 模拟器）；`comic-1-panel.png`～`comic-4-panels.png`（macOS 离屏 1080×1440 成图）。
