# Athos 手表端 v2.4.0 交互重构：设计摘要、实施记录与整改记录

> 设计原文：`docs/design/watch-v2.4.0-interaction-design.md`（Codex `consult.sh design` 输出，2026-12-16）
> 实施：WorkBuddy；验收：Codex `consult.sh review`（第一轮报告存档：`docs/design/watch-v2.4.0-review-round1.md`）
> 截图证据：`docs/screenshots/v2.4.0-watch/`（当前 96 张：42mm 无前缀、46mm 带 `46-` 前缀、AOD 带 `-dimmed`、实时实跑带 `live-`）
> 本文档的每条验证结论都标注证据类型：**自动化回归** / **模拟器截图** / **模拟器实跑** / **源码核对** / **真机待验证**。没有实际执行过的操作不写成「已通过」。

---

## 1. 产品定义（Codex 定稿摘要）

一句话职责：**抬腕记录，低头确认，偶尔回顾。让 Athos 帮你记住答应过的事，慢慢理解自己的习惯。**

- 保留为核心：一键录/停、监听与录音状态区分、会话计时、答应了什么（待确认 / 等我回应 / 接下来）、确认/完成/否定、截止时间与改期次数、自动同步与简要同步状态、AOD 录音状态、本周复盘。
- 降级为辅助：本地录音列表与试听、删除、手动同步、版本号（移入「同步与录音」）。
- 从日常界面移除：顶栏两个无文字小图标、主屏版本号、整屏点击录停、上滑同步手势、全屏环形声波、工程诊断数字、无条件显示的「Audio stays on your Watch」、只能靠滑动发现的承诺操作、设置一级入口。
- 边界不变：手表采集/判断/确认，手机转写/提醒事项；不改通信协议与账本格式。

三条文化联想落为设计原则：力量与勇气 → 录音控制清晰直接；宁静与沉思 → 纯黑、克制色彩、安静动效；沉稳与忠诚 → 状态可信、保存失败如实告知、不夸大 AI 判断。

## 2. 视觉设计方案（摘要，完整版见设计原文 §2）

- **主题**：「安静的陪伴」。纯黑背景、系统字体、大面积留白、单一主要操作、原生列表与胶囊按钮、文字状态明确、颜色克制且有功能含义；保留一笔式 `AthosMark`。
- **三个核心视觉元素**：
  1. `AthosMark`（不改变 `Shared/UI/AthosMark.swift` 路径）：待机紫蓝静态、启动中降亮度、监听青、录音绿（仅允许极轻微明暗，尊重减少动态效果）、AOD 隐藏完整标记；不旋转跳动、不叠霓虹光晕、不用形变表音量。42mm 50pt / 46mm 58pt，线宽 3pt；录音进行中收紧为 38pt 以保证停止按钮首屏完整可见。
  2. 状态色（同状态全页面一致，禁止只靠颜色区分）：`#000000` 背景、`#1C1C1E`/`#2C2C2E` 容器、`#8FA3FA` 品牌紫蓝、`#59D1F2` 监听青、`#4DEB8C` 录音绿、`#FFB341` 待确认橙、`#A6D8B8` 完成、`#FFD166` 警告、`#FF6961` 错误/破坏性。
  3. 状态指示与时间：小圆点 + 停止方块 + 等宽数字计时；一次抬腕回答「有没有在录 / 是否正在记录声音 / 已开启多久」；**不画 10 分钟环形进度**（避免误以为到点自动停止）。
- **字体与间距**：计时 `.title2` 圆角等宽（约 26–30pt）、状态/按钮 `.headline`、承诺标题 `.body`、截止时间 `.subheadline`、辅助 `.footnote`、版本 `.caption`；4pt 基础间距、卡片圆角 14pt、主按钮高 48pt、独立操作 ≥44pt；移除 7pt 版本号与 10–11pt 关键小字。
- **AOD**：录音/监听/中断显示低亮度状态点 + 文字 + 分钟级时长（不到 1 分钟 / N 分钟 / H 小时 M 分钟）；待机只留低亮度标记；无秒级跳动、无动画、无私人内容。低亮度替换覆盖整个导航容器（首页与所有子页），抬腕恢复原页面。

## 3. 交互流程说明（摘要，完整版见设计原文 §3）

导航：`LiveWatchRoot` 单一 `NavigationStack(path:)` + `WatchRouter`；AOD 隐私层置于导航容器外层；首页纵向滚动，子页系统返回。

```
首页（AthosMark + 状态/计时 + 开始/停止 + 三个入口）
├── 答应了什么
│   ├── 待确认（本人）→ 确认 / 不是（二次确认）
│   ├── 等我回应（对方提出）→ 不是
│   ├── 接下来 → 完成
│   └── 承诺详情 → 原话 / 截止时间 / 操作（最新状态已处理时只显示说明并禁用旧操作）
├── 本周复盘（共享 WeeklyReview 口径）
└── 同步与录音
    ├── 立即同步（按通道/积压/提交结果如实说明）
    └── 手表上的录音 → 录音详情 → 试听 / 删除（二次确认）
```

- 开始录音：点击「开始录音」→（未授权过且未看过说明时先弹简短说明「记录日常对话」+ 继续/暂不录音）→ 启动中禁用按钮 → 监听中（青色，≥4 秒无人声提示「还没听到人声，靠近一点说」）→ 录音中（绿色）→ 点击「停止录音」→ 有片段「录音已保存 本次 mm:ss」约 3 秒；无片段「没有录到人声」；本轮出现任何错误、中断或写盘失败则不显示已保存。
- 录音被来电或其他应用中断：首页/子页状态条/AOD 显示「录音已中断」并保留「停止录音」；采集引擎确认恢复成功后才切回监听/录音，否则保持中断并提示「停止后可重新开始」。
- 录音期间可进入子页（顶部 `RecordingBanner` 显示「● 录音中 · mm:ss / 返回录音控制」，点击回首页）；详情页（承诺详情、录音详情）与空态共用 `RecordingPage` 容器；录音中禁止试听。
- 本地录音列表不显示带 `.writing` 占位的正在写入切片；录音中列表空态说明「正在录音 / 录音结束后，这一段会出现在这里」；删除前再次复查写入标记，删除失败保留 sidecar。
- 同步状态分级呈现：首页仅在有待发送时显示「待发送 N 段」；承诺页只在无数据时解释原因（有历史承诺但仍有积压时先提示待发送段数）；详细状态与手动同步在「同步与录音」，手动同步说明放在按钮上方。
- 空态：按「待发送（优先）/ 已全部处理 / 已收到部分转写 / 收到但未发现承诺 / 等待转写 / 手机不可达 / 还没有承诺」区分，不再用本地录音数推断「从未录音」；同一信息不在空态与提示行/脚注中重复。
- 关键状态机：录音（待机/启动/监听/录音/中断/保存反馈/无人声/错误）、同步（待发送/已提交/回执核验/失败保留）、转写（部分/完整/旧版/落账失败）、承诺（待确认/等我回应/接下来/已完成/已移除/已取代；过期或非本人操作被拒绝并显示「这条承诺已处理」）。
- 无障碍：VoiceOver 标签含数量与动作对象（首页三个入口全部非空分组）；按钮 ≥44pt；减少动态效果时关闭标记呼吸；文字与颜色同时表意。

## 4. 各阶段分工与交付物

| 阶段 | 负责 | 交付物 | 通过条件 | 本轮状态 |
|---|---|---|---|---|
| 01 产品与交互设计 | Codex | `docs/design/watch-v2.4.0-interaction-design.md`（产品定义、视觉方案、交互流程、分工、验收清单 A01–G14、真机剧本） | 功能边界清晰、可开发 | 已完成（2026-12-16） |
| 02 开发实施 | WorkBuddy | v2.4.0 SwiftUI 实现、DEBUG 场景、接口最小扩展、文档 | 满足视觉/交互/兼容约束 | 已完成（见 §5） |
| 03 模拟器自验证 | WorkBuddy | 42mm/46mm 场景与实跑截图、构建日志、自测表 | 核心布局与格式化通过 | 已完成并补交（见 §6） |
| 04 独立验收 | Codex | 第一轮报告（需整改）；第二轮报告（需整改，见 `watch-v2.4.0-review-round2.md`）；第三轮复验结论 | 阻断与主要问题关闭 | 第二轮 P0×2、P1×4 已整改，第三轮复验中 |
| 05 真机验收 | Codex 主验 / WorkBuddy 配合 | 真机录音、转写、同步、AOD、中断、VoiceOver 证据 | 四个核心剧本全部通过 | 未开始（缺真机） |
| 06 发布 | WorkBuddy | 正式构建、版本记录、发布说明 | 包与验收候选一致 | 待复验通过后执行 |

## 5. 实现清单

### 新增文件（手表端）
| 文件 | 职责 |
|---|---|
| `Sources/App/WatchRouter.swift` | `WatchRoute` 与 `WatchRouter`（push/pop/popToRoot） |
| `Sources/UI/AthosTheme.swift` | 色板、间距、`AthosMarkView`、胶囊按钮、状态点、提示行、空态、首页导航行、行内按钮 |
| `Sources/UI/WatchCopy.swift` | 全量简体中文文案、截止时间（区分纯日期 23:59:59 与明确 23:59，上海时区）、时钟、AOD 时长、字节、周区间 |
| `Sources/UI/WatchPresentation.swift` | 录音（含 `.interrupted`）/承诺（已处理不生成卡片）/复盘/同步/本地录音展示模型与派生 |
| `Sources/UI/WatchPolicy.swift` | 纯逻辑策略：`PromiseActionPolicy`、`PromiseAnchor`/`PromiseActionContext`/`PromiseActionEngine`、`SegmentSaveIssue`（六分类，含 `severity` 严重度）/`SegmentSaveIssuePolicy`（文案 + 结构化 `title(_:producedCount:)`）、`SegmentSessionSettlement`（整轮结算：严重问题、成功/失败片段数、内容损失、可恢复原件、元数据异常、不可见已写音频）、`SessionTokenSequence`（单调递增、永不复位的会话身份）、`SessionFeedbackPolicy`（停止时保存反馈优先于过程提示）、`SegmentFilePolicy`（`.writing` + `.recovery` 双重保护）、`SegmentSendPolicy`（发送/计数/自动清理资格 + 历史强杀残留 >300 秒策略）、`SegmentFileDeletion`、`SegmentAutoPurge`/`AutoPurgeOutcome`（自动清理单一入口，写入中/待恢复一律拒绝）、`ReceiptPolicy`/`ReceiptVerdict`（回执字节、大小、摘要核验与自动清理裁决）、`DeleteConfirmationFlow`、`DetailReturnInteraction`（`returnToRoot(router:)` 经真实 `WatchRouter.popToRoot()`）、`PromisesEmptyStatePolicy`、`TranscriptNoticePolicy`、`SyncHintPolicy`、`SyncFeedbackPolicy` |
| `Sources/UI/RecordingPage.swift` | 子页统一容器（`RecordingBanner`），覆盖复盘/同步/录音列表/两个详情页（P1-08） |
| `Sources/UI/RecordingControlView.swift` | `HomeContent` 首页纯展示（含中断状态、紧凑布局、VoiceOver 全量分组） |
| `Sources/UI/DimmedRecordingView.swift` | AOD 内容（含中断）、允许换行的 `RecordingBanner`、首次录音说明 |
| `Sources/UI/PromiseRowView.swift` | 承诺卡片与常显按钮（确认/不是/完成） |
| `Sources/UI/PromiseDetailView.swift` | 承诺详情内容（已处理态禁用旧操作）+ 实时详情页（按最新状态校验、弹层随 AOD 收起） |
| `Sources/UI/WeeklyReviewView.swift` | 复盘内容 + 实时复盘页 |
| `Sources/UI/SyncStatusView.swift` | 同步与录音内容（同步说明置于按钮上方）+ 实时页（真实反馈） |
| `Sources/UI/SegmentDetailView.swift` | 录音详情内容（试听/写入中禁删/二次确认删除；正式页删除状态改用共享 `DeleteConfirmationFlow`，确认后按 `onDelete()` 成功与否决定保留或失败提示）+ 实时页 |
| `Sources/Debug/WatchPreviewScenario.swift` | `#if DEBUG`：38 个 `-uiScenario` 场景（含 `overflowCombo`：无空格长串 + 超长中文 + 长日期 + 最大字号）与隔离演示数据；`-dimmed` 在场景分发前统一处理；`-uiScrollBottom` / `-uiScrollCardCenter <id>` / `-uiScrollRail <n>` 仅用于滚动截图定位（非场景）；`-uiScrollRail` 时预览页改用 `railPreview`（`ScrollView` + 同一 `PromiseCardRow` 与容器样式 + 置于背景层的透明定位轨，每 8pt 一个锚点，不参与布局），正式页面未改动 |
| `Tests/watch/main.swift` | 170 项手表端纯逻辑回归：含过期交互锚点（场景 7/8）、整轮会话结算（场景 4/5/6/9 与多片段多异常排列 21 项）、会话身份序列、保存反馈优先级与结构化标题、六分类文案/严重度、发送/自动清理资格与历史残留策略（场景 1–4）、回执裁决与自动清理结果、详情返回首页（用真实 `WatchRouter` 分别构造承诺详情与录音详情路径，`@MainActor`）与删除确认取消/失败重试（场景 11/12）、转写提示去重、同步/保存文案与真实文件删除（`make watchcheck`） |
| `Tests/segment/main.swift` | 73 项录音写入层回归：真实文件系统 + 真实 AVAudioFile/AAC 写入，注入首次失败/部分失败/属性读取失败/占位创建失败/恢复标记失败/sidecar 失败/标记解除失败/损坏音频，验证 `.recovery` 持久保护、重启清扫后仍被隔离、闲置 301 秒不进入发送资格、历史强杀残留仍可补发、手动删除清理恢复标记；P0-R4-01 完整生命周期（恢复标记建立失败保留 `.writing` → 闲置 301 秒仍无资格 → 恢复权限后清扫补建 `.recovery` → 仍无资格 → `ReceiptPolicy` 判 `protectedLocal`、`SegmentAutoPurge` 拒绝、原件保留）；清扫三用例（无 JSON 残留 → `.recovery` 保护；孤立 `.writing` 删除；有 JSON 只摘占位）；回执与自动清理真实入口 12 项（`make segmentcheck`） |
| `Tests/engine/main.swift` + `Tests/engine/AVAudioSessionStub.swift` | 14 项真实 `AudioCaptureEngine` 会话隔离回归（macOS，`AVAudioSession` 最小替身，不调用麦克风）：直接驱动 `beginSession`/`process(converted:token:)`/`stop()` 与真实 `writerQueue` 写盘，覆盖场景 5（三轮 token 互异、r1/r3 有片段、r2 空）、场景 6（新会话后旧事件/旧错误回调被拒、旧 token 缓冲被拒）、场景 7（旧 token 写盘不产片段/问题）、场景 8（`chunk: 5` 连续 6.5 秒说话：`stop()` 结算含 2 片段 `[5.0, 1.52]`，旧轮换回调未投递）、以及 `writerFault` 注入保存失败后 `stop()` 结算 `nothingWritten` 且重启后旧错误被拒（`make enginecheck`） |

### 修改文件
- `Sources/App/RootView.swift`：首页（控制器来自环境；本轮临时 UI 状态；首次说明；错误映射；停止反馈；离开首页清空临时提示；低亮度收起 sheet/错误弹窗）。
- `Sources/App/AthosWatchApp.swift`：启动模式先判定（演示场景不初始化真实账本/链路，`-linkProbe` 与演示互斥）；`LiveWatchRoot` 导航容器层统一 AOD 隐私替换（覆盖全部目的页面，抬腕保留导航栈）。
- `Sources/UI/PromisesView.swift`：重写（分组、常显按钮、二次确认否定、动作结果三态、空态策略、转写提示去重、AOD 收起弹层）。
- `Sources/UI/SegmentsView.swift`：重写为 `WatchLibraryView`（排障列表、录音中空态说明、脚注去重）。
- `Sources/Link/WatchLedger.swift`：只读接口；`perform(_ context:)` 携带发起时状态/主体锚点，经 `PromiseActionEngine` 校验最新状态并返回 `PromiseActionResult`（不合法无变化不落盘不推送）；转写展示事件仅内存。
- `Sources/Link/WatchLink.swift`：回执展示事件；`recount()`/`readInfo()`/`syncPending()` 统一经 `SegmentSendPolicy.isEligible`（写入中与待恢复一律排除）；自动清理 `purge()` 改为调用 `SegmentAutoPurge.purge`（写入中/待恢复返回 `.blocked`，文件缺失 `.missing` 清 sent，删除失败 `.failed` 保留记录，成功 `.purged` 并清理 `.recovery` 后更新计数）；`handle(_:)` 的 `LandedReceipt` 分支经 `ReceiptPolicy.verdict` 裁决（无效字节/大小不符/摘要缺失或不符 → `.mismatch` 保留原件；受保护 → `.protectedLocal` 记「回执已核验，原件受保护，保留本地」；按偏好保留 → `.keptByPreference`；允许 → 走 `purge`）；无 JSON 仅对「无 `.writing` 且无 `.recovery`」的历史强杀残留按 `SegmentSendPolicy.shouldOfferLegacyResidue`（300 秒）补发。
- `Sources/Audio/SegmentStore.swift`：`reload()` 经 `SegmentFilePolicy` 排除写入中文件（待恢复文件仍可见，供查看与手动删除）；`delete()` 统一调用 `SegmentFileDeletion`（复查写入标记、仅音频删除成功后清 sidecar 与 `.recovery` 标记）；`SegmentPlayer` 仅在自身持有会话时停用音频会话。
- `Sources/Audio/SegmentWriter.swift`：**先建立 `.writing` 占位并校验成功，再创建音频文件**（失败即抛错且不留文件）；`close() -> SegmentCloseOutcome`（`saved` / `empty` / `failed(SegmentSaveIssue)`）：首次写入即失败清理空残片；**成功写入过内容后任何异常（部分写入失败/收尾失败/属性读取失败/音频不可读/sidecar 失败）都保留原件并写 `.recovery` 标记（先建恢复标记再解除 `.writing`；恢复标记建不起来则保守保留 `.writing`），不写 sidecar，不进入自动发送/计数/清理**；成功判定要求最终音频可读且含有效 PCM 帧（`isReadableAudio()`：`AVAudioFile(forReading:)` + `length > 0` + 实际 `read(into:)` 至少 1 帧）、sidecar 写入成功、`.writing` 确实解除，否则分别返回 `metadataWriteFailed`/`markerReleaseFailed`；`sweepStaleMarkers(in:)` 保守清扫：音频已不存在删占位、有 JSON 摘占位、无 JSON 则尝试补建 `.recovery` 后摘占位，**补建失败保留 `.writing`**（不产生「三无」文件）；`SegmentWriterFault` 供测试与 DEBUG 启动参数注入（`-simulateWriteFailure`、`-simulateWriteFailureAfter N`、`-simulateMarkerFailure`、`-simulateFileInfoUnavailable`、`-simulateRecoveryMarkerFailure`、`-simulateSidecarFailure`、`-simulateMarkerRemovalFailure`、`-simulateUnreadableAudio`）。
- `Sources/Audio/AudioCaptureEngine.swift`：会话身份改用 `SessionTokenSequence`（`lastIssued` 单调递增永不复位，停止只清 `current`），每轮 token 必不同；`captureToken` 由 `captureLock` 保护，tap 与合成信号在创建时捕获不可变会话 token，旧回调/旧写盘/旧合成结束回调一律被 `isCurrent` 拒绝；`stop()` 在 `writerQueue` 上同步结算整轮会话 `StopResult(segments:issue:)`（含已轮换片段）；`apply` 遇到保存失败按 `SegmentSessionSettlement.recordFailure` 的升级结果决定是否即时提示（只提示当次最严重问题）；`init(gate:directory:writerFault:)` 可注入写盘故障供 `make enginecheck` 驱动真实引擎（Release 走 `configuredWriterFault()` 恒 `.none`）；`tapInstalled` 独立跟踪并在停止/失败时清理；`resumeAfterInterruption()` 用 `gate.resetForResume()` 保留切片墙钟进度；`trace`/`runSyntheticPass`/`onSyntheticFinished` 全部包在 `#if DEBUG`。
- `Sources/Session/RecordingController.swift`：停止时以引擎结算 `result.segments` 覆盖本轮累计（`PowerLedger.syncSegments`）；中断、权限、启动与过程中写入提示存入 `transientMessage`（过程提示），停止时按 `SessionFeedbackPolicy.finalMessage` 以整轮保存问题生成最终反馈并覆盖过程提示（P1-R3-03），并用结构化 `SegmentSaveIssuePolicy.title(issue, producedCount:)` 写入 `errorTitle`（不再依赖中文关键词反推弹窗标题）；`errorMessage` 清空时同步清 `transientMessage`/`errorTitle`；中断/恢复状态机；合成信号结束自动走真实停止路径。
- `Sources/App/RootView.swift`：错误弹窗标题优先使用 `controller.errorTitle`（结构化），无结构化标题时才回退旧关键词映射。
- `Makefile`：新增 `watchcheck`、`segmentcheck`、`enginecheck` 目标（后两者编译均带 `WatchRouter.swift`）。
- `Tests/promises/main.swift`、`project.yml`、`docs/HANDOFF.md`、`Shared/Domain/AppVersion.swift`：版本 2.4.0 / build 2 与回归。
- 删除 `Sources/UI/SonicOrbView.swift`。
- 既有未提交 v2.3.0 底层改动（转写审计/修订/原子落盘）全部保留，未回退。

### 未改动（约束确认）
`LinkProtocol`、`StoredLedger` 持久化格式、`CommitmentLedger` / `CommitmentMerger` / `WeeklyReview` 规则、`Shared/UI/AthosMark.swift` 路径、`SonicGate` 门控策略与 10 分钟切片策略、手机端业务页面、bundle id、watchOS 10 最低版本。

## 6. 验证证据（第四轮整改后，2026-12-17）

| 项 | 命令 / 方式 | 结果（实际输出） |
|---|---|---|
| 手表端纯逻辑与隔离交互回归 | `make watchcheck` | `检查 170 项，失败 0 项`（较第三轮净增 19 项：新增多片段多异常排列与结构化标题回归、`SegmentSaveIssuePolicy.title` 各分类与严重度、场景 11 改为真实 `WatchRouter` + `@MainActor` 回归、场景 5 升级规则更新、`markerReleaseFailed` 新文案断言） |
| 录音写入层回归（macOS 真实 AVAudioFile/AAC） | `make segmentcheck` | `检查 73 项，失败 0 项`：第三轮 55 项 + 第四轮 18 项：P0-R4-01 生命周期（恢复标记建立失败保留 `.writing`、mtime -301 秒后仍无发送/自动清理资格、恢复权限后清扫补建 `.recovery` 并摘占位、仍无资格、`ReceiptPolicy` 判 `protectedLocal`、`SegmentAutoPurge` 返回 `.blocked` 且原件保留）、清扫三用例、回执与自动清理真实入口 12 项（invalidBytes/sizeMismatch/摘要缺失与错/keptByPreference/purgeAllowed/purged+missing/protectedLocal+blocked/写入中 blocked；**未实际断言 `.failed` 分支，成功 `purge` 用例未预置 `.recovery`**） |
| 录音引擎真实会话隔离回归（macOS，`AVAudioSession` 替身） | `make enginecheck` | `检查 14 项，失败 0 项`：真实 `AudioCaptureEngine` + 真实 `writerQueue` 写盘，覆盖场景 5（三轮 token 互异、r1/r3 有片段、r2 空）、场景 6（新会话后旧 `onEvent`/`onError` 被拒、旧 token 缓冲被拒）、场景 7（旧 token 写盘无片段无问题）、场景 8（`chunk 5` 持续 6.5 秒：`stop()` 结算 2 片段 `[5.0, 1.52]`、旧轮换回调未投递、下一轮 token 不同）、`failFlushFromIndex: 1` 注入后 `stop()` 结算 `nothingWritten`、重启后旧 `onError` 被拒 |
| 承诺/转写/版本自检 | `make promises` | `全部通过（141 项）`，版本断言 `yml=2.4.0 代码=2.4.0` |
| 门控/切片自检 | `make gate` | `切片边界全部通过` |
| 手表模拟器 Debug | `xcodebuild -scheme AthosWatch -destination id=6F262FC7-… (Apple Watch Series 12 42mm) -configuration Debug CODE_SIGNING_ALLOWED=NO build` | `** BUILD SUCCEEDED **`；Debug 包安装到 42mm 与 46mm 两台模拟器 |
| 手表 Release（设备目标） | `xcodebuild -scheme AthosWatch -destination "generic/platform=watchOS" -configuration Release CODE_SIGNING_ALLOWED=NO build` | `** BUILD SUCCEEDED **`；Info.plist `2.4.0` / `2`；Release 可执行文件 `strings` 中 `uiScenario`/`PreviewScenarioRoot`/`WatchPreviewData`/`simulateWriteFailure`/`simulateWriteFailureAfter`/`simulateMarkerFailure`/`simulateRecoveryMarkerFailure`/`simulateSidecarFailure`/`simulateMarkerRemovalFailure`/`simulateUnreadableAudio`/`uiScrollBottom`/`uiScrollRail`/`uiScrollCardCenter`/`runSyntheticPass`/`onSyntheticFinished`/`linkProbe` 计数均为 `0`（`SegmentWriterFault` 类型及判断分支仍在通用源码，Release 的启动参数入口 `configuredWriterFault()` 恒为 `.none`，如实记录） |
| 手机端构建 | `bash tools/build-phone.sh` | `** BUILD SUCCEEDED **`（iPhone 17e 模拟器安装启动） |
| 42mm/46mm 全场景截图 | `xcrun simctl launch <udid> com.kakaqiang.athos.phone.watchkitapp -uiScenario <name> [-dimmed]` | 38 个场景 × 2 尺寸（76）+ AOD 6 场景 × 2 尺寸（12）+ 实时实跑 12 + 滚动截图 8（原有 4 + 第四轮新增 4），共 108 张 PNG 归档 `docs/screenshots/v2.4.0-watch/` |
| 最大字号卡片滚动证据（场景 13，第四轮重拍/新增） | 42mm/46mm 启动 `-uiScenario overflowCombo -uiScrollRail <n>`（调试定位轨） | 双尺寸各新增 2 张：`overflowCombo-titleEnd.png`（n=50）/`46-overflowCombo-titleEnd.png`（n=46）——中文标题末尾「…项目组所有相关同事」位于屏幕中央且完整无截断，下方同时可见日期起始；`overflowCombo-dateCenter.png`（n=66）/`46-overflowCombo-dateCenter.png`（n=50）——「12月24日 / 23:59 / 已改期 2 次」位于屏幕中央且完整可见，下方可见「确认/不是」按钮。相邻截图重叠可辨：原 `overflowCombo.png`（顶部英文长串）→ `overflowCombo-mid.png`（「确认下周供应商评审会议安排并把…」）→ `titleEnd`（「…项目组所有相」与完整末尾）→ `dateCenter`（日期/改期）→ 原 `bottom`（按钮）。注：这 4 张来自 DEBUG 预览页的 `railPreview`（`ScrollView` + 同一 `PromiseCardRow` 与容器样式），非正式 `List` 页，详见 §6.1 |
| 实时录音库写入保护 | 模拟器 42mm 启动 `-synthetic -openSegments`，录音中截图并检查容器 | 容器存在 `seg-*.m4a` 与 `seg-*.m4a.writing`，界面显示「共 0 段 / 正在录音 / 录音中的片段暂不显示，保存后可在这里查看。」+ 顶部「录音中 · 00:04」→ `live-library-while-writing.png`；停止容器变为 `.m4a` + `.json`、无 `.writing` |
| 真实保存成功路径 | 模拟器 42mm 启动 `-synthetic`，等合成语音写完自动停止 | 界面显示「录音已保存 本次 00:11」→ `live-saved.png`；容器有 `.m4a` + `.json`、无 `.writing` |
| 真实保存失败路径 | 模拟器启动 `-synthetic -simulateWriteFailure`（首次写入即失败） | 界面弹出「录音保存失败 / 录音保存失败：未能写入录音文件。」→ `live-save-failure.png`；容器 `Documents/Segments` 为空（无残片、无 sidecar） |
| 真实部分保存失败路径（P0-R2-01） | 模拟器 42mm 启动 `-synthetic -simulateWriteFailureAfter 2 -syntheticSeconds 5` | 界面弹出「部分录音未保存 / 部分录音未能保存，已保留可恢复内容。」→ `live-partial-save-failure.png`；容器仅保留 `seg-*.m4a`（27,803 字节），**无 `.writing`、无 `.json`** |
| 占位创建失败路径（P0-01） | 模拟器 42mm 启动 `-synthetic -simulateMarkerFailure -syntheticSeconds 3` | 界面弹出「录音保存失败 / 无法创建录音文件：无法建立写入保护标记，已停止本次写入。」→ `live-marker-failure.png`；容器 `Documents/Segments` 为空 |
| 实时 AOD（导航容器层） | 模拟器启动 `-dimmed`（实时分支）与 `-openPromises -dimmed` | 均只显示低亮度标记，无承诺内容/入口 → `live-dimmed.png`、`live-openpromises-dimmed.png` |
| 实时入口 | `-openPromises` / `-openSegments` / 无参数 | `openpromises.png`、`opensegments.png`、`live.png`、`46-live.png` |

### 6.1 证据边界与未验证项（明确标注，不等同通过）

- **实际点按**：模拟器命令行没有点击接口，本轮未做手指点按操作。按钮/交互通过「隔离逻辑回归（`make watchcheck` 的 `PromiseActionEngine` / 策略测试）+ 视图源码核对 + 各状态场景截图」覆盖，不宣称「已点按通过」。
- **真机待验证**：真实麦克风采集与门控开门、10 分钟切片连续性、压腕/抬腕 AOD 硬件刷新与恢复、来电/其他应用中断与恢复、离线本地操作与重连快照一致、手机转写回传落账、VoiceOver 实机走查、watchOS 10 最低系统实机运行。
- **真实磁盘写满**：保存失败路径通过 DEBUG 故障注入触发同一代码路径（`writeFailed` → `close()` nil → `onError`），未在真机真实写满磁盘验证。
- **模拟器弹窗类场景**（`microphoneDenied`、`saveFailed` 预览）仍是演示数据，仅用于视觉截图；真实失败反馈由上面的 `live-save-failure.png` 实跑证据承担。
- **第二轮新增证据边界**：`live-partial-save-failure.png`/`live-marker-failure.png` 为 DEBUG 故障注入走到真实写入层/真实弹窗的模拟器实跑；真实磁盘写满、真机 I/O 异常未验证。`make segmentcheck` 在 macOS 上用真实 AVAudioFile/AAC 写入验证失败分类与原件保留，但其文件系统行为与 watchOS 容器仍可能有差异。
- **仍未执行的点按**：列表「不是」确认框取消/确认、详情返回首页、删除二次确认的取消/确认均未在模拟器用手指点按；其底层策略由 `Tests/watch`（锚点、删除成功/失败/拦截、`DeleteConfirmationFlow`、`DetailReturnInteraction` 经真实 `WatchRouter`）与 `Tests/segment`（真实文件取消/失败/重试）自动化覆盖。第四轮后正式页已直接接入共享逻辑：`SegmentDetailContent` 使用 `DeleteConfirmationFlow`，`RecordingPage` 状态条使用 `router.popToRoot()`（与 `DetailReturnInteraction.returnToRoot(router:)` 同一动作），绑定关系为源码核对，仍不宣称已点按通过。预览页（`WatchPreviewScenario`）仍为视觉演示专用，动作与正式页不同，只作布局证据。
- **第三轮/第四轮新增证据边界**：`.recovery` 保护、收尾分类、清扫策略与重试删除由 `make segmentcheck` 在 macOS 真实文件系统 + 真实 AVAudioFile/AAC 上验证（73 项），与 watchOS 容器仍可能有细微差异。`WatchLink` 依赖 WatchConnectivity，无法在 macOS 命令行编译；其回执处理（`ReceiptPolicy.verdict`）、自动清理（`SegmentAutoPurge.purge`）、发送/计数资格（`SegmentSendPolicy`）均为被 `WatchLink.handle`/`purge`/`readInfo`/`syncPending`/`recount` 实际调用的纯逻辑并在 `make segmentcheck` 真实文件上回归，调用点与分支为源码核对；WCSession 实际传输/回执链路仍需真机验证。`make enginecheck`（14 项）在 macOS 上用最小 `AVAudioSession` 替身驱动真实 `AudioCaptureEngine` 与真实 `writerQueue` 写盘，验证会话 token 隔离、旧回调/旧写盘拒绝、切片轮换结算与保存错误注入；不调用真实麦克风/音频会话，真实硬件上跨会话延迟回调与系统级中断时序仍需真机验证。场景 5–8 的 `captureLock`、tap 捕获 token 与合成流终止为源码核对。`SegmentWriterFault` 类型与故障分支保留在通用源码（Release 启动参数入口返回 `.none`，`strings` 计数 0，已如实记录）。
- **最大字号补充截图的边界**：`overflowCombo-titleEnd.png` / `overflowCombo-dateCenter.png` / `46-overflowCombo-titleEnd.png` / `46-overflowCombo-dateCenter.png` 来自 `-uiScenario overflowCombo -uiScrollRail <n>` 触发的 DEBUG 预览页 `railPreview`：它仍用正式卡片组件 `PromiseCardRow`、同一圆角容器与宽度，但外层容器是 `ScrollView`（背景层透明定位轨每 8pt 一个锚点），不是正式 `List` 页，也未改动正式页面；原因是对超出屏高的单个 `List` 行无法用 `scrollTo` 定位到行内任意偏移。截图仅用于证明卡片内容在最大字号下可完整换行/显示、日期与改期可读，不构成正式 `List` 页滚动行为的像素级证据。
- 第一轮审查指出的截图偏差已修正：`dim-idle.png`/`46-dim-idle.png` 等旧文件已删除并重拍为 `idle-dimmed.png`/`46-idle-dimmed.png`；`noSpeech` 42mm 首屏停止按钮完整可见；`partialTranscript` 与 `opensegments` 重复说明已去除。

### 6.2 验收清单状态（按证据类型，保守标注）

- **A 主屏与录音**：A01（截图 `idle`）、A02（截图 `idle`/`firstRun`）、A03（源码 + 截图）、A07（截图 `recording`）、A15（截图 `recordingLong`/`recordingDayPlus`，含 `25:01:01`）有截图/源码支持。A04、A05、A08、A09 为**源码核对**（按钮绑定、重复启动保护、4 秒派生、跨页会话保持），未实际点按/未真机门控变化。A06 有 `interrupted` 场景截图与源码，真实中断**真机待验证**。A10、A11 **真机待验证**。A12 有 `live-saved` 与 `live-save-failure` 模拟器实跑与源码。A13 有 `noSegments` 截图与失败实跑。A14 有 `promiseDetailRecording`/`segmentDetailRecording` 截图与 `SegmentPlayer` 所有权源码，未点按。
- **B AOD 与功耗交互**：B01 源码（旧参数映射 + 38 场景清单）；B02/B03（`listening-dimmed`/`recording-dimmed` 双尺寸截图）；B04（`idle-dimmed`、`promiseDetailRecording-dimmed`、`segmentDetailRecording-dimmed`、`interrupted-dimmed` 双尺寸截图 + `live-openpromises-dimmed` 实跑）；B05–B07 **真机待验证**。
- **C 承诺与操作**：C01–C05（截图 `promises`/`longText` + 源码）；C06–C09、C14（自动化回归：`PromiseActionPolicy` + `PromiseActionEngine` 拒绝过期确认/完成/否定、不覆盖已处理状态；`promiseDetailHandled`/`ledgerReadOnly` 截图；未实际点按）；C10（截图 `promiseDetail`/`promiseDetailRecording`）；C11（源码 + 截图）；C12/C13（自动化回归：纯日期/明确 23:59/跨日/23:59:59 边界，`crossDay` 截图；解析器口径一致）；C15/C16 **真机待验证**。
- **D 同步与转写**：D01（`syncPending3` 截图）；D02/D03（`sync`/`syncOffline` 截图 + 源码）；D04（源码 + 截图）；D05（自动化回归 `SyncFeedbackPolicy` + `syncNotActivated` 截图，未实际点按）；D06–D13 真机或既有链路待复跑（未在本轮真机验证）；D14 源码核对。
- **E 复盘、空态与录音管理**：E01/E02（源码 + 截图 `review`）；E03（既有共享实现 + 自动化回归间接覆盖）；E04/E05（`reviewEmpty` 截图 + 源码）；E06/E07（自动化回归优先积压 + `promisesHistoryPending` 截图）；E08（源码 + 截图）；E09（`libraryMany` 截图：共 61 段、仅列出 60 段提示）；E10/E11（源码 + 截图 `segmentDetailRecording`，`SegmentPlayer` 所有权修复由源码核对）；E12/E13（`SegmentFilePolicy` 自动化回归 + `segmentDetailWriting` 截图 + `live-library-while-writing` 模拟器实跑；实际删除点按未做）。
- **F 错误态与数据安全**：F01（`microphoneDenied` 演示截图 + 错误标题映射源码）；F02（`live-save-failure` 模拟器实跑 + 自动化/源码 `writeFailed` 链路）；F03/F05/F06（源码核对，未做 UI 故障注入）；F04（源码 + `ledgerReadOnly` 截图）；F07（`SegmentStore.delete` 源码核对 + 自动化回归保护部分）；F08（源码 + 截图）；F09（源码 `isInterrupted` 状态机 + `interrupted` 截图，真实中断**真机待验证**）。
- **G 视觉、语言及兼容性**：G01（固定文案全中文，系统错误 `localizedDescription` 仍可能包含英文/系统话语）；G02（源码）；G03（源码）；G04（双尺寸截图；42mm `noSpeech`/`recording`/`interrupted` 停止按钮完整可见）；G05（`largeText` 截图：最大动态字号 `.accessibility5` 下承诺列表换行可滚动；`RecordingBanner` 已取消单行限制；`overflowCombo` 双尺寸补充 `titleEnd`/`dateCenter` 截图，见 §6 与 §6.1 边界）；G06（`longEnglish` 连续英文换行、`crossDay` 跨日截止、`recordingDayPlus` 跨日计时、`longText` 三位数徽标 128）；G07（源码固定尺寸；未逐按钮点击热区实测）；G08（源码标签；未做 VoiceOver 实机走查）；G09/G10（源码 + 截图）；G11（工程部署目标 10.0 + 编译目标为模拟器当前 watchOS；最低版本实机未验）；G12（源码与构建）；G13（`AthosWatchApp` 启动隔离源码 + 预览场景截图不复现旧问题）；G14（双端 Release 产物核验：plist 2.4.0/2、场景符号计数 0、手机构建成功）。

## 7. 第一轮 Codex 验收缺陷与整改对照

第一轮结论：**需整改（REJECTED），暂不允许提交/推送/发布**。P0×1、P1×9、P2×5。整改如下：

| 编号 | 缺陷 | 整改实现 | 本轮证据（类型） |
|---|---|---|---|
| P0-01 | 正在写入的录音可能被当作损坏文件删除 | `SegmentFilePolicy` + `SegmentStore.reload` 排除 `.writing`；`delete` 复查写入标记；失败保留 sidecar；`SegmentDetailContent` 写入中禁用删除；录音中列表空态如实说明 | 自动化回归（`SegmentFilePolicy`）；模拟器实跑 `live-library-while-writing.png`（容器有 `.writing` 而列表 0 段）；截图 `segmentDetailWriting.png`；源码核对 |
| P1-01 | AOD 只覆盖首页 | `LiveWatchRoot` 在导航容器层统一替换（隐藏/不可点/不朗读原内容，保留导航栈）；子页弹层/确认框/首个 sheet/错误弹窗随低亮度收起 | 截图 `idle-dimmed`、`promiseDetailRecording-dimmed`、`segmentDetailRecording-dimmed`、`interrupted-dimmed`（双尺寸）与实跑 `live-dimmed`、`live-openpromises-dimmed`；源码核对 |
| P1-02 | 过期承诺页面覆盖已处理状态 | `PromiseActionPolicy` + `PromiseActionEngine` 校验最新 UUID/主体/状态/只读；`perform` 无变化不落盘不推送；`card` 不再把已处理归为 active；详情显示「这条承诺已处理」并撤掉旧操作 | 自动化回归（`PromiseActionPolicy` + `PromiseActionEngine`，含确认后/完成后旧操作被拒）；截图 `promiseDetailHandled`；源码核对 |
| P1-03 | 写入失败仍显示「录音已保存」 | `SegmentWriter.writeFailed`；`close()` 失败返回 nil 不写 sidecar；`AudioCaptureEngine.StopResult` + `onError`；`RecordingController.lastSessionSaveFailed`；首页抑制保存成功 | 模拟器实跑（故障注入）`live-save-failure.png`：真实链路弹「录音保存失败」且容器无残片；对照 `live-saved.png`；源码核对 |
| P1-04 | 详情页退出可能停用录音会话 | `SegmentPlayer` 记录 `ownsAudioSession`，仅自身持有会话时 `setActive(false)`；无播放时 `stop()` 安全返回；录音中禁试听 | 源码核对（`SegmentStore.swift` `SegmentPlayer`）；构建通过；真机语音会话未验 |
| P1-05 | 手动同步零返回与空态误导 | `SyncFeedbackPolicy` 区分未激活/仍有积压/已提交/确实没有；`PromisesEmptyStatePolicy` 积压优先于历史；`recount()` 不计写入中切片 | 自动化回归（`SyncFeedbackPolicy` + `PromisesEmptyStatePolicy`）；截图 `syncNotActivated`（含「同步通道尚未就绪，仍有 3 段待发送」）、`syncPending3`、`promisesHistoryPending`；源码核对 |
| P1-06 | DEBUG 场景触发真实账本加载 | `AthosWatchApp.init` 先判定 `WatchPreviewConfig.current`，演示模式直接 return，不触碰 `WatchLedger.shared`/链路；`-linkProbe` 仅非演示模式 | 源码核对；Release `strings` 计数 0；场景截图 |
| P1-07 | 待机 AOD 场景失效 | `PreviewScenarioRoot` 在场景分发前统一处理 `dimmed`；新增详情+录音场景；重拍待机 AOD | 截图 `idle-dimmed`、`46-idle-dimmed`（仅低亮度标记）、`promiseDetailRecording-dimmed`；旧 `dim-*.png` 已删除 |
| P1-08 | 两个详情页缺录音状态条 | 新增 `RecordingPage` 容器，承诺详情/录音详情（含空态）及其他子页统一接入 | 截图 `promiseDetailRecording`、`segmentDetailRecording`（含「录音中 · 05:28 / 返回录音控制」）；源码核对 |
| P1-09 | 真实中断后仍显示「监听中」 | `RecordingController.isInterrupted`；`livePhase` 中断优先；`HomeContent`/`DimmedRecordingContent`/`RecordingBanner` 支持「录音已中断」并保留停止；`resumeAfterInterruption()` 返回 Bool，恢复成功才切回 | 截图 `interrupted`、`interrupted-dimmed`；源码核对；真实来电中断**真机待验证** |
| P2-01 | 保存提示跨页残留 | `RootView.onDisappear` 取消计时并清空 `notice` | 源码核对 |
| P2-02 | 23:59 被当作纯日期、时区不统一 | `dueText` 仅在 23:59:59 视为纯日期；`shanghaiCalendar` 统一上海时区；解析器与展示口径一致性测试 | 自动化回归（日期文案 + 解析器口径一致性）；截图 `crossDay` |
| P2-03 | VoiceOver 缺「等我回应」数量 | 首页标签按全部非空分组朗读 | 源码核对 |
| P2-04 | 部分转写/录音空态重复说明 | 承诺页空态为部分转写时隐藏重复提示行；录音列表脚注仅非空显示 | 截图 `partialTranscript`、`library`；源码核对 |
| P2-05 | 42mm 无人声挤压停止按钮、状态条单行缩放 | 录音进行中收紧标记与留白；`RecordingBanner` 取消 `lineLimit`/`minimumScaleFactor` 允许换行；提示可换行 | 截图 `noSpeech`、`46-noSpeech`、`recording`、`interrupted`；`live-recording.png` |
| 附 | 删除音频失败仍删 sidecar | `SegmentStore.delete` 仅在音频删除成功后清 sidecar | 源码核对 |

### 7.1 第二轮复验所需补充（已准备）

- 模拟器证据见 §6 表格与 `docs/screenshots/v2.4.0-watch/`（38 场景 × 2 + 8 AOD + 实时实跑）。
- 仍属真机或需要手动点按才能产生的内容，已在 §6.1 与 §6.2 明确标注为「未验证/待真机」，不计作通过。

## 7.2 第二轮 Codex 验收缺陷与整改对照（Round 2 → Round 3）

第二轮报告：`docs/design/watch-v2.4.0-review-round2.md`，结论 **需整改（REJECTED）**：首轮 15 项中 11 项关闭、2 项部分整改、2 项未关闭；新增 P0×2、P1×4 与若干 P2/证据缺口。整改如下：

| 编号 | 缺陷 | 整改实现 | 证据（类型） |
|---|---|---|---|
| P0-R2-01 | 写盘异常直接删除已有有效录音 | `SegmentSaveIssue` 四分类（首次失败/部分写入后失败/收尾失败/属性读取失败）；`framesWritten` 仅累计**成功写入**帧数；成功写入过内容后任何失败都保留原件、建立 `.recovery` 保护标记后摘占位、**不写 sidecar**（不当成完整片段；经 `.recovery` 排除自动发送/计数/自动清理，本地列表仍可见/可排障；此句为第三轮修正后的准确语义） | 自动化真实写入 `make segmentcheck`（首次失败清理、成功 2 次后失败保留 27KB 级原件且无 json、属性失败保留）；模拟器实跑 `live-partial-save-failure.png`（容器仅 `.m4a`；第三轮后同类路径还会带 `.m4a.recovery`）；`live-save-failure.png` 仍覆盖首次失败 |
| P0-01 复开 | `.writing` 保护依赖未经检查的标记创建 | `SegmentWriter.init` 先创建并校验 `.writing` 成功，再创建音频文件；创建失败抛 `markerCreationFailed` 且清理；初始化失败清理标记/文件；占位创建失败进入本轮失败结算（`onError` + `StopResult.issue`）；`purge()` 自动清理入口再次核对 `SegmentFilePolicy.isActivelyWriting`；`readInfo`/`recount` 统一用策略 | `make segmentcheck`（占位创建失败抛错且目录为空、写入期间 m4a+writing 并存）；`make watchcheck`（`SegmentFileDeletion` 真实文件写入中拦截、成功/失败/JSON 保留）；模拟器实跑 `live-marker-failure.png`（容器为空）；`live-library-while-writing.png` |
| P1-R2-01 | 跨切片停止保存结果竞争 | 会话 token 贯穿写盘闭包/主线程回调/事件；`beginSession()` 重置结算；`stop()` 先作废投递 token、摘 tap、停引擎，再在 `writerQueue.sync` 上关闭当前 writer 并返回整轮 `StopResult(segments:issue:)`；`apply` 统一合并 `sessionSegments`/`sessionIssue`；`RecordingController.stop()` 用 `PowerLedger.syncSegments` 以整轮为准；合成信号不再提前异步 `closeSegment`；`openSegmentLocked` 关旧片也走 `apply` | `make watchcheck` 场景 4/5/6（整轮结算：已轮换片段+停止收尾、前成后败、复位清空；`SegmentSessionSettlement` 被引擎实际使用）；`make segmentcheck`（`SonicGate`/writer 收尾）；旧回调由 token 拦截（源码）；实机切片轮换竞争**真机待验证** |
| P1-R2-02 | 承诺否定覆盖手机刚确认的事项 | `PromiseAnchor`（状态+主体）+ `PromiseActionContext`；`PromiseActionEngine.apply(context,to:)` 先校验锚点匹配再校验许可；`WatchLedger.perform(context)` 同时校验锚点与最新许可；`PromiseCardModel.anchor` / `PromiseDetailModel.anchor`；列表按钮点击、否定确认框打开、详情按钮与详情确认框打开时捕获上下文，提交时带回；列表/详情页 AOD 只收起确认框不清错误 | `make watchcheck` 新增：场景 7（待确认否定框 → 手机确认 → 旧框提交被拒 → 最新详情重新发起允许）、场景 8a/8b/8c（完成/移除/取代后旧页面操作拒绝）、主体锚点不一致拒绝、锚点状态过期完成拒绝 |
| P1-R2-03 | 中断后停止再启动遗留 tap；恢复清零切片进度 | `tapInstalled` 独立跟踪，`stop()` 按实际安装状态摘 tap（可重复安全）；`start()` 先清理残留 tap；启动失败清理 tap 与会话；`SonicGate.resetForResume()` 只清连续帧判定、保留 `chunkSeconds` 与噪声底；`resumeAfterInterruption()` 改用 `resetForResume`；`start()` 用完整 `reset()` | `make segmentcheck`：599.9s 处中断恢复后进度保留、临近 600s 恢复仍按原边界 `.rotated`、恢复后状态 idle、完整重置清零；`make gate` 切片边界通过；真实来电中断**真机待验证** |
| P1-R2-04 | 部分转写空态隐藏更新的落账失败 | `TranscriptNoticePolicy.kind/shouldShow`：只在「提示确实是部分转写」且「列表为空且空态为部分转写」时去重；保存失败/只读优先始终显示；`PromisesView` 改用策略 | `make watchcheck` 10 项：部分转写→新失败仍显示、完整转写→新失败、仅失败、失败后成功、积压+失败同时显示、去重仅限重复文案 |
| P2-01-R2 | 连续英文样例含空格 | `longEnglishCard` 改为含无空格长 URL 串；新增 `overflowCombo` 场景（超长无空格 token + 超长中文 + `12月24日 23:59` + 已改期 2 次 + `.accessibility5`）并双尺寸截图 | `longEnglish.png`、`overflowCombo.png`、`46-overflowCombo.png`（换行无截断、无横向溢出） |
| P2-02-R2 | 已连接仍提示恢复连接 | `SyncHintPolicy.pendingHint` 按连接状态派生；`SyncStatusModel.pendingHint`；`SyncStatusView` 使用；不再使用固定 `syncAutoHint` | `make watchcheck` 4 项；重拍 `syncPending3.png`（手机已连接 → 「正在等待发送，可立即同步」）、`46-syncPending3.png` |
| P2-03-R2 | 录音库空态过度承诺 | `libraryEmptyRecordingMessage` 改为「录音中的片段暂不显示，保存后可在这里查看。」 | 实跑重拍 `live-library-while-writing.png` |
| 一般：AOD 清空错误 | 低亮度清空 `controller.errorMessage`，抬腕丢失败原因 | `RootView`/`PromisesView`/`PromiseDetailView` 不再在 AOD 清空错误；弹层绑定在低亮度时不呈现，抬腕恢复后仍显示；确认框仍随 AOD 收起 | 源码核对；`interrupted-dimmed` 等截图 |
| 一般：DEBUG 符号范围 | `trace`/`runSyntheticPass`/`onSyntheticFinished` 未全在 `#if DEBUG` | 三者整体包入 `#if DEBUG`；`RecordingController` 的 trace 调用同样包裹；`AudioCaptureEngine` 事件 trace 调用包裹；保留既有心跳日志（`writeHeartbeat`，单独登记） | Release 构建 `strings`：`runSyntheticPass`/`onSyntheticFinished`/`gate opened` 等计数 0 |
| 证据质量：预览页与正式页动作不同 | 预览页用内存数组模拟、部分闭包为空 | 已明确标注为视觉证据而非交互证据；真实交互由带锚点的隔离回归 + `SegmentFileDeletion` 真实文件回归覆盖；模拟器无点击接口的限制如实声明 | §6.1；`watch-v2.4.0-review-round2.md` §5.2 对照 |

## 7.3 第三轮 Codex 验收缺陷与整改对照（Round 3 → Round 4）

第三轮报告：`docs/design/watch-v2.4.0-review-round3.md`，结论 **需整改（REJECTED）**：P0×1（P0-R3-01）、P1×3（P1-R3-01～03）、证据缺口（场景 13、#11/#12 交互、P1 清单）。整改如下：

| 编号 | 缺陷 | 整改实现 | 证据（类型） |
|---|---|---|---|
| P0-R3-01 | 异常保留录音（无 JSON、无 `.writing`）闲置 >300 秒后被当历史强杀残留补发并自动清理 | `SegmentWriter` 异常保留路径统一走 `preserveForRecovery()`：**先建立 `<音频>.recovery` 持久标记，成功后才解除 `.writing`**；恢复标记建不起来（含改名回退失败）则保守保留 `.writing`，不解除保护；`SegmentFilePolicy.isRecoverable`；`SegmentSendPolicy.isEligible`/`canAutoPurge`/`shouldOfferLegacyResidue`；`WatchLink.readInfo`/`syncPending`/`recount` 统一排除待恢复文件，`purge()` 删除前复查写入+恢复状态并清理恢复标记；`SegmentStore` 列表仍显示待恢复文件；手动删除经二次确认且一并删除 `.recovery`；历史强杀残留（无 JSON、无 `.writing`、无 `.recovery`、闲置 >300 秒）保持原补发逻辑 | `make segmentcheck` 场景 1–4：部分写入失败/属性失败建立 `.recovery`、模拟闲置 301 秒 + `sweepStaleMarkers` 重启清扫后仍受保护、待恢复文件收到匹配指纹回执仍拒绝自动清理、历史强杀残留仍具备资格并 >300 秒补发、299 秒不提前补发、恢复标记失败保留 `.writing`；`make watchcheck` 发送/清理资格 8 项；源码核对 `WatchLink` 调用点 |
| P1-R3-01 | `activeSessionToken` 停止后归零 → 每轮都是 token 1，旧回调可通过校验 | 新增 `SessionTokenSequence`（`lastIssued` 单调递增永不复位，`current` 为当前有效会话，`endCurrent()` 只清 `current`）；`AudioCaptureEngine.beginSession() -> UInt64` 返回新 token；所有写盘闭包校验 `sessionSequence.isCurrent(token)`；`captureToken` 由 `captureLock` 保护（主线程替换、音频线程校验）；tap 回调捕获创建时不可变 token；DEBUG 合成路径 `process(converted:token:)` 与延迟 `onSyntheticFinished` 绑定原会话 token，停止/新会话后旧合成流终止且结束回调被丢弃 | `make watchcheck` 会话身份序列 9 项（三轮 token 1/2/3 互异、停止后不为当前、旧 token 在新会话被拒、场景 6/7/8）；`make gate` 通过；源码核对引擎线程边界；真实跨会话延迟回调时序未在真机制造 |
| P1-R3-02 | `close()` 成功判定不完整：不可读音频、sidecar 失败、`.writing` 解除失败仍返回 `.saved` | `SegmentInfo.writeSidecar` 返回 `Bool`；`isReadableAudio()`（文件存在 + `AVAudioFile(forReading:)` 可打开 + `length > 0`）；`close()` 依次校验可读性 → 字节/时长 → sidecar 写入 → 标记解除；新增 `SegmentSaveIssue.metadataWriteFailed`、`.markerReleaseFailed` 与文案；前两类音频异常走恢复保护，sidecar 失败也走恢复保护，标记解除失败保留 `.json` 与 `.writing` 如实提示「重新打开应用后可查看」；`SegmentWriterFault` 新增四类故障与 DEBUG 参数 `-simulateRecoveryMarkerFailure`、`-simulateSidecarFailure`、`-simulateMarkerRemovalFailure`、`-simulateUnreadableAudio` | `make segmentcheck` 场景 10 四类：`metadataWriteFailed`（无 JSON、有 `.recovery`）、`markerReleaseFailed`（`.writing` 仍在、JSON 在、重启清扫后恢复可见）、非零损坏音频 `finalizePreserved`（有 `.recovery`）、恢复标记失败保守保留 `.writing`；`make watchcheck` 新文案与 `isPreserved` |
| P1-R3-03 | 已有中断/创建失败等错误文案遮蔽整轮保存结算的最终问题 | `RecordingController` 将中断、权限、启动、过程中写入提示归入 `transientMessage`（`setTransientError`）；`errorMessage` 清空时同步清 `transientMessage`；`SessionFeedbackPolicy.finalMessage(issue:producedCount:existing:)` 使整轮保存问题优先；`stop()` 只要 `result.issue != nil` 就用整轮结算文案覆盖过程提示（首片创建失败后成功、中断未恢复叠加写入失败、保留类升级均可见最终结果） | `make watchcheck` 保存反馈优先级 10 项（场景 9 组合：首片成功 + 后片保留失败 + 中断提示 → 最终保留类文案；创建失败 + 后片成功 → 部分未保存；无保存问题保留过程提示） |
| P2：最大字号组合补证（场景 13） | 缺滚动后的中文、长日期、改期及操作区域截图 | 预览页加 `-uiScrollBottom` / `-uiScrollCardCenter <id>` 定位（非新场景，场景数仍 38） | `overflowCombo-bottom.png`、`46-overflowCombo-bottom.png`（23:59 / 改期 2 次 / 确认·不是）；`overflowCombo-mid.png`、`46-overflowCombo-mid.png`（中文长标题完整换行）；原 `overflowCombo.png` 为顶部英文长串；共 4 张新截图。**第四轮认定仍不完整（标题末尾未入镜、底部日期被遮挡），见 §7.4 场景 13 的重拍结果** |
| 证据缺口：场景 11 两个详情页返回首页并停止 | 无隔离交互回归/点按证据 | `DetailReturnInteraction`（`isRecording/seconds/routeDepth/stopCount`、`tick`、`returnToRoot`、`stopFromHome`）与 `RecordingPage` 状态条 `router.popToRoot()`、首页停止 `controller.stop()`（`guard isRunning`）一一对应；`DetailReturnInteraction` 进 `Tests/watch` | `make watchcheck` 4 项（返回首页不停止、计时继续、停止成功且只一次、子页不可达首页停止）；正式页点按仍需真机/手动验证（如实声明） |
| 证据缺口：场景 12 删除确认取消及失败重试 | 无实际取消/失败/重试自动化 | `DeleteConfirmationFlow`（`request/cancel/dismissForLowLuminance/confirm`）；真实文件取消/只读目录失败/重试成功进 `Tests/segment`，取消/失败重试流程进 `Tests/watch` | `make watchcheck` 5 项；`make segmentcheck` 3 项（取消后音频+JSON+`.recovery` 保留、只读目录失败返回 `false` 且三文件保留、重试成功三文件全删） |
| 一般：文档旧结论/接口与数量 | 实施记录 §7.2「不写 sidecar 即不自动发送」不准确；HANDOFF §5.13 残留旧 `Bool` 返回与 37 场景 | 本文件 §5/§6/§6.1/§7.2/§7.3 已更新为 `.recovery` 隔离语义、151/55 项、104 张、38 场景；`docs/HANDOFF.md` §5.13 同步修订 | 文档核对 |

## 7.4 第四轮 Codex 验收缺陷与整改对照（Round 4 → Round 5）

第四轮报告：`docs/design/watch-v2.4.0-review-round4.md`，结论 **需整改（REJECTED）**：P0×1（P0-R4-01）、P1×2（P1-R4-01、P1-R4-02）、P1-R3-01 线程风险登记、证据缺口（场景 3/6/7/8/10/11/12/13）与文档修正。整改如下：

| 编号 | 缺陷 | 整改实现 | 证据（类型） |
|---|---|---|---|
| P0-R4-01 | 恢复标记建立失败仅保留 `.writing`，但同进程再次开始录音（或重启）时 `sweepStaleMarkers` 无条件删除所有 `.writing`，文件变成「无 JSON、无占位、无恢复标记」的「三无」文件，闲置 >300 秒后恢复补发资格并可能被自动清理 | `sweepStaleMarkers(in:)` 改为保守策略：音频不存在 → 删占位；有 `.json` → 只摘占位（恢复可见）；无 `.json` → 先尝试建立 `.recovery`（已存在或新建成功）再摘 `.writing`，**补建失败则保留 `.writing`**，不产生三无文件；保护状态由 `.writing` 或 `.recovery` 任一存在即生效（`SegmentFilePolicy.isProtected/isRecoverable`、`SegmentSendPolicy.isEligible/canAutoPurge`、回执经 `ReceiptPolicy`、清理经 `SegmentAutoPurge` 均拒绝）；真正无标记的历史残留仍按 >300 秒补发 | `make segmentcheck`：恢复标记建立失败路径（目录只读）`sweepStaleMarkers` 后仍保留 `.writing` 且无 `.recovery`；把文件 mtime 提前 301 秒后 `isEligible`/`canAutoPurge` 均为假；恢复目录权限后再次 `sweepStaleMarkers` 补建 `.recovery` 并摘 `.writing`，mtime 仍 -301 秒仍不具资格；`ReceiptPolicy.verdict == .protectedLocal`、`SegmentAutoPurge.purge == .blocked`、音频/标记仍在（同进程再次清扫等价路径）；清扫三用例（无 JSON 残留 → `.recovery` 保护，孤立 `.writing` 删除，有 JSON 只摘占位）；历史强杀残留补发用例保持通过。**未覆盖**：进程在补建 `.recovery` 成功之前被杀的真实时序（macOS 测试为同进程清扫，结果与重启后清扫代码路径相同） |
| P1-R4-01 | `markerReleaseFailed` 文案与 `RootView` 中文关键词映射组合出「录音保存失败 / 录音已保存…」矛盾弹窗；「重新打开应用后可查看」无实现保证（清扫只在开始录音时触发）；`AVAudioFile(forReading:) + length > 0` 不能证明 PCM 可解码 | `SegmentSaveIssuePolicy.title(_:producedCount:)` 按结构化问题类型给标题（`.markerReleaseFailed` → 「录音暂时无法显示」，`.metadataWriteFailed` → 「录音保存异常」，保留类 → 「部分录音未保存」，`.nothingWritten` 按 `producedCount` 区分）；`RecordingController.errorTitle` 传递、`RootView.errorTitle` 优先使用结构化标题；`markerReleaseFailed` 文案改为「录音已写入，但暂时无法在列表中显示。」，不再承诺重新打开即可查看；`isReadableAudio()` 增加实际 `read(into:)` 至少 1 帧校验 | `make watchcheck`：新文案断言（不含「重新打开」）、`SegmentSaveIssuePolicy.title` 各分类 + `producedCount` 组合、`severity` 排序、多片段多异常最终问题升级；`make segmentcheck`：`markerReleaseFailed` 文案断言；源码核对 `RootView` 优先结构化标题。**未新增**「仅重开应用进录音库即可见」的回归（当前无应用启动清扫，文案已撤回该承诺；见 §8 风险 9） |
| P1-R4-02 | `SegmentSessionSettlement.recordFailure` 仅按 `isPreserved` 升级，保留类问题互不升级（`markerReleaseFailed` 后 `partialWritePreserved` 仍只提示「暂时无法显示」等）；结算未区分内容损失/待恢复原件/元数据异常/不可见已保存音频；`apply` 只在首次失败即时通知 | `SegmentSaveIssue.severity`（不可见=1、元数据异常=2、内容损失/保留类=3）；`SegmentSessionSettlement` 新增 `failureCount`、`hasContentLoss`、`hasRecoverableOriginal`、`hasMetadataIssue`、`hasInvisibleSavedAudio`；`recordFailure` 返回「最严重问题是否变化」（严重度更高，或同级且从非保留升级为保留）；`AudioCaptureEngine.apply` 仅当升级时按当次最严重问题文案即时 `deliverError`；`stop()` 的最终文案由 `SessionFeedbackPolicy.finalMessage` 取最严重问题生成，内容损失优先于可见性/元数据异常 | `make watchcheck` 新增「多片段多异常排列与结构化标题」回归：`multi1`–`multi6` 组合（含先 `.markerReleaseFailed` 后 `.partialWritePreserved` → 升级为「部分录音未保存」；先 `.metadataWriteFailed` 后 `.nothingWritten`；先 `.markerReleaseFailed` 后 `.nothingWritten`；先 `.metadataWriteFailed` 后 `.finalizePreserved`）、同级保留类不重复升级、`reset` 清空全部统计、`title` 各 case、`severity` 排序；`make enginecheck` 验证真实引擎注入保存失败后 `stop()` 结算 `nothingWritten` |
| P1-R3-01（线程风险登记） | `handle()` 在检查 token 前 `convert()`；`process()` 入口检查一次后门控状态、预录数组、计数器、心跳仍共享可变；`pendingWrites` 增减在不同执行上下文无同步 | 本轮未重构线程模型（属已登记的待验证 P1 风险，第五轮复验确认保持登记）：`pendingWrites` 在写入方 +1、`writerQueue` 闭包 `defer` -1，二者无同步；`[weak self]` 只解决生命周期不提供并发保护。该竞争的实际影响范围（是否只会轻微偏高、是否会导致额外丢弃或超出上限）**未经测量、不作确定性结论**。真实引擎回归已证明 `process` 入口拒绝旧 token 缓冲与 `writerQueue` 写盘正常，但**未**实际执行「已入队的旧写盘闭包」并验证其被拒。 | `make enginecheck` 14 项（真实 `AudioCaptureEngine` + `writerQueue`：三轮 token 互异、旧会话事件/错误回调与轮换回调不投递、5 秒切片轮换结算、`stop()` 旧 token 缓冲在入口被拒）；线程安全本身仍为源码核对，未用暂停点/交错注入验证。第五轮指出 `Tests/engine/main.swift` 中「旧 token 缓冲被拒」的断言恒为 `true`（`{ feed(...); return true }()`），该断言不属于有效证据，待替换 |
| 证据缺口：场景 3（回执处理与 `purge()`） | `Tests/segment` 只验指纹与资格，未调用回执处理及真实 `purge()` | 新增 `ReceiptPolicy.verdict`（`invalidBytes`/`sizeMismatch`/`digestMissingOrMismatch`/`protectedLocal`/`keptByPreference`/`purgeAllowed`）与 `SegmentAutoPurge.purge`（`purged`/`blocked`/`missing`/`failed`）；`WatchLink.handle(_:)` 的 `LandedReceipt` 分支与 `purge(_:)` 改为调用这两个策略 | `make segmentcheck` 12 项在真实文件上覆盖两类入口的全部分支：无效字节、大小不符、摘要缺失、摘要错误 → 拒绝并保留原件；按偏好保留；允许 → `purge` 删除音频 + JSON + `.recovery`；`padding` 等边界（含 audio 缺失返回 `.missing`、待恢复 → `.protectedLocal` + `.blocked`、写入中 → `.blocked`）；`WatchLink` 调用点为源码核对（无法在 macOS 编译） |
| 证据缺口：场景 6/7/8 | `Tests/watch` 只比较 token，未投递实际回调/执行排队写盘闭包，未制造真实队列时序 | 新增 `Tests/engine`（`make enginecheck`）：直接驱动真实 `AudioCaptureEngine.beginSession/process/stop`，喂入 16k 合成缓冲（每 20ms 帧间隔 3ms 模拟实时），真实写入 `writerQueue` 与真实 `SegmentWriter` | `make enginecheck` 14 项：场景 5 三轮 token 不同且 r1/r3 产出片段、r2 空；场景 6 新会话后旧 `onEvent`/`onError` 不投递；场景 7 旧 token 缓冲在 `process()` 入口被拒（**未**实际触发 `writerQueue` 中已入队旧写盘闭包的 `isCurrent` 校验；且对应断言恒真，无证据价值）；场景 8 `chunk 5` 持续 6.5 秒：`stop()` 结算 2 片段 `[5.0, 1.52]`、已入队的主线程旧轮换回调在停止后不投递、下一轮 token 不同；`writerFault` 注入保存失败后重启旧错误被拒；**未**在下一轮启动后再投递旧轮换 `onSegment` |
| 证据缺口：场景 10（标记类异常最终用户反馈） | 分类改善但「已写入但暂时无法显示」仍可能与「保存失败」标题冲突 | 同 P1-R4-01：结构化标题 + 新文案 + `RecordingController.errorTitle` → `RootView` 优先使用 | `make watchcheck`：`title(.markerReleaseFailed) == "录音暂时无法显示"`、`message` 含「暂时无法在列表中显示」且不含「重新打开」；`make segmentcheck` 同步断言 |
| 证据缺口：场景 11（详情返回首页路径未接入正式 `WatchRouter`） | `DetailReturnInteraction` 未被正式页使用；测试在返回前计时 | `DetailReturnInteraction.returnToRoot(router: WatchRouter)` 标 `@MainActor`，实际调用 `router.popToRoot()` 并同步 `routeDepth = router.path.count`；`Tests/watch` 用真实 `WatchRouter` 构造两条路径并全程 `MainActor.assumeIsolated` | `make watchcheck` 场景 11：承诺详情路径 `[.promises, .promiseDetail(id)]` 与录音详情路径 `[.sync, .library, .segmentDetail(url)]` 分别 `returnToRoot(router:)` → `router.path.isEmpty`、`routeDepth == 0`、`isRecording` 保持、返回后 `tick` 计时继续、`stopFromHome()` 仅一次、重复停止无效、子页深度时首页停止不可达；正式页 `RecordingPage` 状态条调用 `router.popToRoot()`（源码核对） |
| 证据缺口：场景 12（正式删除确认未共用逻辑、附属文件 `try?`） | `SegmentDetailContent` 仍用独立 `@State confirmDelete`，删失败仍可能返回 `.deleted` | `SegmentDetailContent` 改用 `DeleteConfirmationFlow`：`deleteDialogPresented` 绑定 `isPresented/cancel()`、按钮 `request()`、AOD `dismissForLowLuminance()`、确认走 `confirm { onDelete() ? (清错, return true) : (设 deleteFailed, return false) }`；`SegmentFileDeletion.delete` 仍对 JSON/`.recovery` 用 `try?`（附属文件删除失败不影响 `.deleted` 返回，属残留文件风险，登记 §8） | `make watchcheck` 5 项（取消/失败返回 false 保留/失败后可重试/AOD 只收起框/确认执行一次）；`make segmentcheck` 3 项真实文件（取消保留三文件、只读目录失败返回 false 且三文件保留、重试成功三文件全删）；正式页绑定为源码核对，未手指点按 |
| 证据缺口：场景 13（最大字号滚动截图不完整） | 六张截图未完整覆盖标题末尾、日期与改期；底部日期被顶部模糊遮挡、改期文本不完整、相邻截面无重叠 | 预览页新增 `-uiScrollRail <n>` 的 `railPreview` 定位（既有 `-uiScrollBottom`/`-uiScrollCardCenter` 保留），不改正式页、不改卡片 | 双尺寸各新增 2 张并重拍：`overflowCombo-titleEnd.png`（42mm, rail 50）、`46-overflowCombo-titleEnd.png`（46mm, rail 46）——标题末尾「…相关同事」居屏幕中央且完整，下方可见日期；`overflowCombo-dateCenter.png`（42mm, rail 66）、`46-overflowCombo-dateCenter.png`（46mm, rail 50）——「12月24日 / 23:59 / 已改期 2 次」居屏幕中央且完整，下方可见确认/不是按钮。截图来源为 DEBUG 预览 `ScrollView` 复制外层，非正式 `List`，边界见 §6.1。**第五轮复验裁决**：接受这 4 张作为「卡片内容可读」证据；但指出 42mm 顶部（`TokenWith…`）与 mid（从 `tunity…` 开始）之间有内容未完整衔接、相邻截图并非全部有可辨重叠，且预览 `ScrollView` 与正式 `List` 卡片左右边距存在可见差异，**正式列表连续滚动仍需验证**（P2 保留） |
| 文档修正 | `implementation.md` 风险 9 限定为「同时被杀」、§7.3 截图完整性描述过高、§7.3 未说明隔离模型未被正式页使用；`HANDOFF.md` 未区分 `.recovery` 持久保护与仅保留 `.writing` 的临时保护；`WatchPolicy.swift` 文案缺实现保证 | 本文件 §5/§6/§6.1/§7.4/§8 已更新；`HANDOFF.md` §5.7 区分两类保护与清扫规则、§5.13 补第四轮整改；`WatchPolicy.swift` 文案改为不承诺「重新打开可查看」 | 文档与源码核对 |

## 8. 剩余风险

1. 模拟器无法验证跨设备链路与真实音频硬件行为；`WatchLink.push` 未激活时保留快照、离线恢复后的快照一致性属既有链路风险（设计 §6.2 风险六），本轮未改动，需真机剧本二验证。
2. `WatchLedger` 的转写展示事件仍仅存内存，重启后退回保守文案（设计 D08/D09 的降级约定）。
3. 既有 v2.3.0 未提交底层改动（转写审计/修订/原子落盘）第六轮遗留 H01–H08 尚未关闭，应与本次 v2.4.0 UI 重构分别记录与评估；本轮未将其视为已通过验收。
4. 模拟器命令行无点击接口，按钮操作的实际点按未执行；隔离逻辑回归与场景截图不能替代真机点按与 VoiceOver 走查。
5. 真实来电/其他应用中断、真实磁盘写满、watchOS 10 最低系统兼容性、压腕/抬腕 AOD 硬件刷新均需真机验证。
6. 版本号已升至 2.4.0（`AppVersion.current` 与 `project.yml`），如回退 UI 改动需同步回退版本号。
7. `SegmentWriterFault` 类型与故障判断分支仍在通用源码（非 `#if DEBUG`），Release 仅保证启动参数入口 `configuredWriterFault()` 恒返回 `.none`；第四轮报告已要求如实表述，本轮未调整其编译归属（`WatchPreviewScenario.swift` 整体在 `#if DEBUG` 内，Release `strings` 计数 0）。
8. 场景 5–8 的会话隔离：`SessionTokenSequence` 纯逻辑与真实 `AudioCaptureEngine` 队列写盘已由 `make enginecheck` 覆盖；但 `captureLock` 保护的 `captureToken`、tap 回调在真实音频线程上的时序、跨会话延迟回调的真实硬件时序、`process()` 内部共享可变状态（门控状态、预录数组、计数器、`pendingWrites`）的线程安全仍为源码核对，未用可控暂停点/交错注入验证（P1-R3-01 线程风险保持登记）。
9. 保护标记与清扫的残余风险：恢复标记建立失败时保留 `.writing`，该文件仍被排除发送/自动清理/列表显示（不产生三无文件）；它只有在**下一次开始录音**触发 `sweepStaleMarkers` 且目录权限恢复后才补建 `.recovery` 并从隐藏转为「待恢复可见」；当前应用启动或打开录音库时不会主动清扫，因此若用户不再开始新录音，该文件会一直隐藏但受到保护（不丢、不误发、不误删）。进程在「补建 `.recovery` 前被杀」的时序未在真机演练，但由于清扫已改为补建失败保留 `.writing`，重启后最坏结果仍是 `.writing` 保护而非三无文件。
10. `SegmentFileDeletion.delete` 对 JSON/`.recovery` 附属文件仍用 `try?`，音频删除成功后即使附属文件删除失败也返回 `.deleted`，可能残留孤立 sidecar/标记（一般风险，登记未改）。
11. `make enginecheck` 在 macOS 上以 `AVAudioSession` 替身运行，不调用真实麦克风，合成缓冲按每 20ms 帧间隔 3ms 喂入；真实硬件全能门控与切片时序仍需真机验证。
12. **第五轮复验（`docs/design/watch-v2.4.0-review-round5.md`，结论 REJECTED）遗留，尚未整改**：① P1-R4-01 未完全关闭——切片轮换期间的即时错误仍经 `onError(String)` → `RecordingController.setTransientError` 清空 `errorTitle` → `RootView` 关键词回退，`.markerReleaseFailed`/`.metadataWriteFailed` 在停止前仍会出现「录音保存失败 / 录音已写入…」矛盾；② P1-R4-02 未完全关闭——`StopResult` 只带 `segments` 与最严重 `issue`，停止结算后 `settlement` 被清空，元数据失败+完全写入失败、不可见+完全写入失败、部分保留+另一片完全失败等组合的最终正文仍丢失「已保留原件 / 已写入但不可见」信息（`Tests/watch/main.swift` 还把其中一种误报写成了期望）；③ 证据缺口——`enginecheck` 中旧 token 缓冲断言恒真，未实际执行已入队旧写盘闭包与「新会话启动后旧轮换 `onSegment`」；场景 11 的正式停止控制（`RecordingController.stop`/`isRunning`）仍由隔离模型模拟而非真实控制器验证；P0 测试用只读目录同时阻止删 `.writing`，区分能力不足；④ `sweepStaleMarkers` 仅凭 JSON 存在即摘 `.writing`，未校验 JSON 可解码与身份匹配；⑤ 正式 `List` 连续滚动（最大字号）未验证；⑥ `DeleteConfirmationFlow.confirm()` 未校验仍处于确认态（幂等/迟到确认未测）、`SegmentFileDeletion` 附属文件 `try?` 残留未改；⑦ 实施记录与 `HANDOFF.md` 多处措辞已按第五轮意见修正（见本轮编辑）。
