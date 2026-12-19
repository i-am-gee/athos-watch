# Athos 交接文档

> 写给接手继续开发的 agent / 开发者。目标：读完这一份就能改代码，不重复踩已经踩过的坑。
>
> 当前基线：**v2.3.0**（`AppVersion.current` = `project.yml` 的 `MARKETING_VERSION` = `2.3.0`；见 §9.5 版本号规矩）。
> 本文只写**已经用命令或设备验证过**的事实；凡是推不出来的一律标注「未验证」。
> `README.md` 里那份「当前状态」表停在 v1.x，**多行已作废**，见文末「文档地图」。

---

## 1. 产品是什么

一句话：**戴在手腕上的记录员，把「我说过要做什么」整理成待办，不靠你事后回忆。**

它不是录音笔，也不是会议纪要工具。产品的核心问题是「我答应了什么」，
录音只是原料。所以判断发生在拿到原话的那一端，而不是拿到文字的那一端。

两端分工（这是架构，不是实现细节）：

| 端 | 职责 | 刻意不做 |
|---|---|---|
| Apple Watch | 采集（只在有人说话时写盘）、切片、传输；**承诺判断在这里做** | 不做语音识别 —— watchOS 没有 Speech 框架，是系统边界 |
| iPhone | 语音转文字、按段落整理；展示手表算出的结论、等你确认、写进「提醒事项」、周复盘 | 不做承诺判断 —— 判断的真相在手表，手机只是镜像 |

「判断在手表」的理由：原话、时间顺序、跨片上下文都在手表本地，改期（「周五」→「改周一」）
要靠 utterance 的先后顺序，回传手机再判断会把顺序拍平成同一时刻。

---

## 2. 两条不可绕过的系统约束

先记住这两条，能省掉一整天的错误方向。

1. **watchOS 没有 `Speech` 框架。** 手表自己转文字在任何版本都不成立，不是权限问题。
2. **手表不能写「提醒事项」。** `EKEventStore.saveReminder` 等 API 在 watchOS SDK 里
   全部标了 `__WATCHOS_PROHIBITED`。所以落提醒必须由 iPhone 做。

推论：转写和落库都在手机，判断必须在手表，二者之间靠 WCSession 走一个来回。

---

## 3. 数据流（一条链，按时间顺序）

```
手腕说话
  └─ SonicGate 判「有人声 / 静默」            Sources/Audio/SonicGate.swift
       └─ AudioCaptureEngine 写 AAC 切片       Sources/Audio/AudioCaptureEngine.swift
            └─ SegmentWriter 落 .m4a + sidecar Sources/Audio/SegmentWriter.swift
                 └─ WatchLink 发文件（WCSession）Sources/Link/WatchLink.swift
                      └─ PhoneLink 收、落盘 Received/  Phone/Services/PhoneLink.swift
                           └─ LocalTranscriber 转文字 + 聚段  Phone/Services/LocalTranscriber.swift
                                └─ 文本回传手表（字典通道）
                                     └─ WatchLedger → CommitmentLedger 判承诺  Sources/Link/WatchLedger.swift
                                          └─ 快照回传手机 → 首页展示 → 你确认 → 写提醒事项
                                               └─ 手机回「落地回执」→ 手表删原件
```

三个关键约定：

- **落地即删。** 手机收下并回执之后，手表才删 `.m4a`。回执是唯一的送达证据，
  `transferFile` 返回成功只代表「交出去了」，不代表对方落盘。
- **回执要说实话。** 手机侧 `handleIncoming` 返回 `Bool`，只有真的落盘才回 `ok:true`。
  曾经无条件回 `ok:true`，手表立刻删原件，音频就这么消失了。
- **手机存储目录叫 `Received`，不叫 `Inbox`。** `Documents/Inbox` 是 iOS 的 WCSession
  系统投递区，往同名目录写会报「没有权限保存到 Inbox」。改名是踩出来的。

---

## 4. 代码地图

```
Sources/          watchOS App（含判断中枢）
  App/RootView.swift                v2.4.0 首页：AthosMark + 状态/计时 + 唯一开始/停止按钮 + 答应了什么/本周复盘/同步与录音入口（见 §5.13）
  App/AthosWatchApp.swift           入口：LiveWatchRoot（唯一 RecordingController + WatchRouter）/ DEBUG 场景分支
  App/WatchRouter.swift             统一导航路径（WatchRoute）与 popToRoot
  Audio/SonicGate.swift             纯状态机的静音门控（可编译到 macOS 跑测试）
  Audio/AudioCaptureEngine.swift    采集、预录、写盘、切片的编排
  Audio/SegmentWriter.swift         单个 m4a 的编码与收尾（含 .writing 占位）
  Audio/MP4Compactor.swift          摘掉 AVAudioFile 预留的 ~23KB free 原子
  Audio/SegmentStore.swift          列表页的数据源
  Audio/PowerLedger.swift           功耗与占空比估算
  Audio/ClockText.swift             时长格式化（有 13 组边界断言）
  Audio/Transcriber.swift           手表侧调用手机转写的封装（仅探针用）
  Session/RecordingController.swift 状态中枢 + 启动参数 + 后台会话保活
  Link/WatchLink.swift              WCSession：发文件、收发字典、回执、重发
  Link/WatchLedger.swift            把回传的段落灌进承诺账本，快照推回手机；按 revision 接收补转修订
  UI/AthosTheme.swift               色板 / 间距 / 胶囊按钮 / 状态点 / 导航行（v2.4.0）
  UI/WatchCopy.swift                简体中文文案、截止时间/时长/周区间格式化
  UI/WatchPresentation.swift        纯展示模型与派生（录音/承诺/复盘/同步/本地录音）
  UI/WatchPolicy.swift              纯逻辑策略：承诺操作许可 / 写入中与待恢复保护（`.writing`+`.recovery`）/ 回执裁决 `ReceiptPolicy` / 自动清理 `SegmentAutoPurge` / 保存问题分类与严重度 / 会话结算 / 删除确认与返回模型
  UI/RecordingPage.swift            子页容器：录音中统一在顶部显示状态条（点击回到首页）
  UI/RecordingControlView.swift     首页主体 HomeContent（纯展示）
  UI/DimmedRecordingView.swift      AOD 精简状态 + 子页录音状态条 + 首次录音说明
  UI/PromisesView.swift             答应了什么（待确认 / 等我回应 / 接下来 + 空态 + 只读提示）
  UI/PromiseRowView.swift           承诺卡片与常显操作按钮
  UI/PromiseDetailView.swift        承诺详情（原话、截止时间、确认/完成/否定）
  UI/WeeklyReviewView.swift         本周复盘（共享 WeeklyReview 口径）
  UI/SyncStatusView.swift           同步与录音（连接/待发送/立即同步/本地录音入口/版本号）
  UI/SegmentsView.swift             手表上的录音列表（WatchLibraryView，排障入口）
  UI/SegmentDetailView.swift        录音详情（试听/损坏/二次确认删除）
  Debug/WatchPreviewScenario.swift  DEBUG 场景数据与 -uiScenario 截图入口（Release 不参与编译）

Phone/            iPhone App
  Services/PhoneLink.swift          收文件、转写、回执、诊断日志
  Services/LocalTranscriber.swift   两条识别引擎封装 + 缺口审计 + 局部补转 + 结果合并
  Services/AudioNormalizer.swift    归一化（16k 单声道 WAV + 放大）+ 疑似语音区间估计
  Services/ReminderWriter.swift     写 Apple 提醒事项（需用户确认后才写）
  Data/AudioLibrary.swift           录音库 + 转写记录（版本/缺口/降级保护）+ 播放
  Data/PromiseStore.swift           承诺镜像与指令回传
  UI/AudioLibraryView.swift         录音页（同步状态 / 月历 / 回放 / 写成提醒）
  UI/PromiseHomeView.swift          首页：「时光」时间线（见 §5.11）
  UI/Theme.swift                    颜色（ink / sky / bar 动态色、分类色）与 DueText
  UI/SettingsView.swift             设置页 + 长期记忆页（v2.2.6）
  Data/AppSettings.swift            设置存储（转写方式 / 自动转写 / 记忆范围 / 确认后写提醒）
  UI/ReviewView.swift               周复盘
  UI/LinkStatusCard.swift           连接状态四态

Shared/           两端共用（也编译进 macOS 命令行测试）
  Domain/PromiseParser.swift        中文句子 → 承诺（动词表、时间、对象）
  Domain/ChineseDueParser.swift     中文时间说法 → Date
  Domain/CommitmentMerger.swift     改期 / 确认 / 忽略 的合并规则 + 子句拆分
  Domain/CommitmentLedger.swift     账本：按子句逐条判定
  Domain/ParagraphGrouper.swift     句子 → 段落（停顿、句数、字数三约束；时间取并集、稳定排序）
  Domain/TranscriptAudit.swift      完整转写纯逻辑：区间运算 / 语音活动 / 缺口审计 / 多引擎合并
  Domain/WeeklyReview.swift         周复盘指标
  Domain/Timeline.swift            时间线纯计算：周条、24 小时活动桶、当天承诺、时间范围文案、记忆范围
  Domain/EventCategory.swift       当日事件分类（工作 / 学习 / 生活 / 其他），关键词规则
  UI/AthosMark.swift               线形 Athos 标记（手表主屏、设置品牌卡共用）
  Domain/AppVersion.swift          双端版本号唯一来源
  Domain/Utterance.swift            一句话 + 它来自哪个文件哪个偏移
  Transport/LinkProtocol.swift      Dictionary/File 载荷的编解码（毫秒时间戳）
  Transport/LinkLog.swift           两端共用的链路日志

Tests/main.swift                    门控 + 切片边界 + 时长格式，编译成 macOS 命令行
Tests/promises/main.swift           承诺引擎 + 段落聚段 + 时间线 + 分类 / 记忆范围 + 完整转写审计 / 合并 / 协议兼容 / 整改回归 + 版本号，141 项断言
Tests/watch/main.swift              手表纯逻辑与隔离交互回归（截止时间 / 时钟 / 承诺锚点与操作许可 / 空态 / 转写提示 / 同步反馈 / 真实文件删除 / 会话身份序列 / 保存反馈优先级与结构化标题 / 多异常排列 / 发送与清理资格 / 真实 WatchRouter 返回与删除确认模型），170 项断言
Tests/segment/main.swift            录音写入层回归（真实 AVAudioFile/AAC：占位先建与失败、首次/部分/属性失败分类与原件保留、`.recovery` 恢复保护与重启/闲置 301 秒隔离、恢复标记失败保守清扫生命周期、元数据/标记解除/不可读音频分类、删除确认取消/失败重试、回执裁决与自动清理入口、中断恢复切片进度），73 项断言
Tests/engine/main.swift             真实 AudioCaptureEngine 会话隔离回归（macOS + AVAudioSession 替身，不调用麦克风：三轮 token、旧事件/错误/写盘拒绝、5 秒切片轮换结算、保存失败注入），14 项断言（`make enginecheck`）
```

---

## 5. 关键决策与理由（含被推翻的旧决策）

这一节最重要。**每一条都是先有一个看起来对的方案，被实测或系统规则否掉之后才变成现在这样。**
改动前请先读对应条目，不要凭直觉回退。

### 5.1 切片：10 分钟一片，按墙上时间，静默不收片

- 传输单元是 10 分钟（`maxSegmentSeconds = 600`），语义切分交给手机的段落。
- 边界判据是 `chunkSeconds`（每帧都涨）**而不是** `segmentSeconds`（只累加写盘时间）：
  一场会一半时间在听别人说，按说话时长算，一片要 20 分钟才收尾。
- **静默只「暂停写盘」，不收片。** `SonicGate` 的 `.closed` 事件 = 这一轮话说完了，
  引擎收到它不关文件。收片只有两个触发点：满一片、用户手动停止。
  - 旧行为：静默 45 秒收片 → 收片即落盘即发送即转写 → 用户看到「怎么马上就传过去了」，
    待办只能从半句话里抽。**这是被用户明确否掉的设计。**
- 用户手动停止是最常见的收片时机，所以 `AudioCaptureEngine.stop()` **同步返回**
  最后一片的元数据（`finishOpenChunk()`）。旧实现只 close 不登记，每停一次就丢一片。

### 5.2 门控：不达标帧半速衰减，不是清零

`SonicGate` 判定「有人声」需要累计 `openDwellSeconds`。旧实现遇到不达标帧 `aboveSeconds = 0`，
等于要求「连续 0.2 秒每一帧都超标」。语音音节间有 20–40ms 低谷，帧长就是 20ms，
于是**只有刻意喊才触发**。现为 `aboveSeconds = max(0, aboveSeconds - dt * 0.3)`。

当前默认：`openAboveFloorDB = 8`、`absoluteGateDBFS = -68`、`aboveDecayRate = 0.3`、
`openDwellSeconds = 0.2`、`speechZeroCrossingRange = 0.008...0.5`。
合成信号四组参数扫描的结果：安静底噪 0 次误开，轻声（峰 -54）与更轻声（峰 -58）都能开门。

### 5.3 收场阈值必须由开场阈值往回让

`currentCloseAt = currentOpenAt - (openAboveFloorDB - closeBelowFloorDB)`。
**不能**再套一层绝对下限。旧实现写 `max(floor+6, absGate-8)`，绝对门限一下调，
收场值就被拽到环境噪声以下，门开了再也关不上（真机出现过 59 秒一整段）。

### 5.4 段落：停顿 ≥ 2 秒 + 最多 3 句 + 最多 140 字

`Shared/Domain/ParagraphGrouper.swift`。三约束缺一不可：

- 1.5 秒太松，真机录音里连换气都不算 1.5 秒，整场会聚成一坨，等于没分段。
- 只靠停顿也不行：连续性发言没有停顿，一段能写到几百字，抽取只看得到开头。
- 段落长度直接决定「待办从多大的上下文里抽」。一段 = 一个 utterance 送进账本。

### 5.5 后台录音：`WKExtendedRuntimeSession` + `physical-therapy`

- **准入键必须写进 Info.plist**：`WKBackgroundModes = [physical-therapy]`。
  缺它 `start()` 被系统当场拒：`reason=-1` +「does not have an appropriate Info plist key
  or entitlement」。补上之后报错**会变成**下一句，这就是「键有没有配对」最快的判据。
- 选 `physical-therapy` 不选 `self-care`，依据 Apple 行为表：

  | 类型 | 运行位置 | 时长上限 |
  |---|---|---|
  | self care | 前台（屏幕可灭） | 10 分钟 |
  | mindfulness | 前台 | 1 小时 |
  | physical therapy | **后台**（离开 App 也继续） | **1 小时** |
  | smart alarm | 后台 | 30 分钟 |

- 会话必须在 App **active 且未 resignActive** 时启动。代码里已改成「不在 active 就挂
  `applicationDidBecomeActive` 排队补启」，所以 `devicectl` 无界面拉起也能自愈。
- **代价（必须向用户交代）**：后台会话下 App 不再是最前台 App，抬手看到的是表盘，
  不是 App 界面。要在真表盘上画任何东西，唯一合法途径是做 complication（要另开
  Widget Extension target）。

### 5.6 界面：前台大圆球 + 电平效果，息屏只留一个点

> v2.4.0 已按 Codex 设计稿重构手表界面，本节的大圆球 / 整屏点击 / 上滑同步 / 顶栏小图标均被取代，见 §5.13 与 `docs/design/watch-v2.4.0-interaction-design.md`。

规则只有两条，`RootView` 用 `@Environment(\.isLuminanceReduced)` 分流：

- **前台（正常亮度）**：完整界面。`SonicOrbView` 外圈 48 根短棒随 `levelDBFS` 伸缩
  （说话时约 10px 长棒，静默时缩成点），外加状态字与时长。**不能退成只剩一个点**——
  用户明确要求「前台要展示声音高低的效果图」。
- **息屏/压腕（低亮度，AOD）**：纯黑底 + 一个 6px 的 `RunningDot`（绿=记录中，青=在听），
  无文字无按钮。这是唯一能「后台还画得出东西」的状态：App 仍是最前台，只是屏幕压暗。

进度弧分母是 600 秒（切片长度），不是 120 —— 用 120 会在两分钟就绕满一圈，看着像要停。

**边界（必须说清）**：`isLuminanceReduced` 只覆盖「App 仍是最前台、屏幕压暗」。
真按 home 回到表盘后，watchOS 不给我们画面，那个点就看不见了——要在表盘上画只能做
complication（见 §8-D）。另外：`physical-therapy` 后台会话下 App 不是最前台，压腕看到的是
表盘而不是 AOD；要「压腕也能看到点」得换 `self-care`（前台会话，上限 10 分钟）或 workout 会话。

### 5.7 发送侧：有 `.writing` 或 `.recovery` 就一律不发

`SegmentWriter` 开文件时创建 `<name>.m4a.writing`，`close()` 写完 sidecar 后删除。
`WatchLink.readInfo()`/`recount()`/`syncPending()` 经 `SegmentSendPolicy.isEligible` 见到
`.writing`（写入中或临时保护）或 `<name>.m4a.recovery`（待恢复）即排除；回执处理经 `ReceiptPolicy`
裁决、自动清理经 `SegmentAutoPurge.purge`（写入前复查两者，受保护返回 `.blocked`）。

两类保护要分清：
- **持久保护 `.recovery`**：`SegmentWriter.preserveForRecovery()` 在异常保留录音时先建立
  `<name>.m4a.recovery` 再解除 `.writing`。重启、清扫后仍有效，直到手动删除或恢复完成。
- **`.writing` 保护（磁盘上可跨进程存在，但通常只在恢复标记建不起来时成为唯一保护）**：恢复标记建不起来时保守保留
  `.writing`；它同样让发送/计数/自动清理全部排除，但录音库也不显示该文件（`SegmentStore` 排除
  `.writing`）。注意：`.writing` 是磁盘文件，进程被杀后仍存在；「暂时无法在列表中显示」这一提示只在
  停止结算且最严重问题为 `.markerReleaseFailed` 时给出，轮换期间该异常经旧的关键词映射仍可能显示
  「录音保存失败」标题（第五轮 P1-R4-01 未关闭，待改）。`AudioCaptureEngine.start()`
  调用 `SegmentWriter.sweepStaleMarkers(in:)`：音频不存在 → 删占位；有 `.json` → 只摘占位（尚未校验
  JSON 可解码/身份，属已知边界）；无 `.json` → **先尝试补建 `.recovery`（已存在或新建成功）再摘
  `.writing`，补建失败则保留 `.writing`**。因此不会再产生「无 JSON、无 `.writing`、无 `.recovery`」
  的三无文件。真正无任何标记、无 JSON 且闲置 >300 秒的历史强杀残留仍按原逻辑补发。
  注意：清扫只在 `AudioCaptureEngine.start()` 时运行；应用启动或仅打开录音库不清扫，所以只保留
  `.writing`（且无 JSON）的文件要到下一次开始录音且目录可写时才会补建 `.recovery` 并转为可见。

原因：切片长时间开着而不被修改（会议里大段静默时根本不写盘），旧规则「mtime 闲置
5 分钟以上当残留补发」会误判——把没有 `moov` 的活文件发出去，手机打开即失败，
收到落地回执后手表还会删原件，音频永久丢失。`sweepStaleMarkers` 只清无保护标记的残留，
不动 `.recovery`，补建恢复标记失败时也不动 `.writing`。

### 5.8 转写：先放大，再交给长音频引擎（v2.2.4，真机日志验证）

- **先放大再识别。** 2026-12-15 真机 10 分钟切片实测：整段平均 −58.8 dBFS、峰值 −18.6 dBFS，
  1 秒帧 RMS 中位 −66.2 dB、最响一秒 −38.2 dB，说话帧落在 −48 ~ −43 dB——比正常语音低
  25–30 dB。同一段 +32 dB 后 whisper-small 能转出通顺成段的中文，不放大直接送 on-device
  `SFSpeechRecognizer` 只得一句乱码。`Phone/Services/AudioNormalizer.swift` 按「高于噪声底
  8 dB 的块的中位 RMS」估语音电平，拉到 −20 dBFS（增益上限 +42 dB），>0.7 的样点软限幅，
  写成 16 kHz 单声道 WAV 临时文件。真机日志样例：
  `归一化 seg-…586.m4a 片长 600.0s 语音RMS -57.0dB 增益 +37.0dB 峰值 -18.6→-0.2dB 限幅 10032 帧`。
- **主引擎：iOS 26+ `SpeechAnalyzer` + `SpeechTranscriber`（端侧，长音频）。** 整段 600 秒
  直接 `analyzeSequence(from:)`，`attributeOptions: [.audioTimeRange]` 拿时间戳；
  一个 result 多句时 `ParagraphGrouper.splitSentences` 切开、按字数分摊时间，再走原来的
  `mergeUnfinished` + `group`。真机日志：`SpeechAnalyzer 返回 31 条结果` →
  `转写完成 … → 16 段 [speech-analyzer]`，覆盖 1.4s–386.8s（该文件 387s 后确实没人声，
  whisper 只听到一句「差不多了」+ 幻觉字幕）。旧引擎同一文件只有末尾一句乱码。
  语言模型资产没装时先 `AssetInventory.assetInstallationRequest` 下载；失败/不支持则回退。
- **兜底：`SFSpeechRecognizer` 分窗。** 旧引擎对长文件有约 1 分钟上限，所以按 ~50 秒切窗
  （`AudioNormalizer.cutPoints` 把刀口放在 ±1 秒内最安静的 20 ms 块），逐窗识别后时间戳加
  偏移再合并。仍优先 on-device，`-serverASR` 强制服务。
- **旧误报已删除（v2.3.0）**：「片长 > 60s 且最后一段结束 < 片长 × 0.8」启发式在「后半段没人
  说话」的长片上必然误报（386.8/600 就是一次），且对「中间有缺口」完全无感。v2.3.0 起删掉该
  告警，改由 `TranscriptAuditor` 按语音活动区间给出缺口清单与 `speechCoverage`；判定是否有
  缺失看 §5.12 的 `audit` 日志，不再看最后一句时间。

### 5.9 手机端链路健康 & 传输进度（v2.2.4）

- **`isWatchAppInstalled` 在真机上不可靠。** 2026-12-15 真机日志：手机 `激活完成
  state=2 reachable=false paired=true watchApp=false`，同一会话 05:10 起却连续收下 5 段
  600 秒音频。Xcode / devicectl 直装进手表的 App 会报 `watchApp=false`。所以
  `PhoneLink.health` 只在「`isWatchAppInstalled == false` **且** 从未收到过手表任何数据
  （`lastContactAt` 落盘持久化，或 Inbox 已有 `.m4a`）」时才给 `.watchAppMissing`；
  收到过就判 `.away`（「已配对 · 手表在后台」）。`LinkPill`、`LinkStatusCard` 同步改文案/勾。
- **传输进度只能由手表推。** `WCSession.transferFile` 的 `progress` 只在发送方
  （`WatchLink.activeTransfers` 保留返回句柄）；接收方落盘前没有 API 可查。手表每 0.5s
  读一次 `progress`，变化 ≥1% 或每 3s 心跳，把 `TransferStatus`（Shared/Transport/
  LinkProtocol.swift）写进 `updateApplicationContext` 的 `athos.transfer` key——与账本
  快照的 `athos.payload` **共用一个 context 字典**，不能互相覆盖。手机 `PhoneLink`
  读出后 `activeTransfer(at:)` 只看 15s 内的进度，`TimelineView` 每秒重判，手表没声了
  进度条自动收起。手机录音页 `TransferProgressCard`：`sending` 显示百分比进度条/字节，
  `queued` 显示「等待蓝牙通道」/「手表上还有 n 段等待传输」。
- 验证：卡片两种状态的布局用 `-fakeTransfer` / `-fakeQueued` 在手机模拟器截过图
  （数据手写，仅界面）；**手表真机上的进度回传尚未验证**（见 §6 未验证表）。

### 5.10 首页 = 按天时间线（v2.2.5，按参考稿重做）

- **结构**（`Phone/UI/PromiseHomeView.swift`）：浅蓝渐变底 → 大号日期（衬线数字）+ 星期 / 年月 /
  当天计数 → 一周小日历条（周一开头，可左右切周、可点某天，圆点 = 那天有录音或承诺）→
  24 小时录音活动柱（每小时一格，细胶囊柱；无活动的钟点只画 3pt 浅色底座）→ 当天录音 →
  当天承诺卡片 → 「还没结束」→ 版本号。
- **数据全部来自已有的两处**：录音列表与活动柱取 `AudioLibrary.items`（`startedAt/duration`）；
  承诺取 `store.ledger.commitments` 按 `createdAt` 归日。演示模式（`-seedDemo`）没有音频文件，
  由 `PromiseStore.demoRecordings` 手写 8 段与演示原话时间对齐的录音，仅用于截图评审。
- **纯计算在 `Shared/Domain/Timeline.swift`**：`weekDays(containing:calendar:)`、
  `hourlySeconds(spans:on:calendar:)`（跨整点按时钟边界切开、跨午夜只算当天、≤0 秒不计）、
  `commitments(on:from:calendar:)`（当天 + 正序）、`rangeLabel(from:to:calendar:)`
  （同一分钟写 `09:12`，否则 `09:20-09:45`）。`make promises` 有 11 项断言覆盖。
- **卡片**：顶部 `时间范围` 小字（首句开始 → 末句结束）+ 状态徽标（已完成 / 已放弃 / 改期 N /
  对方提的 / 提醒同步结果）；标题用 `store.title(for:)`；摘录取第一句与标题不同的原话，避免重复；
  meta 行是截止 + 给谁 + 原话数；展开后是原来的原话时间线（播放钮仍弹「演示数据只有文本」）；
  底部右下是描边按钮（待确认 →「确认承诺」+ 左侧「不是承诺」；进行中 →「标记完成」）。
  「标记完成」调的是已有 `store.complete`，与手表账本同一套回传规则。
- **默认只显示选中那一天**，因此「待确认 / 进行中但说在别的日子」的承诺收在今天的页面底部
  「还没结束」卡片里，点一条会把 `selected` 跳到它被说下的那天并展开，避免换版后丢可见性。
- **验收钩子（仅 DEBUG）**：`-seedDemo` 演示数据、`-scrollToEvents` 开场滚到承诺卡片、
  `-selectPreviousDay` 直接看前一天。模拟器截过：今天（4 段录音 / 3 条承诺）、前一天（3 段 / 3 条）、
  空态（无手表配对）、深色模式（卡片与文字可读）。真机未重新装包（锁屏）。

### 5.11 「时光」时间线 + 设置页 + 手表黑色 logo 界面（v2.2.6，参考稿 4 张图）

- **首页形态（`PromiseHomeView.swift`）**：顶部「时光」字标 + 右侧胶囊（齿轮 → 设置 sheet；⋯ 菜单 → 回到今天 /
  检查同步）→ 大号衬线日期 + 星期 / 年月 / 当天计数 + 「今天」胶囊 → 一周数字条（周一开头，可左右切周）→
  24 小时录音活动柱（峰值深、其余浅、空小时 3pt 底座）→ 「当日事件」（左侧蓝色竖条标题 + 「全部 ▾」状态筛选菜单 +
  「检查同步」按钮，点了 `library.reload()` 并激活 `PhoneLink`）。
- **事件行 = 左时间列 + 右卡片**：左列开始时刻（如 `09:00`）、结束时刻（不同分钟才有，如 `- 16:40`）、分类标签
  （工作蓝 / 学习紫 / 生活绿）；右卡片 = 图标方块 + 标题 + 原话摘录（第一句与标题不同的）+ 状态徽标
  （待确认 / 已完成 / 已放弃 / 已被取代 / 改期 N / 对方提的 / 提醒同步结果）+ chevron。点卡片才展开：
  Divider + 截止 / 给谁 / 原话数 + 原话时间线 + 操作按钮（确认承诺 + 不是承诺 / 标记完成）。
  分类由 `EventCategory.classify` 按关键词粗分（工作 → 学习 → 生活，命中词最多者胜，否则「其他」）。
- **首页不再有「今天的录音」列表**（录音页仍有完整列表）：录音只在活动柱与计数里出现；
  `当日事件` 只显示 `createdAt` 落在选中那天的承诺。
- **「还没结束」**（仅今天页）：跨天的待确认 / 进行中承诺，点一条会把 `filter` 复位为「全部」、跳到它被说下的那天并展开。
- **记忆范围**：`AppSettings.memoryRange`（默认「全天」；可选 08:00-18:00 / 09:00-21:00）通过
  `Timeline.withinMemoryRange` 过滤首页的事件、活动柱与计数。默认全天是为了不把晚上的话藏起来；
  范围设窄时首页空态会写明当前范围。设置里选好后立刻生效（`@ObservedObject`）。
- **设置页（`SettingsView.swift`，从首页齿轮打开，图3 布局）**：左上圆形 ✕、居中「设置」；品牌卡 = AthosMark 图标 +
  `Athos v2.2.6` 胶囊 + 「本机处理」盾牌；「转写」= 自定义分段（本机转写 / 系统转写，绑定
  `AppSettings.transcriptionMode`）+ 本地模型「Apple Speech」（点开说明弹窗）+ 自动转写开关；
  「时光与记忆」= 记忆范围菜单 + 长期记忆（`NavigationLink` → `LongTermMemoryView`，按记下月份倒序全部承诺）+
  确认后写入提醒事项开关。
- **每个设置都真实生效（不是装饰）**：
  - `transcriptionMode == .local`：先走 `SpeechAnalyzer`（iOS 26）；`.system` 跳过它，直接走
    `LocalTranscriber.windowed(forceSystem: true)`（`requiresOnDeviceRecognition = false`）。
  - `autoTranscribe == false`：`PhoneLink.accept` 落盘 + 回执后不入转写队列（日志「自动转写已关闭…留作待转写」）；
    手动「重新转写」(`force: true`) 不受影响；重新打开开关时 `PhoneLink.transcribePending()` 把「待转写」逐段补转。
  - `writeReminders == false`：`PromiseStore.confirm` 只改账本状态 + 回传手表，不调 `ReminderWriter`。
  - 记忆范围见上。默认值：本机转写、自动转写开、全天、确认后写提醒开。
- **手表主屏（`Sources/App/RootView.swift` 重写）**：纯黑底（去掉旧深灰/青/绿渐变）+ `AthosMark`（紫蓝 `#8FA3FA`
  圆头描边，112×58、线宽 9）。待机：「Tap to start recording」白字 15pt +「• Audio stays on your Watch」；
  录音中（`controller.isRunning`）：标记加两层紫蓝发光阴影 +「Recording...」+「• HH:MM:SS」+「Swipe up for sync」。
  轻点中央开始 / 停止；**上滑**（DragGesture 向上 ≥24pt）调用 `WatchLink.shared.syncPending()`。
  「没听到人声」两种情况仍说出来：录音中引擎 ≥4s 没开门时把上滑提示换成红字「没听到人声 · 靠近一点说」；
  停止后本次 ≥3s 且零片段时待机副标题换成红字「没听到人声 · 检查麦克风」。
  顶栏左侧保留两个入口（`checkmark.seal` → 承诺页、`waveform` → 录音页）与 7pt 版本号；**不再自绘时钟**
  （与 watchOS 状态栏时钟重叠，实测截图证实）；息屏/压腕（`-dimmed`）仍是纯黑 + 单个 6px 点（只在录音时），无文字。
  `SonicOrbView.swift` 文件仍在仓库里但不再被引用。
- **验收钩子（仅 DEBUG）**：手机 `-seedDemo`、`-scrollToEvents`、`-selectPreviousDay`、`-openSettings`；
  手表 `-recordingUI`（强制界面显示为录音中 00:05，只改显示不动控制器）、`-dimmed`。
  演示数据新增「我周六把体检预约一下」（生活 / 待确认）与「我明天把英语课笔记整理一下」（学习 / 进行中）
  以及对应两条 demo 录音，让当日事件有三种分类标签。
- 模拟器截图验证：手机首页（浅色 / 深色）、事件区下滚（5 条事件 + 还没结束 + 版本脚注）、设置页（浅色 / 深色）；
  手表待机 / 录音中 / 息屏单点。真机重装与截图见 §6。

### 5.12 完整转写审计、缺口补转、修订协议（v2.3.0，Codex 方案裁剪为 P0）

- **问题定性（Codex 架构分析）**：旧代码把「识别出文字 / 跑完 / 保存成功 / 手表收到修订」
  混为一谈。具体缺陷：`SpeechAnalyzer` 只要结果非空就判成功，分窗路径任一窗失败后整体
  仍报成功；`AudioLibrary` 重转写直接覆盖旧稿且 `saveRecords` 吞错误；`WatchLedger.hasProcessed`
  使同一片的修订永远被跳过；`PhoneLink` 重复投递先删旧文件再复制（中途失败两空）；UI 对已
  转写项不给重转入口。**「非空」不等于「完整」**是这次修复的主线。
- **语音活动与审计（新文件 `Shared/Domain/TranscriptAudit.swift`，纯逻辑无平台依赖）**：
  - `SpeechActivity.spans(samples:sampleRate:)`：20ms 块 RMS，门限 `max(-62, min(P10+8, P95-6))`
    dB，合并间隙 0.30s、最短 0.10s、前后 pad 0.20s。在 `AudioNormalizer` **放大前**的原始 PCM 上算
    （放大是线性的，活动区间不变，但限幅会削平峰值），随 `Report.activity` 带出。
  - `TranscriptAuditor.audit(audioDuration:activity:recognized:failedRanges:)`：识别区间按
    `[start, end]` 投影，各向外扩 0.35s 容差后从活动区间减去，得到缺口；缺口合并 0.50s、
    `minGapSeconds = 0.60`。识别失败的窗口（`failedRanges`，不是「无语音」）即使 RMS 没检出
    活动也算强制缺口。判定：`silent`（无活动且无文本、无失败窗）、`complete`（无缺口）、
    `partial`（有缺口，带 `gaps`）、`unverified`（无活动却出了文字，完整度无法核对）。
    `speechCoverage = 已识别∩活动 / 活动`（≤1）；活动为 0 时覆盖率记 0（不是 100%）。
  - `TranscriptSpans.cappedEdges(_:maxDuration:)`：单条识别区间跨度过长（SpeechAnalyzer 一条
    result 按字数比例分摊、可能跨几十秒）时只保留首尾各一半，中间交给审计；分窗路径改用
    `SFTranscriptionSegment` 逐词时间，不依赖这一截断。
  - `TranscriptMerge.merge(primary:supplement:)`：稳定排序；仅当时间重叠 ≥ 较短者 50% 且规范化
    文本相等或互相包含时去重（留较长者）；不同时间同文本保留；规范化 = 去空白与标点、小写。
    合法时长保持原值（下限统一 0.05s，不再把 0.05s 抬成 0.2s）。
- **两条转写路径都先审计再决定**（`Phone/Services/LocalTranscriber.swift`）：
  `SpeechAnalyzer` 与 `Windowed` 结果先 `audit`；不完整时按缺口调 `repairGaps`（每缺口前后扩
  1.5s，`cutPoints(window: 38, search: 2.0, minTail: 4)` 切窗，最多 18 窗，逐窗 `recognizeWindow`
  并把时间戳偏移回整片）→ `TranscriptMerge.merge`（补转结果为空不合并）→ 再审计。补不到则
  **返回部分稿**并在 `Outcome.audit` 标明缺口，不假装完整。
  - **本机模式不放宽到联网识别**：「本机转写」下 `windowed` 与 `repairGaps` 若端侧不支持该语种
    就明确失败/放弃补转，不再构造 `requiresOnDeviceRecognition = false` 的请求；只有用户选了
    「系统转写」或调试参数 `-serverASR` 才允许服务端。`-serverASR` 在选择主引擎前就生效
    （跳过 SpeechAnalyzer）。
  - 分窗失败（不是 noSpeech）的窗口记录为 `failedRanges` 参与审计；`WindowedOutcome` 携带逐
    词 `spans` 与 `failedRanges`。纯静默在 SpeechAnalyzer 路径也走「没有返回结果」→ 分窗 →
    报没识别出文字，两条路径一致。
- **持久化与降级保护（`Phone/Data/AudioLibrary.swift` + `Shared/Domain/TranscriptPolicies.swift`）**：
  - `TranscriptRecord` 新增可选字段 `revision / complete`（三态：true 完整 / false 有缺口 /
    nil 未核对）`/ gaps`。旧 JSON 解码为 nil → 列表状态为「已转写」但详情只叫「转写内容 · 旧版未核对」
    **不自动重转历史记录**。
  - `Status` 新增 `.partial`（「部分转写」，橙色）。
  - `markTranscribed` 返回 `SaveOutcome(.saved/.kept/.failed)`；`saveRecords()` 先写盘，失败则回滚
    内存、把失败原因记进 `failures`（第一次保存失败显示为可重试的「转写失败」）并返回 `.failed`；
    **先落盘成功再回传手表**。
  - `TranscriptStoreState` / `TranscriptStorePolicy`：`transcripts.json` 存在但读不出或整表+逐条
    都解不出 → 状态 `unreadable`，**拒绝覆盖原文件**（保存失败并记日志）；逐条救回一部分 →
    `recovered`，首次覆盖前先把原文件复制到 `transcripts.recovery-backup-<时间戳>.json`（时间戳不删旧备份），备份失败也拒绝写。
    `loadRecords` 整表解码失败时用 `LossyRecord` 逐条救回，避免一条坏记录清空全部历史。
  - 降级保护抽成纯逻辑 `TranscriptDowngradePolicy.shouldKeep(old:new:)`：旧稿 `complete == nil`
    **按未审计处理**（不再当成完整稿，旧版 15 字残稿不会挡住补回的 1500 字新稿）；旧稿有字新稿
    0 字、旧稿 ≥20 字且新稿不足一半、旧稿明确完整而新稿不完整、缺口更大且字数没变多 → 保留旧稿。
- **链路健壮性（`Phone/Services/PhoneLink.swift`）**：
  - `inFlight` 集合防重复排队且 **对 `force` 同样生效**；`accept` 用「内存集合 ∪ 已落盘转写记录」
    判断是否已转写（冷启动后重复投递不会自动重转）；手动重转/调试重放 `sendReceipt: false`，
    不再给手表重发删除授权。
  - `isUsableAudio(url, expectedBytes:expectedDuration:)`：存在、非空、字节数与期望一致、
    `AVAudioFile` 可读、帧数 > 0；给了时长时允许 `max(1.5s, 10%)` 误差。字典/文件两条通道统一
    先写同目录 `.part-*`、校验后再 `rename(2)` **原子换名**（同目录互斥锁串行），不存在
    「先删旧文件再移入」的窗口；改了字典通道/文件通道的安装逻辑，旧的 `handle(file:)` 已删。
  - 转写 `await` 返回后先检查录音文件与条目仍在（期间被用户删除则丢弃结果，不写记录不回传）。
  - 不再把全文逐句写进 `link.log`（隐私与体积），只记句数/覆盖率/缺口。
- **手表修订协议（`Shared/Transport/LinkProtocol.swift` + `Sources/Link/WatchLedger.swift`）**：
  `TranscriptEnvelope` 新增可选 `revision / complete / gaps`（Codable 向后兼容，旧 JSON 可解码）。
  版本门控抽成纯逻辑 `TranscriptRevisionGate.decide(incoming:recorded:processed:)`：带版本号且
  `revision ≤ recorded` → 跳过；**旧协议（无 revision）按 legacy 处理，不占用第 1 版**（账本已处理
  过则跳过，手机升级后发的 rev1 可作修订进入）；已应用新版本后收到旧协议消息 → 跳过。
  `WatchLedger` 把账本与 `appliedRevisions` 写进**同一个 `ledger.json`**（`StoredLedger{snapshot, appliedRevisions, formatVersion}`，一次原子写盘，失败整体回滚内存且不推送；旧纯 `LedgerSnapshot` 仍能解码并在启动时迁移、旧 `transcriptRevisions.json` 隔离为 `.stale-*`）。正常加载只保留账本里确实有该段原话的版本号。修订片段按 chunk 拆句、**时间重叠 ≥50% 且规范化文本完全相等**才跳过（文本包含不再当重复，避免吞掉新增否定词/限定条件）；新旧两侧都按字数分摊句内时间，`CommitmentLedger` 拆出的派生子句也按字数分摊区间（旧账本读盘时归一化）。承诺侧（`CommitmentMerger`）改期只能改「该原话说出时已存在」的承诺（`createdAt ≤ recordedAt+0.5s`），目标在这句话之后被更新过就跳过；确认语句同理只认当时已存在的待确认项；`Commitment.apply` 的 `updatedAt = max(旧值, 时间)` 只前进不回退；不重复事项名的改期找不到目标时忽略而非新建。
- **UI（`Phone/UI/AudioLibraryView.swift`）**：sheet 改为按 id 从 `library.items` 取最新；
  `SyncStatusCard` 加「部分转写」计数与保存异常提示；详情页标题只在 `complete == true` 时叫「完整转写」（部分/未核对/旧记录分别叫「部分转写」「转写内容」等）
  「部分转写」显示橙色说明与缺口时间列表（`gaps` 为空时写「完整度未能核对」），**所有状态都显示
  重新转写按钮**（已转写/部分为「重新转写整段」，待转写/失败为「重新转写」）。
- **第一轮 Codex 审查与整改**：review 结论「需整改」（3 阻断 / 7 高 / 6 中 / 3 低）。已按证据整改
  并补纯逻辑用例（99 → 123 项）：B01 加载失败不覆盖历史；B02 账本先于版本号落盘、账本未恢复时忽略
  版本文件；B03 旧 `complete == nil` 按未审计处理；H01 失败窗口参与审计；H02 逐词时间 +
  `cappedEdges`；H03 本机模式强制端侧；H04 legacy 不占第 1 版；H05 时间+文本去重；H06 历史改期
  不碰更晚的承诺/不回退；H07 原子换名 + 字节/时长校验 + 重转不发删除授权；M01 保存失败可重试；
  M02 在途任务不重复排队（现为 activeTasks 令牌）+ 落盘记录判重；M03 删除后丢弃结果；M04 0.05s 下限统一 + 空补转不
  合并；M05 `-serverASR` 前置（Release 不再生效，仅 DEBUG）；M06 活动为空但出字 → `unverified`、覆盖率 0；L01 删 `handle(file:)`；
  L02 文档修正；L03 测试收紧（正弦边界 ±0.05s、同开始时间稳定排序、H06 用例）。
  **未采纳/未做**：P1/P2 全部保持裁剪；`TranscriptEnvelope` 文本超 65KB 防护、会话清单等仍未做。
- **裁剪范围**：Codex 方案中的 P1/P2 未做（完整稿 `TranscriptDocument` 分片版本文件与 overlay
  历史、`TranscriptReceipt` 确认与分包、`PromiseStore.apply` 版本防回退、手表修订全量重放、
  会话清单/跨片边界补转、采集丢帧上报、`TranscriptEnvelope` 文本超 65KB 防护）。
- **第二轮 Codex 审查与整改**：结论仍为「需整改」（上轮 19 项中 10 项解决、9 项部分解决；新发现 N01–N10）。本轮整改：
  N01 手表账本读不出且备份失败 → `ledgerWritable=false` 拒绝一切写入；`ingest`/`commit` 写盘失败回滚内存（`snapshot` 恢复）且不推送；`apply/confirm/dismiss/complete` 统一走 `commit`。
  N02 账本未恢复时把旧 `transcriptRevisions.json` 改名隔离为 `.stale-<ts>.json`，隔离失败禁止写账本；正常加载时只保留账本里确实有原话的段的版本号（`ledger.hasProcessed`），旧版本不会挡住缺失段重进。
  N03 SpeechAnalyzer 审计区间改为在**原始 result 层**先 `cappedEdges` 再拆句（`AnalyzerOutput { sentences, auditSpans }`）。
  N04 无活动出字且有失败窗 → `.partial` 并保留缺口；`AudioLibrary` 把「新稿 complete==nil（revision 存在）」也归为 `.partial`，UI 标题动态（只有 `.transcribed` 才叫「完整转写」，其余叫「转写内容」），有旧稿时的最近失败原因在详情里提示，旧记录显示「旧版记录 · 引擎」而非第 1 版。
  N05 确认语句只确认 `createdAt/updatedAt ≤ recordedAt+0.5s` 的待确认事项，历史「好」不激活未来事项。
  N06 手表修订去重两侧统一按句拆开、按字数分摊时间（`sentenceUnits`），文本包含去重还要求长度比 ≥60%，避免吞掉新增否定词/限定条件的句子。
  N07 `accept` 每个分支（含 inFlight/已转写提前返回）与 `sendLanded` 前都重新校验目标文件（`targetStillUsable`）；`isUsableAudio` 校验字节/时长；手表收到落地回执时核对本地原件字节数，不符则保留原件。
  N08 `WatchLedger.ingest` 返回 Bool（写盘成功才 true），`WatchLink.handle` 返回 Bool 并把 `ok` 回给手机；手机 `send` 收到 `ok:false` 改走 `transferUserInfo`。
  N09 注入触发块整体包进 `#if DEBUG`；Release 模拟器构建 `BUILD SUCCEEDED`，产物二进制 `strings` 无「我周五前把报价发给小李」、`nm` 无 `injectKnownLines` 符号（详见 §6）。
  N10 部分：删除音频后转写异常也检查文件身份（`AudioIdentity` 大小+修改时间）与条目仍在，任务跨删除后丢弃；转写记录备份改为带时间戳、不删旧备份；`delete` 保存失败记日志。
- **第三轮 Codex 最终复核（2026-12-15，结论：需整改，P0 暂不可交付）**：N01/N03/N09 判定已解决，N02/N04–N08/N10 仍为部分解决；新列 R01（阻断：失效版本号过滤后未写回磁盘，二次重启后旧版本复活并跳过缺失段修订）、R02（高：账本派生子句继承整段时间参与去重）、R03（高：文本包含去重仍吞掉新增否定词/限定条件，含"参加会议/我不参加会议"比例成立反例）、R04（高：删除后同 ID 重投被 `transcribed`/`inFlight` 残留跳过，既不转写也不刷新列表）、R05（高：即时发送失败异步重排队未复检、零字节回执可绕过手表字节核对、安装锁仅护 rename）、R06（高：有文字但无有效时间戳的 result 被当静默判完整，空文本有效区间被计入覆盖），以及 R07–R14（中低：旧稿仍显示"完整转写"、0.5s 容差内 updatedAt 可小幅回退、删除保存失败残留、失败记录写盘用 try?、文件身份仅大小+修改时间、账本快照不含 decisions、备份同秒覆盖、HANDOFF 仍自相矛盾）与 `-serverASR` 调试开关未置于 `#if DEBUG`。本轮为三轮上限内的最终审查（历史结论）；随后经用户同意已按 R01–R14 做第四轮整改（见下）。
- **第四轮整改（针对第三轮 R01–R14 与调试开关，2026-12-15）**：
  - R01 账本与版本号同文件原子提交（`StoredLedger`），旧格式迁移/旧版本文件隔离，加载过滤后的版本表随新账本一起落盘，不再有二次重启复活；`persist()` 失败同时回滚账本、版本号与 `updatedAt`，不推送。
  - R02/R03：`CommitmentLedger` 派生子句按字数分摊时间（旧账本读盘归一化 `normalizedDerivedClauses`）；`WatchLedger` 只对规范化文本完全相同且时间重叠 ≥50% 的句子跳过；`TranscriptMerge` 包含去重要求长度比 ≥60% 且保留更长的修订文本。
  - R04：`PhoneLink` 用 `activeTasks[id] = (token, AudioIdentity)` 管生命周期；同一文件重复投递才跳过，同 ID 新文件/删除重投作废旧令牌并重新排队；删除时 `didDeleteAudio` 清在途状态；已转写改查落盘记录，`transcribeAndReply` 令牌+身份双校验。
  - R05：`sendLanded` 用实际核验过的正字节数，回执排队兜底前再次校验目标；手表要求 `receipt.bytes > 0 && size == receipt.bytes` 才删除，sidecar 0 字节回退实际大小；`AudioIdentity` 增加内容摘要（大小+修改时间+FNV 摘要）。
  - R06：`TranscriptAuditor.audit` 新增 `hasRecognizedText`；有文字无有效时间判「未核对」、空文字的时间区间不计覆盖；SpeechAnalyzer 只为非空文本且有效区间的 result 建审计区间。
  - R07–R14：详情标题按 `complete == true` 才叫「完整转写」（旧记录「转写内容 · 旧版未核对」）；`Commitment.apply` 时间单调；删除墓碑 `transcripts-pending-delete.json` 防删除保存失败后旧记录复活；`saveFailures`/`savePendingDeletes` 失败写 `lastSaveError` 并在同步卡片持续提示；账本备份加 UUID 后缀；`-serverASR` 收进 DEBUG 辅助 `forceServerRequested`（Release 恒 false）。
  - 回归（第四轮时点）：`make promises` 137 项全过（新增 9 项：有文字无区间→unverified、有文字无区间+失败窗→partial、空文字区间不覆盖、空文字活动→partial、派生子句分摊、旧账本归一化、容差内 updatedAt 不回退、否定词新稿保留）。双端 Debug + 手机/手表 Release 构建均 `BUILD SUCCEEDED`（Release 产物无注入字符串/符号）。
- **第五轮整改（针对第四轮 F01–F06 / R02–R06 / R09–R10 / R14，2026-12-15）**：
  - F01：`AudioLibrary` 增加独立于正文的 `transcripts-max-revisions.json`（历史最高版本号），删除录音不删版本下限；同 ID 重投从历史最高+1 继续递增，不再归零被手表跳过。
  - F02：`markTranscribed` 成功后清除并持久化该 ID 删除墓碑、保存版本号；失败回滚墓碑/版本；`delete` 先删音频（失败不删记录），墓碑写盘失败记 `lastSaveError`；重启加载按墓碑过滤。
  - F03/R05：`LandedReceipt` 增可选 `digest`；手机回执带 `TranscriptFingerprint` FNV 摘要，手表核对本地原件摘要与正字节后才自动删除；`accept` 用记录里的 `sourceDigest` 判断同 ID 不同内容必须重转；`supersedesOldTask` 立即移除旧令牌。
  - F04/R06：`TranscriptAudit` 在「有文字但零有效识别区间」时直接判 `.partial`（不因短缺口阈值过滤成 complete）；分窗逐 segment 与 `spans(of:)` 只收非空文字且时间有限/时长>0 的区间。
  - F05：旧格式迁移遇到旧版本文件存在但读不出/解不开 → 只读保护，不迁移不隔离。
  - F06/R03：`TranscriptMerge.normalized` 保留 `.-+%` 语义符号；`TranscriptMerge.merge` 只对规范化文本完全相同的句子去重，包含但文本不同两条都保留（不再猜哪句更完整）。
  - R02：子句时间按原文真实字符位置分摊（连接词/标点时间不丢失），旧账本重复同文子句按出现顺序匹配。
  - R14：HANDOFF 同步更新（旧 `inFlight` 描述、`-serverASR` 仅 DEBUG、备份秒级时间戳说明）。
  - 回归：`make promises` 141 项全过（新增反向否定保留、短活动零覆盖 partial、数字语义规范化、连接词时间分摊 4 项）；手机/手表 Debug 与 Release 均 `BUILD SUCCEEDED`。
- **第五轮 Codex 复核（2026-12-15，结论：需整改，P0 暂不可交付）**：R03、F05、F06 已解决；R02 基本解决（测试不足）；R04/R05/R06/R09/R10/R14 与 F01–F04 部分解决。新发现：G01 阻断（旧版正文 rev3 无版本下限文件，升级后直接删除重投仍从 rev1 开始；`saveRevisionFloors` 失败被忽略）、G02 高（两个接收入口只按大小/时长判断，同 ID 同大小不同内容 B 不安装；无摘要旧回执仍可删原件）、G03 高（替换后的新音频仍被同 ID 旧稿的防降级策略压制）、G04 高（聚句兜底 0.05s 时间经 `spans(of:)` 回退重新进入审计覆盖）、G05 高（正文/墓碑/版本号分文件保存，墓碑清除失败会隐藏新稿）、G06 中（回执重试不复核摘要、手表 purge 失败仍回 true、失败记录读取失败静默按空表）。之后已做第六轮整改（见下）。
- **第六轮整改（针对第五轮 G01–G06，2026-12-15/16）**：
  - G01/G05：`AudioLibrary` 加载正文后把最高 revision 并入版本下限并落盘；删除前先落版本下限再写墓碑（任一写失败取消删除）；`markTranscribed` 顺序为清墓碑→写版本下限→写正文，逐步失败回滚返回 `.failed`；版本表/失败记录存在但读不出时进入只读保护。
  - G02：`SegmentDescriptor` 增可选 `digest`，手表 readInfo 填内容指纹；手机两个接收入口（字典/文件）仅在目标可用且摘要一致时跳过安装，不同内容必须安装新文件；手表回执必须带摘要且与本地摘要一致才删原件。
  - G03：防降级仅在同 `sourceDigest` 时生效；无 `sourceDigest` 的旧记录在已转写判重时按未确认处理，重新转写。
  - G04：删除 `LocalTranscriber` 中 `spans(of:)` 回退，主转写/补转/最终审计只使用原始 segment/result 区间（空即空，由 `hasRecognizedText` 判部分/未核对）。
  - G06：`sendFallback` 重发前复核目标摘要与回执一致；手表 `purge` 失败返回 false；`failures.json` 读取失败只读保护。
  - 验证：`make promises` 141 项全过；手机/手表 Debug 构建均 `BUILD SUCCEEDED`。Release 复核见下。
- **第六轮 Codex 复核（2026-12-16，结论：需整改，P0 不放行）**：G04、G06 通过；G01 部分通过（迁移先过滤墓碑/覆盖记录后算版本下限，特殊历史可能漏最高版本）；G02/G03/G05 部分通过，新列 P0：H01 两通道安装前未核对来件摘要（可覆盖已有音频）；H02 同 ID 换源后旧稿仍按 ID 展示/判状态（应绑定 sourceDigest，摘要不符旧稿隔离、新音频进待转写）；H03 墓碑文件读取失败被当空集合（应只读保护）；H04 清墓碑早于新正文提交，中断重启旧稿可能复活（需可恢复提交状态/统一原子存储）；P1 H05–H07（回滚结果未全处理、只读错误提示被清、迁移版本遗漏）；P2 H08 未调用的 `spans(of:)` 待删。**第七轮整改未做**，当前代码/141 项测试未变，H01–H08 为已知未关闭项。
- **验证边界**：本机仅能跑纯逻辑测试（`make promises` 141 项全过）与双端编译（含 Release 手机与手表构建）；模拟器
  `SFSpeechRecognizer` 必失败，真机当前不可用（锁屏/未装 2.3.0），因此 **SpeechAnalyzer 与分窗
  两条路径下缺口补转的实际执行、手表修订回放、UI 缺口卡片/重转点击、真实音频上的门限误报漏报
  均未在设备上跑过**。

---

### 5.13 手表端交互重构（v2.4.0，Codex 设计 → WorkBuddy 实现）

- **设计来源**：`docs/design/watch-v2.4.0-interaction-design.md`（Codex `consult.sh design` 输出，2026-12-16）。产品定义：抬腕记录，低头确认，偶尔回顾；首页只保留 AthosMark、一个明确的开始/停止按钮、三个可发现入口（答应了什么 / 本周复盘 / 同步与录音）。
- **导航与状态**：`LiveWatchRoot` 持有唯一 `RecordingController` 与 `WatchRouter`（`[WatchRoute]`），子页面不再各自创建控制器；录音期间子页顶部显示 `RecordingBanner`，点击回首页。`RootView` 的状态全部由 `RecordingController` 派生（`WatchPresentation.recordingState`），只保留本轮临时 UI 状态（启动中 / 本轮是否听到人声 / 停止后 3 秒反馈 / 本轮是否出错）。
- **界面清单**：
  - 首页 `HomeContent`：AthosMark 48–58pt；待机紫蓝 + 「开始录音」；启动中禁用；监听中青色 + 计时 + 首次「听到人声时记录」/ ≥4s 无人声「还没听到人声 靠近一点说」；录音中绿色轻微明暗（尊重减少动态效果）+ 计时；停止后「录音已保存 本次 mm:ss」3 秒或「没有录到人声」；入口行「答应了什么（数量徽标）」/「本周复盘」/「同步与录音（待发送 N 段）」。整屏点击、上滑手势、顶栏图标与 7pt 版本号全部移除；首屏不再出现版本号。
  - AOD `DimmedRecordingContent`：录音中/监听中显示低亮度圆点 + 文字 + 分钟级时长（不到 1 分钟 / N 分钟 / H 小时 M 分钟）；待机只留低亮度标记；无秒级跳动、无动画、无私人内容。
  - 答应了什么 `PromisesView`：分组「待确认」（本人待确认）/「等我回应」（对方提出）/「接下来」；卡片标题区点击进详情，操作按钮常显（确认 / 不是 / 完成，均 ≥44pt）；否定使用 `confirmationDialog` 二次确认；操作经 `PromiseActionContext`/`PromiseActionEngine` 校验最新状态与主体后落盘，`WatchLedger.perform(context)` 返回 `PromiseActionResult`（`performed`/`alreadyHandled`/`readOnly`/`saveFailed`），仅 `performed` 算成功，失败提示「更改未保存，请重试。」；只读时显示 `lock` 提示并禁用操作；空态按「无历史 / 待发送 / 等待转写 / 已收到部分转写 / 收到但未发现承诺 / 手机不可达 / 全部处理完」区分，不再用本地录音数推断「从未录音」。
  - 承诺详情：状态、标题、截止时间、改期次数、关联原话（只读现有账本，不生成摘要），底部操作随分组变化。
  - 本周复盘：直接调用 `WeeklyReview.compute`（上海时区、周一起算），只展示新增承诺、其中没定时间、本周更新中改期、本周完成的有截止时间承诺、待确认数量，无完成率/评分/打卡。
  - 同步与录音：连接状态（手机已连接 / 手机暂不可达 / 正在准备同步）、待发送 N 段或「暂无待发送录音」、最近回执事件（已接收 / 核验失败 / 清理失败）、最近转写事件（部分 / 完整 / 已收到 / 转写未保存）、「立即同步」按钮（结果只说「已提交 N 段，等待手机接收」或「已检查，暂无新的待发送录音」）、「手表上的录音」入口与 `Athos v2.4.0`。
  - 手表上的录音 + 录音详情：列表为排障入口（今天/昨天/日期 + 时长或「文件损坏」，超过展示上限说明只显示最近 N 段）；详情显示时间/时长/大小、试听（录音中禁用并提示「停止录音后可试听」）、损坏不可试听、删除必须二次确认；删除失败显示「录音未删除，请重试。」；试听失败提示；离开详情、开始录音或原件被回执清理时停止播放。
- **最小接口扩展（不改协议/账本格式）**：`WatchLedger` 新增只读 `isReadOnly` / `allCommitments` / `hasAnyUtterance` / `commitment(id:)` / `utteranceTexts(for:)`；动作入口为 `perform(_ context: PromiseActionContext) -> PromiseActionResult`（`confirm/complete/dismiss` 旧 `Bool` 方法已移除），新增内存态 `lastTranscriptAccepted` / `lastTranscriptFailureAt`（仅成功落盘后写入）；`WatchLink` 新增 `lastReceipt`（仅展示用，删除授权仍在原回执核验分支）；`SegmentStore.delete` 经 `SegmentFileDeletion` 返回 `SegmentDeletionOutcome`（`succeeded`），`SegmentPlayer.toggle` 返回是否成功。`LinkProtocol` 未改。
- **删除**：`Sources/UI/SonicOrbView.swift`（无引用）。
- **版本**：`AppVersion.current` 与 `project.yml` `MARKETING_VERSION` = `2.4.0`，`CURRENT_PROJECT_VERSION` = `2`。
- **DEBUG 场景**：`-uiScenario <name>` 共 38 个场景（idle、firstRun、listening、noSpeech、recording、recordingLong、recordingDayPlus、interrupted、saved、noSegments、promises、promisesEmpty、promisesHistoryPending、promiseDetail、promiseDetailRecording、promiseDetailHandled、ledgerReadOnly、longEnglish、crossDay、largeText、overflowCombo、review、reviewEmpty、sync、syncOffline、syncPending3、syncNotActivated、partialTranscript、fullTranscript、microphoneDenied、saveFailed、damagedSegment、library、libraryMany、segmentDetail、segmentDetailRecording、segmentDetailWriting、longText），可叠加 `-dimmed`（在场景分发前统一处理）。滚动截图定位参数 `-uiScrollBottom`、`-uiScrollCardCenter <rowID>`、`-uiScrollRail <n>`（`railPreview` 专用 `ScrollView` 复制外层，共用 `PromiseCardRow` 与容器样式，不改正式页）仅用于预览页滚动，不是额外场景。旧参数 `-recordingUI`（映射 recording）、`-dimmed`、`-openPromises`、`-openSegments`、`-linkProbe` 保持可用。`AthosWatchApp.init` 在任何真实服务初始化前判定演示模式：演示场景只走内存数据，不触碰真实账本（load/迁移/备份/隔离）、蓝牙链路或真实文件，`-linkProbe` 与演示模式互斥；Release 构建不包含场景与调试启动参数（已验证产物字符串 `uiScenario`/`PreviewScenarioRoot`/`WatchPreviewData`/`simulateWriteFailure*`/`simulateRecoveryMarkerFailure`/`simulateSidecarFailure`/`simulateMarkerRemovalFailure`/`simulateUnreadableAudio`/`uiScrollBottom`/`uiScrollRail`/`uiScrollCardCenter`/`runSyntheticPass`/`onSyntheticFinished`/`linkProbe` 计数为 0；`SegmentWriterFault` 类型与判断分支仍在通用源码，Release 的启动参数入口恒为 `.none`）。
- **第一轮验收整改（v2.4.0）**：Codex 第一轮报告存档 `docs/design/watch-v2.4.0-review-round1.md`（需整改）。已整改 P0-01、P1-01～P1-09、P2-01～P2-05，记录见 `docs/design/watch-v2.4.0-implementation.md` §7：写入中切片隐藏并禁删（`SegmentFilePolicy`）、承诺操作按最新状态经 `PromiseActionEngine` 校验、`SegmentWriter.writeFailed` 经 `StopResult/onError` 传到首页、播放器持有会话才释放、导航容器层统一 AOD、详情页统一 `RecordingPage`、`SyncFeedbackPolicy`/`PromisesEmptyStatePolicy`、DEBUG 启动隔离、待机 AOD 场景修正。新增 `make watchcheck`（72 项纯逻辑/隔离交互回归）。
- **第二轮验收整改（v2.4.0，Round 3 复验前）**：Codex 第二轮报告存档 `docs/design/watch-v2.4.0-review-round2.md`（需整改：P0-R2-01、P0-01 复开、P1-R2-01～04 + 一般问题）。整改：`SegmentWriter` 先建并校验 `.writing` 再建音频文件；`close() -> SegmentCloseOutcome` 区分首次失败/部分写入后失败/收尾失败/属性读取失败，成功写入过的原件**一律保留且不写 sidecar**（准确语义见第三轮：由 `.recovery` 标记隔离，见下一条）；`AudioCaptureEngine` 会话 token 隔离 + `stop()` 在写盘队列同步结算整轮 `StopResult(segments:issue:)`；`tapInstalled` 跟踪与 `SonicGate.resetForResume()` 保留切片进度；`PromiseAnchor`/`PromiseActionContext` 校验用户发起时的状态与主体；`TranscriptNoticePolicy` 仅去重重复的部分转写提示；`SegmentFileDeletion` 统一删除保护与 `WatchLink.purge` 写入标记复查；`SyncHintPolicy` 按连接状态派生；AOD 不再清空错误。
- **第三轮验收整改（v2.4.0，Round 4 复验前）**：Codex 第三轮报告存档 `docs/design/watch-v2.4.0-review-round3.md`（需整改：P0-R3-01、P1-R3-01～03 + 证据缺口）。整改：① 异常保留录音持久化隔离——`SegmentWriter.preserveForRecovery()` **先建 `<音频>.recovery` 再解除 `.writing`**（恢复标记建不起来则保守保留 `.writing`），`SegmentFilePolicy.isRecoverable`、`SegmentSendPolicy`（`isEligible`/`canAutoPurge`/`shouldOfferLegacyResidue`），`WatchLink` 的 `readInfo`/`syncPending`/`recount` 排除待恢复文件、`purge()` 删除前复查写入+恢复并清理恢复标记，无保护标记的历史强杀残留仍按 300 秒补发，手动删除经确认并清理 `.recovery`；② 会话身份 `SessionTokenSequence`（`lastIssued` 永不复位、只清 `current`），`AudioCaptureEngine` token 每轮必不同、tap 与合成路径捕获不可变 token、`captureLock` 保护 `captureToken`；③ `close()` 完整成功判定：`isReadableAudio()`、`writeSidecar()->Bool`、`removeWritingMarker()->Bool`，新增 `metadataWriteFailed`/`markerReleaseFailed` 分类与文案及四类 DEBUG 故障注入参数；④ `RecordingController` 以 `transientMessage` 分离过程提示，`SessionFeedbackPolicy.finalMessage` 让整轮保存问题在停止时覆盖中断/创建失败提示；⑤ `DeleteConfirmationFlow`/`DetailReturnInteraction` 隔离交互模型与真实文件删除确认回归；⑥ 双尺寸 `overflowCombo` 滚动截图（顶部/中段/底部 6 张）。`make watchcheck` 151 项、`make segmentcheck` 55 项全过。
- **第四轮验收整改（v2.4.0，Round 5 复验前）**：Codex 第四轮报告存档 `docs/design/watch-v2.4.0-review-round4.md`（需整改：P0-R4-01、P1-R4-01、P1-R4-02、P1-R3-01 线程风险登记、证据缺口场景 3/6/7/8/10/11/12/13、文档修正）。整改：① `sweepStaleMarkers` 保守清扫——无 JSON 先补建 `.recovery` 成功才摘 `.writing`，补建失败保留 `.writing`，不再产生三无文件（见 §5.7）；② `SegmentSaveIssuePolicy.title(_:producedCount:)` 结构化标题、`markerReleaseFailed` 新文案「录音已写入，但暂时无法在列表中显示。」、`RecordingController.errorTitle` 传递且 `RootView` 优先使用；`isReadableAudio()` 实际读 PCM 帧；③ `SegmentSaveIssue.severity` 与 `SegmentSessionSettlement` 多维统计（`failureCount`/`hasContentLoss`/`hasRecoverableOriginal`/`hasMetadataIssue`/`hasInvisibleSavedAudio`）、`recordFailure` 返回是否升级、`apply` 仅在升级时即时提示；④ `ReceiptPolicy`/`ReceiptVerdict` 与 `SegmentAutoPurge`/`AutoPurgeOutcome` 被 `WatchLink.handle`/`purge` 实际调用；⑤ `DetailReturnInteraction.returnToRoot(router:)` 改 `@MainActor` 并调用真实 `WatchRouter.popToRoot()`，`SegmentDetailContent` 正式页改用 `DeleteConfirmationFlow`；⑥ 新增 `Tests/engine`（`make enginecheck`）用真实 `AudioCaptureEngine` + `writerQueue` 回归场景 5–8；⑦ 新增 4 张双尺寸最大字号滚动截图（`overflowCombo-titleEnd.png`、`overflowCombo-dateCenter.png` 及 46mm 同款）。`make watchcheck` 170 项、`make segmentcheck` 73 项、`make enginecheck` 14 项、`make promises` 141 项、`make gate` 全过；截图共 108 张。
- **第五轮复验（2026-12-17，未整改完）**：报告存档 `docs/design/watch-v2.4.0-review-round5.md`，结论 **需整改（REJECTED）**。P0-R4-01 原故障路径源码整改获认可（另有故障注入区分能力、JSON 存在性校验两项边界建议）；P1-R4-01 部分解决——切片轮换期间即时错误仍经 `onError(String)` → `setTransientError` 清空 `errorTitle` → `RootView` 关键词回退，停止前仍可能出现「录音保存失败 / 录音已写入…」矛盾；P1-R4-02 部分解决——`StopResult` 未带整轮统计快照，元数据失败+完全写入失败、不可见+完全写入失败等组合的最终正文仍丢失已保留原作信息；P1-R3-01 保持登记。证据缺口：旧写盘闭包未实际执行、正式停止控制仍由隔离模型模拟、最大字号正式 `List` 连续滚动未验证。正式发布仍需 P0/P1 清零 + 真机剧本 1–4；当前真机 0/4。未提交、未推送、未发布。

### 5.14 品牌标记重设计：静山映影（2026-12-17，Codex 设计 → WorkBuddy 实现）

- **设计来源**：`docs/design/athos-logo-redesign-v1.md`（Codex 三方向评分：静山映影 4.65 选定，归序 / 同行各 3.75）；规范摘要 `docs/brand/athos-reflection/specification.md`。旧 AO 字母 monogram 全面替换。
- **几何**：`Shared/UI/AthosMarkGeometry.swift` 是线形与实心路径唯一来源；线形为两条独立开放路径（上方非对称山脊 + 下方更短更浅的倒影），100×100 网格、视口 `y 20..80`，`scale = min(w/100, h/60)`。`Shared/UI/AthosMark.swift` 改为直接使用该几何。实心路径已做光学校正（横向 ×0.80、纵向 ×1.25）。坐标以设计网格指令保存一次，`CGPath` 与 SVG `d`（`svgPathData`）同源生成，`make-icon.swift` 不维护第二套坐标（审查 R01）。
- **产品内**：`AthosMarkView` 新增 `glow: Bool = false`；首页待机 58/50pt 品牌色 3.0/2.8pt 带 18% 同色单层光晕，活跃 38pt 2.2pt 状态色、仅录音中呼吸（1.00↔0.86，单程 1.6s，减少动态效果时固定 1.0）；AOD 非活跃 40pt 品牌色 35% 2.2pt 无光晕，活跃仍不显示 Logo；手机设置页品牌卡 28×16pt 白色 1.8pt。`AthosTheme.brand` 未改。
- **图标**：`tools/make-icon.swift` 重写为编译共享几何 + CoreGraphics sRGB 精确渐变；`make icon` 输出 `docs/brand/athos-reflection/` 全部预览/SVG/评审板，并写 `Phone/.../AppIcon-1024[-dark|-tinted].png` 与 `Sources/.../AppIcon-1024.png`（手机 Light/Dark/Tinted 三态、手表同几何不放大、不预烘焙圆角/蒙版）。已有 `Contents.json` 不无条件覆盖。
- **第一轮审查整改（R01–R05）**：报告存档 `docs/design/athos-logo-redesign-review-round1.md`（结论 REJECTED：视觉通过，问题在工程一致性/动态/无障碍/证据）。整改：R01 SVG 与 `CGPath` 改为同一批网格指令生成（三份 SVG 与四张图标和整改前逐字节一致）；R02 `AthosMarkView` 改用 `shouldBreathe = breathes && !reduceMotion` 并 `onChange(of: shouldBreathe)`，策略 `AthosMarkMotionPolicy` 进 `WatchPolicy.swift`，`make watchcheck` 新增 8 项连续切换用例（178 项全过）；R03 AOD 非活跃改由外层 `ZStack.accessibilityElement(children: .ignore).accessibilityLabel("未录音")` 承担语义，设置页 `AthosMark()` 显式 `accessibilityHidden(true)`；R04 两份评审板拆分纯几何/真实场景样本，设置页样本改为 44×44pt 渐变底板 + 白色 28×16pt 1.8pt，待机样本含真实光晕，状态样本用状态色；R05 规范摘要更正对比度数据（设置页渐变最亮端 `#7087F7` 3.22:1，理论计算）并如实标注新旧对照未交付。**第二轮复审（`docs/design/athos-logo-redesign-review-round2.md`）**：R01/R04/R05 CLOSED，R02（减少动态效果）与 R03（无障碍）证据不足。补充整改：① 呼吸策略拆到 `Sources/UI/AthosMarkMotionPolicy.swift`；`AthosMarkView` 支持 `athosReduceMotionOverride` 环境键（生产默认 nil 用系统值），新增 `Sources/Debug/AthosMarkMotionProbe.swift`（`#if DEBUG`，`-uiScenario markMotionProbe`，5s 一段时间线切换 breathes/reduceMotion）。42mm 模拟器连续截屏 71 张（`evidence/motion-probe-scan.csv`）：0.76–5.41s 峰值 201↔235（≈0.86）呼吸 → 5.55–9.03s 4 个采样点恒 235（裁剪 MD5 一致，跨度 3.48s）→ 10.20s 为 234 后恢复呼吸（谷值 201 @12.06/15.26s，峰值 235 @12.94s）→ 15.56–23.71s 恒 235（8 个采样点 MD5 一致，跨度 8.15s）；另有 `evidence/mark-motion-probe.mov` 与 8 张代表截图。② AOD 非活跃外层容器加 `.accessibilityAddTraits(.isStaticText)`；用 macOS 宿主 `NSHostingView` 运行实际 `DimmedRecordingContent`/`AthosMarkView`/`AthosMark` 并通过 `AXUIElement` 导出元素树（`evidence/accessibility-tree.txt`）：AOD 非活跃仅 `AXStaticText value="未录音"`、活跃 `AXStaticText value="正在录音，5 分钟"`、装饰 `AthosMarkView` 与设置页同款 `.accessibilityHidden(true)` 链均无子元素。`make watchcheck` 178 项；手表 Debug/Release 与手机模拟器重建 `BUILD SUCCEEDED`。**第三轮复审（`docs/design/athos-logo-redesign-review-round3.md`）**：R02 CLOSED、R03-A/B CLOSED，仅剩 R03-C（手机设置页品牌卡运行期无障碍证据）。收尾整改：设置页品牌卡提取为 `Phone/UI/SettingsBrandCard.swift`（`SettingsView.brandCard` 直接使用）；`AthosTheme` 的覆盖环境键与读取改为 `#if DEBUG`，Release 只读系统 `accessibilityReduceMotion`（Release 二进制 `strings` 中 `athosReduceMotionOverride`/`AthosMarkMotionProbe`/`markMotionProbe` 计数 0）；无障碍宿主新增渲染实际 `SettingsBrandCard()`，AX 树显示 `Athos`、`v2.4.0`、说明文字、`本机处理`、既有 `lock.shield` 图标，Logo 无独立节点、`Athos` 仅出现一次（`evidence/accessibility-tree.txt`）；`make watchcheck` 178 项；手机 Debug 模拟器、手表 Debug/Release 模拟器重建均 `BUILD SUCCEEDED`（iPhone Release 构建及正式 Archive 仍未验证）。**最终确认复审（`docs/design/athos-logo-redesign-review-round4.md`）**：R03-C CLOSED、P3 采样记录 CLOSED、DEBUG 增强通过，结论 **PASS**（阻断项 0；仅余非阻断文档建议已按意见修正）。未验证项见规范 §8（A08 五人识别、真机 VoiceOver、真机系统设置切换、真机显示/AOD、主屏图标实拍、启动态截图、iPhone Release/Archive、独立字标、新旧页面级对照）。仍未做：A08 五人识别、真机 VoiceOver 朗读、真机系统设置切换录屏、真机显示。

### 5.15 「只记答应的事」：转写后只提取明确承诺（设计 v1，2026-12-17）

- **设计来源**：`docs/design/promise-extraction-design-v1.md`（Codex `consult.sh design` 输出）。产品口径：录音转成文字后只提取明确答应/自我提醒/改期；闲聊、提问、征询、含糊、否定、转述、假设、已完成、请求他人、单独「好/行」全部静默忽略，原话仍保留；不新增任何审批入口。
- **判定规则（`Shared/Domain/PromiseParser.swift`、`CommitmentMerger.swift`）**：`PromiseIntent{commitment,selfReminder,reschedule,acknowledgement,question,proposal,tentative,request,negated,reported,conditional,completedStatement,unknown}` + `SubjectEvidence`。顺序：空白噪声 → 已知他人说话 → 纯确认词 → 转述 → 假设 → 已完成 → 否定 → 疑问 → 请求他人 → 提议/征询 → 保留语气 → 改期（必须解析出新日期，不要求事项名）→ 自我提醒 → 明确本人承担 → 保守忽略。动作必须完整可执行；无主语句忽略，同句后续子句可继承显式「我」，不跨句/跨段推断。合并：改期只作用于 `promisor.isMe && active && createdAt <= 原话时间 && updatedAt <= 原话时间` 的本人有效承诺；有事项名按相似度（0.60 阈值、一二名差 ≥0.15、对象冲突禁配），无事项名只取最近 10 分钟唯一符合条件承诺；目标 due 相同不增加改期次数；原话层去重仅规范化文本完全相同+重叠≥0.5；承诺层去重仅本人 `.active`，`done/dropped/superseded` 不阻止以后明确承担；**同一 `segmentFile` 来源中用户亲手移除（`.dropped`）的同一动作不再因重转恢复**。
- **账本与兼容（`CommitmentLedger.swift`、`ExtractionRecord.swift`、`LinkProtocol.swift`）**：`ingestDetailed -> IngestResult` 返回全部子句 outcome；`setStatus` 仅本人 active→done/dropped/superseded；删 `confirm`；`snapshot` 带 `extractionPolicyVersion=1`、`ledgerSequence`。协议新增可选 `expectedUpdatedAt`、`commandID`；保留 `Action.confirm/drop/complete`，`.confirm` 仅可解码不执行。`SnapshotSequencePolicy` 忽略重复/乱序快照（毫秒时间戳对齐）。`correctDue` 用于完整稿纠正日期并保留原 UUID。`Commitment.revisions` / `historicalPending` 只作历史归档，旧 `needsConfirmation` 不进入业务列表、不回退、不激活、不计复盘。
- **手表（`Sources/Link/WatchLedger.swift`、`Sources/UI/*`）**：`WatchLedger.ingest` 原子提交账本/版本/来源索引/提交序号，写盘失败整体回滚且不推送；`reconcileRevision` 仅在完整新稿且旧自动结论无其他支持、无更晚独立更新时撤销，日期纠正保留原 UUID；`perform` 提交前把来源索引标 `userOverridden`，同一来源重转不恢复。`apply(LinkCommand)`：`.confirm` 拒绝；`.complete/.drop` 仅本人 active 且 `expectedUpdatedAt`（按毫秒取整对齐）一致时执行，过期/重复/已处理忽略并回推快照；写盘失败回滚。界面只保留「接下来」分区与「完成」按钮，按已到期→有明确时间升序→无时间按创建倒序；详情保留原话/回听/「完成」/「不是我答应的」（危险确认框「移除这条承诺？」）；首页入口只统计本人 active「接下来 N 条」；空态文案按未录音/等转写/部分稿/无承诺/全部完成/保存失败/只读区分。
- **手机（`Phone/Data/PromiseStore.swift`、`Phone/UI/PromiseHomeView.swift`、`ReviewView.swift`）**：首页筛选 `[全部][进行中][已完成]`（均只含本人有效承诺；`dropped/superseded/needsConfirmation` 不进默认列表）；badge 保留进行中/已完成/已改期/没定时间；active 操作「标记完成」「不是我答应的」，提交期间「正在同步」防重复，完成后只读原话/回听；`leftoverSection` 改名「还没完成」；`syncNote` 区分首次同步/新增/更新/等待手表；空态与首次成功说明一次性提示（不新增弹窗）；复盘只统计本人有效承诺，指标为本周答应、本周完成（含无截止时间）、答应时没定时间、后来改期（按真实 `.dueChanged`），旧待确认/对方请求/已移除/等待回应全部移出统计与建议。页面截图见 `docs/screenshots/promise-extraction/`。
- **提醒事项自动同步（`Shared/Domain/ReminderSyncPolicy.swift`、`Phone/Services/ReminderWriter.swift`、`ReminderSyncCoordinator.swift`、`Phone/Data/AppSettings.swift`、`SettingsView.swift`）**：新增 `autoSyncCommitments` 默认关闭；用户主动开启才申请权限；首次开启/首次快照只建立基线，不补写历史。只写标题、截止时间与 `athos://promise/<uuid>` 来源标记；映射持久化 `commitmentID → identifier / lastFingerprint / state`。active 新增创建一次，改期更新原提醒，done 打勾，移除/被修订推翻时撤销 Athos 创建且未被用户改过的提醒；用户自行删除则不再重建；用户改过则保留并提示「系统提醒已修改，未自动移除」；失败不回滚承诺，文案「承诺已记录，未获得提醒事项权限」「承诺已记录，请先设置提醒事项列表」「承诺已记录，提醒事项同步失败」、成功「已同步到提醒事项」，提供轻量「重试」/「前往设置」。旧版本手表接入时手机提示「更新手表 App 后可使用新的承诺识别规则」。
- **第一轮审查（`docs/design/promise-extraction-review-round1.md`）：REJECTED（5 P0 / 8 P1 / 5 P2）**。已按证据完成整改：
  - **P0-01 修订撤销错误**：`WatchLedger.reconcileRevision` 增加前置门禁 `complete == true && gaps 为空 && hasContent`（空稿/缺口稿不撤销）；`ExtractionRecord.matches(textKey:start:end:)` 先要求时间重叠 ≥0.5，再比语义键，冲突（否定/问句/含「我」「你」/日期字符集合不同）直接 false，最后 bigram ≥0.80；新建 `.corrected` 决策。
  - **P0-02 独立支持未关联**：`CommitmentMerger.MergeOutcome` 新增 `.supported(commitmentID:)`，`ExtractionRecord.Decision` 新增 `.supported`；`WatchLedger.record/apply` 与 `CommitmentLedger` 持久化支持索引；`clauses(of:)` 改为按句末标点分组后组内按连接词切（`sentenceClauseGroups`），`ingestDetailed` / 修订对账逐句组处理；`otherSupport` 支持跨段按语义键检索。
  - **P0-03 历史批量导出 / 旧规则手表**：`LedgerSnapshot` 增 `ledgerID` 与 `acknowledgedCommandID`；`WatchLedger` 持久化 `ledgerID` 并随快照回传；`ReminderSyncEngine` 发现 `ledgerID` 变化即清空映射、重建基线、不删不建；`isEnabled` 条件包含 `extractionPolicyVersion >= 1`；`WatchLedger` 通过 `WatchLinkTransport` 协议可注入，`WatchLink` 显式实现。
  - **P0-04 用户改过的提醒被删**：`ReminderSyncPolicy.fingerprint` 扩展为 标题|分钟到期|备注字节数+FNV-1a|URL|完成状态|闹钟摘要；`ReminderWriter.StoredReminder` 增 `notes/alarmSummary/url` 与 `fingerprint`；`ReminderSyncEngine` 在 `.update/.complete/.remove` 前校验 `owns`（`markerURL(for:)` 与 `RemoteItem.markerID/url` 一致）且 `lastFingerprint == remote.fingerprint`，不符记 `.userModified` 并提示「系统提醒已修改，未自动移除」。
  - **P0-05 测试恒真 / 未编入 `WatchLedger`**：移除 promises 中恒真 R-A14/R-A15 断言；`Makefile watchcheck` 编译输入纳入 `Sources/Link/WatchLedger.swift`，`Tests/watch/main.swift` 用真实 `WatchLedger` 覆盖空稿、缺口、乱序对账、完成/移除保护、日期纠正、写失败回滚、幂等重发、端到端更新与旧指令。
  - **P1-01～P1-06**：`PromiseParser` 收紧动作词（新增状态/感受排除 `isStateOrFeeling`、泛化称呼转述、`scopeExclusion(for:)` 整句排除转述/假设/疑问、`isOtherAddressingMe` 处理别人提醒/吩咐）；语义键去重；`suppressesResolvedSource/Piece` 覆盖同源已完成与已移除；`RevisionChange` 新增 `.dueCorrected`（不计 `rescheduleCount`）、`restoreDue`、`restoreSuperseded`；改期目标池过滤 `updatedAt <= 原话时间`、对象相关人冲突排除；「改一下」移出改期词表。
  - **P1-07 跨端过期保护**：手表 `PromiseAnchor` 增 `updatedAt` 毫秒比较；`applyExternal` 对非本人 active、缺 `expectedUpdatedAt`（旧指令）且 `at + 0.5 < updatedAt`、目标不存在、毫秒不等一律拒绝并回推；`SnapshotApplyGate` 纯逻辑处理序列号/`ledgerID` 重置/回执匹配；手机 `PromiseStore` 持久化游标（`lastSequence/lastGeneratedAt/lastLedgerID`）并按动作给出 `syncNote`，回执缺失时仅在状态/updatedAt 变化时清理，超时给「同步超时，请重试」。
  - **P1-08 提醒协调器**：新增 `Shared/Domain/ReminderSyncEngine.swift`（可命令行回归）与重写的 `Phone/Services/ReminderSyncCoordinator.swift`（只做 EventKit 适配）；`restore()` 解码失败/`ledgerID` 丢失→清映射并要求重建基线；`prepareRetry()` 重试 `.failed`；`runPass` 前后校验取消与开关，权限拒绝自动关闭开关并提示，查询失败不当作不存在，创建前按 marker 找回，保存失败给明确文案；`UserDefaultsReminderStateStore` 持久化映射/基线/ledgerID。
  - **P2-01～P2-05**：`PromisesView` 用 `hasMyDoneHistory` 判断历史，空态优先新录音等待（`lastReceiptNewerThanTranscript`）；新增 `Shared/Domain/PromiseDayEmptyStatePolicy.swift` 区分等待转写/部分转写/完整无承诺/未录音；手机播放按钮接入真实 `AudioPlayback` 与 `AudioLibrary`，不可用时弹「无法播放」；手表详情加「回听原话请在 iPhone 上打开这条承诺。」；手机首页「不是我答应的」改用危险 `Alert` 确认，首页显示 `syncNote` 行；长期记忆与复盘改用 `store.validCommitments/validUtterances` 分开有效与归档，`leftoverSection` 严格 `createdAt < selected`。
- **验证记录（Round 1 整改后）**：`make promises` 291 项全过（含 FIX13 提醒引擎崩溃恢复/幂等 7 项、FIX14 指纹 3 项、FIX15 模拟崩溃 4 项、FIX16 备注/闹钟/URL/完成/改期保护 4 项、FIX17 开关竞争 3 项、FIX18 引擎错误路径 9 项、FIX19/20 语义与改期边界、SnapshotApplyGate 9 项、P2-02 空态策略 5 项）；`make watchcheck` 202 项全过（含真实 `WatchLedger` 修订/恢复/写失败/幂等/端到端/旧指令用例与空态 P2-01 用例）；`make segmentcheck` 73 项、`make enginecheck` 14 项、`make gate` 全过。`xcodegen generate` 后手机模拟器（iPhone 17e）与手表模拟器（Apple Watch 42mm）`BUILD SUCCEEDED`；模拟器截图重新采集并归档 `docs/screenshots/promise-extraction/`（首页、演示数据、前一日、设置页、手表「答应了什么」、手表详情）。
- **未验证/待复核**：真机 EventKit 完整链路（权限弹窗、系统提醒 App 内用户编辑/删除、重新授予权限）只在 `ReminderSyncEngine` 以替身 `ReminderSyncRemote` 验证，未在真机操作；真实 WatchConnectivity 跨端回执/ledgerID 重绑定未在两台真机实测；AOD/无障碍、大字号滚动与真实点按未实测；手表详情底部「回听」提示在 46mm 首屏折叠下方（代码路径已构建，滚动截图未单独归档）；真实中文长录音乐/方言对标定阈值（0.60/0.15/600s/10 分钟）未校准。

## 6. 当前验证状态

### 已验证（有命令输出或设备截图为证）

| 项 | 证据 |
|---|---|
| 切片边界：静默不收片，满 600 秒才切 | `make gate` →「700 秒里只切一次」「切点在 600.02 秒」「静默产生 23 次收场事件」 |
| 门控灵敏度 | 合成四组参数扫描 + `make gate` 全过 |
| 录音引擎真实会话隔离（第四轮） | `make enginecheck` → 14 项全过（真实 `AudioCaptureEngine` + `writerQueue`，macOS + `AVAudioSession` 替身：三轮 token 互异、旧会话 `onEvent`/`onError` 与轮换回调不再投递、5 秒切片轮换结算 `[5.0, 1.52]`、保存失败注入 `nothingWritten`）。**第五轮指出**：旧 token 缓冲在 `process()` 入口即被拒，「旧写盘任务被拒」的断言恒真；已入队旧写盘闭包与「新会话启动后旧 `onSegment`」仍未实际验证 |
| 段落聚段 + 拆句 | `make promises` 13 项聚段/拆句用例（共 141 项全过） |
| 承诺抽取 / 合并 / 改期 / 周复盘 | `make promises` 141 项（含 11 项时间线、11 项分类/记忆范围、23 项完整转写审计/合并/协议、24 项第一轮审查整改回归、5 项第二轮整改回归（原始 result 截断、失败窗优先 partial、未核对、历史确认）、13 项第三轮/第四轮整改回归（反向否定保留、短活动零覆盖、数字语义规范化、连接词时间分摊、无文字/无区间/空文字审计边界、派生子句分摊、旧账本归一化、updatedAt 不回退、否定词新稿保留）、3 项版本号一致性断言） |
| 完整转写审计与缺口补转（纯逻辑） | `make promises` 全部通过（141 项）：原 23 项（嵌套时间戳 `end` 取并集、乱序稳定排序、区间运算、尾部静默、只识别开头检出 `[3.35, 500]` 缺口、中间缺口、全静默、短气口、重复识别覆盖率 ≤1、全零样本、1s 正弦活动 `[1.8, 3.2]`（±0.05s 精确边界）、合并去重/保留更完整文本、旧版/新版 `TranscriptEnvelope` 编解码、`normalized`）+ 第一轮整改 24 项 + 第二轮整改 5 项（60s result 先截断再拆句、无活动出字且有失败窗→partial、无失败窗→unverified、09:00「好」不激活 11:00 待确认事项）+ 第三轮/第四轮整改 13 项；**设备端补转/修订运行未验证** |
| 双端版本号 | `AppVersion.current == project.yml MARKETING_VERSION == 2.4.0`（`make promises` PASS，输出 `v2.4.0`）；Release Info.plist `2.4.0` / build `2`；2.4.0 界面截图见 `docs/screenshots/v2.4.0-watch/` |
| 「时光」时间线布局 | 手机模拟器（iPhone 17e，`-seedDemo`）截图：浅色 / 深色首页（5 条事件：工作×3 + 生活×1 + 学习×1）、下滚到「当日事件 + 还没结束 + 版本脚注」；卡片展开与操作未点过（无点击接口） |
| 设置页布局 | 模拟器 `-seedDemo -openSettings` 截图：品牌卡、分段（本机/系统）、本地模型、自动转写、记忆范围、长期记忆、确认后写提醒；开关的真实联动只经过了编译与代码路径，未在模拟器里点过 |
| 手表黑色 logo 界面 | 模拟器截图：待机（Tap to start recording / Audio stays on your Watch）、`-recordingUI`（发光标记 + Recording... + 00:05 + Swipe up for sync）、`-dimmed -recordingUI`（纯黑单点）；上滑同步与轻点启停未在模拟器点击 |
| 手表端 v2.4.0 界面（第四轮整改后） | `docs/screenshots/v2.4.0-watch/` 共 108 张：38 个 `-uiScenario` 场景 × 42mm/46mm（76，含 `overflowCombo`）+ 6 个 AOD 场景 × 2 尺寸（12）+ 实时实跑 12 张（`live`、`live-dimmed`、`live-openpromises-dimmed`、`live-library-while-writing`、`live-saved`、`live-save-failure`、`live-partial-save-failure`、`live-marker-failure`、`live-recording`、`openpromises`、`opensegments`、`46-live`）+ 最大字号滚动 8 张（`overflowCombo-mid/-bottom`、`overflowCombo-titleEnd`、`overflowCombo-dateCenter` 及 46mm 同款；其中 `titleEnd`/`dateCenter` 来自 DEBUG 预览 `railPreview` 的 `ScrollView` 复制外层，共用 `PromiseCardRow`，非正式 `List` 页）。模拟器命令行无点击接口，未做实际点按；承诺锚点、转写提示、删除保护、写入失败分类、会话身份序列、真实引擎队列、保存反馈优先级与结构化标题、发送/清理资格与回执裁决、删除确认由 `make watchcheck`（170 项）、`make segmentcheck`（73 项）、`make enginecheck`（14 项）与场景/实跑截图覆盖 |
| 品牌标记与图标重设计（2026-12-17） | `make icon` 通过，连续两次生成哈希一致；四张 1024 资产像素与规范逐值一致（Tinted 非灰像素 0）；`make gen` 后新几何文件进入工程；手表模拟器 Debug / Release、手机模拟器 `AthosPhone` 均 `BUILD SUCCEEDED`；`promises` 141 / `watchcheck` 178 / `segmentcheck` 73 / `enginecheck` 14 / `gate` 全过；SVG 与四张 1024 图标经 R01 重构后与整改前逐字节一致；42mm/46mm 截图 `docs/brand/athos-reflection/screenshots/`（idle / listening / recording / interrupted / idle-dimmed / listening-dimmed）与手机 `phone-settings.png`。**未做**：A08 五人无提示识别测试、真机实显、手表/手机主屏图标实拍。 |
| 手表端 v2.4.0 构建（第四轮整改后） | `make watchcheck` 170 项全过；`make segmentcheck` 73 项全过；`make enginecheck` 14 项全过；`make promises` 141 项全过（版本号 2.4.0）；`make gate` 全过；手表模拟器 Debug `BUILD SUCCEEDED`；手表 `generic/platform=watchOS` Release `BUILD SUCCEEDED`（Info.plist 2.4.0 / build 2，产物 `strings` 无 `uiScenario`/`PreviewScenarioRoot`/`WatchPreviewData`/`simulateWriteFailure*`/`simulateMarkerFailure`/`simulateRecoveryMarkerFailure`/`simulateSidecarFailure`/`simulateMarkerRemovalFailure`/`simulateUnreadableAudio`/`uiScrollBottom`/`uiScrollRail`/`uiScrollCardCenter`/`runSyntheticPass`/`onSyntheticFinished`/`linkProbe`）；`tools/build-phone.sh`（iOS 模拟器）`BUILD SUCCEEDED` |
| 真机 10 分钟转写质量 | 2026-12-15 iPhone 15 Pro Max 真机：旧路径 600s 片只出 1 句乱码（覆盖 374.9s）；新路径 `AudioNormalizer + SpeechAnalyzer` 31 条结果 → 16 段，覆盖 386.8s（该片 387s 后无人声，whisper 核对一致） |
| 手机传输进度卡片布局 | 模拟器 `-showAudio -fakeTransfer` / `-fakeQueued` 截图（数据为手写，不代表真实传输） |
| 两端编译 | `make device`、`make phone` 均 `BUILD SUCCEEDED` |
| Release 构建（N09 调试注入排除） | `xcodebuild -project AthosWatch.xcodeproj -scheme AthosPhone -destination 'generic/platform=iOS Simulator' -derivedDataPath build-release-check -configuration Release CODE_SIGNING_ALLOWED=NO build` → `** BUILD SUCCEEDED **`（exit 0）；`build-release-check/Build/Products/Release-iphonesimulator/Athos.app/Athos` 中 `strings` 无注入话术、`nm` 无 `injectKnownLines`。手表 Release 同命令（`-scheme AthosWatch -destination 'generic/platform=watchOS' -derivedDataPath build-release-watch`）也 `BUILD SUCCEEDED` |
| 手表画面 | 模拟器截屏：前台大圆球 + 电平短棒（说话约 10px 长棒、静默缩成点，2026-12-15 实测两帧对比）；`-dimmed` 下纯黑底 + 单个 6px 点；待机布局无溢出 |
| 手表→手机→手表 全链路（模拟器，**仅字典通道 ≤56KB**） | `-synthetic -syntheticSeconds 40 -chunk 12` → 3 次 rotate，产物 12.0s / 12.0s / 4.0s，手机落盘后回执，手表删除；2026-12-14 又用 42KB 真实语音复验，1 秒内完成交付→收下→回执→删除 |
| 后台会话准入键 | 真机日志：报错由「缺 plist 键」变为「App 必须 active」，证明键已生效 |

> 模拟器上 watchOS 与 iPhone 两台模拟器**是配对的**，但「能跑通」只对**字典通道**成立。
> 见下方 6.1——文件通道与语音识别在模拟器里都不可用，别拿模拟器去验 10 分钟长片。

### 6.1 模拟器能验什么、不能验什么（2026-12-14 实测）

在 iPhone 18 Pro Max + Apple Watch Series 12 (46mm) 两台模拟器上做的对照实验：

| 现象 | 实测结果 | 结论 |
|---|---|---|
| 42KB 小片（走字典通道，`smallPayloadLimit = 56_000`） | 交付 → 收下 → 回执 → 手表删原件，**1 秒内完成** | 字典通道可用 |
| 163KB 片（走文件通道） | 「文件通道交付」后 **7 分钟无回执**，手机 `Received/` 里没有该文件 | 文件通道在模拟器**不投递** |
| 1970KB 片（648.5s，10 分钟量级） | 同上，且 180 秒后会被 `reviveStaleSends` 撤回重发，循环往复 | 同上 |
| `SFSpeechRecognizer` | 每段都报 `Failed to initialize recognizer`；**重启模拟器无效**；`corespeechd` 在跑；强制服务端（`-serverASR`）也无效 | 模拟器**无法验证转写** |

历史日志佐证：这台模拟器上所有成功的「收下」都在 12–43KB 之间，**没有任何一条文件通道投递成功的记录**。
文件通道在真机上是好的（v1.x 时期 94.1s / 约 280KB 的段真实落地过）。

因此：
- 切片边界、门控、写盘、UI、字典通道回执与删除 → **模拟器可验**
- 10 分钟长片的传输、转写、段落、截断 → **必须上真 iPhone**（手表端不受影响）

### 未验证（必须标着，不要假设它好）

| 项 | 缺什么 | 怎么验 |
|---|---|---|
| 真机后台录音 | 需要人工在手表上点开始、再放下手腕 | 见 §8-A |
| 10 分钟长片是否被 `SFSpeechRecognizer` 截断 | 没有 10 分钟真实中文音频跑过 | 见 §8-B（检测已埋） |
| 真机门控实际手感 | 参数按合成信号定，真机未跑 | 见 §8-A 顺带观察 |
| v2.2.0 全链路真实中文回归 | 真机装的还是 v2.2.0 之前的构建 | 见 §8-B |
| 手表→手机的实时 TransferStatus 回传 | 2026-12-15 真机手表休眠，`devicectl ddiServices` 报 4000/1001，新版装不上 | 唤醒手表解锁后装表端、录一段满 10 分钟，手机日志应有 `手机：传输进度 …%`，录音页顶部出现进度条 |
| 真机手机端链路卡片（`.away` 而非「未安装」） | 真机锁屏时截不到图 | 解锁真机打开录音页，应显示「已配对 · 手表在后台」/「手表 App」勾亮 |

---

## 7. 已知缺陷与风险

按「会不会悄悄丢数据」排序。

1. **长音频被识别引擎截断导致内容缺失（v2.3.0 已加检测与局部补转，设备端运行未验证）。**
   `SFSpeechRecognizer` 对单次请求的音频时长有上限，不同系统版本/引擎（on-device vs server）
   不同。v2.3.0 起两条转写路径都会用 `TranscriptAuditor` 对照语音活动区间检查缺口，并按缺口
   局部补转后合并（§5.12）；补转仍失败时保留部分稿并在手机详情页标橙色「部分转写」+ 缺口
   时间列表，不再静默当成完整稿。**未验证项**：缺口补转的真实执行、`SpeechAnalyzer` 在大
   静默片上的门限是否漏检/误报，需要在真 iPhone 上用 §8-B 的离线片实跑一次。

2. **段落规则未用真实 10 分钟转写结果校准。** 现在的 2.0 秒 / 3 句 / 140 字是按单句
   构造用例定的。真实中文长转写里的停顿分布不一样，可能出现「一段太长」或「切太碎」。
   校准方法：拿一段真实录音的转写结果跑 `ParagraphGrouper`，看段数与每段字数分布。

3. **切片刻度是墙钟，静默也占时长。** 一片 10 分钟里若有 8 分钟静默，文件里就有
   接近 8 分钟的静默（`closeDwellSeconds = 45`，即每轮说话结束后最多再录 45 秒静默）。
   好处是时间轴与真实世界对齐（段落停顿判断要用），代价是文件偏大、转写白跑。
   若后续要做「只用说话段」，需在手机端按转写时间戳裁剪。

4. **`.writing` 占位若进程被强杀且用户再不启动 App，那片永不补发。**
   清扫只在 `AudioCaptureEngine.start()` 执行。可接受（下次一开就补），但要知道。

5. **旧账本里有 4 条从噪声里抽出来的假承诺**，需要用户在手机上手动按掉，不要写进提醒事项。

6. **手表 UI 的进度弧现在 10 分钟才走完一圈**，比原来「两分钟一圈」慢五倍。
   这是切片变长的直接后果，不是 bug；若用户抱怨，改成显示整片剩余时间即可。

---

## 8. 下一步（建议顺序，含验收标准）

### A. 真机验证后台录音（半天，需要人配合）

1. `./redeploy.sh <手表 UDID>` 装最新构建
2. 手表上打开 Athos → 点圆球开始 → **放下手腕**让表息屏，撑满 5 分钟（中途零星说话）
3. 抬手停止 → `make export` → 看 `athos-heartbeat.log`

验收：心跳约每 30 秒一行、共 9–10 行；最后一行 `frames` 接近 `5×60×16000 = 4,800,000`；
`link.log` 有 `后台会话：已运行 到期=…` 且**没有** `后台会话：失效`。
若中途断，断在第几行就是第几分钟被挂起——那是唯一有价值的产出。

### B. 10 分钟长片转写（半天）

**必须在真 iPhone 上做**：模拟器的 `SFSpeechRecognizer` 初始化必失败（6.1 已验证，
`-serverASR` 也救不了）。

路径一（推荐，真机直连）：手机装 Debug 包，手表录满 10 分钟自动收片 → 手机收到 →
读 `link.log`。缺点是要等 10 分钟真实录制。

路径二（快，离线）：把 ≥9 分钟的 m4a 直接放进真 iPhone 的 `Documents/Received/`，
用 `-retranscribe` 触发重放：

```bash
xcrun devicectl device process launch --device <iphone-udid> \
  com.kakaqiang.athos.phone -- -retranscribe
```

读日志：

- 有 `转写完成 … 段  片长 540.0s` 且**没有** `注意 转写覆盖只到` → 引擎能吃 10 分钟，收工。
- 出现覆盖警告 → 实现分片转写：按 55 秒切、1 秒重叠、按时间戳合并去重，
  并保持 `Sentence.start` 是**整片**的绝对偏移（回传手表要靠它排序）。

> 文件名必须是 `seg-yyyyMMdd-HHmmss-SSS.m4a`，`SegmentStamp` 从文件名解起始时间。

### C. 段落校准（半天，依赖 B）

用 B 里的真实转写结果跑 `ParagraphGrouper`，输出段数 / 每段字数 / 每段句数分布，
再调 `pauseForNewTopic` / `maxSentences` / `maxCharacters`。
判据：一场 40 分钟会议产出 15–40 段，单段 30–120 字。低于 10 段说明太松，高于 60 段说明太碎。

### D. 表盘上的状态点（1 天，需要新 target）

只有 `complication` 能做到。要新建 Widget Extension target（`com.apple.widgetkit-extension`），
用 `.accessoryCircular` 显示「后台录音中」。注意免费 Personal Team 加第三个 target
很可能又要走一次 Xcode GUI 注册设备。

### E. 其他待做（未排序）

- 说话人分离（现在整段按「我」处理，`Utterance.speaker` 已留字段）
- 手机端段落编辑 / 批量确认待办
- iCloud 同步、Live Activity

---

## 9. 命令与日志速查

```bash
# 编译
make device          # 手表（generic watchOS，不签名）
make phone           # 手机（模拟器，构建 + 安装 + 启动 + 截图）
make sim             # 手表模拟器预览 + 截图
make gate            # 门控 + 切片边界 + 时长格式（macOS 命令行，秒级）
make promises        # 承诺引擎 + 段落聚段（47 项）
make export          # 从设备导出录音 + athos-heartbeat.log

# 真机部署（免费签名 7 天过期，每周一次）
./redeploy.sh 00008301-8880B0CE22D3C02E

# 模拟器造一段切片，验证「满一片自动收尾」
xcrun simctl launch <watch-udid> com.kakaqiang.athos.phone.watchkitapp \
  -synthetic -syntheticSeconds 40 -chunk 12
```

启动参数（都是 DEBUG 或诊断用，正式使用不需要）：

| 参数 | 作用 |
|---|---|
| `-synthetic` | 喂合成信号，不碰麦克风（模拟器无麦克风） |
| `-syntheticSeconds N` | 合成信号时长 |
| `-autostart` | 启动即开始监听 |
| `-trace` | 真机也输出逐帧电平原话到 `athos-trace.log` |
| `-chunk N` | 切片长度临时改成 N 秒（下限 5，上限 600） |
| `-absGate X` / `-sensitivity X` / `-closeDwell X` | 现调门控阈值，免重新构建 |
| `-locale en-US` | 手机端识别语种（用于长音频实验） |
| `-serverASR` | 手机端强制走服务端识别（模拟器端侧资产缺失时用来区分「引擎坏」与「资产缺」） |
| `-retranscribe` | 手机端重放 `Received/` 全部文件 |
| `-dimmed` | 已废弃（界面不再有低亮度点模式），保留无害 |

日志位置（都在 App 的 `Documents/`）：

| 文件 | 端 | 内容 |
|---|---|---|
| `link.log` | 两端 | 链路事件：收发、回执、删除、后台会话、账本摘要 |
| `athos-heartbeat.log` | 手表 | 每 30 秒一行 `frames= state= engine= lvl= floor= open=` |
| `athos-trace.log` | 手表 | 仅 `-trace`/`-synthetic` 下写，逐帧电平 |
| `transcribe-probe.log` | 手表 | 转写探针 |

真机拉日志：

```bash
xcrun devicectl device copy from \
  --device <watch-udid> --domain-type appDataContainer \
  --domain-identifier com.kakaqiang.athos.phone.watchkitapp \
  --source Documents/link.log --destination /tmp/link.log
```

> 首次可能撞 `RemotePairingError 1001`（手表休眠）。**隔几秒重试就好**，这不是故障。

---

## 9.5 版本号（日期 + 时间戳，双端一致）

- **规则（`HHssyyMMdd`，10 位数字）**：由 `Shared/Domain/VersionStamp.swift` 实现，
  `VersionStampGenerator.next(at:issued:)` / `next(at:previous:)` 生成，`AppVersion.current`
    与 `project.yml` `MARKETING_VERSION` 保存当前值（当前 `1900261217`，即 2026-12-17 19 时首版；本版接入本机语义模型 Qwen3-4B，此前 17 时为 `1701261217`）。
  - `HH`：生成版本的小时（24 小时制，00–23；`09` 即上午 9 点）；
  - `ss`：该小时内的版本序号（00–99）：该小时第一版 `00`，第二版 `01`、第三版 `02`……
    同一小时多个版本依次递增；跨小时（含跨天）重新从 `00` 开始；
  - `yyMMdd`：两位年 + 两位月 + 两位日。
  - 示例：`0900261217` = 2026-12-17 09 时第一版；同小时再发版为 `0901261217`、`0902261217`。
    顺序按用户示例实现为**时间戳（`HHss`）在前、日期（`yyMMdd`）在后**。
  - 每小时最多 100 个版本（`00`–`99`）；用尽后生成抛 `VersionStampError.hourlySequenceExhausted`，
    不自动进位污染小时位。
  - `issued` 传入该小时已发布的版本（顺序无关，非法值忽略），取同「日期+小时」槽位最大序号 +1；
    未发过则从 `00` 起。`AppVersion.display` 展示为 `v1900261217`。
- **界面唯一来源**：`Shared/Domain/AppVersion.swift` → `AppVersion.current`，展示用
  `AppVersion.display`（带 `v` 前缀）。两个 target 都编 `Shared`，所以手机端与手表端界面上的
  版本号必然相同，不可能一边新一边旧。
- **系统层面**（设置 → 通用 → 关于本机、`Info.plist` 的 `CFBundleShortVersionString`）
  由 `project.yml` 的 `settings.base.MARKETING_VERSION` 经 `$(MARKETING_VERSION)` 注入两端；
  `CURRENT_PROJECT_VERSION` 同理给 `CFBundleVersion`。
- **发版规矩：任意一端有功能改动就要做**（不要只改一端）：
  1. 用 `VersionStampGenerator.next(at:previous: AppVersion.current)` 算出新版本号，改 `AppVersion.current`；
  2. 改 `project.yml` 的 `MARKETING_VERSION` 为同一个字符串；
  3. `make promises`（最后断言 `project.yml` 里只有一处 `MARKETING_VERSION` 且与
     `AppVersion.current` 相等，并覆盖版本号示例、同小时递增、跨小时归零、序号耗尽与非法值；
     忘了第 2 步会红）；
  4. `make gen`（或 `make phone` / `make device` / `redeploy.sh`）重新生成两端 `Info.plist`；
  5. 双端都重装，确认界面上是同一个 `v1900261217`。
- **展示位置**（都带可访问性标签「Athos 版本 X」）：
  - 手机：首页（时间线）底部居中 `Athos v1900261217`；设置页底部与品牌卡；录音页日历/当日列表下方居中。
  - 手表：主屏顶栏（两个入口右侧，7pt，`v1900261217`）；承诺页蓝牙状态行末尾；
    录音页顶部统计行右侧。息屏态（`-dimmed`）不显示版本号——那一屏只留一个点。

---

## 10. 坑清单（每一条都花过时间）

1. **手表休眠 = 隧道失败。** 报错文案一律写「网络参数协商超时」，看起来像网络故障，
   实际是屏幕熄灭进低功耗。判断隧道通不通只看 `devicectl device info ddiServices`：
   5 秒返回、`isUsable: true`、`isCryptexDDI: true` 就是通。
2. **`~/Library/Developer/Xcode/watchOS DeviceSupport` 不存在不是故障。** Xcode 26 起
   DDI 改走 cryptex 挂载，这个目录本来就不再创建。曾把它当验收指标，白绕两小时。
3. **免费 Personal Team 的设备注册只对 Xcode GUI 开放。**
   `xcodebuild -allowProvisioningUpdates` 必报 `No Accounts`，与账号是否登录无关。
4. **`devicectl device process launch` 传 App 参数要加 `--`。**
   否则 `-trace` 会被解析成 `-t race`，报「Missing value for '-t <seconds>'」。
5. **`devicectl capture screenshot` 的路径参数是 `--destination`**，写成位置参数会报
   误导性的 `Unknown option '--device'`。
6. **无界面拉起的 App 永远不是 active**，所以任何依赖 active 状态的系统能力
   （如启动 extended runtime session）都无法远程验证，必须有人真机点一下。
7. **`WCSessionFile` 的临时文件只在 `didReceive` 回调期间有效。** 派发到主线程再拷贝
   是竞态，源文件已被系统删除（`source=false` + `NSCocoaErrorDomain#4`）。必须回调内同步拷贝。
8. **`transferFile` 返回 ≠ 落盘。** 必须靠落地回执；`sent` 标记持久化在 UserDefaults，
   失败不撤销就永久卡死（曾出现「手表共 3 段，永不重发」——缺 `didFinish fileTransfer` 回调）。
9. **MP4 的 `moov` 只在文件关闭时落盘。** 正在写入的 m4a 发出去就是打不开的残 file。
10. **整块缓冲只能写一次。** 逐帧判断时若在 `switch` 里写盘，同一块会被写多遍，
    实测音频膨胀 1.44 倍（41 秒会话产出 59.2 秒文件），播放卡顿、ASR 只能听出「嘟嘟嘟」。
11. **`CharacterSet.contains` 只认 `Unicode.Scalar`。** 判断「最后一个字是不是句号」时
    用 `Set<Character>` 更省事。
12. **`SFSpeechRecognizer` 实例要复用。** 每段新建会报「Failed to initialize recognizer」，
    看起来像权限问题，其实是实例竞争。

---

## 11. 术语

| 词 | 含义 |
|---|---|
| 门控 / gate | 判断「此刻有没有人声」的状态机，决定要不要写盘 |
| 切片 / chunk | 一个 m4a 文件，固定 10 分钟墙上时间 |
| 收场 / closed | 这一轮话说完了，停止写盘（**不是**收片） |
| 收片 | 关闭文件 → 触发传输 → 手机转写 |
| 段落 / chunk(transcript) | 转写结果里的一段话，是待办的上下文单元 |
| utterance | 一段话 + 它在哪个文件、哪个偏移、什么时候说的 |
| 承诺 / commitment | 从 utterance 里判出来的「我答应了什么」 |
| 落地回执 | 手机确认音频已落盘的回复，手表凭它删原件 |

---

## 12. 文档地图

| 文件 | 现在是否可信 |
|---|---|
| `docs/HANDOFF.md`（本文） | **权威**。产品意图 + 架构 + 现状 + 下一步 |
| `README.md` | 工程细节（签名、部署、图标、目录）仍可用；**「当前状态」表停在 v1.x，多行作废**（例：「判断在手表」现在成立，但「转写未在真机跑」「按 5 分钟切片」等口径已变） |
| `docs/FEATURES.html` | 功能清单仍可参考；「每 5 分钟切片」「手表界面为圆球 + 小点」等描述已被 v2.2.0 取代 |
| `docs/DEVICE-CHECKLIST.md` | 真机验收清单，⑦ 节已按 v2.2.0 更新，可直接用 |
| `docs/WATCH-PAIRING.md` | 手表配对与隧道排查，9.5 节是实测成功路径 |
| `docs/recording-to-todo.md` | 早期可行性分析（哪些路走不通），结论仍成立 |
| `docs/design/asr-topic-final-design-v2.md` | ASR V2 目标态设计（Codex）；实现进度见 §13 |
| `docs/ICON-V2.md` | 图标，与功能无关 |

---

## 13. 话题时间线（ASR V2 第一稿，2026-12-17）

目标（用户确认的 V2 方向）：录音按**真实聊天话题**分类，每段转写内容尽量准确；按话题提炼标题与摘要，**只有存在待办项的话题才单独罗列待办**；App 不再按「10 分钟音频文件」分段，而是展示完整话题时间线。

- **设计文档**：`docs/design/asr-topic-final-design-v2.md`（Codex 目标态方案：Qwen3-ASR-0.6B + ForcedAligner + SenseVoice 复核 + Qwen3-4B 端侧语义 + 声纹本人识别 + 手机主账本；第一稿只落地其中的时间线/话题派生层与可替换引擎骨架，未上全新 ASR/声纹模型）。
- **派生领域层（`Shared/Domain/`，纯 Swift，可跑 `make topiccheck`）**：
  - `ConversationTimeline.swift`：`MediaTimeSpan` 媒体时间→墙上时间映射（静默暂停不写盘造成的媒体时间 ≠ 实际时间；句首按 `offset >= mediaStart && offset < mediaEnd` 精确归属、边界归后一段起点，仅最后终点 ±0.001 归最后一段 `wallEnd`；新增 `wallEndTime(forMediaOffset:duration:)`：句尾恰在段终点归该段 `wallEnd`、落在静默空洞按时间定位到已结束段的 `wallEnd`、无 timeline 时退回 `wallTime + duration` 并标 `isTimeEstimated`；负起点/重叠/溢出/墙上时间倒退的 span 在构造时过滤）；`AssembledSession` 按 `sessionID` 聚合、按 `sequence` 排序并提供 `wallTime/wallEndTime(segmentID:mediaOffset:duration:)`；会话完整性 `integrity(of:)`/`missingSequences` 报告缺片（含缺首片）、重复片序、负序、缺 sequence、超大跨度/溢出，旧协议每片独立 `legacy-` 会话且时间标记估算。领域层已实现；生产路径 `TopicStore` 已调用 `assemble` 并把完整性状态传给模型/界面，但手表采集端是否真实产出 `sessionID/sequence/timelineSpans` 尚未实机验证。
  - `TopicDigest.swift`：`TranscriptSentence`（ID = `段ID#r<revision>#句序号`，**仅在同一转写版本内稳定**；重转 revision 变化会让指纹失配并隐藏旧摘要；含 `wallEndTime/isEndTimeEstimated/timeZoneID/speaker`）；`TopicDigestDraft` + `TopicDigestValidator`（算法版本 2；全部句子恰好覆盖一次或显式 ignored；允许全部寒暄的合法空话题；话题必须连续，不能跳开别的话题拼 A-B-A；待办必须有非空正文、证据句同话题且经 `TopicEvidenceGuard` 校验语义：否定/未确定/撤回/已完成/疑问不能生成待办，生产 `speaker` 未知时要求第一人称「我/咱」支持；待办/期限里的数字（`15` 不等于 `5`）与时间表达（`周五` 与 `下周五` 不等）必须在原话出现，标题/摘要不得出现原话没有的数字或时间，且待办双字词须与原话有共同表述）；`TopicDigestPrompt`（模型只看到每次输入从 S1 开始的短编号，服务层映射回真实 ID；系统指令、完整性提示、重试反馈与预留输出全部计入预算；输入行完整 `yyyy-MM-dd HH:mm:ss` 并列出采集时区、相对时间按采集时区解释；严格顶层 JSON 对象提取，顶层数组/多对象拒绝）；`TopicDigestService.organize`（入口预检重复 ID/非法偏移/非有限时间与时间倒退；按当前估算的请求预算（原话行 + 系统指令 + 预留输出/反馈 + 完整性提示；跨天上下文与核定草稿尚未计入，X07）3200 字、40 句切重叠窗口（重叠 2 句）→ 逐窗调用/校验（失败反馈用窗口内 S 编号，最多 3 次）→ 跨窗合并：唯一命中才合并且后窗标题/摘要优先、相同正文待办合并证据并更新期限（正文改写/取消期限/撤回仍依赖最终核定，N03 未完全关闭），命中多个已有话题视为边界争议不合并；存在跨窗话题或边界争议时把初步结果交模型做最终语义核定（全量输入不超 3600 字时整篇核定，否则按跨窗话题分组核定；X01 已修复分组核定残留旧话题的确定性错误，测试覆盖强制分组时每句恰好覆盖一次；核定失败且边界争议时保留拆分结果并在 `reviewNotes` 说明）；输出超预算抛 `outputBudgetExceeded` 不静默截断（全量合并后的最终校验尚未再查预算）；`ConversationDigest` 带模型 ID、算法版本、`sessionStatusFingerprint`、`reviewNotes`、`contextFingerprint`；`isStale(for:sessionStatusFingerprint:contextFingerprint:)` 原话指纹、算法版本、会话完整性或跨天上下文指纹任一变化即过期）。指纹为 FNV-1a。
  - `TopicTimeline.swift`：`TopicDaySnapshot`（含 `completenessNotes` 会话完整性提示、`reviewNotes` 复核提示）/ `TopicDisplayItem` / `TopicTimelineLayout.snapshot`；`TopicDisplayItem.showsActionSection` 仅当 `actionItems` 非空为真；原话指纹、算法版本或会话完整性指纹不一致时整天空快照标 `isStale`（不展示旧摘要与待办，保留 `reviewNotes`），缺句话题跳过。
  - `SegmentDescriptor` 新增可选 `sessionID/sequence/wallEndedAt/timelineSpans/timeZoneID/schemaVersion`（旧文件解码为 nil 兼容）；`Speaker` 改为 public。
- **手机端**：
  - `Phone/Data/TopicStore.swift`：把 `AudioLibrary.Item` 转成带媒体/墙上定位的句子（`speaker: .unknown`，`timeZoneID` 取 sidecar）；**按句子映射后的墙上时间分日**（23:57–00:07 跨午夜录音的句子归真正说话那天）；按会话聚合生成带会话归属的缺片/重复/旧协议提示（`TopicSessionStatus.note`）传给模型与界面，完整性指纹写入 digest；同一会话跨天时把其他日期的同会话句子整理成只读上下文经「补充要求」注入模型（要求不为这些上下文生成当日话题、不改当日编号与覆盖范围）；持久化 `conversation-topics-v2.json`（写失败回滚内存并提示；损坏时尝试备份到 `.corrupt-*`/`.recovery-*` 并只读，备份失败如实提示不覆盖历史；提供 `resetCorruptStore()` 备份原文件后清空重建，失败再置只读）；`schemaVersion/sourceDigest/recordReplaced` 变化即重建该录音句子（同 ID 内容替换后旧句子/旧摘要立即失效）；按项签名缓存 + 日期版本号 `dayVersions` 只重建受影响日期；某天无句子时清理该天遗留 digest（保存失败回滚，R02-B）；自动整理单飞循环：无论成功或失败退出前都重新同步索引并检查「等待重跑或输入版本变化」→ 继续循环（R03-A），整理某日不会消耗其他日期的变更（R03-B）；模型不可用时只刷新句子标记过期、不记自动失败，恢复可用（回前台 `refresh()` 重新调度）时对缺失或过期日期自动补整理（R03-C）；`organize` 不清空全局 `lastError`（R04）；提供 `hasPendingTranscription/hasFailedTranscription/hasUnfinishedTranscription/hasPartialTranscription` 供界面区分提示；演示模式仅由 `-seedTopicDemo` 开启，完全隔离真实存储/真实录音库/整理，仅内存演示 3 个话题（`-uiScenario topics` 不触发演示，空库时展示真实空态）。
  - `Phone/UI/TopicTimelineView.swift`：**默认首屏「话题」Tab**（`RootTabView` 4 个 Tab：话题 / 答应了什么 / 录音 / 复盘；`-showAudio`→录音、`-showReview`→复盘、`-showPromises`→答应了什么）。按天展示话题卡片：时间范围、时长、说话人、标题、摘要；有待办才显示「待办 N 项」区（含 `deadlineText`）；展开可看逐句原话（说话人/时间/文本）并点击回听（`AudioPlayback` 定位 `audioOffset`，文件缺失/演示数据给提示）；状态区分：整理中 / 失败重试（附旧快照说明；失败卡与整理中卡独立显示）/ 旧摘要过期只显示重新整理卡 / 只读存储恢复卡（备份并重建）/ 空态区分无可用日期、等待转写、转写失败、模型不可用（保留转写与回听，说明恢复方式）/ 部分转写待整理；已有快照时也显示会话完整性、复核提示及「仍在等待转写 / 转写失败 / 存在识别缺口 / 部分转写」提示；不再订阅 `AudioLibrary.shared`（由 `onAppear` 与回前台 `refresh()` 驱动刷新与补偿整理）。DEBUG `-scrollToTopic <n>`、`-expandFirstTopic` 仅用于截图定位。
  - `Phone/Services/WhisperTranscription.swift`：本机长录音转写引擎改为 **WhisperKit + Whisper large-v3（`large-v3-v20240930_626MB`，Core ML 端侧）**，首次下载约 620MB 到 `Application Support/WhisperKit`，之后离线；结果层做繁→简与半角→中文标点规整。**注意：不要用 `DecodingOptions.promptTokens` 强行要求简体**——实测会破坏时间戳（8.5s 音频词时间被压到 2.4s，审计失真），已改为结果层规整。**词级审计与质量（R09）**：segment 起止必须有限、非负、`end > start` 且不超 `音频时长 + 0.25s`；词级 start/end 必须有限且 `start >= lastEnd - 0.001`，乱序/越界词直接剔除，不计入覆盖也不作后续基准；低置信度（`probability < 0.35`）计入 `lowConfidenceRatio`；产出 `RecognitionQuality{hasReliableWordTiming, invalidWordCount, outOfOrderWordCount, lowConfidenceRatio, requiresSecondaryRecognition}`——无有效词时间、存在无效/乱序词或低置信度占比 > 0.4 时 `requiresSecondaryRecognition = true`，需 Apple 端侧二次补核（不再只写日志）。`LocalTranscriber` 在多个候选间按「完整且无需补核 > 可靠词时间 > 异常更少 > 覆盖率 > 低置信度更少 > 字数」比较；需补核时保留候选并继续尝试 Apple 端侧；Apple 补核仍不可用时 `PhoneLink` 不把该段标为完整（落盘/回传/日志统一使用同一最终完整度；补核链路的运行证据仍缺）。**缓存完整性（R10）**：每个模型目录校验 `config.json` 与三个 `.mlmodelc` 的 `model.mil/weights/weight.bin/coremldata.bin` 均为非空常规文件；存在 `athos-model-manifest.json` 时必须可解码、variant/repo 匹配且清单文件大小与磁盘一致，清单损坏判 `.damaged`；无清单但必需文件齐全视为旧缓存补写清单后迁移；枚举缓存只按 `repo/<目录名>` 一级目录（不依赖 `AudioEncoder.mlmodelc`）；仅对疑似缓存损坏的错误隔离（内存不足/中断/超时等临时错误直接报错），隔离移到 `Quarantine/<name>-<ts>`，隔离失败写 `athos-cache-damaged.marker` 排除原目录；下载先到 `Staging-<ts>`，完整校验后才移入规范目录（同名已存在则改名 `recovered-<ts>-<variant>`，移动失败写 `athos.whisper.stagingModelPath` 下次直接用），切换后再校验。已知：TTS 同音字「试点名单→是点名单」「付款周期→付款周七」仍存在，真实人声未验证；`large-v3_947MB` 质量更差已弃用。`LocalTranscriber` 在「本机转写」模式优先走 WhisperKit，失败/下载不可用时回退 Apple 端侧识别；只有 Apple 兜底路径才请求系统语音授权（WhisperKit 不需要；若已有 WhisperKit 候选且 Apple 未授权则返回候选）。`AudioLibrary.engineLabel` 新增 `whisperkit-large-v3 → WhisperKit 本机识别`；设置页文案已收敛为说明性表述（不再宣称相对 Apple 普遍更准）。
  - `Phone/Services/FoundationModelsTopicClient.swift`：语义整理客户端（iOS 26 `FoundationModels` 本机模型）；`TopicModelProvider` 统一可用性判断与不可用文案。本机 macOS 实测 `unavailable(deviceNotEligible)`，模拟器不可用，因此截图使用演示话题。
  - `Phone/Data/AppSettings.swift` / `AudioLibrary.swift` / `Phone/Services/PhoneLink.swift`：转写模式文案与引擎标签随 WhisperKit 更新；`AudioLibrary` 读取 sidecar 的 `schemaVersion/sourceDigest`，用源文件指纹（`TranscriptFingerprint.file`）判断已存转写是否仍对应同一音频——内容被替换即 `recordReplaced`、旧转写不再展示并重新转写，旧记录无 `sourceDigest` 时保守视为仍有效；`PhoneLink` 在重复投递/已转写提前返回分支也先合并保存 sidecar 再补发落地回执（R01-A）；`mergeSidecar` 仅当新值非空/有效（`wallEndedAt >= startedAt - 0.5`、`timelineSpans` 能构造非空 `ConversationTimeline`、`timeZoneID` 合法、`schemaVersion > 0` 等）才覆盖，同 ID 但 `digest` 不同不继承旧映射（R01-B）；`writeSidecar` 失败记 `lastSidecarError`/日志且**不发落地回执**（手表保留原件，R01-C）；主接收路径 sidecar 保存失败同样不发回执。
- **验证证据（2026-12-17，含 Round 2 整改后 Round 3 复跑；证据等级见 §13.2）**：
  - `make topiccheck` **113 项全过**（原 49 + Round 1 回归 37 + Round 2 回归 27：跨静默句尾/边界归属/墙上时间倒退 span、跨窗重复 ID/时间倒退/顶层数组拒绝、输出预算不截断、重试反馈短编号、跨窗最终语义核定与边界争议不合并不丢证据、否定/已完成/疑问/混合语义/数字与期限匹配、会话完整性指纹与提示压缩等）；`make promises` **303 项全过**；`make watchcheck` **202 项全过**；`make enginecheck` **14 项全过**；`make segmentcheck` **73 项全过**；`make gate` 通过。
  - 手机模拟器（iPhone 17e，iOS 27.2）带 WhisperKit 包 `xcodebuild` **BUILD SUCCEEDED**（需 `-skipPackagePluginValidation -skipMacroValidation ENABLE_USER_SCRIPT_SANDBOXING=NO -IDEPackageSupportDisableManifestSandbox=YES`；改 `project.yml` 或新增源文件后先 `xcodegen generate`；产物为 `build-phone-v2/Build/Products/Debug-iphonesimulator/Athos.app`）；Round 3 收尾（`PhoneLink` 重复投递分支与 `TopicStore` 演示开关调整）后再次 BUILD SUCCEEDED 并重装模拟器。
  - WhisperKit 模拟器实跑（DEBUG `-whisperProbe <Documents/Probe 下文件名>`，输出 `Documents/whisper-probe.txt`）：改造后复测 20s 两段 TTS 仍 `complete=complete gaps=0`，2 句时间 `1.38+8.42`、`12.46+7.24`；Round 2 缓存/质量审计重写后再测 `topic-test2.m4a`，日志显示从缓存目录加载 `whisperkit-large-v3-v20240930_626MB`，输出同上。审计覆盖按新规则 100%（只能说明现有规则下词级时间覆盖充分，**不能证明文字准确率 100%**）。TTS 已知同音字错误：「试点名单→是点名单」「付款周期→付款周七」；另测 `large-v3_947MB` 时标点全丢且整段并成一句，已弃用。真实中文多人对话/真实人声尚未对照验收。
  - 截图（已用最终构建重拍）：`docs/screenshots/v2-topics-first-draft/01-topics-home.png`（话题首页：演示模式提示、3 个话题、3 条待办）、`02-topic-expanded-sentences.png`（展开原话+回听入口）、`03-topic-no-action.png`（第三个话题无待办 → 不显示待办区）、`04-empty-state.png`（无演示参数的真实空态，`-uiScenario topics` 不再触发演示）。截图使用内存演示数据，非真实录音整理。
- **未完成 / 风险**：
  - ① 真实端侧语义整理未端到端验证：本机 macOS 与模拟器 `FoundationModels` 均不可用（`deviceNotEligible`）；Qwen3-4B/MLX 已于 2026-12-17 接入（见 §13.4），真机干净样例 smoke 通过，但**真实整日转写的话题整理仍未通过语义校验**（4B 模型在句子划分与待办证据上反复失败），因此第一稿仍未验收。
  - ② 说话人分离/本人声纹未接入，`TopicStore.makeSentences` 中 `speaker` 暂为 `.unknown`（演示数据除外）；语义保护因此更保守（未知说话人时必须出现第一人称「我/咱」支持才生成待办），可能漏掉真实本人承诺，且多人对话中的责任归属仍未经真实样本核对。
  - ③ WhisperKit 词级审计、`RecognitionQuality` 与候选质量比较已实现并模拟器复测，但真实人声准确率、回听定位与实际词时间一致性未人工对照；低置信度触发 Apple 补核、以及补核仍不可用时不标完整，目前只有逻辑/编译验证，未在模拟器或真机产出可核对证据；`R15` 性能优化仅做到按项签名缓存 + 日期版本号 + 受影响日期重建，主线程上的音频/繁简转换、全库扫描（每轮自动整理仍扫描全库）与大列表懒加载未系统压测；`R16–R21`（P2 建议，R17 建议提为 P1）未处理。
  - ④ 自动整理触发依赖模型可用；缺失/重复/旧协议提示进入模型与界面，但 **WatchLink 实际构造的发送对象目前不携带 `sessionID/sequence/timelineSpans/wallEndedAt/timeZoneID/schemaVersion`（Round 3 X02，录制端也未生成这些字段），真机 V2 元数据链路尚未成立**；跨天索引按手机当前时区划分日期（产品口径待定，R08）；同一会话跨天上下文已注入模型提示，其指纹已进入 `ConversationDigest` 过期判定与日期版本（X04 本轮修复），但真机跨天整理未验证。
  - ⑤ 删除录音后旧 digest 不再展示（快照按最新句子重建，无句子日期清空遗留 digest 并保存），同 ID 内容替换靠源文件指纹判 `recordReplaced`；但新增/删除/替换/重转的并发与落盘失败路径目前主要靠领域单测 + 代码审阅 + 模拟器冒烟，**iOS 侧 `AudioLibrary`/`PhoneLink`/`TopicStore`/`WhisperTranscription`/`LocalTranscriber` 尚无自动化单测或故障注入测试**（Round 2 报告第 6.1 节建议的依赖注入测试留待下轮），未做真机故障注入验证。
  - ⑥ 新增文件与改动均未提交、未推送（用户未授权提交）。

### 13.1 Round 1 审查整改记录（2026-12-17）

Codex Round 1 独立审查结论为「需整改」（阻断 P0 5 项 / 应修 P1 10 项 / 建议 P2 6 项，报告归档于 `docs/design/asr-topic-first-draft-review-round1.md`）。本轮整改：

- **R01 重转/接收覆盖 sidecar**：`SegmentDescriptor` 基础字段改 `var`；新增 `AudioLibrary.readSidecar/mergeSidecar`；`PhoneLink.accept` 与 `retranscribe` 合并已有 sidecar 保留 `sessionID/sequence/timelineSpans/wallEndedAt/timeZoneID/schemaVersion/digest`，新消息非空字段覆盖。
- **R02 旧摘要/待办错位或残留**：句子 ID 绑定 `#r<revision>`；原话指纹变化或算法版本变化 `isStale` → 快照整天空、隐藏旧摘要与待办；缺句话题整条跳过；删除/重转后录音库变化触发过期日期自动重整理（模型可用时）。
- **R03 自动整理竞争**：`organizeTasks` 单飞 + `needsReorganize` 待重跑；模型返回后重新同步索引并比对指纹，输入变化则丢弃旧结果用最新输入重跑。
- **R04 保存失败仍报成功**：`storeDigest` 返回 `Bool`，仅落盘成功才 `.ready`；失败回滚内存并显示具体原因；损坏记录备份失败如实提示并只读。
- **R05 真实语义整理闭环**：未接入 Qwen3（本轮不强制），但补齐服务层：短编号 `S1…Sn` 映射真实 ID；输入字符/句数预算 + 重叠窗口 + 跨窗同话题合并；输出标题/摘要/待办上限截断；解析/校验失败带问题说明有限次重试；模型不可用时界面明确说明保留转写与回听及恢复方式。**真实 Foundation Models 成功整理仍未验证（环境不可用）**，见上「未完成 / 风险」①。
- **R06 时间边界/span 校验**：边界归后一段起点、最后终点归最后一段 wallEnd；负起点/重叠 span 过滤；溢出安全处理。
- **R07 会话聚合/缺片**：`TopicStore` 接入 `ConversationSessionAssembler.assemble`，完整性 `integrity` 覆盖缺首片/重复/负序/缺 sequence/超大跨度溢出；缺片与旧协议提示进入模型提示词与页面提示（`TopicDaySnapshot.completenessNotes`）。
- **R08 跨天/时区**：句子按映射后的墙上时间归日；`AudioLibrary.Item` 保留 `timeZoneID` 并传入 descriptor；录音变化刷新所有涉及日期。
- **R09 Whisper 审计**：审计区间改用有效词级时间并校验有限性/范围/顺序；不再用 0.05s 兜底证明覆盖；无词时间/低置信度/异常与缺口结果保留候选、交 Apple 端侧补核并按质量比较；授权被拒时若有候选则返回候选。
- **R10 模型缓存完整性**：模型目录写 `athos-model-manifest.json` 清单+大小校验，必需文件校验；加载失败隔离缓存到 `Quarantine/` 并只重下一次；旧缓存无清单时在必需文件齐全下补写完成一次性迁移。
- **R11 状态表达**：话题页补齐 stale/failed/partial/等待转写/模型不可用/完整性提示状态。
- **R12 演示隔离**：`-seedTopicDemo`/`-uiScenario topics` 不读真实 digest、不订阅录音库、不写盘、整理操作被拒；演示数据自身必须通过新校验器。
- **R13 语义证据保护/演示数据**：新增 `TopicEvidenceGuard`（否定/未确定/疑问/对方证据、期限与待办/摘要中的数字与时间表达）；演示数据修订为无“排班系统”等无依据表述、第三话题改为纯闲聊无待办。
- **R14 领域边界**：重复句子 ID 抛错不崩溃；全 ignored 合法空话题；话题连续性校验；排序后重编 order/id；算法版本与估算标记进入过期判定；严格顶层 JSON 对象提取。
- **R15 性能（部分）**：按项签名缓存句子、只重建受影响日期与快照、合并录音库订阅刷新；未做异步化/懒加载/长录音峰值压测（列入下轮）。
- **未处理**：P2 `R16–R21`（Dynamic Type/VoiceOver、播放/删除停止同步、下载进度管理 UI、错误类型保真、待办跳证据、截图参数文档）留待下一轮。

### 13.2 Round 2 审查整改记录（2026-12-17）

Codex Round 2 独立复审结论为「需整改（CHANGES REQUIRED）」（报告 `docs/design/asr-topic-first-draft-review-round2.md`，请求 `docs/design/asr-topic-first-draft-review-request-round2.md`）：R04 核心关闭，R09/R13/R14 仍为 P0，R01–R03/R05 有残留；新增 N01–N05；R06–R08、R10–R12 有缺口；R15 允许下轮；R16–R21 为下轮建议（R17 建议提为 P1）。本轮按报告 A/B 清单整改：

**证据等级**：`[代码]` 代码路径已实现但无自动测试；`[单测]` 有确定性测试覆盖（本文件所列数字为 `make topiccheck` 等当前通过数）；`[构建]` 模拟器 `xcodebuild` 成功；`[冒烟]` 模拟器实跑/截图/探针；`[真机]` 真实设备（**本轮均无**）。同一行可同时标注；未标注的 B/C/D/E 项即未验证。

| 编号 | 整改内容 | 证据等级 |
|---|---|---|
| R01-A | `PhoneLink.accept`「同文件仍在转写队列」与「已转写过」提前返回分支先合并保存 sidecar（失败不发回执）并 `AudioLibrary.reload()`，再补发落地回执 | `[代码][构建]` |
| R01-B | `mergeSidecar` 仅新值非空/有效才覆盖 `wallEndedAt/timelineSpans/timeZoneID/schemaVersion/digest`；同 ID `digest` 不同直接采用 incoming，不继承旧映射 | `[代码][构建]` |
| R01-C | `writeSidecar` 返回失败原因并记 `lastSidecarError`/日志；主路径与提前返回分支保存失败均不发落地回执（手表保留原件） | `[代码][构建]` |
| R02-A | `AudioLibrary.Item` 带 `schemaVersion/sourceDigest/recordReplaced`；`reload()` 以源文件指纹对比已存 `sourceDigest`，同 ID 内容替换即不采用旧转写、状态回 `.pending` | `[代码][构建]` |
| R02-B | `TopicStore` 某天无句子时清理该天遗留 digest 并保存（失败回滚）；`availableDays` 不再返回空日期 | `[代码][构建][冒烟空态]` |
| R03-A | `runOrganize` 失败退出前同样重新同步并检查 `needsReorganize`/输入版本，变化则继续循环 | `[代码][构建]` |
| R03-B | `synchronizeIndex` 仅对真正被引用变化的日期递增 `dayVersions`，不再提前消耗其他日期变更 | `[代码][构建]` |
| R03-C | 模型不可用时不记自动失败；`refresh()`/回前台清理失败版本并重新调度缺失或过期日期 | `[代码][构建][冒烟空态]` |
| R04 收尾 | `organize` 不清空全局 `lastError`；新增 `resetCorruptStore()` 备份→清空重建→失败再置只读 | `[代码][构建]` |
| R05 | 未接入 Qwen3；真实 Foundation Models 在本机 macOS 与模拟器均不可用，仅确定性假模型验证服务层 | 真实设备未验证 |
| N01 | `merge` 去除 `Dictionary(uniqueKeysWithValues:)`；服务入口预检重复 ID 抛 `.validation(.duplicateSentence)` | `[单测]` |
| N02 | 共享句子同时命中多个已有话题视为边界争议，不合并；新句与待办证据按顺序距离就近归属 | `[单测]` |
| N03 | 跨窗话题/边界争议把初步结果交模型最终核定（≤3600 字整篇，否则按跨窗话题分组）；待办按正文去重并合并证据、期限以后窗为准；核定失败且边界争议时保留拆分结果写 `reviewNotes` | `[单测]` |
| N04 | 输出超预算（话题/待办数、标题/摘要/待办/期限长度）抛 `outputBudgetExceeded` 并带反馈重试，不再 prefix/截断；7 条待办用例触发错误并重试 2 次 | `[单测]` |
| N05 | 系统指令、完整性提示、重试反馈、预留输出全部计入预算；反馈只暴露窗口内 `S` 编号；去掉句子 600 字截断，输入行用完整 `yyyy-MM-dd HH:mm:ss` | `[单测]` |
| R06 | 句首精确边界归属（去掉 0.001 正向宽容，仅最后终点 ±0.001）；新增 `wallEndTime`（跨静默按时间定位/末段终点/无 timeline 标估算）；丢弃墙上时间倒退 span | `[单测]` |
| R07 | `sessionStatuses(for:)` 全库按会话聚合一次再投影到涉及日期；缺失状态带会话归属与压缩序号 | `[单测][代码]` |
| R08 | 句子携带 `timeZoneID` 并按采集时区渲染完整时间与解释相对时间；`sameSessionContext` 注入跨天同会话只读上下文；透传真实 `schemaVersion` | `[代码]`（仅提示词时区部分 `[单测]`） |
| R09 | `RecognitionQuality` + segment/词级边界与乱序剔除 + 低置信度比例 > 0.4 或时间不可靠即 `requiresSecondaryRecognition`；`LocalTranscriber` 按质量打分；补核不可用时不标完整 | `[代码][构建]`（无单测、无补核冒烟） |
| R10 | 模型目录必需文件非空校验、清单解码/大小校验、损坏 `Quarantine`（失败写 marker 排除）、下载到 Staging 校验后再切换（失败写 staging 覆写路径） | `[代码][构建][冒烟缓存加载]`（隔离/下载中断未注入） |
| R11 | 页面独立整理中/失败卡、只读恢复卡、复核提示、pending/failed/partial 分别提示；有可用句子不被未完成录音阻断；`canOrganize` 要求非只读且模型可用；空态文案安全展开 | `[代码][构建][冒烟空态]` |
| R12 | 演示仅 `-seedTopicDemo` 开启；话题页不再订阅 `AudioLibrary.shared`，`play` 仅查真实库且演示数据给提示；演示状态不读真实库 | `[代码][构建][冒烟]` |
| R13 | 语义保护增加已完成/撤回/拒绝标记、未知说话人必须第一人称支持、`15≠5` 数字边界、`周五≠下周五` 期限边界、待办双字词须与原话有共同表述；演示数据第二个话题责任归属改为本人并消歧 | `[单测]` |
| R14 | 服务入口校验重复 ID/非法偏移/非有限时间/时间倒退；顶层 JSON 数组拒绝；指纹加入 `wallEndTime/isEndTimeEstimated/timeZoneID/speaker`、模型 ID、会话完整性指纹、原始时区；算法版本 2 | `[单测]` |
| R15 | 仅完成按项签名缓存 + 日期版本号 + 受影响日期重建；全库扫描/主线程归一化/懒加载/压测留待下轮 | 部分，`[代码][构建]` |

**Round 3 复跑与遗留**：`make topiccheck` 113 / `make promises` 303 / `make watchcheck` 202 / `make enginecheck` 14 / `make segmentcheck` 73 / `make gate` 全过；模拟器构建成功、`-whisperProbe` 复测成功、4 张截图重拍（含真实空态）。Round 2 报告 B 清单中下列项**仍只有代码审阅、无确定性测试或模拟器注入证据**：23:57–00:07 跨午夜录音、同一会话跨午夜片序连续不误报缺片、采集时区与手机当前时区不同的端到端行为、删除唯一待办证据后的快照、JSON 损坏/读取失败/备份失败/编码失败/写盘失败各分支、模型清单损坏/截断/缺文件/隔离失败/下载中断、pending/failed/partial/stale/模型不可用/只读组合状态。真实设备 C/D 与上架 E 未做；R16–R21 未处理。iOS 侧状态机尚无自动化单测（Round 2 §6.1 建议）。

### 13.3 Round 3 审查结论与 Round 4 首批整改（2026-12-17）

Codex Round 3 复审结论仍为**「需整改（CHANGES REQUIRED）」**（报告 `docs/design/asr-topic-first-draft-review-round3.md`，请求 `...-request-round3.md`）。肯定句首/句尾独立时间映射、全库会话聚合、持久化回滚、低置信度进入补核路径、乱序词剔除、重复 ID 入口校验、取消静默截断、短输入最终核定与演示隔离；同时新增 P0/阻断发现：

| 编号 | 发现 | 本轮（Round 4 首批）状态 |
|---|---|---|
| X01 | 长对话分组核定 `consolidateGroups` 只删后续成员、未删第一个旧话题 → 确定性重复覆盖 | **已修复**：删除全部成员旧话题再于最小原位置插入新结果；只替换完整落在组内的话题、清掉组内旧 ignored；新增 2 项强制分组测试（4 窗口合并 + 分组重拆为两话题，每句恰好覆盖一次）`[单测]` |
| X02 | 手表生产发送链路（`WatchLink.readInfo` 及录制端）未生成/传递 `sessionID/sequence/timelineSpans/wallEndedAt/timeZoneID/schemaVersion` | **未修复**（需改录制端会话/片序/span 维护、sidecar 与 `WatchLink` 传输）——链路确认缺失，HANDOFF 已如实改写 |
| X03 | 已转写重复投递保存 sidecar 后未 `reload`；sidecar 失败仍可能向即时通道回 `ok=true`；无摘要时内容一致性判定不足 | **部分修复**：`accept` 改为返回 `Bool`，即时通道 `ok` 取真实接收/保存结果；已转写分支补 `reload()`；**未修**：无摘要时按实际音频内容比对、安装前后摘要核验、历史无摘要/摘要读取失败的显式三分状态 |
| X04 | 跨天上下文未进入输入指纹、`isStale`、版本与分组核定；上下文按默认时区格式化；固定取最早 1200 字 | **已修复**：`ConversationDigest.contextFingerprint` + `isStale(contextFingerprint:)`；`TopicStore` 计算按边界最近的跨天上下文（各自采集时区、双向各取至 1200 字），进入 `dayVersions`/同步指纹/整理前后比对；分组核定透传 `extra` 与上下文指纹 `[单测][构建]` |
| X05 | 语义保护仍可错判责任人（「你明天把名单发给我」）、动作对象（「采购合同→提交采购合同」）、否定（「不发」）、单位（5 万元→5 元）、期限方向（周五之后→周五前）、撤回句仅靠模型主动引用 | **未修复**：需要结构化语义抽取与冲突校验（责任人/言语行为/动作/对象/状态/数量/时间/证据），不是继续扩词表；本轮未动，仍为 P0 |
| X06 | 录音目录读取失败被当作空目录 → `purgeOrphanDigests` 误清有效派生数据 | **已修复（核心）**：`AudioLibrary.readState`（loaded/failed）扫描失败保留上次索引；`TopicStore.refreshFromLibrary` 在读取失败时直接保留索引与快照、不清理；**未修**：删除单条证据（日期仍有其他录音）后的依赖失效只靠过期隐藏/整日清理 |
| X07/N05 | 请求预算未计跨天上下文、核定草稿/初步话题、时区说明等；单句超长直接装入；分组证据越界 `?? id` 暴露内部 ID | 未修复（P1） |
| X08 | 页面移除录音库订阅后纯状态变化（pending→failed 等）可能不刷新；替换后失败优先于待转写 | **部分修复**：`AudioLibrary.reload` 状态判定改为失败优先于 `.pending`；`TopicStore.stateRevision` 每次同步/刷新递增供界面重算；**未修**：未按日期聚合发布页面状态、失败记录未绑定音频身份 |
| X09/R10 | 清单未要求覆盖全部必需文件；无清单旧缓存可凭截断权重补写有效；缺文件只忽略不隔离；宽泛损坏判断；隔离与 marker 双重失败；`isCompleteCache` 隐式写清单 | **部分修复**：清单必须覆盖全部必需文件；缺必需文件的规范目录判 `.damaged`（暂存目录仍 `.incompleteDownload`）；`isCompleteCache` 只读（无清单直接 false）；隔离与 marker 都失败时进程内排除该目录；**未修**：下载中断暂存清理、临时错误误隔离词表收窄、可信来源大小/摘要 |
| R06 收尾 | `wallEndTime` 超出最后 span 终点仍可能返回前段终点；`TopicStore` 句尾需保留估算标记 | **已修复**：越界/早于首段/不在空洞之间返回 nil 走估算；新增 2 项测试 `[单测]` |
| R09 收尾 | Apple 候选无质量统计默认最优；无效 segment 的词仍计覆盖；日志仍按 `audit.completeness` 报「转写完整」 | **部分修复**：未知质量不再默认最优（reliableTiming=0、异常=1、低置信度=0.5）；`PhoneLink` 日志改用最终 `complete` 三态；**未修**：`allWords` 在过滤无效 segment 前生成、句子级顺序校验 |
| R14 收尾 | 指纹秒级截断、`Int(Double)` 溢出风险；模型 ID/上下文/音频摘要未入 stale；`modelID` 未比较 | **部分修复**：指纹改安全毫秒精度编码（`nan`/`huge±` 兜底）、入口检查 `wallEndTime` 有限与派生结束时间溢出；**未修**：输入音频内容摘要入 stale |
| R12 收尾 | `TopicStore.recordedDays()` 无演示防护（无调用点） | **已修复**：删除未使用方法 |
| R03 调度 | 失败保存/写盘失败路径未登记 `autoFailureVersion`、调度注册窗口等 P1 | 未处理 |
| R13 语义 | 同 X05，仍为 P0 | 未修复 |

**Round 4 首批复跑结果**：`make topiccheck` **121 项全过**（新增 8 项 Round 3 回归：分组覆盖、上下文指纹 2 项、越界句尾 2 项、亚秒/极值指纹 2 项）；`make promises` 303 / `make watchcheck` 202 / `make enginecheck` 14 / `make segmentcheck` 73 / `make gate` 全过；手机模拟器 `xcodebuild` **BUILD SUCCEEDED**（未重装/未重拍截图）。

**尚未关闭的阻断（下一轮必须继续）**：X02 手表 V2 元数据生产链路（录制端+`WatchLink`+消息测试 T03）；X05/R13 结构化语义证据与撤回保护（T07）；X03 剩余内容身份核验与三态（T01/T02）；X07 完整请求预算；以及 Round 3 报告 §9.1 的 T01–T13 状态机/故障注入测试组（`PhoneLink`/`AudioLibrary`/`TopicStore`/`LocalTranscriber`/`WhisperTranscription` 目前仅 `[代码][构建]`）。真实设备 C/D、R15 完整性能、R16–R21 仍按 Round 3 意见延后。**第一稿正式验收仍未通过，暂不可上架。**

### 13.4 本机语义模型（Qwen3-4B/MLX）接入记录（2026-12-17，版本 1900261217）

背景：iPhone 15 Pro Max 提示「本设备不支持 Apple Intelligence」（`deviceNotEligible`），语义整理不可用。用户确认接入不依赖 Apple Intelligence 的本机模型：**Qwen3-4B（4bit）/ MLX**，模型缓存在 App 内；用户指令「好，对接」。

**依赖与构建**
- `project.yml` 新增包：`mlx-swift-lm`（from 3.33.0，解析 mlx-swift 0.33.1 / swift-syntax 603.0.2）、`swift-huggingface`（from 0.9.0 → 0.13.0）、`swift-transformers`（from 1.3.0 → 1.4.0）；`AthosPhone` 新增产品 `MLXLLM`、`MLXLMCommon`、`HuggingFace`、`Tokenizers`，本轮再加 `MLXGuidedGeneration`（内置 C++ XGrammar）。**没有引入 `MLXHuggingFace` 宏及 FoundationModels 适配**，下载/分词/模板桥接手写在 `LocalTopicModelClient.swift`。
- 构建前置：Xcode 27 缺 Metal Toolchain 时先 `xcodebuild -downloadComponent MetalToolchain`（曾报 `error: cannot execute tool 'metal' due to missing Metal Toolchain`）；编译需 `OTHER_SWIFT_FLAGS='$(inherited) -disable-sandbox' -skipPackagePluginValidation -skipMacroValidation ENABLE_USER_SCRIPT_SANDBOXING=NO -IDEPackageSupportDisableManifestSandbox=YES`（依赖解析同样需 `-IDEPackageSupportDisableManifestSandbox=YES`，分包目录 `-clonedSourcePackagesDirPath build-phone-v2/SourcePackages`）。缺 `$(inherited)` 会丢包内 flags 触发 `swift-collections … no such module 'Builtin'`；不加 `-disable-sandbox` 报 `SwiftMacros.TaskLocalMacro could not be found`。
- 真机 `generic/platform=iOS` Debug **BUILD SUCCEEDED**，App 约 121 MB（Debug，含 XGrammar）；安装到 15 PM 成功（`devicectl device info apps`：`com.kakaqiang.athos.phone 1900261217`）。加入 `MLXGuidedGeneration` 后未重编模拟器目标。

**模型与存储**（`Phone/Services/LocalTopicModelClient.swift`，新建）
- 模型：`mlx-community/Qwen3-4B-4bit`（revision `main`），`model.safetensors` 2,263,022,529 字节（约 2.11 GiB；连同 tokenizer 提示「约 2.3 GB」）；完整性要求 `model.safetensors`（或 `model.safetensors.index.json`）+ `config.json` + `tokenizer.json` + `tokenizer_config.json`。
- 目录：App 私有 `Application Support/LocalTopicModel`（`isExcludedFromBackup`），HF 缓存布局 `models--mlx-community--Qwen3-4B-4bit/snapshots/<commitHash>/` + `installed.json`（`{modelID, revision, commitHash, installedAt}`）；仅当清单存在且快照文件齐全才算已安装，否则回到未下载。
- 下载：`HubClient` + `HubCache` 调 `downloadSnapshot(of:kind:revision:matching:progressHandler:)`（`*.safetensors/*.json/*.jinja`），完成后写清单；**载入始终走本地快照离线路径**（`LocalSnapshotDownloader` + `LocalHuggingFaceTokenizerLoader`，不经网络）。分词由 `Tokenizers.AutoTokenizer` 经自写 `HuggingFaceTokenizerBridge` 适配到 `MLXLMCommon.Tokenizer`（含 `applyChatTemplate`）。
- **本机下载路径（用户在设置里点「下载模型」）尚未在真机端到端验证**：本次真机验证的模型快照是用 `devicectl device copy` 推入容器的；`downloadSnapshot` 的网络下载只做过代码审阅（模拟器曾因沙箱网络 TLS 失败，非代码路径）。

**运行时**（`LocalTopicModelEngine` actor / `LocalTopicModelStore` @MainActor）
- 单飞载入、生成门（串行，不并发推理）、在途计数；退后台时标记 `wantsUnload`，仅当没有生成任务时释放容器；回前台解除；删除模型时等待载入结束再丢弃容器并清空目录。
- **内存修复（关键）**：MLX 默认缓冲池上限随设备内存，首次生成后第二次请求开始即被系统 `SIGKILL`（`--console` 打印 `App terminated due to signal 9`）。现设置 `Memory.cacheLimit = 256MB`，载入前后与每次生成后 `Memory.clearCache()`；日志记录 active/peak/cache：载入 active≈2159 MB，生成期 peak≈2782–2841 MB，稳定不再在正常生成中被杀。一次长时间无人值守运行（18:29 请求未完成、18:48 结束）仍出现 signal 9，期间设备锁屏/退后台，原因未取证（可能为挂起后回收）。
- **约束解码（关键）**：接入 `MLXGuidedGeneration`（XGrammar），按 `TopicDigestDraft` 的 JSON Schema 约束每个 token；`LocalGuidedGrammar` 缓存 `GrammarTokenizer` 与编译好的 `GrammarConstraint`（每次 `freshMatcher()`），并传 `enable_thinking: false`、贪心（`temperature 0`）、`maxOutputTokens = 1600`。此前 Qwen3-4B 4bit 在多话题输出时频繁缺 `{`/括号错位/缺必填字段导致 JSON 解析失败（日志样例：`{"topics":[{"title":"会议安排",…},"title":"工作进展",…`），约束解码后**不再出现 JSON 语法/结构错误**。
- 日志（`LinkLog`，`Documents/link.log`）：模型载入/就绪/请求开始/请求完成（耗时、输出字数）/失败、内存快照、话题整理开始/完成/失败；DEBUG 下解析或校验失败写模型原始输出开头 240 字（`TopicDigest` 内，仅 DEBUG）。
- **供应商与界面**：
  - `TopicModelProvider`（@MainActor）：已安装本机模型 → `LocalLLMTopicClient`；否则 iOS 26+ 且 FoundationModels 可用 → `FoundationModelsTopicClient`；否则按状态抛 `localModelNotDownloaded / localModelDownloading(percent) / localModelFailed(reason)`。文案改为「本机语义整理模型（Qwen3-4B，约 2.3 GB）…」，引导到「设置 → 语义整理」下载。
  - `SettingsView` 新增「语义整理」区：说明（Qwen3-4B（4bit）用 MLX 在本机运行，不依赖 Apple Intelligence，原话不出手机）、未下载/下载进度条/载入/已就绪·离线可用/失败原因、下载模型（约 2.3 GB）/重试/删除本地模型（确认对话框，删除后话题整理停用、已整理记录保留）；模型就绪时 `TopicStore.shared.refresh()`。
  - `TopicTimelineView` 在有原话但模型不可用时显示「本机语义模型尚未就绪」卡（下载/进度/重试），就绪时刷新；空态文案说明转写与回听仍可用。
  - DEBUG `-smokeTopicModel`：独占模型队列（`TopicStore` 自动整理在 smoke 模式下跳过），写入 `Documents/topic-model-smoke.txt`（OK/ERROR + 原始输出 `RAW(xs):` + 最终 digest JSON）；样例为 6 句第一人称承诺对话。
- **冷启动修复（真机实测发现）**：默认首屏「话题」Tab 不调用 `AudioLibrary.reload()`，冷启动 `items` 为空 → 首页无内容也不自动整理（之前只打开过录音/承诺页才会加载）。现 `TopicStore.init` 与 `refresh()` 开头先 `AudioLibrary.shared.reload()`；真机上冷启动即可看到 3 个有转写的日期并自动排队整理。
- **真机验证结果**（iPhone 15 Pro Max，iOS 27.2.1，`00008130-001211900EF8001C`）：
  - smoke（约束解码版）：`OK model=mlx-qwen3-4b-4bit elapsed=63.5s topics=3`（RAW 41.4s，整理 22.1s），3 个话题通过校验并落盘；该次最终 digest 的 `actionItems` 为空数组（模型第二次生成未输出待办；RAW 输出里有 2 条待办）。此前非约束版 smoke 为 `OK … 59.0s topics=3`。
  - 真实数据（设备上已有 SpeechAnalyzer 转写共 516 句：12/11 17 句、12/15 330 句、12/17 169 句）：App 自动整理 3 天，体验证全失败，3 天均显示「整理结果未通过证据校验」。失败原因（约束解码后全部可解析）：摘要写了原话没有的数字「11」；句子编号重复（S1/S9/S10 被重复使用）；话题跨过别的话题句子（非连续 S4/S10/S11）；待办证据含否定/未确定表达。单次模型生成 24–146 s（多窗口、重试叠加，后期明显受发热/降频影响），3 天合计 7 分钟以上；峰值内存 2.84 GB 未崩。
  - 模拟器：MLX Metal 设备名为 null，一进入推理即 `SIGABRT`（`~/Library/Logs/DiagnosticReports/Athos-2026-12-17-175315.ips`），**模拟器不能验证真实推理**；只验证了 UI 状态（把快照+`installed.json` 放入模拟器容器显示「已就绪·离线可用」，移走清单显示未下载）。
- **结论与遗留**：MLX 对接、下载入口/状态机、约束解码、内存与冷启动修复、真机 smoke 通过；但**真实整日转写的自动整理未通过**——4B 4bit 模型难以同时满足「句子不重不漏且连续成话题 + 待办证据严格语义校验」，且整日多窗口串行耗时不可接受。下一步需产品/设计决策：把本地模型改为两阶段（先约束输出连续话题划分/标签，再按话题小批量生成标题摘要与待办，或改用更易校验的结构）；或调整/拆分 X05 语义校验规则；并补真机下载路径验证与性能压测（/tmp 中模拟器截图 `settings-ready.png`、`settings-notdownloaded.png` 未入 docs）。本轮未关闭 Round 4 阻断（X02/X03/X05/X07/X09、T01–T13）。

### 13.5 两阶段话题整理（v3）、断点续跑与调度收敛（2026-12-17，版本 2100261217）

**为什么 v2 会一直显示「正在按聊天话题整理这一天的转写」**（用户报告，要求根本解决）
- 一次性整篇 JSON 草稿被 `TopicDigestValidator` 反复拒绝（结构性）：话题跨句/句子编号重复、摘要编造原话没有的数字/时间、待办证据含否定或未定；每窗最多 3 次 × 多窗串行，真实 169/330 句数据单日 7 分钟以上仍不通过。
- `TopicStore.refresh()` 每次进页面/回前台/重启都清 `autoFailureVersion`，失败的日子被反复重排重跑。
- 设备自动锁屏挂起或长 prompt 内存峰值被系统回收（`signal 9`），没有断点 → 下次整日从头再来。

**两阶段管线（`Shared/Domain/TopicDigest.swift`，`TopicDigestValidator.currentAlgorithmVersion = 3`，旧 v2 digest 全部视为过期）**
1. 阶段一「逐句标签分段」：每窗只让模型输出 `{"labels":["N","K","I",…]}`；`segmentationJSONSchema(count:)` 固定 `minItems=maxItems=句数`、`enum ["N","K","I"]`，约束解码保证 JSON 合法；`parseSegmentation` 归一化大写并校验数量/取值。`topicGroups` 确定性归一化：`N` 开新话题、`K` 延续（前面为空视为开始）、`I` 忽略；整窗全为 `I` 是合法结果（这一窗全是寒暄/噪声，全部进入 `ignoredSentenceIDs`，不生成内容也不判失败），超过 `maxTopicsPerWindow` 时合并相邻句数最少的一对，保证不重不漏——**连续性不再依赖模型自己写对编号**。
2. 确定性跨窗合并 `mergePartitions`：共享重叠句的话题并成一个；一窗中的话题同时命中多个已有话题（边界争议）时**不强行合并**，未覆盖的新句按与各话题的时间距离就近归入并置 `boundaryConflict` → 复核提示「跨段话题边界存在争议，已按时间就近保留不同话题，请复核」；最后安全修复：某话题句子之间夹着别的话题句子时按断点拆开（`I` 忽略的句子不算断点）。不再调用模型做「整体/分组语义核定」。
3. 阶段二「单话题内容」：每个合并后的话题只给它自己的连续原话（`S1…` 重新编号），schema 为 `title / summary / actionItems[{text, evidenceSentenceIDs, deadlineText?}]`；`validateSingle` 逐话题校验，`checkContentBudget` 校验标题 24 / 摘要 160 / 待办正文 60 / 期限 24 字 / 最多 6 条（`outputBudgetExceeded` 走重试/降级，不静默截断）。
4. 重试与降级（`makeTopic` / `salvageContent`）：解析/生成失败按 `maxAttempts`；校验类失败最多再试 1 次（`attempt >= min(2, maxAttempts)` 即降级）。降级时标题/摘要用 `repairedText`（丢掉含无依据 token 的分句、按完整分句截断），修不出改用 `excerpt` 原话摘录（`tokenSafePrefix` 不截断数字）；待办逐条校验，先尝试去掉无依据期限、再按证据分句修正正文，仍不过则略去；每条降级写入 `reviewNotes`（如「第 n 个话题有 k 条待办未通过证据校验，已略去」）。单条坏待办不再拖垮整天。
5. 提示词：`segmentationMarker/contentMarker`、`segmentationSystemInstructions/contentSystemInstructions`、`segmentationUserPrompt/contentUserPrompt`；`requestOverheadCharacters` 取两套系统指令较长者。**内容阶段原话行不带时间戳**（`includeTimestamp: false`）：真机实测模型会把行首 `2026-12-17 10:00:00` 抄进 `deadlineText`，被证据校验判「期限无依据」。
6. 证据规则（`TopicEvidenceGuard`）：按分句 `splitClauses` + `sentenceVerdict`：硬否定/撤回/取消/已完成出现在任何分句 → 整句不可作证据；弱疑问（是否/能不能/要不要…）被探究动词（确认/检查/看看/判断/评估…）支配时是承诺内容（「确认测试数据是否过滤」不再误判为未定），未被支配或整句疑问才算未定；含「我/咱」+ 肯定表述且无否定/已完成/软不确定的分句才算支撑。「周五 vs 礼拜五」「六个 vs 6个」这类同义写法由 `containsSemanticToken` 归一化（礼拜/星期→周、周天→周日、中文数字 ⇄ 阿拉伯数字），「周六」里的「六」不再被当作数量。
7. 协议与运行时：`TopicLanguageModel` 新增 `complete(system:user:jsonSchema:)`（协议扩展默认忽略 schema 兼容 Foundation Models）；`LocalGuidedGrammar` 按 schema 字符串缓存 `GrammarConstraint`（FIFO 6）；`LocalTopicModelStore.complete(system:user:schema:)`；`LocalLLMTopicClient` 两套方法都实现，本机模型必带 schema。
8. 断点续跑：`TopicDigestService.organize(…, checkpoint:onCheckpoint:)` + `OrganizeCheckpoint{partitions, topics}`，每完成一个分段窗口/一个话题回调保存；`TopicStore` 写 `Documents/topic-organize-checkpoint-<dayKey>.json`（每天一份，内容含 dayKey + 输入指纹 + 算法版本 + modelID），同天同指纹同版本同模型才续跑并跳过已完成分段与话题，落盘成功后删除；断点里引用了不存在的句子时丢弃该窗及之后的断点重算。窗口预算保持默认 3200 字符/窗：实测放大到 5200 后单窗 29 句、内容提示 ~6000 字，KV cache 峰值超过 3GB 被系统 `signal 9` 回收，而且分段总耗时几乎不变（每窗耗时随字数线性增长）。

**调度、进度与防中断（`Phone/Data/TopicStore.swift`、`Phone/UI/TopicTimelineView.swift`、`Phone/UI/SettingsView.swift`、`Phone/App/AthosPhoneApp.swift`）**
- `refresh()` 不再清 `autoFailureVersion`：进页面/回前台/重启不重跑失败版本；`modelDidBecomeReady()` 清空失败标记并刷新（模型就绪触发）。
- `scheduleAutoOrganize()` 一次只启动一天：优先 `preferredDay`（当前查看日期，`focus(on:)` 设置），其余从新到旧；`runOrganize` 收尾释放任务后再调度下一天。**真机实测发现并修复竞态**：`scheduleAutoOrganize()` 只创建 `Task { organize(day:) }`，`organizeTasks` 要等 Task 实际执行才登记；连续多次调用（onAppear + 刷新 + 模型就绪）会在登记前排下多天，不同日期的 `organize(day:)` 各自建任务并行跑——日志出现 12/17 的「第 18 个话题」与 12/15 的「分段完成 17 句」交错、两天共用模型互相排队且共用一份断点文件互相覆盖。修复：`organize(day:)` 在登记前加任意日期互斥 `guard organizeTasks.isEmpty else { return }`（同日仍走 needsReorganize 等待路径），并由当前任务收尾后的 `scheduleAutoOrganize()` 按优先级重新调度；断点文件改为按天命名，互不覆盖。
- `organizingProgress: [Date: String]` + `progress(for:)`：整理卡显示「正在切分话题：共 N 段原话」「正在切分话题（x/n）」「正在合并跨段时间线」「正在整理话题（i/total）」「正在校验整理结果」，不再只是一句无进度的文案。
- 整理期间 `UIApplication.shared.isIdleTimerDisabled = true`（`refreshIdleTimer()` 在任务登记/收尾/回前台同步），避免自动锁屏把 App 挂起/回收导致半途而废；整理结束恢复系统自动锁屏。

**验证**
- 回归：`make topiccheck` **165 项全过**（v3 两阶段、证据同义写法、断点续跑、进度回报等）；`make promises` **303 项全过**。
- 真机（iPhone 15 Pro Max，`00008130-001211900EF8001C`，iOS 27.2.1）：Debug 设备构建成功并安装（`com.kakaqiang.athos.phone 2100261217`）。
  - smoke：`OK model=mlx-qwen3-4b-4bit elapsed=118.1s topics=3`（最终 digest `algorithmVersion: 3`）。
  - 真实数据三天结论（`conversation-topics-v2.json` 17→51 KB，三天 `algorithmVersion: 3` 全部落盘；整理完成后断点文件已删除，无任何 date 再被自动重排）：**12/11** 4 话题 / 3 待办 / 忽略 8 句 / 0 条复核提示（22:27:58→22:30:03，约 2 分钟）；**12/17** 22 话题 / 19 待办 / 忽略 10 句 / 11 条复核提示（1 条跨段边界争议 + 10 条降级），22:01:37→22:23:27 约 21 分 50 秒（18 窗分段到 22:07:13 约 5.6 分钟，其余为 22 个话题内容）；**12/15** 330 句 51 话题 / 29 待办 / 忽略 106 句 / 17 条复核提示（1 条争议 + 16 条降级），22:23:27→23:05:41 约 42 分钟（其中 22:23:27→22:27:58 第一次在分段窗被模型全标 `I` 判失败；修复全 `I` 合法并重启后「从断点继续 2026-12-15：已完成分段 9 段」续跑，22:38:33 分段完，22:38:34→23:05:41 生成 51 个话题）。逐话题内容 13–40 秒/次（单话题校验不过最多重试 1 次后降级），内存 active≈2159 MB、peak≈2778–2880 MB，整理期间前台常亮、进程不再被回收。
  - 其他：`-smokeTopicModel` 与手动重试互不干扰；真机首次在 5200 预算/无互斥版本上复现并修复了两个只在真机长跑出现的问题（prompt 过长被 `signal 9` 回收；`scheduleAutoOrganize` 连续调用导致两天并行整理、共用断点互相覆盖）。**仍未验证**：App 内下载模型路径；模拟器目标的本轮构建；Round 4 阻断项（X02/X03/X05/X07/X09、T01–T13）未关闭。

### 13.6 话题粒度改为「一场连续对话 = 1 个话题」+ 长话题分段汇总（v4，2026-12-17，版本 2300261217）

**为什么 v3 仍被用户反馈「拆得太零碎」「语义不完整」**
- 阶段一让模型逐句判断 N（新话题）/K（继续）：「同一件事被别的事情打断、回来标 N」「不同对象、不同目标的两件事不要合并」→ 一场会议谈 3 个问题就切成 ≥3 个话题；3200 字预算下每窗才 10 句左右，窗口内模型还给 3–12 个 N，12/15 330 句被切成 51 个话题（约 20 个只有 1 句，如「去向确认」「宫保基地另一个小馄饨」「未知说话人提到N」）。
- 内容阶段只给单个碎片话题的原话，标题/摘要只能复述碎片；模型把 106 句（12/15）标 I 忽略，其中不少是含有信息的原话（如「只要是我们核准给他一根网线，他就只能装一根网线对吧」），语义进一步残缺。

**v4 管线（`Shared/Domain/TopicDigest.swift`，`TopicDigestValidator.currentAlgorithmVersion = 4`，旧 v3 digest / 断点一律过期）**
1. 阶段一改名实为「保留/忽略」：schema `labels` 仍为固定长度数组，`enum ["K","I"]`（`parseSegmentation` 把旧标签 `N` 兼容成 `K`）；提示词明确「话题边界不由你决定，同一场连续对话谈多个问题/换说话人/被打断都算一个话题」；只过滤纯语气词/附和；拿不准/含信息/转写不完整一律 K。`segmentWindow` 返回该窗保留句 `[[ids]]`（全忽略为 `[]`）。
2. 确定性兜底 `TopicEvidenceGuard.isIgnorableFiller`：模型标 I 的句子只有去掉标点空白后能完全由寒暄短语表（嗯/好的/对/谢谢/稍等/收到…）拼出才真的忽略；含数字/ASCII 字母/实词（如「好的，继续吧」「36.40」「周五四个人开会」）一律保留，不再把有内容的原话当噪声丢掉。
3. 确定性时段归并 `TopicDigestService.topicBlocks(sentences:partitions:maxGapSeconds:)`：各窗保留句取并集（重叠窗不重复），按时间顺序：相邻保留句的静默间隔（前句句尾 `endWallTime` 到后句句首 `wallTime`）≤ `TopicDigestBudget.maxConversationGapSeconds`（默认 900s = 15 分钟）就归入同一话题；超过才开启下一话题（另一场会议/另一段独立对话）；未保留句进入 `ignoredSentenceIDs` 不打断话题。这样一场会议谈几个问题、模型标多少 N 都只产出 1 个话题；12/11 测试录音间隔 >15 分钟仍会拆开。旧的 `topicGroups`/`mergePartitions`（共享重叠句合并 + 边界争议保留不同话题）不再使用并已删除。
4. 阶段二长话题分段：`contentChunks` 按内容请求字符预算（系统指令 + 输出/反馈预留 + 完整性提示 + 160 余量；行长度按无时间戳的 `contentLineCharacterCount`）和 `maxSentencesPerContentChunk`（默认 40）切成不重叠的段。每段复用 `makeTopic`（提示带 `【分段整理】第 x/N 段`，只给本段原话；逐段校验、最多重试一次、失败 `salvageContent(subject:)` 降级，复核提示写「第 n 个话题第 c 段…」）。段内容草稿存入 `OrganizeCheckpoint.chunks`，每段完成即回调落盘，续跑按 `sentenceIDs` 精确复用，不重做已完成段。
5. 分层汇总 `synthesizeHierarchically` + `synthesizeOverview`：每批最多 `maxOverviewBatchSize`（默认 8）段标题/摘要交给合成提示（新 `synthesisMarker/synthesisSystemInstructions/synthesisJSONSchema/parseOverview`），输出整话题总标题/总摘要并校验预算与证据 token（校验范围是该批对应的原话）；批数超过上限就逐层汇总到只剩一个，保证请求始终很短、不会把几十段摘要一次塞给 4B 模型。单批失败按反馈重试一次，仍失败确定性降级：`repairedText` 修复 → `combineChunkSummaries` 各段摘要合并 → `excerpt` 原话摘录；总标题回退各段标题 → 摘录；写明「第 n 个话题的总摘要未通过校验，已…」。
6. 跨段待办：按时间顺序合并各段通过校验的 actionItems，完全相同的（text/evidence/deadline）去重，超过 `maxActionsPerTopic`（6）的略去并提示；最终整话题再 `validateSingle`，不过走 `salvageContent` 降级，不让整天失败。单段话题（≤ 1 段）仍走原来的单次内容生成 + 校验路径。
7. 语义完整性：内容提示明确「综合全部原话、覆盖本（段）话题主要事项，不要只写开头或某一句；语音转写可能有同音错字/漏字，结合上下文用通顺完整说法概括，同音错词可按上下文写对，但不得改数字/日期/人名或添加原话没有的内容；标题不要照抄碎片、不要写「未知说话人提到N」」；摘要默认上限 160→200 字、`reservedOutputCharacters` 600→700。`semanticTokens` 周几正则修正为 `(?:下|上|本|这)?(?:周|礼拜)[一二三四五六日天]`，「下周一」「下礼拜一」是完整 token，不再被截成「周一」误判未支持。
8. 进度文案：`正在识别原话：共 N 段窗口` → `正在识别原话（x/n）` → `正在按时段归并话题` → `正在整理话题（i/total）` →（长话题）`正在整理话题（i/total） · 第 c/m 段` / `· 汇总总标题与摘要` → `正在校验整理结果`；`TopicStore` 断点结构随 Codable 自动包含 chunks，落盘成功仍清除断点文件。

**验证**
- 回归：`make topiccheck` **176 项全过**（v4 纯逻辑：保留/忽略归一化、寒暄兜底、时段归并/阈值边界、内容分段不重不漏且不超预算、长话题 3 段提炼+汇总、汇总编造时间重试后降级为各段摘要合并、分层汇总、分段断点续跑、跨段待办合并/去重、证据同义 token 与下周一修复；v4.1 新增「待办证据不成立时跳过整段重试并直接降级略去」）；`make promises` **303 项全过**；`make watchcheck` 202、`make segmentcheck` 73、`make enginecheck` 14、`make gate` 全过。
- 真机 v4（iPhone 15 Pro Max `00008130-001211900EF8001C`，构建 Debug 安装 `com.kakaqiang.athos.phone 2300261217`）：
  - **12/17（169 句）**：旧 v3 为 51 个碎话题（含「未知说话人提到N」「宫保基地另一个小馄饨」「去向确认」等 1 句碎片）；v4 整理完成 **2 个话题**、待办 6 条：第 1 个话题 2 句（09:25「周五找小张开会、周六跟麦克碰头」），第 2 个话题 167 句（10:00–10:51 整场会议，标题「项目协作与技术进展讨论」，摘要 167 字覆盖加工商/CD 问题追踪、MAU/知识命中率数据、官网推进、线索处理、AI 技术可靠性、AB 测试、任务分工、会议时间调整、用餐、抽签规则与价格异常等主线）。2 个话题按设计切分：09:25 那 2 句与 10:00 会议相隔 35 分钟 > 15 分钟静默阈值，属两场对话。
  - v4 真机暴露的问题（已由 v4.1 修复）：① 12/17 耗时 **26 分 49 秒**（阶段一 28 窗约 6 分钟；阶段二 21 段每段 25–30 秒，其中 18 段因待办证据校验失败重试一次——16 段第 2 次仍失败后降级、2 段第 2 次通过，耗时几乎翻倍）；② 单话题待办上限 6 条，合并后略去 13 条已通过校验的待办；③ 日志校验文案用段内序号（「第 1 个话题」）与分段标题不一致。
- 真机 v4.1（版本 `2301261217`）：待办证据不成立（`actionUnsupportedEvidence`）不再整段重试，直接由 `salvageContent` 确定性略去并写复核提示；分段合并后待办上限按段数累加（`maxActionsPerTopic × 段数`）。安装启动后日志确认 `话题：从断点继续 2026-12-15：已完成分段 4 段、话题内容 0 个`，分段断点续跑生效；（12/15 完整结果见下）。
  - **12/15（330 句）**：v3 为 51 个话题/29 条待办（约 42 分钟）；v4.1 为 **2 个话题/26 条待办**：第 1 个话题 263 句「工作与生活安排讨论」（摘要 108 字，含合同条款/项目安排/周末行程/北京出行/OKRPMS/工作交接/财务/网络/搬家清洁等），第 2 个话题 61 句「项目分工与活动安排讨论」（摘要 136 字，含团队分组、H5 项目提交、点餐系统与 AI 需求、展示评分与活动流程）。从 4 段断点续跑起耗时 **25 分 03 秒**（16:04:22→16:29:25）；`reviewNotes` 26 条（均为各段待办证据校验未通过略去，不再整段重试；无标题/摘要降级）。
  - **12/11（17 句）**：v3 为 4 个话题；v4.1 为 **2 个话题/5 条待办**（「会议安排与任务讨论」15 句、「体检与接人安排及确认」2 句），耗时 **1 分 09 秒**，`reviewNotes` 为空。
  - 断点文件 `topic-organize-checkpoint-*.json` 三天整理完成后均已删除；`currentAlgorithmVersion` 仍为 4，因此 12/17 的 6 条待办是 v4 旧上限（6 条）下的结果，未用 v4.1 重跑；未知说话人小话题的摘要仍会写「未知说话人提到…」（仅摘要，标题已无此问题）。

### 13.7 ASR 术语表/置信度（Apple 端侧）与 WhisperKit 真机打通（2026-12-18，版本 0000261218 → 0002261218）

**Apple 端侧转写接入术语表 + 置信度 + 多候选（版本 `0000261218`，已提交 `ed404e4`）**
- 新增 `Shared/Domain/TranscriptionGlossary.swift`：默认 12 个术语（CD、MAU、SLA、H5、OKR、KPI、PMS、AB测试、堂食、外卖、宫保鸡丁、小馄饨），分隔符 `\n \r , ， 、 ; ；`，去引号/空白、忽略大小写去重、单条 ≤24 字、最多 100 条。`AppSettings.transcriptionGlossary` 持久化，设置页「转写术语表」`TextEditor` + 「恢复默认」可维护。
- `SpeechAnalyzer`：`SpeechTranscriber(transcriptionOptions: [], reportingOptions: [.alternativeTranscriptions], attributeOptions: [.audioTimeRange, .transcriptionConfidence])`；术语表通过 `AnalysisContext().contextualStrings[.general]` + `analyzer.setContext(context)`（`analyzeSequence` 之前）。置信度读 `run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self]`（点语法 `run[\.speech.transcriptionConfidence]` 编译不过）；汇总样本/低置信度（<0.35）占比/最低值/候选数 → `RecognitionQuality`（`lowConfidenceRatio > 0.4` 且样本存在 → `requiresSecondaryRecognition = true`），无样本不伪造质量。日志：`SpeechAnalyzer 置信度 样本 N 低置信度 x% 最低 y 候选 z 条`。
- `SFSpeechURLRecognitionRequest`（分窗/补转路径）：`request.contextualStrings = glossary`。
- 真机探针（`seg-20261211-230147-414.m4a`，TTS 合成音，含已知「小小」读音）：`SpeechAnalyzer 返回 5 条结果 片长 15.4s 术语 12 个`、`置信度 样本 8 低置信度 12% 最低 0.22 候选 8 条`、输出 `engine=speech-analyzer complete=partial [0.78 +7.26] 看望小小小小李。`。

**WhisperKit 真机为什么一直没生效（根因与修复）**
- 现象：真机无 `Library/Application Support/WhisperKit` 模型缓存；日志 `WhisperKit 首次使用，开始下载模型…` 后直接 `Download failed: The request timed out.`（默认端点 `huggingface.co` 60 秒超时），被 `isLikelyCacheDamage` 识别为临时错误不隔离，回退 Apple。
- 修复 1（下载镜像回退）：`WhisperTranscription.downloadModel()` 默认端点失败 → 改试 `https://hf-mirror.com`，日志 `WhisperKit 默认端点下载失败（…），改试镜像`；下载到独立 `Staging-…` 目录（约 10 分钟、620MB，402.4MB AudioEncoder + 193.8MB TextDecoder 等），校验必需文件非空 + 写清单后移入规范目录 `…/WhisperKit/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_626MB`；失败清理本次 Staging。
- 根因 2：模型下载完成后 `WhisperKit(config)` → `loadModels()` → `loadTokenizerIfNeeded()` → `ModelUtilities.loadTokenizer(for:variant, tokenizerFolder:, additionalSearchPaths:)` 依次找 `hubTokenizerFolder`（`<modelBase>/models/openai/whisper-large-v3`）、`tokenizerFolder`、`[modelFolder, modelFolder 下 hub 路径]` 中是否存在 `tokenizer.json`（本地加载还需 `tokenizer_config.json`，`config.json` 可选）。模型目录没有分词器文件 → 退回 `AutoTokenizerWrapper.from(pretrained: "openai/whisper-large-v3")` 联网下载 → 再次 60 秒超时 → 加载失败回退 Apple。
- 修复 2（随包预置分词器，版本 `0001261218`）：从 `hf-mirror.com/openai/whisper-large-v3` 取官方分词器文件放入 `Phone/Resources/WhisperTokenizer/`（`whisper-large-v3-tokenizer.json` 2,480,617 B、`whisper-large-v3-tokenizer-config.json` 282,843 B、`whisper-large-v3-config.json` 1,272 B；XcodeGen 作为 App 资源随包）。`WhisperTranscription.createModel()` 开头调用 `installBundledTokenizerIfNeeded()`：复制到 `tokenizerRepoDirectory() = HubApiWrapper(downloadBase: modelBase).localRepoLocation(Repo(id: "openai/whisper-large-v3"))`（同名目标大小一致跳过，不一致覆盖）；日志 `WhisperKit 已预置本地分词器 … → <路径>`。纯离线加载，不再依赖加载期网络。
- 修复 3（DEBUG 对比探针，版本 `0002261218`）：`LocalTranscriber.transcribe(url:locale:preferWhisper:)` 新增参数（默认 false，供 `-whisperProbe <文件> -whisperProbeOnly` 使用）：有 WhisperKit 候选时直接返回其文本，不等 Apple；正常路径不变。注意 devicectl 透传带 `-whisper…` 的应用参数需加 `--` 分隔。

**真机验证（iPhone 15 Pro Max `00008130-001211900EF8001C`，安装版本 `0002261218`）**
- 加载：`171705.343Z` 预置分词器 → `171829.839Z 模型已加载 large-v3-v20240930_626MB`（首次含图编译约 84.5 秒）；同进程后续或下次启动约 1.2 秒（`171920.704Z` / `172521.071Z`）。无任何加载期网络请求，离线可用。
- TTS 探针 `seg-20261211-230147-414.m4a`（15.4 秒，疑似语音 5.8 秒）：WhisperKit 输出 `results=1 segments=1 words=2`、`[0.80 +0.58] 看望`，覆盖 18.0%、2 处缺口 → 判不完整；探针最终仍选 Apple `speech-analyzer`（覆盖 86.9%）。说明该合成音上 WhisperKit 仅识别出开头两字，不能以「已加载」当质量达标。
- 真实会议片段 `seg-20261217-100014-233.m4a`（598.6 秒，1.8MB，疑似语音 521.7s/103 段）：
  - WhisperKit：`171920.704`（模型就绪）→ `172040.414` 转写完成，约 **79.7 秒**（约 7.5× 实时）；`results=26 segments=281 words=2071`，聚成 15 句；词级审计覆盖 **86.7%**、缺口 26 处 63.3s；低置信度 5%、无效词时间 20、乱序 56 → `requiresSecondaryRecognition=true`。`-whisperProbeOnly` 复跑同样结果（`172642.855Z`，模型 1.2s 加载后约 81 秒）。
  - Apple SpeechAnalyzer：`172040.414` → `172054.160` 返回 223 条结果（约 **13.7 秒**），样本 2840、低置信度 3%、最低 0.12、候选 355 条；6 处缺口补转得 2 句（4 窗无语音）；最终 31 句、覆盖 **98.7%**、缺口 4 处 6.0s。
  - 候选选择：`bestOutcome` 中两者都非完整；Apple 异常计数 0（无无效/乱序词）优于 WhisperKit 的 20 + 2×56 = 132，故自动选中 Apple；随后覆盖 98.7% > 86.7% 也指向 Apple。**WhisperKit 路径已通，但长会议自动选择结果仍是 Apple**。
  - 文本抽检（非人工标注 CER，仅定性）：WhisperKit 保住了 `MAU / 知识命中率 / Token / Codex / SIP / P95 / 6.93秒 / 7.9 / 活跃数` 等术语与数字，Apple 对应出现 `MVAU / 知识命生率 / 巨大率 / TDU / 首想`；两者对业务词仍有同音错字（WhisperKit `巨答率、互兰、家众商`，Apple `巨大率、布栏/互兰、加工高/加工商`）。尚无人工校对基准，不能给出 CER/漏字率结论。
- 回归（版本 `0002261218`）：`make promises` 308 项全过、`make topiccheck` 176 项全过、`make watchcheck` 202、`make segmentcheck` 73、`make enginecheck` 14，`make gen` 后工程含 3 个分词器资源且 Info.plist 版本 `0002261218`。
- 残留：真机容器内留有两个旧暂存目录 `Staging-1797526286`（空）与 `Staging-1797526466-1C40B6`（仅 `.cache/huggingface/download` 元数据）；未在代码里加清理逻辑。
- 后续：① 排查 WhisperKit 长音频 `AudioInputOptions(audioLoadingMode: .incremental)` 下 20 无效/56 乱序词时间（可评估 `.full` 或 30 秒分窗逐段转写再拼接），让词级时间可靠、覆盖提升；② 建人工校对基准（CER/漏字率/专名正确率）再决定默认引擎；③ 可考虑对 WhisperKit 也做业务词偏置（注意 promptTokens 曾导致时间戳退化）与旧 Staging 自动清理（>24h 且非当前）。

### 13.8 WhisperKit 整文件解码、词级时间过滤与首窗空段排查（2026-12-18，版本 0003261218）

**代码改动**
- `.fullFile` 替代 `.incremental`（`WhisperTranscription.transcribe`）：音频 ≤30 分钟时改走 `AudioInputOptions(audioLoadingMode: .fullFile)`，由 `TranscribeTask` 按 30 秒窗口连续推进；超过 30 分钟仍 `.incremental` 限内存。原因：`.incremental` 的 VAD 30 秒分块在块边界产生乱序词与覆盖缺口（10 分钟会议：20 无效、56 乱序、覆盖 86.7%）；改 `.fullFile` 后乱序 56→0、覆盖 86.7%→92.1%（后续随过滤口径 94.2%）。
- 新增 `WordTimingFilter`（`Shared/Domain/TranscriptAudit.swift`）：逐词校验并判定——
  - 无效（非有限 / `start<0` / `end<start` / `end>upperBound`，`upperBound = 片长+0.25`）→ 剔除计入 `invalid`；
  - 零时长词（`end == start`）→ 剔除不证明覆盖；在非空词中占比 ≤`maxZeroDurationRatio`（5%）时视为 0.01 秒取整噪声，不计 `invalid`（`zeroDurationTolerated=true`），超过 5% 才全部计入 `invalid`；
  - 乱序词（`start < 上一有效词 end - 0.001`）：与前词重叠 ≤`maxBoundaryOverlapTrim`（0.2s）且 `end > 前词 end` → 裁掉开头（`start = 前词 end`）后计入覆盖（仍是原词区间子集）、计 `trimmedOverlaps`、低置信度按有效词统计；否则按 `outOfOrder` 剔除、不作后续基准；
  - `summary()` 返回 `spans / invalid / outOfOrder / zeroDuration / trimmedOverlaps / lowConfidence / consideredWords / zeroDurationTolerated`。
- `LocalTranscriber.bestOutcome` 增加「无 ≥8s 大缺口」层级（`largeGapSeconds = 8.0`，`audit.gaps.contains { $0.duration >= 8 }`）：顺序改为 完整 > 无大缺口 > 词时间可靠 > 异常计数（`invalid + 2×outOfOrder`）> 覆盖率（差 >0.01）> 低置信度（差 >0.02）> 字数；`logAudit` 输出「（最大 %.1fs）」。目的：WhisperKit 偶发整窗丢失 30 秒（最大缺口 14.7s）时不能压过最大缺口 2.1s 的 Apple 候选。
- DEBUG 诊断（不影响正常路径）：`WhisperKit 解码诊断` 日志（回退次数/窗口/解码循环/前 4 段温度、avgLP、压缩比/首段 token 数与解码/当前选项）；启动参数开关 `-whisperFallback <n>`、`-whisperInitTemp <x>`、`-whisperNoPrefill`、`-whisperNoFirstTok`、`-whisperNoLogProb`、`-whisperNoCompression`、`-whisperNoNoSpeech`（`applyProbeOverrides`，仅 DEBUG）。
- `Tests/promises/main.swift` 新增 8 条 `WordTimingFilter` 断言（有效/空词/零时长容忍、乱序剔除、越界与倒置、>5% 零时长判无效、≤0.2s 边界重叠裁剪、整词落在前词内仍剔除）。

**真机验证（iPhone 15 Pro Max，版本 `0003261218`）**
- 录音 `seg-20261217-100014-233.m4a`（598.6s，疑似语音 521.7s）：
  - `.fullFile` 正常多窗口运行：`segments=319/320 words=2068`，首段 `4.22-4.86` 或 `2.38-3.72`，零时长词 12–14 个（0.6%）容忍、边界重叠词 2 个（0.02s/0.08s）裁剪后计入覆盖，乱序 0，词级覆盖 94.2%，缺口 16 处 23.4s。
  - 首窗偶发空段（同文件同模型重复探针）：有时 `0.00-2.56「」` / `0.00-30.00「」` 整窗无文字（`segments=297、words=2053`，覆盖 89.8–89.9%，缺口 18 处 46.8s，最大缺口 10.5–14.7s）；一次首窗正常但 `27.80-57.80「」` 整窗空（`segments=303、words=2050`，覆盖 89.8%）。
  - 根因（解码诊断）：温度 0 贪心解码在失败窗口直接输出 `<|startoftranscript|><|zh|><|transcribe|>` + 时间戳无文字（`首段token{n=5 lp=[0,0,0,0,0]}`），即整窗判静默；默认 `temperatureFallbackCount=5` 触发回退，温度以 0.2 递增到 1.0，`GreedyTokenSampler` 在温度≠0 时用 `Float.random` 采样 → 同一音频每次结果不同。`-whisperFallback 0` 时首窗稳定输出 `0.00-30.00「」`（裁剪段 `seg75.m4a`，75s，覆盖 55.1%）；回退上限 5 时首次失败落在 τ=1.00 的随机结果。`TextDecoder` 的 `noSpeechProb` 硬编码为 0，故 `noSpeechThreshold`/`SegmentSeeker` 整窗跳过不是原因。`.fullFile` 下一个失败的 30 秒窗会让其错位（seek 只进到空段末 2.64–27.8s）。
  - 候选选择效果：连续多次正常探针（WhisperKit 首窗空、最大缺口 14.7s）`bestOutcome` 均选中 `speech-analyzer+repair`（覆盖 98.7%，缺口 4 处 6.0s，最大 2.1s）；日志 `WhisperKit 审计不完整 覆盖 89.9% …` → `转写审计 完整/部分 engine=speech-analyzer+repair …（最大 2.1s）`。
- 回归：`make promises` 316 项全过、`make topiccheck` 176 项全过。
- 环境备注：devicectl 重装后数据容器 UUID 会变化（模型路径随之变），首次模型加载有时需 ~2 分钟（疑 CoreML 重新编译/失温）；期间多次启动在加载阶段被系统 `signal 9` 结束，`-whisperNoPrefill` 等对照实验未取得结论。真机 `Documents/Probe/` 留有 `seg75.m4a`（原录音前 75s）、`seg75b.m4a`（30s 起 75s）。

**未解决 / 下一步**
- WhisperKit 首窗贪心判静默的根因未修；待试方向：① `usePrefillPrompt=false` / 调阈值组合对照；② 对审计 ≥3s 的缺口按窗口切片用 WhisperKit 再转写并 `TranscriptMerge.merge` 回填（与 Apple 缺口补转同构）；③ 让 WhisperKit 成为默认引擎前需先建人工校对基准（CER / 漏字率 / 专名正确率）。
- 自动选择当前仍是 Apple `speech-analyzer+repair`（覆盖最高、无大缺口）；WhisperKit 仅在无 ≥8s 缺口且词时间可靠时进入覆盖/低置信度比较。
- 更早遗留：真机旧 `Staging-*` 目录清理（>24h 且非当前）、业务词偏置与同音字、模拟器构建、手表真机安装。

### 13.9 Tab 切换卡顿修复、界面简化重构与语音导出分享（2026-12-18，版本 0900261218）

**Tab 切换卡顿根因与修复**
- 根因：`PromiseHomeView` / `AudioLibraryView` / `TopicTimelineView` 的 `onAppear` 每次切 Tab 都调用 `library.reload()` 或 `topics.refresh()`（内部再调 `reload()`）；旧 `AudioLibrary.reload()` 在主线程对每个 m4a **整文件读入计算 FNV 摘要**、重读 sidecar、按需 `AVAudioFile` 读时长，并无条件给 `@Published items` 赋值，触发 `TopicStore` 观察者 `synchronizeIndex()` 整库重算句子/指纹/跨天上下文。切一次 Tab 等于全库 I/O + CPU 重活。
- `Phone/Data/AudioLibrary.swift`：新增 `CachedFileMeta`（按音频文件名缓存 sidecar 元数据 + `sourceDigest`，校验音频与 sidecar 的 `fileSize`/`contentModificationDate`，任一变化才重新扫描）；`Status`/`Item` 改为 `Equatable`，`reload()` 仅在排序后 `items` 内容真的变化时赋值；`lastReload` 去掉 `@Published`，无变化时不触发任何对象通知。
- 视图：`PromiseHomeView` 与 `AudioLibraryView` 的 `onAppear` 不再调 `reload()`；`TopicTimelineView` 的 `onAppear` 不再调 `topics.refresh()`（只保留 `focus(on:)`；回前台通知仍 refresh）。`AudioLibraryView` 顶栏刷新按钮保留手动 `reload()` + `link.activate()`。
- `Phone/Data/TopicStore.swift`：`focus(on:)` 的 `scheduleAutoOrganize()` 改为 40ms 后异步执行（合并调度任务），不阻塞切页当帧；新增 `freshDayVersions` 缓存「当前输入版本已确认 digest 新鲜」的日期（`synchronizeIndex` 版本变化 / `storeDigest` 成功 / `resetCorruptStore` 时失效），避免每次 focus 对所有历史日期重算指纹。

**界面简化重构**
- 四个 Tab 改为「话题 / 承诺 / 录音 / 复盘」（`PromiseHomeView` 标签由「答应了什么」缩短为「承诺」）。
- 设置入口只留在「话题」页右上角（`PromiseHomeView` 的齿轮与 `...` 菜单删除；`-openSettings` 兼容参数移到 `TopicTimelineView` 与 `-showSettings` 一并处理）。
- `PromiseHomeView`：移除 24 小时录音活动柱、`syncStatusRow`、`daySummary`、「检查同步」按钮、版本号 footer；当日区块更名「当日承诺」；保留大号日期、周条、筛选（全部/进行中/已完成）、承诺行展开原话回听/完成/移除、「还没完成」。
- `AudioLibraryView`：去掉 `NavigationStack`，统一自定义顶栏；原 `LinkStatusCard` + `TransferProgressCard` + `SyncStatusCard` 三张卡合并为 `AudioSyncCard`（一行链路状态 + 段数/转写计数；传输进度、排队段数、链路异常指引、保存/读取失败只在需要时展开）；录音行仅在非「已转写」时显示状态徽标、去掉引擎标签；详情头部去掉字节数/引擎/修订号，正文去掉版本号行；工作表布局保留。
- `ReviewView`：去掉 `NavigationStack` 与冗长说明，加「本周 / 全部记忆」分段；「全部记忆」并入原设置页 `LongTermMemoryView` 的按月归档；`MetricTile` 改为 `caption: String?`，只保留占比类有信息量的百分比说明。
- `SettingsView`：删除品牌卡与「本地模型」说明弹窗行；删除「长期记忆」入口（已迁至复盘）；记忆范围/自动提醒说明文案精简；版本号仅在设置页底部保留一处。
- 删除不再使用的 `Phone/UI/LinkStatusCard.swift`、`Phone/UI/SettingsBrandCard.swift`；`project.yml` 经 `make gen` 重新生成。

**语音导出分享**
- `AudioLibraryView.swift` 新增 `ShareFile`、`ShareSheet`（`UIActivityViewController` 包装）、`AudioExporter.shareCopy(of:)`：把 `Documents/Received/<id>.m4a` 复制到临时目录 `tmp/AthosShare/Athos_yyyyMMdd-HHmmss.m4a`（带可读文件名），不改动/不移动手机上的唯一原件；失败返回中文提示。
- `AudioDetailSheet` 操作区顶部新增主按钮「分享语音」（`square.and.arrow.up`），点击弹出系统分享面板；失败弹「无法分享」提示。其余操作（重新转写、写成提醒事项、删除）保留。

**验证（版本 0900261218）**
- 回归：`make promises` 316 项全过、`make topiccheck` 176 项全过、`make watchcheck` 202 项全过、`make segmentcheck` 73 项全过、`make enginecheck` 14 项全过、`make gate` 通过。
- 模拟器（iPhone 17e，iOS 27.2）：用 `-clonedSourcePackagesDirPath build-phone-v4/SourcePackages -disableAutomaticPackageResolution` 构建成功；安装后截图检查「话题（含设置弹窗）/ 承诺（演示数据）/ 录音（含放入示例 m4a 后的同步卡与月历）/ 复盘 / 声音详情（含分享语音按钮）」。分享面板点击动作未自动化验证（待真机/手动点按确认）。

### 13.10 架构梳理与交互优化：每日漫画、按句语音分享、待办编辑并加入承诺（2026-12-18，版本 1000261218）

**架构与文档**
- `docs/ARCHITECTURE.md`：双端模块边界、存储清单（手机 Documents/Caches/tmp、手表账本与 UserDefaults）、`LinkProtocol` 消息表与三条流程时序说明；`docs/diagrams/architecture.svg`、`content-pipeline.svg`、`audio-delivery.svg`、`commitment-create.svg`（`xmllint` 通过）。

**实现**
- 语音裁剪分享：`Shared/Domain/AudioClipPlan.swift`（纯逻辑：媒体时间 `audioOffset`、句子版本 `#rN#` 校验、同文件相邻/重叠合并、不连续不吞中间、缺失/已替换/越界阻止或显式部分导出、文件名 `Athos_yyyyMMdd_HHmm_片段.m4a`）；`Phone/Services/AudioClipExporter.swift`（`AVMutableComposition` + `AVAssetExportPresetAppleM4A`，临时目录 `tmp/AthosShare/<UUID>/`，校验导出大小/时长，失败与取消清理）；`Phone/UI/AudioShareSheet.swift`（逐句多选、缺失项提示卡、分享到其他 App / 存储到文件 / 试听）；`TopicTimelineView` 折叠态「回听话题 / 分享语音」，展开逐句长按分享。
- 每日漫画：`Shared/Domain/DailyComic.swift`（确定性四格分镜、标题、场景时段、FNV 指纹、缓存预算淘汰策略）；`Phone/Services/DailyComicService.swift`（`ImageRenderer` 1080×1440 JPEG + 270 缩略图，缓存 `Library/Caches/DailyComics/v1/<dayKey>/<fingerprint>.jpg`，100MB LRU，待整理/部分转写标签）；`Phone/UI/ComicCanvasView.swift`（原创矢量角色与场景）；`Phone/UI/ReviewView.swift` 重写（日期切换、保存相册 `.addOnly`、分享、重新生成、空态、无统计）；手表 `WeeklyReviewView` 重写为 `WeeklyReviewGuide` 引导页，`WatchPreviewScenario` 更新，删除统计展示。`project.yml` 增 `NSPhotoLibraryAddUsageDescription`。
- 待办编辑与加入承诺：`Shared/Domain/ActionEdit.swift`（覆盖层、墓碑、模型 ID 变化后原文唯一匹配重新关联、规范化）；`Phone/Data/ActionEditStore.swift`（`Documents/topic-action-overrides-v1.json` 原子写、读失败只读）；`Phone/UI/TopicActionEditorSheet.swift`；`Shared/Domain/Commitment.swift` / `CommitmentLedger.swift`（`CommitmentOrigin.manual`、`createManual`、`matchingOpenMine`、`normalizedManualAction`）；协议 `LinkProtocol` 增 `LinkCommand.Action.create`、`CreateCommitmentPayload`、`LinkCapability`（`commandProtocolVersion=2`、`supportedCommandActions`、`ledgerWritable`）、回执 `resolvedCommitmentID/reasonCode`、快照能力字段；手表 `WatchLedger` 应用 create（`manualSources` 持久指纹去重、`alreadyHandled/similarExisting`、`expired/ledgerChanged`、只读拒绝、写盘失败回滚）；手机 `Phone/Data/CommandOutbox.swift`（`Documents/command-outbox-v1.json` 等待/重试/能力检查，复用 commandID）；`PromiseStore` 消费回执与快照；`PromiseHomeView` 改「答应了什么」+「进行中/已完成/全部记忆」+ 等待同步区 + 手动加入标记；`AppNavigation` 跨 Tab 路由（查看承诺、查看对应话题）。
- 其他：4 Tab 入口收口（设置仅话题页齿轮）；`AudioLibraryView` 录音详情增「查看对应话题」、删除二次确认、技术信息折叠；`ShareFileStore.sweepStale` 启动清理；版本 `1000261218`，`make gen` 重新生成工程。

**验证**
- 既有回归全过：`make promises` 316、`make topiccheck` 176、`make watchcheck` 202、`make segmentcheck` 73、`make enginecheck` 14、`make gate`。
- 新增回归全过：`make clipcheck` 25、`make actioncheck` 17、`make comiccheck` 41、`make commandcheck` 32。
- 模拟器 `xcodebuild`（AthosPhone scheme 同时编译 AthosWatch）BUILD SUCCEEDED；模拟器截图检查复盘空态、承诺页、录音页；漫画离屏 1080×1440 样例人工检查无溢出。
- 文档：`docs/acceptance/REPORT.md`、`regression-results.md`、`compatibility-matrix.md`。
- 未验证（需真机/人工）：微信实际接收 `.m4a`、存到文件后重播、相册授权拒绝路径、离线恢复与双端真机 create 联调、旧版 App 实例兼容、深色/大字体/VoiceOver 走查、逐状态注入截图；`-seedTopicDemo` 既有演示摘要未通过校验（非本轮改动，漫画成图改用离屏样例验证）。

### 13.11 Codex 验收整改（2026-12-18，版本 1100261218）

- 第一轮 `consult.sh review`（基准 `a0649cd` / 版本 `1000261218`）结论「需整改」：P1-01～P1-09（创建承诺事务链路）、F10–F22（交互/漫画/性能/无障碍）与文档偏差。
- 已整改：快照门控纳入持久队列命令（`SnapshotApplyGate.extraCommandIDs`）；命令入队绑定账本、手表强制目标账本与协议版本；`pending` 超时重发、只读恢复补发、同承诺 ID 核对恢复；关联已有承诺持久来源映射且比对截止时间；队列与关联写盘失败不发送/可重试（`needsLink`）、损坏备份失败只读；手动承诺排除自动改期；`ActionOverlay` 重写（跨话题唯一原文、ID 复用校验、墓碑唯一、按日隔离、`deadlineEdited`）；裁剪规划分组去重合并与导出前后摘要复核；分享临时文件生命周期与漫画缓存失效/LRU/后台编码；持久导航路由、话题区间连续回听、漫画来源签名指纹与无障碍。
- 复测（1100261218）：promises 316 / topiccheck 176 / watchcheck 202 / segmentcheck 73 / enginecheck 14 / gate；clipcheck 30 / actioncheck 22 / comiccheck 45 / commandcheck 44；`xcodebuild` 双 Target BUILD SUCCEEDED。
- 验收材料：`docs/acceptance/REPORT.md` §5 整改对照、`regression-results.md`、`compatibility-matrix.md`；架构图 `docs/diagrams/audio-delivery.svg` 已按实际传输方式与回执字段修正。
- 未验证：真机微信/相册/离线换表/旧包兼容/深色大字体 VoiceOver/实机故障注入；手机 `CommandOutbox` 完整状态机无命令行集成测试（依赖 iOS 环境）。

### 13.12 Codex 第二轮复验与整改（2026-12-18，版本 1101261218）

- 第二轮 `consult.sh review`（审查版本 `1100261218`）结论「需整改，暂不签署验收通过（REJECTED）」：P1-01/P1-04/P1-06 与 F11/F13/F15/F17/F18/F19/F20/F21/F22、`audio-delivery.svg`、`compatibility-matrix.md` 通过；仍需整改 P1-02/R2-03、P1-03/R2-02、P1-05/R2-05、P1-07/R2-01、P1-09/R2-06、P1-08/R2-08、R2-04/R2-07 新发现、F10/F12/F14/F16 及文档 D01–D03。
- 已整改（1101261218）：
  - 待办身份：`ActionOverlay.resolve` 有效编辑与墓碑共同参与唯一匹配（歧义不隐藏不套用、编辑进待重新关联）；新增 `ActionOverlay.matches`，`ActionEditStore.ensureRecord` 复用同一规则，ID 复用不同正文不再取回旧记录；`setPending/setLinked/update` 目标不存在返回 false。
  - 手机命令队列（`CommandOutbox` 重写）：所有状态变更经事务 `commit`，写盘失败回滚内存；`submitCreate` 回滚失败标终态阻止重启自动发送；启动 `reconcileOnLoad` 核对未登记 waiting、已关联/已删除残留与孤立等待标记；`attemptSend` 校验 `commandProtocolVersion == 2`；`consume` 校验目标账本=回执来源账本=当前账本，终态 `failed` 吸收回执；`readOnly/saveFailed` 保持等待保护不清标记；独立可取消重试调度（8s 超时/冷却，前台 `resume()` 触发）；`needsLink` 写盘失败保留队列；`cancel` 仅 waiting/needsRetry。`SnapshotApplyGate.allowsCapabilityRefresh` 与 `PromiseStore` 支持同账本同序号较新快照刷新能力并触发补发。`ActionEditStore` 注入 `commandBlocker`，`update/delete` 以队列有效状态统一保护；话题页/承诺页增加取消入口。
  - 每日漫画：`DailyComicService` 为每日期维护生成代数，`invalidate(days:)` 取消并移除运行中任务、清结果/磁盘；后台编码写入独立临时目录，回主线程复核代数与重新计算的来源指纹后原子提交；失败/无输入清理幂等，`cacheRevision` 仅在确有清除时递增（消除空态循环）；删除录音按 `DailyComicInvalidation.days`（跨午夜多天）与话题句子归属失效全部日期；`DailyComicSourceSignature` 纯逻辑覆盖 `wallTime/wallEndTime`/估算标记、发言人/时区、话题句子归属顺序、待办全部状态，逐字段测试。
  - 语音导出/回听/分享：`AudioClipExporter` 开始时 `freezeSources` 冻结 URL/版本/时长/实际文件摘要（摘要缺失也计算冻结），每个 `await` 后与返回前检查取消，完成前与分享前 `verifyFrozen` 重新计算摘要对照；`defer` 清理未交付目录；`AudioShareSheet` 记录 `isVisible`，关闭/取消后不交付并清理；新增 `AudioClipDateRange` 按选中句子最早开始/最晚 `endWallTime` 计算日期范围；`AudioPlayback.playSequence` 改用 `AVPlayer` + `forwardPlaybackEndTime` 精确区间播放并校验播放器/序列身份。
  - 交互与文档：`PromiseHomeView` 路由目标置顶展示（绕过记忆时段/筛选）并在目标不存在时提示；`ARCHITECTURE.md` 回归数字与实现说明、`commitment-create.svg`、`REPORT.md`（§5 修订说明 + §6）、`regression-results.md`、`compatibility-matrix.md` 同步更新。
- 复测（1101261218）：promises 316 / topiccheck 176 / watchcheck 202 / segmentcheck 73 / enginecheck 14 / gate；clipcheck 33 / actioncheck 33 / comiccheck 71 / commandcheck 50 / outboxcheck 25（编译真实 `CommandOutbox` + `ActionEditStore`，桩 `PhoneLink`）；`xcodebuild` AthosPhone（含 AthosWatch）Debug 模拟器 BUILD SUCCEEDED。
- 仍未验证（不作为通过依据）：真机微信接收/重播 `.m4a`、存文件重播、相册权限拒绝、飞行模式离线/换表交叉兼容、持续录音并发、异常退出清理、深色/大字体/VoiceOver、最新截图；`AudioClipExporter`/`DailyComicService`/`AudioPlayback` 运行期与 `SwiftUI` 交互未有命令行测试直接覆盖（源码+构建证据）。

### 13.13 Codex 第三轮复验与整改（2026-12-18，版本 1102261218）

- 第三轮 `consult.sh review`（审查版本 `1101261218`，基准 `a0649cd`）结论：**需整改，暂不签署验收通过（REJECTED）**。确认关闭 R2-02 独立超时重发、R2-07 无输入循环、F10/F12/F14/F16 源码；阻塞项 R3-01～R3-09。
- 已整改（1102261218）：
  - 命令队列（`CommandOutbox`）：`needsLink` 仅吸收 `success/alreadyHandled` 且 `resolvedCommitmentID` 一致时才补关联，迟到 `readOnly/saveFailed/rejected` 回执被吸收；`confirm` 再次校验 `targetLedgerID` 与当前账本，无账本保持 `needsLink`、换表转 `failed/ledgerChanged` 不写旧账本并清本地等待标记；`hold` 使已发送（`lastSentAt != nil`）命令在超时/能力降级/协议不符/只读时保持 `pending`（或 `needsRetry`）与内存退避 `retryNotBefore`，不再降级回 `waiting`；`canCancel` 仅 `waiting && lastSentAt == nil` 且 `override.pendingCommandID` 一致；`cancel` 失败写 `lastError`；`reconcileOnLoad` 仅终止未登记等待标记的 waiting，已登记保留，已发送 waiting 归 pending，`needsLink` 换表终止；新增 `capabilityState.v2` 持久化 `CapabilityCursor`/能力/只读。
  - 协议门控（`LinkProtocol`）：新增 `CapabilityCursor` 与 `CapabilityRefreshGate.accepts`（账本一致、未退役、同序号序号不倒退/`generatedAt` 不早、无序号不能压过有序号）；`PromiseStore` 的 `.ignore`/`.applyReceiptOnly` 调 `consume(acceptLedgerChange: false)`。
  - 待办：`ActionEditStore.ensureRecord` 改为收集全部匹配生成待办记录，>1 直接返回 nil 提示冲突，唯一墓碑提示已删除；`TopicActionEditorSheet` 中文案保持一致。
  - 语音：`AudioLibrary.Item.transcriptSourceVerified`（历史无 `sourceDigest` 或摘要不一致为 false）；`AudioClipPlan` 新增 `unverifiedTranscript`；`AudioClipExporter` catalog/freeze/verify 全链路拒绝未校验来源；设置允许部分导出时只导出已校验来源。
  - 漫画：`DailyComic.ComicRequestPolicy.shouldJoinInFlight`（代数/指纹/强制重生成）与 `displayIsCurrent`；`DailyComicService.InFlight` 带 generation/fingerprint、指纹变化取消旧任务不合并、提交前复核指纹否则清缓存；`ReviewView` 切日/`.task(id:)`/`onChange` 清空不可用结果，保存/分享/放大前校验当前性，加载中禁用。
  - 交互：`PromiseHomeView`/`TopicTimelineView` 仅 `canCancel` 时显示取消按钮，取消失败展示 `lastError`；只读下不展示不可执行取消入口。
  - 文档：`ARCHITECTURE.md` §7.1–§7.3/§8、`commitment-create.svg`、`REPORT.md` §1/§3/§4/§6/§7、`regression-results.md`、`compatibility-matrix.md`。
- 附带修复：`-seedTopicDemo` 演示草稿待办期限「下周一下午」改为「周一下午」（与原话一致），通过校验；重新构建后截图话题/复盘正常。
- 复测（1102261218，全部通过）：promises 316、topiccheck 176、watchcheck 202、segmentcheck 73、enginecheck 14、gate；clipcheck 36、actioncheck 38、comiccheck 81、commandcheck 59、outboxcheck 45（合计 1040 项）；`xcodebuild` AthosPhone（含 AthosWatch）Debug 模拟器 BUILD SUCCEEDED。
- 截图：`docs/acceptance/screenshots/1102261218/`（01 话题、02 展开、03 承诺、04 录音、05 复盘漫画、06 设置、07 编辑待办、08 手表首页）。
- 仍未验证：真机微信接收/重播、存文件重播、相册权限拒绝、飞行模式/离线/换表交叉、持续录音并发、异常退出清理、深色/大字体/VoiceOver、真实语音分享面板（演示数据无对应录音）；`AudioClipExporter`/`DailyComicService`/`AudioPlayback`/`WatchConnectivity`/SwiftUI 生命周期无命令行直接测试；第四轮独立复验待用户确认。

## 14. 待办（跨阶段，供后续会话）
- 诚实保留：`documentation` 中 §13/13.1 的未完成项继续跟踪；真机 Foundation Models 可用性、真实中文对话标注集、说话人分离/声纹、Qwen3-4B、ForcedAligner/SenseVoice 复核、正式账本迁移、Release 产物/性能评测。前进前先 `git diff` 确认未提交状态，向用户确认后再提交/推送。
- **协作规则（2026-12-17 用户指示）**：每次完成代码改动后，按发版规矩更新版本号（`AppVersion.current` + `project.yml` `MARKETING_VERSION`，见 §9.5），运行相关回归（至少 `make promises`，改到话题/共享领域逻辑时加 `make topiccheck`），然后提交并推送到 `https://github.com/i-am-gee/athos-watch.git` 的 `main`，提交信息以当前版本号 `v<HHssyyMMdd>` 开头；不再把多轮改动累积成一次提交。

---


### 13.14 产品体验六项优化验收（2026-12-18，版本 1103261218）

- 依 Codex《Athos v1103261218 产品交付设计与架构方案》实现：
  1. 本地优先加入承诺：`LocalCommitmentProjection`（纯投影、同来源防御去重、resolved 让位）+ `PromiseHomeView` 本机已加入区 + `ActionEditStore` 保护文案；`CommandOutbox` 队列协议未改。
  2. 告警收起为单图标：`ActiveIssueCoordinator`（业务状态实时推导）→ `IssueCenterView` → `DiagnosticLogView`；`DiagnosticLogParser` 脱敏/分级/分类；`DiagnosticLogRetention` 7 天 / 2000 条 / 2MiB；`LinkLog.write` 强制脱敏 + 64KB 触发裁剪；移除 `WhisperTranscription` 日志中的识别文本样本。
  3. 漫画 2.0：`DailyComic` 评分选话题/最多 4 格/多话题整合/模板 3/`ComicVisualPlan`（6 姿态 4 景别 4 构图 4 配色）；`ComicCanvasView` 重绘（奇偶左右交替、五配色、姿态/表情/道具/动作线）。
  4. 话题语音切片与文字稿：`TopicClip`（缓存键仅来源身份）+ `TopicClipCache`（`Library/Caches/TopicClips/v1/<key>/{audio.m4a,manifest.json}`，256MiB/32MiB/SHA-256）+ `TopicClipCoordinator`（单任务、预热、最新来源复核、取消）+ `TopicShareSheet`；`TopicTranscriptDocument`/`Builder`/`TranscriptTextQuality` + `TopicTranscriptPreview`（整理稿/原始转写、复制/分享/存 txt）；`AudioClipExporter.export` 增加 `latestSources`。
  5. 日期密度：`TopicDayDensity`/`TopicDensityRules`（0/1–2/3–5/6–9/10–15/≥16 → 0–5 级）+ `TopicStore.density(s)` + `WeekDensityStrip` + `MonthDensitySheet`。
  6. 设置集中：`SettingsView` 分组重写（录音与转写/识别优化/本机语义模型/记忆与承诺/提醒事项/设备与兼容性/数据与诊断/关于）；`AudioLibraryView` 齿轮入口；话题页移除设置入口并重排首屏（单告警图标/看漫画/摘要药丸/周密度条/话题三入口）。`ReviewView`/`PromiseHomeView`/`AppNavigation` 支持显式日期与 sourceActionID 路由。
- 测试新增：`projectioncheck` 30、`issuecheck` 42、`densitycheck` 28、`topicclipcheck` 28、`transcriptsharecheck` 47、`mediacheck` 23（AVFoundation 合成 440/660/880Hz 真实导出 + PCM 判频 + 来源冻结拦截）、`comiccheck` 90（+9）、`make comicrender` 1–4 格离屏成图；合计 1247 项全过；`xcodebuild` AthosPhone 与 AthosWatch 模拟器均 BUILD SUCCEEDED。
- 截图：`docs/acceptance/screenshots/1103261218/`（01–12、14 深色、15 漫画深色、16 大字号 + comic-1..4）。
- 材料：`docs/acceptance/1103261218/01–08 + transcript-quality-samples.md`；更新 `docs/acceptance/REPORT.md`、`regression-results.md`、`compatibility-matrix.md`、`docs/ARCHITECTURE.md` §8/§10。
- 未验证：真机未部署（`luna` 描述文件过期 / Xcode No Accounts）；微信真实分享、相册权限、离线/换表真机、P95 计时；演示模式禁写导致一键加入成功 toast、承诺页本机投影区、`TopicShareSheet` 交互未截图；大字号固定字号不放大；ASR 层文字质量未改（仅整理稿确定性清理）。
- 状态：已提交 `consult.sh review` 待 Codex 验收；工作区所有改动未 commit/push，待用户确认。


### 13.15 页面交互与展示七项优化（2026-12-19，版本 0807261219）

- 依用户七项要求实现（均手机端，未改协议/账本/手表端）：
  1. 复盘页切换卡顿：`ComicRasterView` 直接显示缓存 JPEG（后台 `preparingForDisplay` 解码，`NSCache` 6 张/72MB，替换每次 body 重建的 1080×1440 矢量 `ComicCanvasView`）；`ReviewView` 单次计算 `availableDays`；`actionRow` 不再每次 body 调 `isCurrentResult`（点击保存/分享时复核）；`DailyComicService.plannedDay(for:)` 合并输入构造与规划供 `planFingerprint`/`load` 复用；可访问文本抽为 `ComicAccessibilityText`。
  2. 录音详情：转写默认 `lineLimit(2)`，超过 2 行才显示「展开全文/收起」；操作区改为图形按钮 `quickActionBar`（分享/话题/重转/提醒/删除），首屏可见。
  3. 录音列表 `AudioLibrary.items(on:)` 改为 `startedAt` 降序。
  4. 录音页瀑布流：`DayFeedPaging`（7 天一页、`nextLimit` 追加、`limitToInclude` 定位补齐）+ `AudioLibraryView` 重写（顶部日期条折叠/按需展开月历、页脚加载中/已显示全部/空态底部提示）。
  5. 承诺页 `PromiseHomeView` 重写为同款按天瀑布流分页（天新→旧、天内正序），筛选收进 `Menu`；保留原 `PromiseEventRow`/`MemoryArchiveRow`。
  6. 话题页：`TopicTimelineOrder.newestFirst` 最新到最早；顶栏告警图标常显（有活跃问题黄色三角、无问题绿色对勾），`IssueCenterView` 空态绿勾；编辑页日期框按钮 + `DueDatePickerSheet`（日期与时间 wheel 选择器）。
  7. 承诺页顶部未绑定手表信息收敛为右上角 `applewatch` 图标 + 条数徽标，点击弹出 `LocalCommitmentsSheet`。
- 测试：新增 `Tests/feed/main.swift`（`make feedcheck`，20 项：按天分组/排序/7 天分页/追加/`limitToInclude`/话题倒序）；全量回归 18 个计项目标 **1350 项全部通过**（promises 316、topiccheck 176、clipcheck 36、actioncheck 38、comiccheck 108、outboxcheck 52、commandcheck 59、projectioncheck 30、issuecheck 54、densitycheck 32、feedcheck 20、topicclipcheck 41、coordinatorcheck 21、transcriptsharecheck 55、mediacheck 23、watchcheck 202、segmentcheck 73、enginecheck 14；另 `gate` 与 `comicrender` 4 图通过）。
- 构建：`xcodebuild` AthosPhone Debug 模拟器（版本 `0807261219`）BUILD SUCCEEDED，已 `simctl install`。
- 截图：`docs/acceptance/screenshots/0807261219/` 10 张（录音首屏折叠日期条/12 天按天降序、详情 2 行折叠+图标按钮、展开月历、滚到底经分页显示全部 12 天、承诺页右上角图标徽标、本机加入弹层、话题最新到最早+黄色告警、编辑日期框、日期时间滚轮、复盘位图漫画）+ comic-1..4。
- 新增 DEBUG 钩子：`-scrollFeedToEnd`（录音页连续滚到底触发追加）、`-showLocalSheet`（承诺页打开本机记录弹层）、`-showDatePicker`（配合 `-editFirstAction` 打开日期时间选择器）。
- 真机：`luna` 当前 `1103261218`（上轮已成功推送），`0807261219` 尚未推送；手表真机版本因蓝牙隧道超时未能核对。
- 文档：`docs/acceptance/0807261219/01–08`、`REPORT.md`、`regression-results.md`、`compatibility-matrix.md`（新增 0807261219 增量）、`docs/ARCHITECTURE.md` §10.9、`Makefile` help 补齐。
- 未验证/遗留：真机人工场景；绿色对勾/录音空态/承诺多页追加无单独截图；复盘性能无量化采样；隔离演示 `localPendingFailed` 根因未定位。
- 状态：工作区改动（含上轮 `1103261218`）仍未 commit/push；待用户授权后按 `v0807261219` 提交与推送。

### 13.16 Codex 第二轮审查整改（2026-12-19，版本 0807261219）

- 审查结论：需整改（R01–R14：P0×2、P1×5、P2×6、P3×1）。已全部整改：
  - R01/R02 隔离演示：`CommandOutbox.init` 构造阶段即切 `Caches/AthosIsolatedDemo/command-outbox-v1.json`、不读正式能力游标、不在 init 核对（由 `activateIsolatedDemo` 统一核对）；`PromiseStore` 隔离模式视为演示，不恢复正式快照、不激活 `PhoneLink`；`attemptSend` 隔离时只 `hold` waiting；`PhoneLink.send(command)` DEBUG 拦截隔离演示命令。
  - R03 承诺页增加折叠日期条 + `MonthCalendar`（`onSelect` → `focusDay`，空日提示）；R04 `DueDatePickerSheet` 内部草稿，仅确定写回；R05 `ActionOverrideRecord.dueCleared` 可选字段，清除后加入承诺不再回填；R06 转写展开入口改为实际容器宽度保守测量；R07 `rejoin`/`submitCreate` 失败记录替换事务化并在 `setPending` 失败时回滚恢复。
  - R08 `ComicRasterView` 失败态+重试+`reloadToken`，服务写新图后淘汰 `ComicImageCache`；R09 `DailyComicService.plannedDay` 按修订版本缓存、`ReviewView.availableDays` 去重复排序；R10 月历显式回调与空日提示按最新分组隐藏；R11 录音/承诺分组缓存 + `LazyVStack` + 22 天连续追加测试；R12 归档行恢复、路由优先级修正；R13 问题中心 `needsLink` 独立计数、`Theme.warningYellow`、问题中心「查看承诺」直达本机弹层；R14 图标点击区 44×44、日历辅助描述、滚轮 `[.medium, .large]` + ScrollView。
- 回归（全部 EXIT=0）：19 个计项目标合计 **1358 项**（actioncheck 40、outboxcheck 54、feedcheck 24，其余同 §13.15）。
- 模拟器验证：隔离演示加入后连续重启 4 次，隔离队列保持 `waiting`、`pendingCommandID == commandID`，弹层显示「本机已加入 1」（不再出现 `localPendingFailed`）；承诺页月历展开/选 15 日自动定位/无承诺日提示；录音详情 2 行折叠与图形按钮回归正常；截图 `11-promise-calendar-expanded.png`、`12-promise-pick-day15.png`、`13-local-sheet-after-rejoin-restarts.png`。
- 仍未验证：真机 `luna`/手表、真实手表零发送（仅源码拦截）、真实微信/相册/离线/换表、复盘性能量化 P50/P95、绿色对勾/录音空态/承诺多页追加截图。
- 状态：工作区改动未 commit/push，待用户授权后以 `v0807261219` 提交并推送。
