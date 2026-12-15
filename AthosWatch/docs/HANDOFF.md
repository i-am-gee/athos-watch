# Athos 交接文档

> 写给接手继续开发的 agent / 开发者。目标：读完这一份就能改代码，不重复踩已经踩过的坑。
>
> 当前基线：**v2.2.6**（`AppVersion.current` = `project.yml` 的 `MARKETING_VERSION` = `2.2.6`；见 §9.5 版本号规矩）。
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
  App/RootView.swift                主屏：纯黑底 + AthosMark（待机 Tap to start recording / 录音中发光 + Recording...）
  App/AthosWatchApp.swift           入口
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
  Link/WatchLedger.swift            把回传的段落灌进承诺账本，快照推回手机
  UI/SonicOrbView.swift             那个圆球（呼吸、进度弧、电平）
  UI/PromisesView.swift             手表上的承诺列表
  UI/SegmentsView.swift             手表上的录音列表 + 就地播放

Phone/            iPhone App
  Services/PhoneLink.swift          收文件、转写、回执、诊断日志
  Services/LocalTranscriber.swift   SFSpeechRecognizer 封装 + 分句
  Services/ReminderWriter.swift     写 Apple 提醒事项（需用户确认后才写）
  Data/AudioLibrary.swift           录音库 + 转写结果 + 播放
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
  Domain/ParagraphGrouper.swift     句子 → 段落（停顿、句数、字数三约束）
  Domain/WeeklyReview.swift         周复盘指标
  Domain/Timeline.swift            时间线纯计算：周条、24 小时活动桶、当天承诺、时间范围文案、记忆范围
  Domain/EventCategory.swift       当日事件分类（工作 / 学习 / 生活 / 其他），关键词规则
  UI/AthosMark.swift               线形 Athos 标记（手表主屏、设置品牌卡共用）
  Domain/AppVersion.swift          双端版本号唯一来源
  Domain/Utterance.swift            一句话 + 它来自哪个文件哪个偏移
  Transport/LinkProtocol.swift      Dictionary/File 载荷的编解码（毫秒时间戳）
  Transport/LinkLog.swift           两端共用的链路日志

Tests/main.swift                    门控 + 切片边界 + 时长格式，编译成 macOS 命令行
Tests/promises/main.swift           承诺引擎 + 段落聚段 + 时间线 + 分类 / 记忆范围 + 版本号，76 项断言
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

### 5.7 发送侧：有 `.writing` 占位就一律不发

`SegmentWriter` 开文件时创建 `<name>.m4a.writing`，`close()` 写完 sidecar 后删除。
`WatchLink.readInfo()` 见到占位即返回 nil。

原因：切片长时间开着而不被修改（会议里大段静默时根本不写盘），旧规则「mtime 闲置
5 分钟以上当残留补发」会误判——把没有 `moov` 的活文件发出去，手机打开即失败，
收到落地回执后手表还会删原件，音频永久丢失。`AudioCaptureEngine.start()` 会清扫
上次被强杀留下的残留占位。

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
- **已知误报**：「片长 > 60s 且最后一段结束 < 片长 × 0.8 ⇒ 可能被截断」这条日志在
  「后半段没人说话」的长片上会误报（386.8/600 就是一次）；它只写日志，不影响结果。
  判断真截断要对照原文或 whisper，不要只看这一行。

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

---

## 6. 当前验证状态

### 已验证（有命令输出或设备截图为证）

| 项 | 证据 |
|---|---|
| 切片边界：静默不收片，满 600 秒才切 | `make gate` →「700 秒里只切一次」「切点在 600.02 秒」「静默产生 23 次收场事件」 |
| 门控灵敏度 | 合成四组参数扫描 + `make gate` 全过 |
| 段落聚段 + 拆句 | `make promises` 13 项聚段/拆句用例（共 76 项全过） |
| 承诺抽取 / 合并 / 改期 / 周复盘 | `make promises` 76 项（含 11 项时间线、11 项分类/记忆范围、3 项版本号一致性断言） |
| 双端版本号 | `AppVersion.current == project.yml MARKETING_VERSION == 2.2.6`（`make promises` PASS）；手机模拟器：首页底部与设置页底部 `Athos v2.2.6`、设置品牌卡 `v2.2.6`；手表模拟器主屏顶栏 `v2.2.6`；`make device` 手表目标 `BUILD SUCCEEDED` |
| 「时光」时间线布局 | 手机模拟器（iPhone 17e，`-seedDemo`）截图：浅色 / 深色首页（5 条事件：工作×3 + 生活×1 + 学习×1）、下滚到「当日事件 + 还没结束 + 版本脚注」；卡片展开与操作未点过（无点击接口） |
| 设置页布局 | 模拟器 `-seedDemo -openSettings` 截图：品牌卡、分段（本机/系统）、本地模型、自动转写、记忆范围、长期记忆、确认后写提醒；开关的真实联动只经过了编译与代码路径，未在模拟器里点过 |
| 手表黑色 logo 界面 | 模拟器截图：待机（Tap to start recording / Audio stays on your Watch）、`-recordingUI`（发光标记 + Recording... + 00:05 + Swipe up for sync）、`-dimmed -recordingUI`（纯黑单点）；上滑同步与轻点启停未在模拟器点击 |
| 真机 10 分钟转写质量 | 2026-12-15 iPhone 15 Pro Max 真机：旧路径 600s 片只出 1 句乱码（覆盖 374.9s）；新路径 `AudioNormalizer + SpeechAnalyzer` 31 条结果 → 16 段，覆盖 386.8s（该片 387s 后无人声，whisper 核对一致） |
| 手机传输进度卡片布局 | 模拟器 `-showAudio -fakeTransfer` / `-fakeQueued` 截图（数据为手写，不代表真实传输） |
| 两端编译 | `make device`、`make phone` 均 `BUILD SUCCEEDED` |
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

1. **长音频被识别引擎截断（风险最高，未证实）。**
   `SFSpeechRecognizer` 对单次请求的音频时长有上限，不同系统版本/引擎（on-device vs server）
   不同。若 10 分钟片只识别出前一两分钟，用户看到的是「前面有任务、后面全空」，
   不查日志根本看不出原因。检测已埋：片长 > 60s 且最后一段结束时间 < 片长的 80%，
   会写 `手机：注意 转写覆盖只到 …`。
   **处置**：先测（§8-B），确认真截断再加「切分 + 偏移合并」。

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

## 9.5 版本号（双端一致）

- **界面唯一来源**：`Shared/Domain/AppVersion.swift` → `AppVersion.current`（当前 `2.2.6`），
  展示用 `AppVersion.display`（`v2.2.6`）。两个 target 都编 `Shared`，所以手机端与手
  表端界面上的版本号必然相同，不可能一边新一边旧。
- **系统层面**（设置 → 通用 → 关于本机、`Info.plist` 的 `CFBundleShortVersionString`）
  由 `project.yml` 的 `settings.base.MARKETING_VERSION` 经 `$(MARKETING_VERSION)` 注入两端；
  `CURRENT_PROJECT_VERSION` 同理给 `CFBundleVersion`。
- **发版规矩：任意一端有功能改动就要做**（不要只改一端）：
  1. 改 `AppVersion.current`；
  2. 改 `project.yml` 的 `MARKETING_VERSION` 为同一个字符串；
  3. `make promises`（最后 3 项断言 `project.yml` 里只有一处 `MARKETING_VERSION` 且与
     `AppVersion.current` 相等；忘了第 2 步会红）；
  4. `make gen`（或 `make phone` / `make device` / `redeploy.sh`）重新生成两端 `Info.plist`；
  5. 双端都重装，确认界面上是同一个 `vX.Y.Z`。
- **展示位置**（都带可访问性标签「Athos 版本 X.Y.Z」）：
  - 手机：首页（时间线）底部居中 `Athos v2.2.6`；设置页底部与品牌卡；录音页日历/当日列表下方居中。
  - 手表：主屏顶栏（两个入口右侧，7pt，`v2.2.6`）；承诺页蓝牙状态行末尾；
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
| `docs/ICON-V2.md` | 图标，与功能无关 |
