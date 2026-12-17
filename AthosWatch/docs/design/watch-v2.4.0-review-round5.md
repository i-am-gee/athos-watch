# Athos Watch v2.4.0 第五轮独立复验报告

**验收结论：需整改（REJECTED）**

第四轮 P0 的主要故障路径已修复，回执保护、切片结算、删除确认也取得实质进展。但两个 P1 尚未完全关闭，跨会话写盘和正式详情页停止操作仍存在验收证据缺口。

**暂不通过模拟器整体验收，不批准进入验收提交或发布环节。**

## 一、审查范围

| 项目 | 核查结果 |
|---|---|
| 仓库 | `AthosWatch` |
| HEAD | `bca183b`，已核实 |
| 审查方式 | 静态源码审查、测试断言审查、文档核对、截图检查 |
| 截图 | 已核实共 108 张，逐张检查最大字号相关 10 张 |
| 测试及构建 | 仅审查开发方报告与测试源码，未执行 |
| 文件修改、提交、推送、发布 | 均未执行 |
| 密钥、外部服务 | 未读取、未调用 |

本次为第五轮复验，已经超过请求中说明的常规三轮整改上限，如实登记。技术验收标准保持不变。

---

## 二、第四轮缺陷关闭情况

| 编号 | 严重度 | 本轮裁决 |
|---|---|---|
| P0-R4-01 恢复保护生命周期 | P0 | 🟢 原故障路径源码整改认可，另有边界风险 |
| P1-R4-01 保存异常标题与恢复承诺 | P1 | 🔴 部分解决，轮换期间仍有错误标题 |
| P1-R4-02 多异常整轮结算 | P1 | 🔴 部分解决，最终反馈仍可能误报 |
| P1-R3-01 跨会话线程竞争 | P1 风险 | 🟡 保持登记，未关闭 |
| 回执核验与删除入口 | 证据缺口 | 🟢 核心策略覆盖认可 |
| 跨会话与轮换时序 | 证据缺口 | 🟡 部分补齐 |
| 正式详情返回及停止 | 证据缺口 | 🔴 未补齐 |
| 正式删除确认流程 | 证据缺口 | 🟢 共用逻辑整改认可 |
| 最大字号展示 | P2 | 🟡 卡片内容认可，正式列表滚动待验证 |
| 文档一致性 | 一般 | 🟡 部分修正 |

## 三、主要缺陷与整改建议

### 1. P0-R4-01 — 原故障路径整改认可

**证据**

- [SegmentWriter.swift:142–164](AthosWatch/Sources/Audio/SegmentWriter.swift#L142)
- [SegmentWriter.swift:329–348](AthosWatch/Sources/Audio/SegmentWriter.swift#L329)
- [WatchPolicy.swift:390–446](AthosWatch/Sources/UI/WatchPolicy.swift#L390)
- [Tests/segment/main.swift:283–339](AthosWatch/Tests/segment/main.swift#L283)

当前清扫逻辑已经具备以下行为：

| 文件状态 | 清扫结果 |
|---|---|
| 音频不存在 | 清除孤立 `.writing` |
| 音频存在且有 JSON | 解除 `.writing` |
| 无 JSON，已有 `.recovery` | 保留恢复保护，解除 `.writing` |
| 无 JSON，可补建 `.recovery` | 建立保护后解除 `.writing` |
| 无 JSON，补建失败 | 保留 `.writing` |

原第四轮发现的无条件摘除 `.writing` 问题已得到修复。发送资格、回执核验及自动删除也分别检查保护状态。

**裁决：认可原故障路径的源码整改。**

仍有两项需要说明。

#### 测试有效性存在局限

`Tests/segment/main.swift:304–309` 使用 `0555` 目录模拟恢复标记创建失败。

该权限通常也会阻止删除 `.writing`。因此，即使恢复到原先错误的无条件删除实现，该次删除也可能因权限不足失败，使保留标记的断言仍然通过。

建议增加可独立注入的文件操作故障，确保：

- 创建 `.recovery` 失败；
- 删除 `.writing` 本来可以成功；
- 清扫逻辑主动选择保留 `.writing`。

这是识别原 P0 回归更有区分能力的测试。

#### JSON 存在性尚不能完全证明片段完整

[SegmentWriter.swift:153–156](AthosWatch/Sources/Audio/SegmentWriter.swift#L153) 只检查 JSON 是否存在，便解除占位。

而 [Tests/segment/main.swift:446–452](AthosWatch/Tests/segment/main.swift#L446) 使用任意 96 字节音频和 `{}` 作为完整文件对照。

结合文件名生成仅检查音频及 `.writing`、附属文件删除可能失败的现状，孤立或损坏 JSON 仍是值得防御的边界风险。

建议在解除保护前验证元数据可解码、身份与文件相符。无法确认时继续保护。

本轮未获得该组合导致实际误删的证据，不另行认定为已发生的 P0。

---

### 2. 🔴 P1-R4-01 — 轮换期间仍会出现矛盾的保存提示

**严重度：P1，用户可能误判录音保存结果。**

停止录音时的结构化标题已经正确接入，但切片轮换期间的即时错误仍经旧关键词映射。

#### 证据链

| 文件位置 | 实际行为 |
|---|---|
| [AudioCaptureEngine.swift:573–578](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L573) | 轮换关闭片段，调用 `apply(... notify: true)` |
| [AudioCaptureEngine.swift:603–615](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L603) | 将问题转为字符串，通过 `onError` 投递 |
| [RecordingController.swift:338–343](AthosWatch/Sources/Session/RecordingController.swift#L338) | 收到字符串后调用 `setTransientError` |
| [RecordingController.swift:182–185](AthosWatch/Sources/Session/RecordingController.swift#L182) | 明确将 `errorTitle` 清空 |
| [RootView.swift:49–58](AthosWatch/Sources/App/RootView.swift#L49) | 正文包含“写入”或“保存”时映射为保存失败 |
| [WatchCopy.swift:45](AthosWatch/Sources/UI/WatchCopy.swift#L45) | 对应标题为“录音保存失败” |

因此，轮换过程中发生 `.markerReleaseFailed` 时，现有源码仍会组合出以下提示：

> **录音保存失败**
>
> 录音已写入，但暂时无法在列表中显示。

`.metadataWriteFailed` 同样会由于正文包含“保存”而回退到保存失败标题。

只有执行 `RecordingController.stop()` 后，才会使用正确的结构化标题。

#### 已认可的部分

- 撤回“重新打开应用后可查看”的承诺。
- 停止结算使用结构化标题。
- [SegmentWriter.swift:297–311](AthosWatch/Sources/Audio/SegmentWriter.swift#L297) 已实际读取 PCM 帧。

PCM 检查目前验证音频开头可解码，尚不能证明整段音频完整。

#### 整改建议

让录音引擎的保存异常回调传递结构化问题类型和片段统计，统一生成即时提示与停止提示。

增加以下回归：

1. 轮换期间标记解除失败，停止前检查标题及正文。
2. 轮换期间元数据写入失败，停止前检查标题及正文。
3. 随后发生更严重异常，验证即时标题同步升级。
4. 最终停止后，验证结算提示与实际文件状态一致。

**关闭条件：录音过程中及停止后均不存在标题与正文矛盾。**

---

### 3. 🔴 P1-R4-02 — 多异常统计已建立，最终反馈仍丢失关键信息

**严重度：P1，整轮录音结果可能误报。**

本轮新增严重度和多维统计值得认可。

[WatchPolicy.swift:86–141](AthosWatch/Sources/UI/WatchPolicy.swift#L86) 已记录：

- 成功片段数；
- 失败片段数；
- 内容损失；
- 待恢复原件；
- 元数据异常；
- 完整但不可见的录音。

问题出现在停止结算。

[AudioCaptureEngine.swift:246–256](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L246) 最终只返回 `segments` 和 `issue`，随后清空 `settlement`。

[WatchPolicy.swift:303–311](AthosWatch/Sources/UI/WatchPolicy.swift#L303) 又只根据最严重问题和成功片段数生成正文。

其余统计没有进入最终用户反馈。

#### 可由源码直接推导的反例

| 第一片 | 第二片 | 当前最终反馈 | 问题 |
|---|---|---|---|
| 元数据失败，原件保留 | 完全写入失败 | 录音保存失败：未能写入录音文件。 | 已有原件被遗漏 |
| 完整音频暂时不可见 | 完全写入失败 | 录音保存失败：未能写入录音文件。 | 已写入音频被遗漏 |
| 部分原件保留 | 另一片完全写入失败 | 部分录音未能保存，已保留可恢复内容。 | 未区分哪些内容仍存在 |

尤其值得注意的是，[Tests/watch/main.swift:559–566](AthosWatch/Tests/watch/main.swift#L559) 已把第一种误报结果写成预期通过条件。

因此，即便该测试实际通过，也无法证明用户反馈准确。

第四轮报告明确要求最终反馈优先说明内容损失，再说明可恢复内容及显示异常。本轮尚未完全满足。

#### 整改建议

让停止结果保留完整结算快照，并根据整轮统计生成提示。

例如：

| 实际结果 | 建议正文 |
|---|---|
| 全部写入失败，无原件 | 未能保存本次录音。 |
| 部分失败，有待恢复原件 | 部分录音未能保存，已保留部分原件。 |
| 部分失败，另有完整但不可见音频 | 部分录音未能保存，另有录音已写入但暂时无法显示。 |
| 仅元数据异常 | 录音已保留，但保存记录失败，暂未同步。 |

不建议继续增加视觉页面或额外交互，仅需完善现有结算及提示。

---

## 四、回归场景逐项核查

以下状态代表本轮取得的证据强度。自动化测试未由我独立执行。

| # | 验收场景 | 裁决 | 证据与原因 |
|---|---|---|---|
| 1 | 部分写入失败，闲置 301 秒后同步 | 🟢 源码认可 | `Tests/segment/main.swift:205–243`，恢复保护、发送及清理资格 |
| 2 | 属性读取失败，重启后同步 | 🟡 部分认可 | `Tests/segment/main.swift:265–281`，同进程清扫，未实际重启 |
| 3 | 待恢复文件收到匹配回执后保留 | 🟢 核心逻辑认可 | `Tests/segment/main.swift:332–339、458–489`，实际调用共享裁决和删除入口 |
| 4 | 历史强杀残留补发 | 🟢 源码认可 | `Tests/segment/main.swift:246–263`，保留无标记历史残留策略 |
| 5 | 三轮会话标识不同 | 🟢 测试设计认可 | `Tests/engine/main.swift:83–117`，真实引擎及片段结果 |
| 6 | 新会话拒绝旧事件、片段及错误 | 🟡 部分认可 | 旧事件和错误有覆盖，旧片段跨新会话投递未充分证明 |
| 7 | 新会话后旧写盘任务 | 🔴 证据不足 | 旧缓冲在 `process()` 入口被拒，未证明旧写盘闭包实际执行并被拒 |
| 8 | 轮换已入队、回调前停止 | 🟢 测试设计认可 | `Tests/engine/main.swift:124–149`，真实切片与停止结算 |
| 9 | 成功、失败、中断并存 | 🟡 部分认可 | 优先级改善，多异常整轮反馈仍存在 P1 |
| 10 | JSON 失败、标记失败、损坏音频 | 🟡 部分认可 | 文件分类改善，轮换即时标题仍存在 P1 |
| 11 | 两个正式详情页返回并停止 | 🔴 证据不足 | 正式路由已使用，录音与停止仍由隔离模型模拟 |
| 12 | 删除取消及失败重试 | 🟢 核心逻辑认可 | 正式页面已共用被测删除确认逻辑，文件测试覆盖主要路径 |
| 13 | 双尺寸最大字号完整滚动 | 🟡 部分认可 | 卡片内容可读，正式列表完整滚动未证明 |
| P0 | 恢复标记失败后的完整生命周期 | 🟡 主要整改认可 | 保守清扫已实现，故障注入区分能力及真实重启仍待补强 |

---

## 五、需要补齐的关键证据

### 5.1 场景 6、7 — 旧缓冲拒绝与旧写盘任务拒绝仍需分别验证

新增 `enginecheck` 使用真实引擎、实际文件和写盘队列，较上一轮明显改善。

但 [Tests/engine/main.swift:101–105](AthosWatch/Tests/engine/main.swift#L101) 中存在以下断言：

```swift
{ feed(engine, token: t1, seconds: 2.0, speechRange: 0.1...1.9); return true }()
```

该检查恒为 `true`。

后续第二轮没有片段的断言有实际价值，但 [AudioCaptureEngine.swift:297–298](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L297) 会在入口直接拒绝旧 token。

因此，该场景没有触发 [AudioCaptureEngine.swift:565–569](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L565) 的旧写盘闭包校验。

另外，场景 8 在 `pump()` 后才开始下一轮，证明了停止后拒绝旧片段回调，尚未单独证明新会话启动后的旧轮换片段投递。

**整改建议：**

- 删除恒真断言。
- 使用可控暂停点，让旧会话处理进入写盘调度边界后再停止、重启。
- 记录旧写盘闭包实际执行及被拒绝次数。
- 同时断言新会话文件、计数、错误和结算没有受到污染。
- 对轮换后的 `onSegment`，在下一轮开始后再运行主线程回调。

### 5.2 P1-R3-01 — 线程风险保持登记

[AudioCaptureEngine.swift:558–569](AthosWatch/Sources/Audio/AudioCaptureEngine.swift#L558) 的 `pendingWrites` 仍在不同执行上下文进行读、加、减。

`[weak self]` 解决的是对象引用生命周期，无法提供并发同步。

实施记录 [第 226 行](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L226) 将风险描述为“最多多入队少量缓冲”，该上限缺乏证据。计数竞争还可能导致计数偏高及额外丢弃缓冲。

建议保持第四轮的待验证风险登记，撤回有关最大影响范围的确定性表述。

本轮没有观察到实际并发丢音，不将其升级为已确认的数据丢失事故。

### 5.3 场景 11 — 正式路由已接入，正式控制逻辑仍未接入测试

已认可：

- [RecordingPage.swift:21](AthosWatch/Sources/UI/RecordingPage.swift#L21) 使用正式 `router.popToRoot()`。
- [RootView.swift:178](AthosWatch/Sources/App/RootView.swift#L178) 调用正式 `controller.stop()`。
- [RecordingController.swift:266–267](AthosWatch/Sources/Session/RecordingController.swift#L266) 提供重复停止保护。
- 测试已经使用真实 `WatchRouter`，且计时检查移到返回之后。

但 [WatchPolicy.swift:476–514](AthosWatch/Sources/UI/WatchPolicy.swift#L476) 的 `DetailReturnInteraction` 仍自行维护录音状态、秒数和停止次数。

[Tests/watch/main.swift:630–669](AthosWatch/Tests/watch/main.swift#L630) 调用的 `tick()` 与 `stopFromHome()` 均属于该独立模型。

正式页面没有使用 `DetailReturnInteraction`。

**裁决：正式路由部分通过，正式停止控制证据不足。**

建议使用正式控制器及可替换采集依赖，分别验证两条详情路径，或者提供正式页面实际操作的录屏和停止结算证据。

### 5.4 场景 12 — 删除确认主要整改认可

[SegmentDetailView.swift:18–27、94、120–138](AthosWatch/Sources/UI/SegmentDetailView.swift#L18) 已将正式删除确认、取消、AOD 收起及错误处理接入同一 `DeleteConfirmationFlow`。

此项符合第四轮提出的共用被测状态逻辑关闭条件。

仍有两个一般风险：

- [WatchPolicy.swift:467–470](AthosWatch/Sources/UI/WatchPolicy.swift#L467) 的 `confirm()` 没有检查当前是否仍处于确认状态，测试也没有验证重复确认或取消后的迟到确认。
- [WatchPolicy.swift:532–551](AthosWatch/Sources/UI/WatchPolicy.swift#L532) 对附属文件使用 `try?`，可能残留孤立 JSON 或 `.recovery`。

建议补充幂等及附属文件删除失败回归。当前未发现正式页面存在无需确认即可直接删除的证据。

---

## 六、最大字号截图独立裁决

**接受新增四张截图作为卡片内容可读性的证据。正式 `List` 的完整滚动验收仍需保留。**

### 42mm

| 标题末尾 | 日期及操作 |
|---|---|
| ![42mm标题末尾](AthosWatch/docs/screenshots/v2.4.0-watch/overflowCombo-titleEnd.png) | ![42mm日期](AthosWatch/docs/screenshots/v2.4.0-watch/overflowCombo-dateCenter.png) |

### 46mm

| 标题末尾 | 日期及操作 |
|---|---|
| ![46mm标题末尾](AthosWatch/docs/screenshots/v2.4.0-watch/46-overflowCombo-titleEnd.png) | ![46mm日期](AthosWatch/docs/screenshots/v2.4.0-watch/46-overflowCombo-dateCenter.png) |

### 检查结果

| 检查项 | 42mm | 46mm |
|---|---|---|
| 中文标题末尾“相关同事”完整 | 通过 | 通过 |
| 日期 12 月 24 日 | 通过 | 通过 |
| 时间 23:59 | 通过 | 通过 |
| 已改期 2 次 | 通过 | 通过 |
| 确认、不是按钮可辨识 | 通过 | 通过 |
| 正式列表连续滚动 | 未验证 | 未验证 |

[WatchPreviewScenario.swift:662–698](AthosWatch/Sources/Debug/WatchPreviewScenario.swift#L662) 确实复用了 `PromiseCardRow`，但外层为独立 `ScrollView`。

正式 [PromisesView.swift:93](AthosWatch/Sources/UI/PromisesView.swift#L93) 使用 `List`。

截图中卡片左右边距也存在可见差异，因此不能认定两种容器的有效布局宽度完全一致。

另外，42mm 顶部截图的英文停留在 `TokenWith...` 附近，中部截图从 `tunity` 附近开始，两者之间缺少清晰完整的连续覆盖。实施记录中所有相邻截图均有可辨识重叠的说法偏强。

**产品视觉裁决：保留现有设计，不要求重新设计卡片、调整字号或新增场景。**

后续仅需补正式列表连续滚动证据。

---

## 七、文档及构建证据

### 7.1 开发方报告的验证结果

| 项目 | 开发方报告 | 独立审查状态 |
|---|---|---|
| `make watchcheck` | 170/170 | 已审查相关断言，未执行 |
| `make segmentcheck` | 73/73 | 已审查相关断言，未执行 |
| `make enginecheck` | 14/14 | 已审查源码，存在恒真断言 |
| `make promises` | 141/141 | 未执行 |
| `make gate` | 全部通过 | 未执行 |
| Watch Debug、Release | 构建成功 | 未独立验证 |
| iPhone 构建 | 构建成功 | 未独立验证 |
| Release 调试字符串 | 计数均为 0 | 未检查二进制 |
| 截图数量 | 108 张 | 已核实 |

`SegmentWriterFault` 仍位于通用源码。Release 启动入口受到限制的声明可以保留，不能据此认定故障注入实现已从二进制完全移除。

### 7.2 文档仍需修正

| 文件位置 | 问题 |
|---|---|
| [implementation.md:226](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L226) | 对线程竞争影响范围的判断缺乏依据 |
| [implementation.md:227](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L227) | 声称自动清理全部分支已覆盖，未见 `.failed` 实际断言；成功清理用例也未预置 `.recovery` |
| [implementation.md:228](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L228) | 旧缓冲拒绝被描述为旧写盘任务实际拒绝 |
| [implementation.md:230](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L230) | 应进一步明确正式停止控制仍由隔离模型模拟 |
| [implementation.md:232](AthosWatch/docs/design/watch-v2.4.0-implementation.md#L232) | 相邻截图连续重叠的描述过高 |
| [HANDOFF.md:233–236](AthosWatch/docs/HANDOFF.md#L233) | `.writing` 可跨进程存在，且恢复标记建立失败不一定产生“暂时无法显示”文案 |
| [HANDOFF.md:517](AthosWatch/docs/HANDOFF.md#L517) | 旧写盘任务拒绝的证据描述需要收敛 |

---

## 八、建议下一步最小整改

建议冻结现有视觉方案，集中完成以下工作。

| 优先级 | 整改内容 | 关闭条件 |
|---|---|---|
| P1 | 保存异常即时回调结构化 | 轮换期间与停止后标题、正文均准确 |
| P1 | 整轮多异常反馈 | 有保留原件时不得误报整轮未写入 |
| 证据阻断 | 旧写盘任务与片段回调 | 实际执行旧任务，证明新会话未受污染 |
| 证据阻断 | 两个详情页正式停止 | 使用正式控制逻辑或实际页面操作验证 |
| 回归补强 | P0 恢复保护 | 建标失败且摘标可成功时仍主动保留保护 |
| P2 | 正式列表滚动 | 双尺寸连续滚动展示完整内容 |
| 一般 | 删除幂等、附属文件、文档 | 明确边界并补充必要回归 |

不要求重新进行视觉重设计，不要求增加场景，不建议扩大到账本或转写管线重构。

---

## 九、真机验收与最终签署

依据[设计定稿 §5.8](AthosWatch/docs/design/watch-v2.4.0-interaction-design.md#L1528)，正式发布要求 P0、P1 清零，核心真机场景全部通过，未关闭 P2 有明确记录。

| 真机核心剧本 | 独立验证状态 |
|---|---|
| 一、日常承诺闭环 | ⚪ 待验证 |
| 二、手机不在身边 | ⚪ 待验证 |
| 三、长时间记录 | ⚪ 待验证 |
| 四、修订与异常恢复 | ⚪ 待验证 |

**真机核心剧本独立验证进度为 0/4。**

真实麦克风、10 分钟切片连续性、中断恢复、硬件 AOD、真实磁盘异常、离线重连、转写回传、VoiceOver、watchOS 10 兼容性均未独立验证。

v2.3.0 第六轮 H01–H08 继续独立登记。

---

> **Athos Apple Watch v2.4.0 / Build 2**
>
> **第五轮独立复验结论：需整改（REJECTED）**
>
> 第四轮 P0 原故障路径的源码整改获得认可。
>
> **仍有 2 项 P1 未完全关闭，以及跨会话写盘和正式停止控制的关键证据缺口。**
>
> 当前视觉方案可以保留。暂不通过整体验收，暂不进入验收提交、推送或发布环节。
