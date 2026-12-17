# Athos Watch v2.4.0 第四轮独立复验报告

**验收结论：需整改（REJECTED）**

| 验收项目 | 结论 |
|---|---|
| 产品定义、视觉设计、主要交互架构 | 维持认可 |
| 第三轮 P0 整改 | 🔴 未关闭 |
| 第三轮三项 P1 整改 | 🟡 一项源码通过，两项仍需整改 |
| 13 个重点回归 | 4 项静态通过，3 项需整改，6 项证据不足 |
| 模拟器验收 | 未通过 |
| 真机核心剧本 | 0/4 独立验证 |
| 进入待真机验证候选 | 暂不批准 |
| 提交、推送、发布 | 未授权，未执行 |

本次严格采用只读审查。已查看相关源码、测试用例、设计与整改记录，逐张检查最大字号组合的六张截图，并核实截图目录共 104 张。未修改文件、读取密钥、执行测试、构建或调用外部服务。

开发方提供的测试与构建结果作为申报证据记录，未计为本轮独立实跑结果。

---

## 一、第三轮缺陷关闭情况

| 编号 | 原缺陷 | 本轮裁决 |
|---|---|---|
| P0-R3-01 | 异常录音被补发并自动清理 | 🔴 未关闭，存在明确保护失效路径 |
| P1-R3-01 | 会话 token 重复 | 🟢 重复问题源码通过，线程时序仍待验证 |
| P1-R3-02 | 收尾成功判定不完整 | 🟡 收尾分类改善，异常反馈仍不准确 |
| P1-R3-03 | 过程错误遮蔽最终保存结果 | 🟡 指定组合通过，多重保存异常仍存在遗漏 |
| 场景 11 | 两个详情页返回并停止 | ⚪ 证据不足 |
| 场景 12 | 删除取消、失败及重试 | ⚪ 文件层有证据，正式交互证据不足 |
| 场景 13 | 最大字号完整滚动展示 | 🟠 截图未满足关闭条件 |
| 文档同步 | 数量、接口及旧结论 | 🟡 基本完成，仍有事实偏差 |

---

# 二、阻断性缺陷

## 🔴 P0-R4-01　恢复标记建立失败后，下一次正常录音即可解除保护

**严重度：P0，数据安全阻断。**

这是本轮最重要的发现，也是第三轮 P0-R3-01 无法关闭的直接原因。

### 源码证据

[SegmentWriter.swift:289–307](Sources/Audio/SegmentWriter.swift#L289)

```swift
private func preserveForRecovery() -> Bool {
    guard establishRecoveryMarker() else { return false }
    _ = removeWritingMarker()
    return true
}
```

当恢复标记建立失败时，确实保留 `.writing`。这一部分整改有效。

但在 [SegmentWriter.swift:133–138](Sources/Audio/SegmentWriter.swift#L133) 中：

```swift
static func sweepStaleMarkers(in directory: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(
        atPath: directory.path
    )) ?? []
    for name in names where name.hasSuffix(".writing") {
        try? FileManager.default.removeItem(
            at: directory.appendingPathComponent(name)
        )
    }
}
```

清扫逻辑无条件删除所有 `.writing`。

关键调用位于 [AudioCaptureEngine.swift:153–181](Sources/Audio/AudioCaptureEngine.swift#L153)：

```swift
SegmentWriter.sweepStaleMarkers(in: directory)
```

**该调用发生在每一次 `start()`，并非仅发生在新进程启动时。**

### 可由源码推导的失效路径

| 步骤 | 文件状态及行为 |
|---|---|
| 1 | 录音已经成功写入部分有效内容 |
| 2 | 后续写入失败 |
| 3 | `.recovery` 新建和改名均失败 |
| 4 | 原件受到 `.writing` 保护，无 JSON |
| 5 | 用户正常停止录音 |
| 6 | 用户再次开始录音，进程始终存活 |
| 7 | `start()` 清扫此前保留的 `.writing` |
| 8 | 原件变成无 JSON、无 `.writing`、无 `.recovery` |
| 9 | 闲置超过 300 秒后重新获得补发资格 |
| 10 | 收到匹配回执且开启自动清理时，原件可能被删除 |

后续处理路径：

- [WatchLink.swift:136–145](Sources/Link/WatchLink.swift#L136) 批量同步资格。
- [WatchLink.swift:399–446](Sources/Link/WatchLink.swift#L399) 历史残留识别。
- [WatchPolicy.swift:300–316](Sources/UI/WatchPolicy.swift#L300) 发送及自动清理资格。
- [WatchLink.swift:527–558](Sources/Link/WatchLink.swift#L527) 回执核验。
- [WatchLink.swift:350–383](Sources/Link/WatchLink.swift#L350) 最终删除。

无需进程被杀即可形成上述条件。

### 现有测试遗漏

[Tests/segment/main.swift:283–300](Tests/segment/main.swift#L283)

测试在确认 `.writing` 仍存在、发送及清理资格均为假之后结束。

没有继续执行：

- 下一次正常开始录音对应的标记清扫；
- 闲置 301 秒；
- 再次发送资格判断；
- 回执自动清理；
- 进程重启后的保护判断。

因此现有测试无法排除此缺陷。

### 整改建议

1. 区分当前进程仍需保留的保护标记与可清扫的历史残留。
2. 当前进程内恢复标记建立失败的文件必须登记为受保护对象，后续录音不得无条件解除其保护。
3. 对跨进程无法确认来源的标记采用保守恢复策略，确保异常保留原件不会直接进入自动删除路径。
4. 保留真正无保护标记的旧版历史残留补发能力。
5. 补充上述完整生命周期回归，分别覆盖同进程再次录音和新进程启动。

**关闭条件：任何已明确判定为需要恢复的录音，在后续启动、同步、重连及匹配回执条件下均不得自动丢失。**

---

## 🟡 P1-R4-01　标记解除失败时，保存提示相互矛盾且恢复承诺不准确

**严重度：P1，用户无法准确判断录音状态。**

### 已通过部分

[SegmentWriter.swift:207–271](Sources/Audio/SegmentWriter.swift#L207) 已增加以下判断：

- 写入是否失败；
- 有效写入帧数；
- 音频能否打开及长度是否为正；
- 文件大小是否可读取；
- sidecar 是否写入成功；
- `.writing` 是否成功解除。

[SegmentWriter.swift:409–417](Sources/Audio/SegmentWriter.swift#L409) 的 sidecar 原子写入也已返回明确结果。

以上整改认可。

### 问题一：弹窗标题与正文矛盾

[WatchPolicy.swift:33–49](Sources/UI/WatchPolicy.swift#L33) 定义：

> 录音已保存，但暂时无法显示，重新打开应用后可查看。

[RootView.swift:49–55](Sources/App/RootView.swift#L49) 使用字符串包含关系决定错误标题：

```swift
if message.contains("文件")
    || message.contains("保存")
    || message.contains("写入") {
    return WatchCopy.errorSaveTitle
}
```

[WatchCopy.swift:45](Sources/UI/WatchCopy.swift#L45) 定义：

```swift
static let errorSaveTitle = "录音保存失败"
```

据此，正式界面将组合出：

> **录音保存失败**
>
> 录音已保存，但暂时无法显示，重新打开应用后可查看。

同一弹窗给出相互矛盾的保存结论。

### 问题二：重新打开应用未必可查看

在本次审查的 `Sources` 范围内，`sweepStaleMarkers` 的实际调用仅发现于 [AudioCaptureEngine.swift:174](Sources/Audio/AudioCaptureEngine.swift#L174)。

用户仅重新打开应用并进入录音库，不一定会启动录音引擎。

而 [WatchPolicy.swift:293–296](Sources/UI/WatchPolicy.swift#L293) 仍然过滤 `.writing` 文件。

因此“重新打开应用后可查看”缺乏对应实现保证。

### 整改建议

- 使用结构化保存问题类型决定标题与正文，避免依赖中文关键词。
- 将标记解除失败对应标题改为「录音暂时无法显示」。
- 只有实际完成安全恢复后，才提示用户重新打开应用即可查看。
- 增加不启动新录音、仅重新打开应用并进入录音库的回归。

### 可读性校验边界

`AVAudioFile(forReading:)` 成功且 `length > 0` 可以证明文件能够打开并报告正长度，尚不能证明实际音频帧能够成功解码。

建议补充封装头可读取但音频数据损坏的用例，以及实际读取有效 PCM 帧的检查。当前无证据证明整个音频内容均可读。

---

## 🟡 P1-R4-02　多重保存异常仍可能被较早的轻度异常遮蔽

**严重度：P1，整轮录音结果可能误报。**

### 已通过部分

[RecordingController.swift:259–287](Sources/Session/RecordingController.swift#L259) 已以整轮结算覆盖过程错误。

[WatchPolicy.swift:245–253](Sources/UI/WatchPolicy.swift#L245) 的 `SessionFeedbackPolicy` 也正确实现保存问题优先。

以下组合源码认可：

- 首片成功、后片部分写入失败、中断提示同时存在；
- 创建失败后又成功产生片段；
- 无成功片段且已有中断提示；
- 无保存异常时保留过程提示。

### 剩余问题

[WatchPolicy.swift:72–83](Sources/UI/WatchPolicy.swift#L72)

```swift
if let current = issue {
    if !current.isPreserved && next.isPreserved {
        issue = next
    }
} else {
    issue = next
}
```

目前只根据 `isPreserved` 判断问题是否升级。

新增的两类异常与部分写入失败都属于 `isPreserved == true`，因此彼此之间不会升级。

| 先发生的问题 | 后发生的问题 | 当前最终结果 |
|---|---|---|
| `.markerReleaseFailed` | `.partialWritePreserved` | 仍提示录音已保存但暂时无法显示 |
| `.metadataWriteFailed` | `.nothingWritten` | 仍仅提示保存记录失败 |
| `.markerReleaseFailed` | `.nothingWritten` | 仍提示录音已保存 |
| `.metadataWriteFailed` | `.finalizePreserved` | 仍仅提示记录失败 |

第一片暂时不可见、第二片发生实际内容损失时，用户可能收到“录音已保存”的结论。

此外，[AudioCaptureEngine.swift:591–595](Sources/Audio/AudioCaptureEngine.swift#L591) 仅在第一处保存问题出现时即时通知，后续问题更加依赖停止时的准确结算。

### 整改建议

整轮结算应至少分别记录：

- 是否存在实际内容损失；
- 是否存在待恢复原件；
- 是否存在元数据异常；
- 是否存在完整音频暂时不可见；
- 成功片段数及失败片段数。

最终反馈优先说明内容损失，再说明可恢复内容及显示异常。

补充多片段、多异常排列测试，尤其是新增两种异常先发生、真实写入失败后发生的组合。

---

# 三、会话隔离复验

## 🟢 P1-R3-01　会话 token 重复问题源码通过

[WatchPolicy.swift:217–241](Sources/UI/WatchPolicy.swift#L217) 已将历史发号状态与当前会话分开。

```swift
lastIssued &+= 1
if lastIssued == 0 { lastIssued = 1 }
current = lastIssued
```

`endCurrent()` 仅清空当前会话，未重置 `lastIssued`。

| 检查项 | 源码位置 | 结果 |
|---|---|---|
| 单调发号及停止失效 | `WatchPolicy.swift:217–241` | 通过 |
| 开启会话并重置结算 | `AudioCaptureEngine.swift:122–131` | 通过 |
| tap 捕获不可变 token | `AudioCaptureEngine.swift:181–187` | 通过 |
| 停止时同步结算 | `AudioCaptureEngine.swift:223–254` | 通过 |
| 预录及开启写盘校验 | `AudioCaptureEngine.swift:458–490` | 通过 |
| 写入与关闭校验 | `AudioCaptureEngine.swift:549–569` | 通过 |
| 主线程事件及错误校验 | `AudioCaptureEngine.swift:336–338、585–603` | 通过 |
| 合成流结束校验 | `AudioCaptureEngine.swift:645–687` | 通过 |

第三轮发现的连续会话重复获得 token 1 的具体缺陷，可以关闭。

### 仍需登记的线程风险

[AudioCaptureEngine.swift:280–362](Sources/Audio/AudioCaptureEngine.swift#L280) 中：

- `handle()` 在检查 token 前执行 `convert()`；
- `process()` 在入口检查一次 token；
- 后续门控状态、预录数组、计数器及心跳仍为共享可变状态。

`captureLock` 保护的是 token 本身。对于已经通过检查、随后与停止或新会话交错执行的旧回调，现有源码尚不能证明这些共享状态完全隔离。

另有 [AudioCaptureEngine.swift:549–559](Sources/Audio/AudioCaptureEngine.swift#L549) 的 `pendingWrites`，其增加与减少发生于不同执行上下文，当前未见统一同步保护。

这些属于待验证并发风险，本轮没有实际运行证据证明已经发生跨会话污染。

建议使用可控制的回调暂停点和写盘队列，验证旧回调已经进入处理后发生停止、重启的交错顺序。

---

# 四、13 个重点回归逐项验收

以下“通过”限于本次静态审查能够确认的范围。

| # | 验收场景 | 裁决 | 证据及缺口 |
|---|---|---|---|
| 1 | 部分写入失败，301 秒后同步 | 🔴 需整改 | `Tests/segment/main.swift:216–229` 普通恢复标记路径有效，标记失败后下一轮清扫存在 P0 |
| 2 | 属性失败，重新启动后同步 | 🟢 静态通过 | `Tests/segment/main.swift:266–280`，成功建立 `.recovery` 后清扫仍保留 |
| 3 | 匹配字节及摘要回执仍保留原件 | ⚪ 证据不足 | `Tests/segment/main.swift:231–239` 验证指纹与资格，未实际调用回执处理及 `purge()` |
| 4 | 历史强杀残留正常补发 | 🟢 静态通过 | `WatchPolicy.swift:307–311`、`WatchLink.swift:436–446`，保留原 300 秒策略 |
| 5 | 连续三轮会话标识不同 | 🟢 静态通过 | `Tests/watch/main.swift:473–485`，正式引擎使用相同序列 |
| 6 | 新会话投递旧事件、片段及错误 | ⚪ 证据不足 | `Tests/watch/main.swift:486–492` 仅比较 token，未投递实际回调 |
| 7 | 新会话投递旧写盘任务 | ⚪ 证据不足 | `Tests/watch/main.swift:493–494` 仅比较 token，未执行排队写盘闭包 |
| 8 | 轮换入队后、主线程回调前停止 | ⚪ 证据不足 | `Tests/watch/main.swift:495–504` 手动写入结算，未制造真实队列时序 |
| 9 | 首片成功、后片失败并存在中断 | 🟢 静态通过 | `Tests/watch/main.swift:514–539` 指定组合正确，多异常升级另列 P1 |
| 10 | JSON 失败、标记解除失败、损坏音频 | 🟡 需整改 | `Tests/segment/main.swift:283–356` 分类改善，标记异常的最终用户反馈仍存在问题 |
| 11 | 两个正式详情页返回首页并停止 | ⚪ 证据不足 | 测试模型未被正式页面使用，未分别执行两个详情路由 |
| 12 | 删除取消、失败、重试 | ⚪ 证据不足 | 文件操作测试有效，正式确认框未接入被测模型 |
| 13 | 双尺寸最大字号完整展示 | 🟠 需整改 | 六张截图均未完整覆盖日期、改期说明及标题末尾 |

---

# 五、交互与视觉证据复验

## 5.1 场景 11　详情页返回并停止

**裁决：正式接线合理，等效交互回归证据不足。**

正式路径已核对：

| 位置 | 行为 |
|---|---|
| [PromiseDetailView.swift:167](Sources/UI/PromiseDetailView.swift#L167) | 承诺详情使用 `RecordingPage` |
| [SegmentDetailView.swift:146](Sources/UI/SegmentDetailView.swift#L146) | 录音详情使用 `RecordingPage` |
| [RecordingPage.swift:21](Sources/UI/RecordingPage.swift#L21) | 状态条调用 `router.popToRoot()` |
| [WatchRouter.swift:30–33](Sources/App/WatchRouter.swift#L30) | 仅清除导航路径 |
| [RootView.swift:68、174–176](Sources/App/RootView.swift#L174) | 首页停止调用 `controller.stop()` |
| [RecordingController.swift:259–260](Sources/Session/RecordingController.swift#L259) | 重复停止受到保护 |

问题集中于 [Tests/watch/main.swift:556–566](Tests/watch/main.swift#L556)。

测试创建了独立的 `DetailReturnInteraction`，自行维护录音状态、时间、路由深度和停止次数。

正式 `RecordingPage`、`WatchRouter`、`RootView` 均未使用该模型。

即使未来正式页面误删返回动作，该测试仍可能全部通过。测试中的计时更新还发生在返回首页之前，没有直接证明返回后的计时继续推进。

**整改建议：**使用正式 `WatchRouter` 和实际控制动作进行隔离回归，分别构造承诺详情与录音详情路径。验证返回后继续计时、停止一次、重复停止无效。

---

## 5.2 场景 12　删除确认、取消及失败重试

**裁决：真实文件删除逻辑认可，正式确认交互证据不足。**

[Tests/segment/main.swift:362–387](Tests/segment/main.swift#L362) 已提供真实文件级用例：

- 取消后保留音频、JSON、恢复标记；
- 只读目录下删除失败；
- 恢复权限后重新确认并删除；
- 最终检查三个文件均不存在。

这比上一轮证据有明显改善。

但 [SegmentDetailView.swift:107–125](Sources/UI/SegmentDetailView.swift#L107) 正式页面仍然使用：

```swift
.confirmationDialog(
    WatchCopy.deleteConfirmTitle,
    isPresented: $confirmDelete,
    ...
)
```

正式交互使用独立的 `confirmDelete` 状态，未调用新增的 `DeleteConfirmationFlow`。

因此当前自动化能够证明文件删除实现及独立模型行为，不能直接证明正式确认框的状态转换。

另一个一般风险位于 [WatchPolicy.swift:408–415](Sources/UI/WatchPolicy.swift#L408)：JSON 和 `.recovery` 删除采用 `try?`，若音频删除成功而附属文件删除失败，仍可能返回 `.deleted`。

建议共享正式删除状态逻辑，并补充附属文件单独删除失败的处理与回归。

---

## 5.3 场景 13　双尺寸最大字号完整滚动

**裁决：P2，补证未完成。**

已独立检查以下六张原始截图。

| 尺寸 | 顶部 | 中部 | 底部 |
|---|---|---|---|
| 42mm | [顶部](docs/screenshots/v2.4.0-watch/overflowCombo.png) | [中部](docs/screenshots/v2.4.0-watch/overflowCombo-mid.png) | [底部](docs/screenshots/v2.4.0-watch/overflowCombo-bottom.png) |
| 46mm | [顶部](docs/screenshots/v2.4.0-watch/46-overflowCombo.png) | [中部](docs/screenshots/v2.4.0-watch/46-overflowCombo-mid.png) | [底部](docs/screenshots/v2.4.0-watch/46-overflowCombo-bottom.png) |

### 本轮实际底部截图

| 42mm | 46mm |
|---|---|
| ![42mm底部](docs/screenshots/v2.4.0-watch/overflowCombo-bottom.png) | ![46mm底部](docs/screenshots/v2.4.0-watch/46-overflowCombo-bottom.png) |

### 实际观察

| 内容 | 42mm | 46mm |
|---|---|---|
| 无空格英文自动换行 | 可见 | 可见 |
| 中文与英文混排换行 | 可见 | 可见 |
| 中文标题最后部分 | 未完整展示 | 未完整展示 |
| 12月24日 | 被顶部模糊区域遮挡 | 被顶部模糊区域遮挡 |
| 23:59 | 部分模糊 | 清晰 |
| 改期 2 次 | 无法完整辨认 | 仅「2 次」清晰 |
| 确认按钮 | 完整 | 完整 |
| 不是按钮 | 完整 | 完整 |

[WatchPreviewScenario.swift:103–110](Sources/Debug/WatchPreviewScenario.swift#L103) 的原始数据确实包含完整标题、`12月24日 23:59` 和两次改期。

[WatchPreviewScenario.swift:394–396](Sources/Debug/WatchPreviewScenario.swift#L394) 也确实设置了 `.accessibility5`。

当前证据可以确认大字号换行能力和底部两个按钮的可见性，但不能支持实施记录中“长日期、改期及中文标题完整展示”的结论。

目前没有充分证据认定正式页面存在不可滚达的布局缺陷，问题首先属于截图取证不足。

**整改建议：**双尺寸分别补充标题末尾、日期与改期区域位于屏幕有效阅读区中央的截图。相邻截图应有可辨识的内容重叠。

无需重新设计卡片。

---

# 六、底层语义保护复核

| 约束 | 本轮结论 | 证据边界 |
|---|---|---|
| 录音门控 | 未发现本轮直接改变核心算法的证据 | 实际采集未验证 |
| 预录 | 保留 | 回调并发隔离仍需验证 |
| 10 分钟切片 | 轮换调用及整轮结算保留 | 真实长录音未验证 |
| 部分写入失败保留原件 | 已改善 | 恢复标记失败路径存在 P0 |
| 回执正字节数检查 | 保留 | `WatchLink.swift:532–539` |
| 回执摘要核验 | 保留 | `WatchLink.swift:544–550` |
| 恢复文件禁止自动删除 | 标记存在时有效 | 标记生命周期仍有缺陷 |
| 承诺账本合并 | 本次指定整改未见直接回退证据 | 未独立复验完整合并流程 |
| 手机转写管线 | 证据不足 | 未扩大到手机完整管线 |
| 离线账本恢复同步 | 保留既有风险 | `WatchLink.swift:492–495` |

特别说明：[WatchLink.swift:492–495](Sources/Link/WatchLink.swift#L492) 的未激活快照推送路径仍需独立登记。录音补发不能证明承诺快照也已同步。

---

# 七、测试、构建及文档可信度

## 7.1 测试与构建

| 提交方申报项目 | 申报结果 | 本轮独立核验 |
|---|---:|---|
| `make watchcheck` | 151 / 151 | 查看用例，未执行 |
| `make segmentcheck` | 55 / 55 | 查看用例，未执行 |
| `make promises` | 141 / 141 | 未执行 |
| `make gate` | 全部通过 | 未执行 |
| Watch Debug | 构建成功 | 未执行 |
| Watch Release | 构建成功 | 未执行 |
| iPhone 构建 | 构建成功 | 未执行 |
| Release 启动参数字符串 | 均为 0 | 未检查二进制产物 |
| 截图数量 | 104 张 | 已核实 |
| 最大字号重点截图 | 6 张 | 已逐张检查 |

`SegmentWriterFault` 仍位于通用源码，其故障判断也仍存在于写入实现中。开发方本轮对此的描述符合源码现状。

Release 中启动参数不可用与故障注入代码完全从产物移除是两个不同的验证事项。后者本轮未获得证据。

## 7.2 文档同步

以下更新认可：

- [HANDOFF.md:136–137](docs/HANDOFF.md#L136) 的 151/55 项记录。
- [HANDOFF.md:222–234](docs/HANDOFF.md#L222) 的 `.recovery` 保护语义。
- [HANDOFF.md:488](docs/HANDOFF.md#L488) 的 `PromiseActionResult` 接口。
- [HANDOFF.md:511–512](docs/HANDOFF.md#L511) 的截图与验证数量。

仍需修正：

| 文件位置 | 问题 |
|---|---|
| [implementation.md:223](docs/design/watch-v2.4.0-implementation.md#L223) | 将恢复标记失效限定为同时被杀的极端组合，遗漏同进程再次开始录音 |
| [implementation.md:208](docs/design/watch-v2.4.0-implementation.md#L208) | 最大字号截图完整性描述高于实际证据 |
| [implementation.md:209–210](docs/design/watch-v2.4.0-implementation.md#L209) | 应明确两个隔离交互模型未被正式页面直接使用 |
| [HANDOFF.md:227–234](docs/HANDOFF.md#L227) | 应区分 `.recovery` 持久保护与仅保留 `.writing` 的临时保护 |
| [WatchPolicy.swift:38](Sources/UI/WatchPolicy.swift#L38) | “重新打开应用后可查看”缺少实现保证 |

---

# 八、下一步最小整改清单

建议保留当前视觉设计、导航结构及主要交互架构，集中处理以下事项。

| 优先级 | 整改内容 | 关闭条件 |
|---|---|---|
| P0 | 修复恢复保护生命周期 | 恢复标记双重失败后，同进程再次录音、重启、301 秒同步及匹配回执均不误删 |
| P1 | 修复保存异常标题与恢复承诺 | 标题正文一致，恢复路径实际可达 |
| P1 | 完善整轮多异常结算 | 轻度异常先发生时，后续内容损失仍被准确报告 |
| 证据阻断 | 发送与回执处理回归 | 实际经过发送决策和删除入口，验证文件最终状态 |
| 证据阻断 | 跨会话与轮换时序 | 实际调度旧回调、旧写盘任务及停止结算 |
| 证据阻断 | 两个详情页返回及停止 | 使用正式路由与控制逻辑分别回归 |
| 证据阻断 | 正式删除确认 | 共用被测状态逻辑或实际操作正式页面 |
| P2 | 最大字号截图 | 双尺寸日期、改期说明、标题末尾清晰可读 |
| 一般 | 文档修正 | 描述与实际代码及截图一致 |

最重要的补充回归是将现有 `failRecoveryMarkerCreation` 用例继续执行到下一次 `sweepStaleMarkers`，然后检查同步和清理资格。该用例可以直接检验本轮发现的 P0。

---

# 九、真机验收与最终签署

依据 [设计定稿 §5.8 验收结论规则](docs/design/watch-v2.4.0-interaction-design.md#L1528)，正式发布需要 P0、P1 清零，核心真机场景全部通过，未关闭 P2 有明确记录。

| 真机核心剧本 | 状态 |
|---|---|
| 一、日常承诺闭环 | ⚪ 待验证 |
| 二、手机不在身边 | ⚪ 待验证 |
| 三、长时间记录 | ⚪ 待验证 |
| 四、修订与异常恢复 | ⚪ 待验证 |

真实麦克风、来电中断、预录及切片连续性、磁盘写满、硬件 AOD、VoiceOver、watchOS 10 最低系统兼容性均未独立验证。

v2.3.0 第六轮 H01–H08 继续保持独立遗留状态。

本次属于第四轮复验，已经超过请求中说明的常规三轮整改上限，应如实登记。该流程情况不改变技术验收标准。

---

> **Athos Apple Watch v2.4.0 / Build 2**
>
> **第四轮独立复验结论：需整改（REJECTED）**
>
> 已认可第三轮关于会话 token 重复问题的源码整改，以及异常收尾分类、保存反馈优先级的主要改进。
>
> 当前仍有 **1 项 P0、2 项 P1**，以及必要的交互与集成验证证据缺口。
>
> **暂不批准模拟器验收通过、进入验收提交环节或发布。**

本轮建议继续保留现有产品与视觉方案。下一次整改的首要任务是确保异常录音的保护能够跨越整个文件生命周期，尤其是用户正常停止后再次开始录音这一日常路径。
