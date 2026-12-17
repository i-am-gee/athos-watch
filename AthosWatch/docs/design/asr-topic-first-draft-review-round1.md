# Athos ASR 话题时间线 · Round 1 独立审查

**审查结论：需整改（暂不 PASS）**

| 严重度 | 数量 | 处理要求 |
|---|---:|---|
| 阻断 P0 | 5 | 本轮必须修复或补齐验收证据 |
| 应修 P1 | 10 | 建议第一稿验收前完成 |
| 建议 P2 | 6 | 可安排下一轮 |
| 核心验收目标 | 5 项 | 1 项通过，3 项部分通过，1 项证据不足 |

第一稿已经建立了可继续迭代的领域模型、转写引擎和话题页面。**目前最大的风险是原话证据与派生话题之间的一致性，以及真实语义整理能力尚未得到验证。**

尤其需要注意，现有实现可能在删除录音、重新转写、连续收到多段录音后，继续展示已经失去依据的摘要和待办。

本次严格采用只读静态审查，仅查看指定文件、设计文档及四张截图。未修改文件、读取密钥、执行测试、构建项目或调用外部服务。下文将源码可以证明的行为与尚未验证的运行结果分开评价。

---

# 一、用户目标逐项验收

| 验收目标 | 结论 | 审查依据 |
|---|---|---|
| ① 按真实聊天话题分类 | **部分通过** | 已建立语义模型接口、提示词和校验器，但生产路径直接把全天内容交给模型，会话聚合和缺片检测尚未接入，真实模型未验证 |
| ② 每段转写准确 | **证据不足** | WhisperKit 已接入，空结果和异常可回退 Apple，但存在已知同音字错误，完整度审计使用较粗粒度的 segment 时间，真实人声未经验证 |
| ③ 按话题生成标题和摘要 | **部分通过** | 数据结构、非空校验、持久化及展示已实现，摘要事实一致性和真实模型生成效果未验证 |
| ④ 只有存在待办的话题才单列待办 | **通过（展示规则）** | `showsActionSection` 与 SwiftUI 条件渲染正确，截图 03 符合要求。待办语义正确性和过期证据问题仍需整改 |
| ⑤ App 展示完整话题时间线 | **部分通过** | 默认话题首页及卡片交互已实现，但跨天、静默边界、重转元数据、缺片及整理竞争会导致时间线不完整或不准确 |

**范围判断：** 本轮按用户确认的第一稿目标验收。V2 中完整的 Qwen3 引擎、声纹注册、正式账本迁移、商业发行体系等，不作为本轮强制通过条件。

---

# 二、阻断项 P0

## R01｜重新转写会覆盖已有的精确时间映射及会话元数据

**严重度：阻断**

**证据位置**

- `Phone/Services/PhoneLink.swift:652–684`，`retranscribe(_:)`
- `Phone/Services/PhoneLink.swift:366–381`，`accept(...)`
- `Phone/Data/AudioLibrary.swift:448–452`，`writeSidecar`
- `Shared/Transport/LinkProtocol.swift:47–57`

重新转写时重新创建了一个只包含基础字段的描述对象。

```swift
SegmentDescriptor(
    id: identifier,
    startedAt: started,
    duration: duration,
    bytes: size
)
```

随后 `force: true` 进入 `accept`，执行：

```swift
AudioLibrary.writeSidecar(descriptor, for: destination)
```

新描述对象中以下字段均为 nil。

- `sessionID`
- `sequence`
- `timelineSpans`
- `wallEndedAt`
- `timeZoneID`
- `schemaVersion`
- `digest`

这会覆盖原有 sidecar，即使后续转写失败，原有元数据也已经丢失。

**实际影响**

一段原本拥有准确静默映射的录音，用户点一次重新转写后，可能永久退回估算时间，并丢失原会话归属。

**整改方向**

- 重转优先读取并保留已有完整 `SegmentDescriptor`。
- 只更新确实需要重新计算的字段。
- 将本地重转与新文件接收的 sidecar 写入逻辑分离。
- 同一文件收到更完整的元数据时，也应允许更新元数据，避免 `already` 提前返回。

**复验要求**

带完整 V2 元数据的录音分别执行重转成功、重转失败、保留旧稿，三种情况下原会话信息和时间映射均不得丢失。

---

## R02｜删除或重转后，旧摘要和待办可能继续引用不存在或错误的原话

**严重度：阻断**

**证据位置**

- `Shared/Domain/TopicDigest.swift:5–6`
- `Phone/Data/TopicStore.swift:67–95`
- `Shared/Domain/TopicTimeline.swift:92–120`
- `Phone/Data/TopicStore.swift:287–317`
- `Phone/Data/AudioLibrary.swift:384–417`

这里存在两个相互叠加的问题。

### 1. 句子 ID 无法跨转写版本保持语义稳定

领域层注释明确要求避免纯序号导致的错位，但实际生成方式为：

```swift
id: "\(item.id)#\(index)"
```

例如：

| ID | 第一次转写 | 第二次转写 |
|---|---|---|
| A#0 | 周五发名单 | 好的 |
| A#1 | 下周安排培训 | 周五发名单 |
| A#2 | — | 下周安排培训 |

旧待办引用 `A#0`，重新转写后可能指向“好的”。

虽然 fingerprint 会发生变化，但旧话题仍然可以被解析和展示。

### 2. 部分原话缺失时仍保留整个话题及其待办

```swift
let resolved = topic.sentenceIDs.compactMap { byID[$0] }
guard !resolved.isEmpty else { continue }
```

这里只要求至少一句原话仍然存在。

之后直接使用：

```swift
actionItems: topic.actionItems
```

假设某话题由录音 A、B 组成，待办唯一证据来自 B。用户删除 B 后，只要 A 仍然存在，原待办仍可能继续显示。

这与 `TopicTimeline.swift:85` 及 `docs/HANDOFF.md:847` 中“缺句子的话题跳过”的描述不一致。

**整改方向**

- 句子 ID 引入不可混淆的录音内容版本、转写 revision 和句子定位信息，或使用持久化原话 ID。
- 快照恢复时检查所有引用是否完整。
- 对任何缺失证据的待办停止正式展示。
- 原文变更后，旧摘要只能明确作为历史版本处理，避免与新原话混合展示。
- 删除后同步处理派生 digest，防止旧内容在相同文件 ID 重新出现时复活。

**复验要求**

覆盖部分删除、全部删除、同 ID 文件替换、重转分句增减、唯一待办证据删除五种情况。

---

## R03｜自动整理存在丢失更新的竞争条件

**严重度：阻断**

**证据位置**

- `Phone/Data/TopicStore.swift:128–138`，`transcriptionDidChange`
- `Phone/Data/TopicStore.swift:168–196`，`organize`
- `Phone/Services/PhoneLink.swift:501–514`

当前逻辑在当天处于 `.organizing` 时直接返回。

```swift
guard TopicModelProvider.isAvailable,
      statusByDay[dayStart] != .organizing,
      !sentences(on: dayStart).isEmpty else { return }
```

而 `organize` 在模型调用前获取句子，在异步调用结束后直接保存。

可以静态推导出以下执行顺序：

| 时刻 | 事件 |
|---|---|
| T1 | 录音 A 转写完成，开始整理 A |
| T2 | 模型仍在运行，录音 B 转写完成 |
| T3 | 因当天正在整理，B 的触发被直接丢弃 |
| T4 | A 的整理结果返回并保存 |
| T5 | 状态被设置为 `.ready`，实际摘要已经过期 |

如果当天没有下一段录音到达，也没有用户手动操作，B 将长期无法进入自动生成的话题。

`@MainActor` 可以保护同步状态访问，但无法消除跨 `await` 的业务竞争。

**整改方向**

- 每天维护输入版本号或 dirty 标记。
- 整理期间收到更新时记录待处理状态。
- 保存前重新计算输入 fingerprint。
- 输入变化时丢弃旧结果，并合并触发一次最新整理。
- 当天录音被删除或替换时，同样作废正在运行的旧任务。
- 对短时间连续收到的切片适当合并触发，避免反复整理全天内容。

**复验要求**

使用可控制返回时机的假模型，在一次整理期间连续新增三段录音、删除一段录音，最终持久化结果必须与最新输入一致。

---

## R04｜话题保存失败仍然显示整理成功

**严重度：阻断**

**证据位置**

- `Phone/Data/TopicStore.swift:188–189`
- `Phone/Data/TopicStore.swift:237–285`
- `Phone/UI/TopicTimelineView.swift:173–227`

`storeDigest` 保存失败时确实会恢复旧值，这是正确的。

```swift
if !saveDigests() {
    if let old { stored[key] = old }
    else { stored.removeValue(forKey: key) }
    return
}
```

但是上层没有接收保存结果。

```swift
storeDigest(digest, for: dayStart)
statusByDay[dayStart] = .ready
```

因此以下场景均可能出现错误的成功状态：

- 文件只读保护。
- 可用存储空间不足。
- 编码失败。
- 原有 JSON 损坏。
- 文件写入失败。

此外：

- `TopicStore.swift:254` 使用 `try?` 复制损坏文件，即使复制失败也提示“已备份”。
- `TopicStore.swift:266` 编码失败直接返回 false，没有具体错误。
- 话题页没有展示 `TopicStore.lastError`。

**整改方向**

- `storeDigest` 改为 `throws` 或返回明确的 `Result`。
- 只有持久化成功后才设置 `.ready`。
- 失败时保留旧快照，展示本次未保存的具体原因。
- 区分损坏备份成功、备份失败、读取失败。
- 只读状态下提供明确的恢复入口或恢复说明。

**复验要求**

注入读失败、JSON 损坏、备份失败、写失败和编码失败，确认旧文件不被覆盖，界面不报告虚假成功。

---

## R05｜真实语义整理尚未形成可验收的端到端闭环

**严重度：阻断，包含验收证据不足**

**证据位置**

- `Phone/Data/TopicStore.swift:99–109、174–188`
- `Shared/Domain/TopicDigest.swift:316–340、392–424`
- `Phone/Services/FoundationModelsTopicClient.swift:14–45、75–101`
- `docs/design/asr-topic-final-design-v2.md:705–721`
- `docs/HANDOFF.md:858–860`

当前实现把一天内全部已转写内容拼成一个 prompt，执行一次：

```swift
let response = try await session.respond(to: user)
```

目前没有看到：

- 输入上下文长度预算。
- 输出 JSON 长度预算。
- 超长输入处理。
- 跨窗口话题合并。
- 模型输出截断后的恢复。
- 约束性重新生成。
- 真实 Foundation Models 成功整理中文录音的证据。

此外，当前唯一客户端依赖支持 Apple Intelligence 的设备。不可用设备能够显示错误，但没有可实际完成整理的其他路径。

实际 prompt 使用文件名形式的句子 ID，系统指令示例却是 `S1`、`S2`。这也会增加模型复制错误和上下文开销。

**整改方向**

本轮无需强制落地完整 Qwen3 方案，但至少应完成：

1. 在可用设备上跑通真实中文录音的语义整理。
2. 建立输入、输出长度控制。
3. 使用短编号和内部真实 ID 的映射。
4. 对长输入采用有重叠的窗口及跨窗口合并。
5. 明确模型不可用时的可用功能与恢复方式。
6. 对生成失败和校验失败提供有限次数的受约束重试。

**最低复验场景**

| 场景 | 预期 |
|---|---|
| 同一话题跨越两个 10 分钟文件 | 保持语义连续 |
| 同一文件内出现三个不同话题 | 分成三个实际话题 |
| 话题中途发生长静默 | 根据语义判断，不机械切断 |
| 纯聊天且无承诺 | 不生成待办 |
| 明确承诺和否定承诺混合 | 不把否定表达提取为正向待办 |
| 连续 30–60 分钟真实录音 | 不因单次输入过长导致整场整理失败 |

这一项是本轮最关键的验收缺口。演示数据和假模型可以证明工程结构，不过真实话题分类能力仍待实证。

---

# 三、应修项 P1

## R06｜静默恢复的 span 边界映射错误，句尾时间可能失真

**位置**

- `Shared/Domain/ConversationTimeline.swift:28–40、46–80`
- `Shared/Domain/TopicDigest.swift:38–40`
- `Phone/Data/TopicStore.swift:83–94`

当前两个相邻 span 都包含自己的终点和起点，匹配时优先前一个。

例如：

| 媒体区间 | 实际时间 |
|---|---|
| 0–120 秒 | 10:00–10:02 |
| 120–180 秒 | 10:07–10:08 |

此时 `wallTime(forMediaOffset: 120)` 返回 10:02。

如果 120 秒是静默恢复后的第一句话起点，正确时间应为 10:07。

另外，`endWallTime` 直接用开始时间加媒体时长。句子跨越未写入音频的静默区间时，会低估实际结束时间。

`isValid` 也没有拒绝负媒体起点、彼此重叠的 span 或倒退的墙上时间。

**整改方向**

采用明确的起点、终点边界规则，分别映射句首与句尾。加入区间连续性、重叠与单调性检查。无法可靠映射时标记估算，并在话题卡片上体现。

---

## R07｜会话聚合和缺片检测尚未进入生产路径

**位置**

- `Shared/Domain/ConversationTimeline.swift:137–183`
- `Phone/Data/TopicStore.swift:68–109`
- `Shared/Transport/LinkProtocol.swift:47–57`

领域层 `assemble` 能够按 `sessionID` 聚合、按 sequence 排序，旧协议独立成组，基本实现正确。

但 `TopicStore` 只调用了 `AssembledSession.wallTime`，没有调用：

```swift
ConversationSessionAssembler.assemble(...)
ConversationSessionAssembler.missingSequences(...)
```

因此真实整理过程中：

- 不知道上下两片是否属于同一个会话。
- 不知道中间是否缺片。
- 无法向模型或页面表达会话尚不完整。
- 旧协议虽然在领域层独立，实际进入模型后仍是全天平铺。

此外，`missingSequences` 只检查已知最小值到最大值之间的空洞。重复序号、缺失首片及超大序号跨度会被忽略，极端整数输入的 `last - first` 还有溢出风险。

**整改方向**

先按会话装配，再组织语义输入；缺片作为完整性信息传给模型和 UI，禁止将缺失内容推断成已经发生的事实。异常片序应报告异常状态。

本轮未授权查看手表采集端实现，因此无法确认实机是否已经产生新协议所需的时间映射。

---

## R08｜跨天录音按文件开始日期归类，可能导致话题显示在错误日期

**位置**

- `Phone/Data/TopicStore.swift:42–47、99–124、154–159、287–295`
- `Phone/Data/AudioLibrary.swift:206–220`
- `Phone/Services/PhoneLink.swift:514`

当前代码先按录音文件的 `startedAt` 过滤，再转换句子。

```swift
.filter { calendar.isDate($0.startedAt, inSameDayAs: dayStart) }
.flatMap { makeSentences(from: $0) }
```

例如 23:57 开始的录音，00:04 的讲话仍然进入前一天。第二天甚至可能没有日期入口。

协议提供了 `timeZoneID`，但 `AudioLibrary.Item` 没有保留该字段，`TopicStore` 重建 descriptor 时也明确传入 nil。

**整改方向**

- 按实际映射后的句子墙上时间建立日期索引。
- 保留原始采集时区。
- 对跨午夜的同一会话保留语义连续性。
- 更新一段跨天录音时同时刷新涉及的全部日期。
- 日期展示策略与相对时间解释策略分别明确。

---

## R09｜WhisperKit 完整度审计粒度不足，低质量结果不会触发兜底

**位置**

- `Phone/Services/WhisperTranscription.swift:35–78`
- `Phone/Services/LocalTranscriber.swift:143–156、232–251`
- `Phone/Services/PhoneLink.swift:483–507`

已确认当前配置开启 `wordTimestamps`，没有传入 `promptTokens`，符合此前时间戳异常的整改方向。

但是 `allWords` 目前只用于日志。

审计实际使用：

```swift
let start = max(0, sentence.start)
let end = start + max(0.05, sentence.duration)
```

这里的数据来自 Whisper segment，而非词级时间。

如果一个 segment 覆盖 20 秒，但其中实际漏识别了若干秒语音，只看 segment 起止可能让审计高估覆盖程度。

同时只要 `grouped` 非空，即使：

- 审计为 partial；
- 时间戳明显异常；
- 识别结果置信度低；
- 只有少量文字；
- 结果疑似重复或幻觉；

当前 Whisper 路径仍然直接返回，没有进入 Apple 补转或质量比较。

**整改方向**

- 优先使用有效词级时间构建审计区间。
- 缺少词级时间时明确降低审计可信度。
- 校验时间有限性、顺序及音频边界。
- 不将人为补出的 0.05 秒用于证明有效覆盖。
- 对明显异常或缺口结果执行局部补转与候选质量比较。
- 保留原始可信结果，避免低质量兜底覆盖更好的旧稿。

**特别说明：覆盖率 100% 只能说明当前审计规则判定覆盖充分，不能证明文字准确率 100%。**

---

## R10｜WhisperKit 模型缓存缺少完整性检查及损坏恢复

**位置**

- `Phone/Services/WhisperTranscription.swift:20–28、96–170`
- `project.yml:33–35、51–52`

首次加载的共享 `loadingTask` 设计合理，能避免默认路径重复创建加载任务。

缓存检查目前只要求发现：

```swift
AudioEncoder.mlmodelc
```

并满足：

```swift
folder.lastPathComponent.contains(modelVariant)
```

存在以下风险：

- 下载中断后只留下部分模型文件。
- 目录存在但文件损坏。
- variant 名称部分匹配。
- 加载损坏缓存失败后，下次仍然命中同一缓存。
- 切换模型后旧缓存没有明确的空间管理策略。

**整改方向**

使用精确 variant 标识、完整文件清单及可验证的完成标记。缓存加载失败后隔离损坏版本，允许一次受控重新下载。下载失败时继续保留 Apple 兜底。

---

## R11｜话题页面未完整表达 partial、failed、unfinished 和模型不可用状态

**位置**

- `Phone/Data/AudioLibrary.swift:235–248`
- `Phone/Data/TopicStore.swift:154–159`
- `Phone/UI/TopicTimelineView.swift:173–249、268–345`
- `Phone/Services/FoundationModelsTopicClient.swift:83–91`

当前状态组合审查结果如下。

| 数据状态 | 当前行为 | 判断 |
|---|---|---|
| 无录音、无快照 | 展示空态 | 正常 |
| 有转写、无快照 | 提供整理入口 | 正常 |
| 整理中、无快照 | 展示整理进度 | 正常 |
| 整理中、有旧快照 | 继续展示旧内容 | 基本合理 |
| 整理失败、无快照 | 失败卡及其他空态可能同时出现 | 需修 |
| 整理失败、有旧快照 | 展示失败及旧内容 | 应说明旧版本 |
| 有快照、新录音待转写 | 不展示尚未完成的录音状态 | 需修 |
| 部分转写 `.partial` | 未计入 unfinished | 需修 |
| 部分成功、部分失败且无快照 | 可能只展示等待转写，隐藏现有内容的整理入口 | 需修 |
| 模型不可用 | 自动整理直接返回，用户点整理后才看到失败 | 需修 |
| 无录音但遗留 digest | 可能展示已有转写的误导性提示 | 需修 |

另外，整理期间如果存在 stale banner，其按钮仍可能出现，虽然存储层会拒绝重复整理，但用户得不到清晰反馈。

**整改方向**

将录音完整性、模型可用性、整理执行状态和已保存结果版本独立表达，统一生成页面状态。存在部分可用内容时允许查看和整理，同时标明尚有缺口。

---

## R12｜DEBUG 演示数据没有完全隔离真实存储

**位置**

- `Phone/Data/TopicStore.swift:42–62、118–146、168–189、309–380`
- `Phone/UI/TopicTimelineView.swift:236–248`

演示快照本身确实只保存在内存。

不过 `TopicStore` 初始化顺序为：

```swift
loadDigests()
observeLibrary()
rebuildSnapshots()
```

随后才判断是否进入演示模式。

因此演示模式仍然可能：

- 读取真实话题记录。
- 对损坏的真实文件执行备份。
- 订阅真实录音库变化。
- 通过“重新整理”读取真实录音并写入真实 digest。
- 接收真实自动整理触发。

这不符合完全隔离的演示数据设计。

**整改方向**

在真实存储初始化之前确定运行模式。演示模式使用独立内存存储，禁止真实整理、文件读写和自动订阅。演示回听应明确禁用或绑定独立演示音频。

---

## R13｜摘要和待办只验证引用存在，尚未验证证据是否支持结论

**位置**

- `Shared/Domain/TopicDigest.swift:154–214、316–326`
- `Phone/Data/TopicStore.swift:335–374`
- `docs/design/asr-topic-final-design-v2.md:764–780`

现有校验器能拒绝：

- 空标题和空摘要。
- 空待办。
- 无证据待办。
- 不存在的证据 ID。
- 引用其他话题的证据。

但以下内容仍可能通过：

| 实际原话 | 模型输出 |
|---|---|
| 我周五不一定能发 | 周五发出 |
| 这个先不要做 | 完成这项工作 |
| 对方说明天回复 | 我明天回复 |
| 是否周五提交还没确定 | 周五前提交 |

只要引用同话题中真实存在的 ID，结构校验就可能通过。

演示数据本身也存在类似证据问题。

- `TopicStore.swift:336–341、352` 的原话没有明确出现“排班系统”，标题加入了该信息。
- `TopicStore.swift:345–346、370` 原话询问是否预约，但摘要直接认定“目前还没有预约”。
- 第三个话题包含“场地我下午去看看”，却被手工指定为空待办，作为无待办语义样例存在歧义。

**整改方向**

本轮至少增加否定、未确定、责任主体、数字及期限的证据一致性保护。证据不足时降级为待确认或不生成待办。同时修订演示数据，使用真正没有行动承诺的纯聊天场景。

---

## R14｜领域校验器仍存在异常输入崩溃及语义边界漏洞

**位置**

- `Shared/Domain/TopicDigest.swift:147–148、163–174、217–245、282–308、344–367`
- `Shared/Domain/ConversationTimeline.swift:177–182`

主要问题如下。

| 问题 | 影响 | 修复方向 |
|---|---|---|
| `Dictionary(uniqueKeysWithValues:)` 接收重复输入 ID | 可能触发运行时崩溃 | 显式检查并抛出可处理错误 |
| 无 topic、全部 ignored | 一律 `emptyTopics` | 允许所有原话均为寒暄或噪声时产生合法空结果 |
| A、B、A 的非连续句子组成同一个话题 | 违反当前提示词第 6 条 | 增加连续性检查，并明确 ignored 句子的处理 |
| topic 排序使用输入数组序号 | 调用方未排序时，不能确保按最早实际时间排序 | 明确输入契约或在内部统一排序 |
| 排序后保留模型原始 `order` | 顺序字段可能与数组显示顺序不同 | 排序后重新编号 |
| fingerprint 未覆盖算法版本、模型版本及估算标记 | 算法变化时可能沿用旧 digest | 明确数据过期与算法过期的判断策略 |
| JSON 使用首个 `{` 到最后一个 `}` | 多个对象、带花括号的前后说明容易解析失败，单元素数组可能被意外接受 | 使用严格顶层结构及感知字符串转义的对象提取 |
| `last - first` | 极端 sequence 输入可能溢出 | 使用安全减法与合法范围检查 |

当前 FNV-1a 实现作为普通变更检测指纹是合理的，本轮无须因此替换为更复杂的算法。

---

## R15｜全量重建及主线程工作存在长录音性能风险

**位置**

- `Phone/Data/TopicStore.swift:14、99–109、128–136、287–317`
- `Shared/Domain/ConversationTimeline.swift:115–127`
- `Phone/Services/WhisperTranscription.swift:13、55–90、143–156`
- `Phone/Services/LocalTranscriber.swift:24、110–129`
- `Phone/UI/TopicTimelineView.swift:28–36、459–466`

目前每次转写更新可能触发：

1. 通过录音库订阅重建快照。
2. 通过 `transcriptionDidChange` 再次重建。
3. 整理保存后再次重建。

每次重建遍历所有日期，每个日期又重新过滤全部录音。每条句子计算映射时还会重新构造并排序 timeline。

另外，音频归一化调用、部分文件操作、繁简转换以及快照构建均位于 `@MainActor` 相关路径。

不能仅凭源码认定 Core ML 推理本身阻塞主线程，但当前同步工作已经有明显的优化空间。

**整改方向**

- 按受影响日期增量重建。
- 每个录音只解析一次 timeline。
- 合并录音库变化与主动刷新。
- 将耗时的纯计算、文件检查和音频处理移出主线程。
- 卡片及长句列表考虑懒加载。
- 明确共享 WhisperKit 实例的推理串行策略。

---

# 四、建议项 P2

| 编号 | 文件位置 | 建议 |
|---|---|---|
| R16 | `Phone/UI/TopicTimelineView.swift:351–375、438–445、474–510` | 采用 Dynamic Type 文本样式，避免大量固定 10–14pt 字号；长说话人名称避免单行截断，VoiceOver 应朗读时间是否估算 |
| R17 | `Phone/UI/TopicTimelineView.swift:86–89、524–541` | 切换话题、删除正在播放的录音、点击缺失音频时同步停止原播放，复核同文件不同句子的跳转行为 |
| R18 | `Phone/Services/WhisperTranscription.swift:159–186`、`Phone/UI/SettingsView.swift:121–129` | 增加模型下载进度、失败重试、取消、磁盘占用及删除管理，避免只有日志可见 |
| R19 | `Phone/Services/FoundationModelsTopicClient.swift:34–44、48–68`、`Shared/Domain/TopicDigest.swift:400–407` | 保留错误类型，避免多次包装 `localizedDescription` 后丢失原本的中文错误原因 |
| R20 | `Phone/UI/TopicTimelineView.swift:420–456` | 待办支持直接跳转到对应证据句，用户可以快速核实责任人、期限及原话 |
| R21 | `Phone/App/AthosPhoneApp.swift:54–80`、`Makefile:64–72` | 明确手机截图脚本所需的 Tab 参数。原依赖默认承诺首页的流程需要显式使用 `-showPromises` |

这些项目不必全部阻塞第一稿，但在进入真实用户长期试用前值得处理。

---

# 五、已审查通过的实现

以下部分具有明确的正面源码证据，建议保留。

| 检查项 | 结果 | 证据 |
|---|---|---|
| 新协议字段向后兼容 | 通过 | `LinkProtocol.swift:47–57`，可选属性设计支持旧记录缺少字段 |
| 旧协议独立会话 | 领域层通过 | `ConversationTimeline.swift:147–166` |
| 静默区间内部反向查询 | 基本通过 | `ConversationTimeline.swift:59–68`，未覆盖的实际时间返回 nil |
| 缺失映射退回估算 | 通过 | `ConversationTimeline.swift:123–127` |
| 正常输入句子唯一覆盖 | 通过 | `TopicDigest.swift:167–174、217–230` |
| 待办非空及同话题引用 | 通过 | `TopicDigest.swift:178–203` |
| 普通 Markdown 和前后缀解析 | 通过 | `TopicDigest.swift:344–367` |
| 说话人去重保序 | 通过 | `TopicTimeline.swift:106–110` |
| 空待办不渲染待办区 | 通过 | `TopicTimeline.swift:39–40`、`TopicTimelineView.swift:378–380` |
| 默认本机转写模式 | 通过 | `AppSettings.swift:113` |
| Whisper 异常及无结果回退 | 通过 | `LocalTranscriber.swift:143–159` |
| 本机模式禁止静默切换联网识别 | 通过 | `LocalTranscriber.swift:529–535、621` |
| Whisper 无须系统 Speech 授权 | 通过 | `LocalTranscriber.swift:143–156` |
| 系统转写保留授权检查 | 通过 | `LocalTranscriber.swift:135–159` |
| 避免自定义 promptTokens | 通过 | `WhisperTranscription.swift:35–49` |
| 首次加载共享任务 | 基本通过 | `WhisperTranscription.swift:96–115` |
| 下载进度日志并发保护 | 通过 | `WhisperTranscription.swift:175–186` |
| JSON 原子写入及内存回滚 | 基础机制通过 | `TopicStore.swift:259–285`，上层成功状态仍需 R04 整改 |
| 真实说话人未知时不冒充本人 | 通过 | `TopicStore.swift:93–94` |
| 默认 Tab 和三个显式参数 | 通过 | `AthosPhoneApp.swift:54–80` |
| Whisper Probe 的 DEBUG 隔离 | 源码通过 | `AthosPhoneApp.swift:7–38` |
| 演示和滚动参数的 DEBUG 隔离 | 源码通过 | `TopicStore.swift:38–40、57–62、322–380`，`TopicTimelineView.swift:44–57、79–84` |
| WhisperKit 手机端依赖声明 | 通过 | `project.yml:33–35、51–52` |

### 关于 `usePrefillPrompt`

当前配置为：

```swift
usePrefillPrompt: true
```

同时没有提供自定义 `promptTokens`。

不能仅根据 `usePrefillPrompt: true` 就认定此前的时间戳问题重新出现。现有整改方向合理，仍应通过词时间与音频实际位置对照来确认效果。

### 关于 Release

新增 `-whisperProbe`、演示及截图定位入口均可见明确的 DEBUG 编译条件。

`-showAudio`、`-showReview`、`-showPromises` 没有 DEBUG 限制，但它们目前仅决定初始页面，未发现借此改变转写策略或注入数据的行为。

本次没有检查 Release 二进制，因此只给出源码层通过结论。

---

# 六、测试与文档证据审查

## 6.1 `topiccheck` 的覆盖范围

`Makefile:38–41` 编译范围为：

```makefile
Shared/Domain/*.swift
Shared/Transport/*.swift
Tests/topics/main.swift
```

因此即使 49 项全部通过，也无法直接覆盖：

- `TopicStore` 的读写、竞争和自动刷新。
- WhisperKit 下载与推理。
- Foundation Models 实际调用。
- SwiftUI 页面状态组合。
- PhoneLink 重转元数据保护。
- 真实录音删除后的派生结果处理。

`Tests/topics/main.swift:254` 使用假模型验证调用、解析及校验链路，这部分有价值。

但 `Tests/topics/main.swift:306–311` 只验证了某话题的句子**全部找不到**时跳过，未覆盖 R02 中更危险的部分证据丢失。

`Makefile:84–87` 的 `gate` 只编译音频门控相关代码，也不能作为话题功能通过的直接证据。

## 6.2 截图核查

已实际查看指定目录内四张截图。

| 截图 | 核查结果 |
|---|---|
| `01-topics-home.png` | 确认默认话题页、四 Tab、3 个话题、3 条待办，卡片展示符合第一稿方向 |
| `02-topic-expanded-sentences.png` | 确认展开原话、说话人、时间及播放入口 |
| `03-topic-no-action.png` | 确认第三个话题没有独立待办区域 |
| `04-empty-state.png` | 确认无话题空态 |

截图能够证明预设数据下的页面呈现。

以下行为没有截图或其他独立运行证据：

- 实际播放及偏移定位。
- 真实语义整理。
- 模型不可用。
- 整理中及失败重试。
- 过期话题。
- 部分转写及缺片。
- 跨天录音。
- 大字号及 VoiceOver。

## 6.3 HANDOFF §13 准确性

`docs/HANDOFF.md:839–860` 整体上较为如实，特别是明确披露了真实人声、Foundation Models 可用性、说话人分离和未提交状态。

以下描述建议修正。

| 文档位置 | 当前表述存在的问题 | 建议 |
|---|---|---|
| 845 | 会话聚合和缺片检测容易被理解为已接入实际流程 | 标注为领域层已实现，生产路径待接入 |
| 846 | 将 `段ID#句序号` 描述为稳定 ID | 说明仅在同一转写版本内稳定 |
| 847 | 缺句子的话题跳过 | 目前仅全部缺失时跳过 |
| 850 | 损坏时已备份 | 复制失败未处理，应表述为尝试备份 |
| 850 | DEBUG 演示不写盘 | 仅演示快照自身不写盘，真实 Store 尚未隔离 |
| 851 | 支持转写未完成状态 | 尚未覆盖 partial 及已有快照的混合状态 |
| 858 | TTS 完整度 100% | 明确为现有审计规则下的覆盖率，不能代替识别准确率 |

`WhisperTranscription.swift:6–8` 和 `SettingsView.swift:121` 中关于中文口语、标点更稳定的表述也建议暂时收敛。现有测试规模不足以支持对真实中文聊天的普遍质量比较。

---

# 七、下一轮建议补充的回归测试

以下为针对本轮缺陷提出的复验用例，本次没有执行。

| 优先级 | 用例 | 验收标准 |
|---|---|---|
| P0 | 重转前后 sidecar 对比 | 全部时间及会话元数据保留 |
| P0 | 重转导致句子序号变化 | 旧待办不得错误关联新句子 |
| P0 | 删除话题中唯一待办证据 | 失效待办不得继续正式展示 |
| P0 | 整理期间新增录音 | 最终摘要包含最新有效输入 |
| P0 | 整理期间删除录音 | 旧任务不得恢复被删除的内容 |
| P0 | 写入失败和损坏只读 | 保留旧数据，明确显示保存失败 |
| P0 | 真实 Foundation Models 跨片中文对话 | 正确生成跨片话题、摘要和证据 |
| P1 | 静默恢复恰好落在 span 边界 | 正确映射句首与句尾 |
| P1 | 一句话跨越静默区间 | 结束时间准确 |
| P1 | 23:57–00:07 跨天录音 | 日期索引及实际时间正确 |
| P1 | 会话序号 0、1、3 | 明确提示缺 2 |
| P1 | 重复 ID、异常 sequence | 返回可处理错误，无崩溃 |
| P1 | 所有句子都是寒暄 | 合法空话题，无虚构摘要 |
| P1 | 损坏模型缓存 | 可恢复或可靠回退 |
| P1 | Whisper 非空但严重漏识别 | 标记缺口并尝试修复 |
| P1 | 演示模式点击重新整理 | 不接触真实话题文件 |
| P1 | 有快照且新增 partial 录音 | 明确提示内容不完整 |

---

# 八、未验证项与下一轮范围

## 第一稿验收前必须补齐

1. 支持 Foundation Models 的真实 iPhone 中文整理端到端证据。
2. 至少一组真实中文多人对话的转写与人工原文对照。
3. 跨越 10 分钟切片的同话题连续性。
4. 删除、重转、自动整理并发及落盘失败回归。
5. 真实采集端是否产生有效的 `sessionID`、`sequence` 和 `timelineSpans`。
6. Whisper 词级时间、审计覆盖和实际回听位置的一致性。

## 可以安排下一轮

- Qwen3-4B 端侧替代方案。
- 说话人分离、本人识别及声纹注册。
- ForcedAligner 和 SenseVoice 复核。
- 完整的模型下载管理和资源回收。
- 长录音峰值内存、耗时、发热及电量评测。
- 商业级标注黄金集及准确率指标。
- 正式账本迁移、用户纠正和多版本历史管理。

本次未独立验证用户提供的测试通过数量、模拟器构建结果、模型下载大小、实际安装包体积、真机内存峰值及 Release 产物。没有证据表明这些报告虚假，也没有足够材料将其认定为已独立复验。

---

# 九、最终评审意见

**结论：需整改。**

建议保留现有第一稿的主体架构，按照以下顺序整改：

1. **先保护原始证据**，解决重转元数据丢失、原话错位和删除后残留待办。
2. **再保证整理结果可靠**，解决异步竞争、落盘失败及过期状态。
3. **接通真实会话时间线**，处理静默、跨天、跨片和缺片。
4. **完成真实模型验收**，验证中文转写、真实话题划分和摘要待办质量。
5. 最后完善交互、性能和无障碍。

当前版本可以认定为**话题时间线工程原型已搭建完成，演示页面基本符合预期**。在上述五项阻断问题关闭前，尚不建议将其认定为已经完成真实聊天话题整理的第一稿验收。
