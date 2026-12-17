# Athos Watch v2.4.0 第三轮独立复验报告

**VERDICT：需整改（REJECTED）**

版本 2.4.0 / Build 2，基准 HEAD `bca183b`。

本轮整改已经解决了多项实质性问题，包括活动录音保护标记创建、承诺操作状态校验、转写失败提示去重、中断恢复切片计时，以及跨切片的整轮结算。

但独立审查发现两个关键缺陷仍然存在。

1. **保存失败后保留的录音，超过五分钟仍可能被自动发送，并在收到回执后自动删除。**
2. **会话 token 每次停止都会归零，下一轮重新使用相同 token，旧回调隔离机制失效。**

另外，收尾失败识别、整轮错误反馈和实际交互证据仍有缺口。

因此，**暂不批准标记为「待真机验证」候选，暂不建议进入验收提交环节。**

| 验收项目 | 第三轮结论 |
|---|---|
| 产品定义与信息架构 | 通过，保留现有方案 |
| 品牌与视觉设计 | 基本通过 |
| 活动录音保护 | 原 P0-01 可关闭 |
| 异常录音原件保护 | **P0 未关闭** |
| 跨切片整轮结算 | 部分通过 |
| 跨会话回调隔离 | **P1 未关闭** |
| 承诺过期操作保护 | 通过 |
| 中断恢复与切片进度 | 源码基本通过，真机待验证 |
| 转写失败提示 | 通过 |
| 同步及录音库文案 | 通过 |
| DEBUG 隔离 | 指定源码范围通过 |
| 模拟器交互验收 | 证据不足 |
| 真机核心剧本 | 0/4 已独立验证 |
| 验收提交、推送、发布 | **暂不批准** |

---

## 一、审查范围与证据边界

本轮严格遵守只读顾问要求。

- 已核对 HEAD 为 `bca183b`。
- 已核对设计定稿、前两轮报告、实施整改记录及必要的交接文档。
- 已检查指定录音引擎、文件管理、同步、承诺账本、界面和回归测试源码。
- 已确认截图目录包含 100 张 PNG，重点独立抽查 11 张本轮关键截图。
- 已对照 HEAD 中与录音原件保护直接相关的历史源码。
- 未修改文件、读取密钥、执行测试、构建、安装或调用外部服务。
- 未提交、推送或发布。

WorkBuddy 提供的 115 项、24 项、141 项测试通过记录，以及构建、容器、Release 字符串检查结果，均作为开发方自测证据采信，未独立复跑。

以下竞争条件及故障路径依据源码静态分析判定，未声称已经在真机或模拟器实际复现。

---

# 二、第二轮缺陷逐项复验

| 编号 | 问题 | 复验结果 | 核心证据 |
|---|---|---|---|
| P0-R2-01 | 写盘异常删除已有有效录音 | 🟡 未关闭 | `SegmentWriter.swift:196–234` 已保留异常文件，但 `WatchLink.swift:412–445` 仍可补发无 JSON 文件，随后自动清理 |
| P0-01 复开 | `.writing` 创建未检查 | ✅ 关闭 | `SegmentWriter.swift:68–109` 先建立标记再创建文件，`WatchLink.swift:346–351` 最终清理复查 |
| P1-R2-01 | 跨切片停止保存结果竞争 | 🟡 未关闭 | 整轮同步结算有效，但 `AudioCaptureEngine.swift:119–129,212–215` 存在 token 重复使用 |
| P1-R2-02 | 旧否定框覆盖手机刚确认的承诺 | ✅ 关闭 | `WatchPolicy.swift:92–126,172–195` 校验预期状态及主体，`WatchLedger.swift:319–347` 再次核验 |
| P1-R2-03 | 中断遗留 tap、切片进度清零 | ✅ 原缺陷源码关闭 | `AudioCaptureEngine.swift:154–175,199–207,237–252`、`SonicGate.swift:137–142` |
| P1-R2-04 | 部分转写空态隐藏更新的失败 | ✅ 关闭 | `WatchPolicy.swift:307–338`、`PromisesView.swift:41–56,120–125,201–209` |
| P2-01-R2 | 连续英文及最大字号组合 | 🟡 部分关闭 | 新样例有效，双尺寸首屏可换行，但未展示下方中文、日期、改期说明和按钮 |
| P2-02-R2 | 已连接仍提示恢复连接 | ✅ 关闭 | `WatchPolicy.swift:344–350`、`WatchPresentation.swift:162–170`，双尺寸截图一致 |
| P2-03-R2 | 录音库空态过度承诺 | ✅ 关闭 | `WatchCopy.swift:103`，实跑截图符合要求 |
| 一般问题 | AOD 清空错误信息 | ✅ 指定源码关闭 | `RootView.swift:90–96,200–204`，承诺列表及详情错误绑定同步整改 |
| 一般问题 | DEBUG 符号范围 | ✅ 指定源码关闭 | `AudioCaptureEngine.swift:287–325,471–491,578–650`，Release 产物未独立核验 |
| 附带修复 | 日期文案忽略传入的 `now` | ✅ 关闭 | `WatchCopy.swift:142–164,192–195` |

**第二轮两项 P0 中，一项关闭，一项未关闭。四项 P1 中，三项原缺陷可按源码关闭，一项仍未关闭。**

以下为影响裁决的详细发现。

---

# 三、阻断项与新增缺陷

## P0-R3-01　异常保留录音仍会进入自动发送及自动清理链路

**严重度 P0，关联 P0-R2-01，阻断验收提交。**

### 已经正确整改的部分

[SegmentWriter.swift](Sources/Audio/SegmentWriter.swift#L196) 第 196–234 行已经区分四种失败类型。

- 首次写入失败。
- 部分写入成功后失败。
- 收尾异常。
- 文件属性读取失败。

成功写入过内容后发生异常时，当前 `close()` 确实不再直接删除原件。

这部分整改有效。

### 仍然存在的缺口

实施记录 §7.2 明确声称：

> 不写 sidecar（不当成完整片段自动发送，本地列表可见/可排障）

但现有同步源码并不满足该条件。

| 文件位置 | 实际行为 |
|---|---|
| `SegmentWriter.swift:200–225` | 保留 `.m4a`，摘掉 `.writing`，不创建 JSON |
| `WatchLink.swift:124–138` | 枚举目录中的所有 `.m4a` 并调用 `readInfo` |
| `WatchLink.swift:386–394` | 排除仍有 `.writing` 的文件 |
| `WatchLink.swift:412–425` | 无 JSON 时，闲置超过 300 秒即可进入历史残留补发逻辑 |
| `WatchLink.swift:426–436` | 即使音频无法打开，仍可能构造时长为零的发送描述 |
| `WatchLink.swift:448–457` | 待发送数量也会计入无 `.writing` 的异常文件 |
| `WatchLink.swift:48–55` | 收到有效回执后自动清理默认开启 |
| `WatchLink.swift:502–533` | 回执字节数、摘要核验通过后调用 `purge()` |
| `WatchLink.swift:342–370` | 最终删除只额外检查 `.writing`，未识别待恢复文件 |

关键源码位于 [WatchLink.swift:418–425](Sources/Link/WatchLink.swift#L418)。

```swift
let idleSeconds = modified.map {
    Date().timeIntervalSince($0)
} ?? .greatestFiniteMagnitude

guard idleSeconds > 300 else { return nil }
```

文件修改时间读取失败时，甚至可能立即满足闲置条件。

### 可发生的完整路径

1. 用户正在录音，当前切片已经写入数分钟有效内容。
2. 后续写盘出现异常。
3. `SegmentWriter.close()` 保留 `.m4a`，不写 JSON，摘掉 `.writing`。
4. 用户看到「部分录音未能保存，已保留可恢复内容」。
5. 五分钟后发生自动同步、重新连接或手动同步。
6. `WatchLink.readInfo()` 将其当作历史强杀残留，重新推送。
7. 手机成功保存收到的文件并返回有效落地回执。
8. 手表通过字节数和摘要核验，自动删除本地原件。

这里需要准确区分风险范围。回执仍然核验内容一致性，因此不能据此认定两端副本一定都会丢失。但已明确违反本轮要求的异常原件本地保留、不自动发送和人工排障语义。

尤其对于无法正常打开的文件，字节一致也不能证明音频已经成功恢复或可以正常转写。

### 为什么现有测试没有发现

[Tests/segment/main.swift:118–152](Tests/segment/main.swift#L118) 只检查：

- 文件仍然存在。
- 文件大小大于零。
- 不存在 JSON。
- 不存在 `.writing`。
- 错误分类及提示正确。

测试中将「不存在 JSON」直接等同于「不会自动发送」。

而 [Makefile:42–45](Makefile#L42) 的 `segmentcheck` 没有编译 `WatchLink.swift`，无法覆盖实际发送资格判断。

### 与原有底层语义的关系

对照 HEAD，300 秒无 JSON 补发机制原本已经存在。

本轮新增了另一类同样没有 JSON、没有 `.writing` 的文件，导致补发机制无法分辨历史强杀残留和明确判定为保存失败的录音。

这是本轮整改与既有同步逻辑组合后产生的回退。

### 必须整改

建议建立持久化、可区分的待恢复状态。

例如使用独立恢复目录，或者可靠的 `.recovery` 标记，并满足以下条件：

- 先建立恢复保护，再解除活动写入保护。
- 若恢复状态建立失败，采用保守保留策略。
- 本地录音列表仍可查看和排障。
- 自动发送、待发送计数、手动批量同步统一排除待恢复文件。
- `purge()` 在真正删除前再次检查恢复状态。
- 重启后恢复保护仍然有效。
- 保留原有历史强杀残留补发能力。
- 手动删除继续要求二次确认。

**不得简单取消所有无 JSON 文件的补发，否则又会回退原有强杀恢复能力。**

---

## P1-R3-01　会话 token 每轮重复，旧回调仍可污染新会话

**严重度 P1，关联 P1-R2-01，阻断验收提交。**

### 已经有效的部分

[AudioCaptureEngine.swift:199–231](Sources/Audio/AudioCaptureEngine.swift#L199) 在串行写盘队列同步结算：

- 已轮换的全部成功片段。
- 当前 writer 的最终结果。
- 整轮保存问题。

[RecordingController.swift:248–262](Sources/Session/RecordingController.swift#L248) 使用整轮结果覆盖累计值。

这已经修复了上一轮单纯依赖主线程异步片段计数的主要问题。

### token 实现存在确定性错误

[AudioCaptureEngine.swift:119–129](Sources/Audio/AudioCaptureEngine.swift#L119)

```swift
writerQueue.sync {
    activeSessionToken &+= 1
    token = activeSessionToken
    sessionSegments.removeAll()
    settlement.reset()
}
captureToken = token
deliveryToken = token
```

停止时，第 212–215 行：

```swift
captureToken = 0

let settled: StopResult = writerQueue.sync {
    guard activeSessionToken != 0 else {
        return StopResult(segments: [], issue: nil)
    }
    activeSessionToken = 0
```

启动失败时，第 184–190 行也会清零 `activeSessionToken`。

因此，正常启动停止顺序如下。

| 操作 | `activeSessionToken` | `deliveryToken` |
|---|---:|---:|
| 初始 | 0 | 0 |
| 第一次开始 | 1 | 1 |
| 第一次停止 | 0 | 0 |
| 第二次开始 | 1 | 1 |
| 第二次停止 | 0 | 0 |
| 第三次开始 | 1 | 1 |

**所有正常会话都重复使用 token 1。**

### 影响范围

以下保护判断均可能接受上一轮残留的 token：

- `AudioCaptureEngine.swift:313–316`，门控事件。
- `AudioCaptureEngine.swift:439–448`，预录及创建 writer。
- `AudioCaptureEngine.swift:465–468`，创建新切片。
- `AudioCaptureEngine.swift:521–525`，写盘。
- `AudioCaptureEngine.swift:529–535`，关闭切片。
- `AudioCaptureEngine.swift:549–552`，成功片段回调。
- `AudioCaptureEngine.swift:565–569`，保存错误回调。

例如，上一轮 `onError` 已排入主线程，在停止后、新会话启动后才执行，如果两轮 token 都为 1，将通过校验。

可能导致：

- 新会话收到上一轮错误。
- 新会话错误标记 `saveFailureThisSession`。
- 新会话被旧片段计数干扰。
- 门控显示暂时与新会话实际状态不一致。
- 未完成的旧采集任务被错误接纳。

是否在真实设备上触发取决于线程时序，但 token 重复本身已经可以从源码确定。

### 现有场景 6 没有覆盖该缺陷

[Tests/watch/main.swift:405–412](Tests/watch/main.swift#L405) 验证的是 `SegmentSessionSettlement.reset()` 后累计值清空。

该测试没有创建两个引擎会话，没有生成 token，也没有向第二轮投递第一轮的延迟回调。

### 必须整改

1. 将永不随停止归零的会话序号与当前有效会话标识分离，或者使用独立 UUID。
2. 停止只使当前会话失效，下一次开始必须取得不同标识。
3. tap 创建时捕获所属会话的不可变标识，避免旧音频回调重新读取新会话标识。
4. 为 `captureToken`、采集状态和停止过程建立明确的线程同步机制。
5. 增加真实会话生命周期或等效隔离回归，验证旧事件、旧成功、旧失败以及旧写盘全部被拒绝。

另外，DEBUG 合成路径第 634–644 行的 `process` 和延迟结束回调也没有绑定原始会话，建议一并处理，避免验证环境自身污染新会话。

---

## P1-R3-02　收尾成功判定仍不完整，可能误报保存成功

**严重度 P1，关联 A12、F02，建议作为提交前阻断项。**

### 源码证据

[SegmentWriter.swift:214–234](Sources/Audio/SegmentWriter.swift#L214)

```swift
guard size > 0, duration > 0 else {
    removeMarker()
    return .failed(.finalizePreserved)
}

let info = SegmentInfo(
    url: url,
    startedAt: startedAt,
    duration: duration,
    bytes: size
)
SegmentInfo.writeSidecar(info)
removeMarker()
return .saved(info)
```

[SegmentWriter.swift:335–343](Sources/Audio/SegmentWriter.swift#L335)

```swift
guard let data = try? LinkPayload.encoder.encode(info)
else { return }

try? data.write(to: sidecar, options: .atomic)
```

[SegmentWriter.swift:248–250](Sources/Audio/SegmentWriter.swift#L248)

```swift
private func removeMarker() {
    try? FileManager.default.removeItem(at: markerURL)
}
```

### 存在三个未处理的边界

| 故障 | 当前可能结果 |
|---|---|
| 文件非零，但 AAC 封装不完整或没有有效可读音频 | 仍返回 `.saved` |
| JSON 编码或原子写入失败 | 仍返回 `.saved` |
| `.writing` 删除失败 | 仍返回 `.saved`，录音却可能持续被列表和同步排除 |

尤其是最后一种情况，用户看到「录音已保存」，却无法在本地录音列表中找到该段。

当前 `.finalizePreserved` 实际只能覆盖有限的零字节或无有效时长情况。`duration` 来自成功提交给编码器的帧数，无法单独证明最终封装文件可读。

这些底层操作部分沿用了旧实现。本轮既然已经提出完整收尾结果分类，其成功条件就需要满足新的验收承诺。

### 整改建议

- 让 sidecar 写入及解除标记操作返回明确结果。
- 校验最终录音文件是否可正常打开、包含有效音频。
- 区分音频保存成功、元数据登记异常、文件封装异常和保护标记异常。
- 所有异常均优先保护已有音频。
- 根据实际结果给出准确反馈，避免把不可见、不可发送或不可读的片段直接登记为完整成功。
- 补充 sidecar 写入失败、标记解除失败、非零损坏音频的故障注入。

---

## P1-R3-03　整轮保存问题可能被已有错误文案遮蔽

**严重度 P1，影响保存结果真实性，提交前应处理。**

[RecordingController.swift:258–262](Sources/Session/RecordingController.swift#L258)

```swift
lastSessionSaveFailed =
    result.saveFailed || saveFailureThisSession

lastSessionProducedSegments =
    !result.segments.isEmpty && !lastSessionSaveFailed

if let issue = result.issue, errorMessage == nil {
    errorMessage = SegmentSaveIssuePolicy.message(
        issue,
        producedCount: result.segments.count
    )
}
```

[WatchPolicy.swift:60–70](Sources/UI/WatchPolicy.swift#L60) 支持将普通失败升级为保留类问题，但 `recordFailure()` 只在第一次失败时返回 `true`。

[AudioCaptureEngine.swift:556–561](Sources/Audio/AudioCaptureEngine.swift#L556) 也只对第一次失败立即投递提示。

### 可发生的情形

- 前一片创建失败，已有「无法创建录音文件」提示。
- 后续成功保存其他片段，或者发生部分写入后保留。
- 最终结算已经得到更准确、更高优先级的结果。
- 由于 `errorMessage` 仍非空，停止时不会更新提示。

另一条路径是中断恢复失败时，第 393 行已经设置「录音未能自动恢复，请停止后重新开始」，停止收尾又出现保存失败，最终保存问题可能被原中断提示遮蔽。

当前实现可以抑制错误的保存成功提示，但不能保证用户看到最终真实的保存结果。

### 整改建议

将保存结算错误与中断、权限、启动等临时错误分开管理。停止时以整轮结算生成最终保存反馈，并保证重要保存失败能够被用户看到。

---

# 四、其余整改项独立评价

## 4.1 P0-01 活动录音保护

**结论：原缺陷可关闭。**

| 验证点 | 证据 |
|---|---|
| 先建立标记，再创建音频 | `SegmentWriter.swift:68–93` |
| 标记创建失败立即抛错 | `SegmentWriter.swift:71–76` |
| 初始化失败清理 | `SegmentWriter.swift:94–109` |
| 列表排除活动文件 | `SegmentStore.swift:31–38` |
| 删除前复查 | `WatchPolicy.swift:234–245` |
| 详情删除复查 | `SegmentDetailView.swift:158–164` |
| 发送入口排除 | `WatchLink.swift:386–394` |
| 自动清理入口复查 | `WatchLink.swift:346–351` |
| 待发送数量排除 | `WatchLink.swift:448–457` |

已经独立查看以下两张实跑截图：

- `live-marker-failure.png`
- `live-library-while-writing.png`

错误说明、录音中状态条和零段空态均符合设计。

原有活动文件保护缺陷可以关闭。前述待恢复文件保护属于另一个生命周期阶段的问题。

---

## 4.2 P1-R2-02 承诺过期操作

**结论：通过。**

本轮 `PromiseAnchor` 与 `PromiseActionContext` 的设计符合第二轮整改要求。

| 路径 | 证据 |
|---|---|
| 保存操作发起时状态及主体 | `WatchPolicy.swift:92–126` |
| 按最新状态校验 | `WatchPolicy.swift:179–183` |
| 列表操作携带上下文 | `PromisesView.swift:217–219` |
| 列表否定框保留原上下文 | `PromisesView.swift:176–190` |
| 详情否定框保留原锚点 | `PromiseDetailView.swift:101–111,127–147` |
| 账本提交前重新判断 | `WatchLedger.swift:319–330` |
| 落盘失败回滚且不推送 | `WatchLedger.swift:332–338` |

[Tests/watch/main.swift:177–211](Tests/watch/main.swift#L177) 已覆盖待确认变为进行中，以及完成、移除、取代后的过期操作。

本轮指定的状态竞争缺陷可以关闭。

剩余两个边界继续登记：

- 同一 UUID 的正文被修订，但状态和主体类别保持不变时，当前锚点不会识别正文变化。
- `WatchLedger.swift:301–311` 的手机下发命令仍采用独立处理路径。

前者属于进一步一致性增强，后者属于已经登记的底层协议风险。本轮没有证据证明发生了新的账本合并回退。

---

## 4.3 P1-R2-03 中断恢复及十分钟切片

**结论：原有两个明确源码缺陷已整改，真实生命周期待验证。**

正确整改包括：

- `tapInstalled` 独立于 `engine.isRunning`。
- 停止时根据实际安装状态摘除 tap。
- 启动前清理残留 tap。
- 引擎启动失败后清理 tap。
- `resetForResume()` 保留 `chunkSeconds`、会话统计和噪声底。
- 新会话继续完整执行 `reset()`。

证据位于：

- [AudioCaptureEngine.swift:154–175](Sources/Audio/AudioCaptureEngine.swift#L154)
- [AudioCaptureEngine.swift:199–207](Sources/Audio/AudioCaptureEngine.swift#L199)
- [AudioCaptureEngine.swift:237–252](Sources/Audio/AudioCaptureEngine.swift#L237)
- [SonicGate.swift:137–142](Sources/Audio/SonicGate.swift#L137)

### 尚未验证

`Tests/segment/main.swift:168–195` 使用静音帧推进门控时间，证明临近 600 秒恢复后仍可按原边界轮换。

它尚未覆盖：

- 正在录音且 writer 已打开时中断。
- 实际恢复失败。
- 停止后重新安装 tap。
- 恢复引擎与清理预录缓冲之间的线程时序。
- 中断恢复后音频内容连续性。

真实来电和硬件行为可以留到真机阶段。引擎生命周期应尽量补充隔离回归。

---

## 4.4 P1-R2-04 转写失败提示

**结论：通过。**

[WatchPolicy.swift:309–338](Sources/UI/WatchPolicy.swift#L309) 已正确区分：

- 最新保存失败。
- 部分转写。
- 完整转写。
- 旧版未知完整性转写。

去重条件也限定为：

```swift
if kind == .partial,
   listIsEmpty,
   emptyKind == .partialTranscript {
    return false
}
```

`PromisesView.swift:41–56,120–125,201–209` 使用该策略。

`Tests/watch/main.swift:331–352` 已覆盖部分成功后新失败、完整成功后新失败、失败后成功以及重复文案去重。

第二轮指定问题可关闭。

---

## 4.5 P2 文案与最大字号

### 已连接同步提示

**通过。**

独立查看 `syncPending3.png` 与 `46-syncPending3.png`，均正确显示：

> 手机已连接  
> 待发送 3 段  
> 正在等待发送，可立即同步

原有连接状态与提示矛盾已经解决。

### 录音库空态

**通过。**

`live-library-while-writing.png` 实际显示：

> 录音中的片段暂不显示，保存后可在这里查看。

符合预期。

### 连续英文及最大字号

**部分通过，G05、G06 尚缺完整证据。**

[WatchPreviewScenario.swift:92–110](Sources/Debug/WatchPreviewScenario.swift#L92) 的样例已经包含无空格连续英文、超长中英文标题、明确长日期和改期两次。

第 394–396 行确实指定 `.accessibility5`。

独立查看：

- `longEnglish.png`
- `46-longEnglish.png`
- `overflowCombo.png`
- `46-overflowCombo.png`

英文首屏能够正常分行，未观察到横向溢出。

但两张 `overflowCombo` 截图均只显示英文标题开头。后续中文、日期、改期说明及操作按钮没有进入截图可视范围。

而 [PromiseRowView.swift:31–43](Sources/UI/PromiseRowView.swift#L31) 仍将日期和改期说明放在同一 `HStack` 中，最大字号组合下的实际布局需要补充证据。

建议双尺寸各补充至少一张滚动到卡片底部的截图，确认日期、改期说明、确认及否定按钮均完整可读。

---

## 4.6 AOD、DEBUG 与日期修复

| 项目 | 结论 |
|---|---|
| 首页 AOD 不清空错误 | 源码通过 |
| 承诺列表及详情 AOD 不清空错误 | 源码通过 |
| AOD 收起危险操作确认框 | 源码通过 |
| `trace` 与合成录音代码编译隔离 | 源码通过 |
| DEBUG 故障参数入口 | 源码通过 |
| `dueText` 使用传入基准日 | 通过 |
| `timeOfDay` 使用传入基准日 | 通过 |
| Release 可执行文件符号 | 开发方证据，未独立核验 |
| 真机压腕、抬腕及弹窗恢复 | 待验证 |

既有 `writeHeartbeat` 诊断能力继续单独登记。

还需要准确表述 DEBUG 隔离范围。`SegmentWriterFault` 类型及部分故障判断仍存在于通用源码中，Release 配置入口返回 `.none`。现有证据支持指定调试入口已隔离，不能据此断言发布产物完全不含任何诊断或故障相关实现。

---

# 五、第三轮 14 个回归场景逐项核对

状态含义：

- ✅ 指定源码或对应测试证据足以支持该项逻辑。
- 🟡 部分覆盖，存在证据缺口。
- ❌ 仍有明确缺陷，或必需交互尚未验证。

| # | 场景 | 复验 | 独立判断 |
|---:|---|---|---|
| 1 | 成功写入多次后发生故障 | 🟡 | 即时原件保留有效，五分钟后仍可能自动发送及清理 |
| 2 | 文件大小读取失败 | 🟡 | `close()` 不直接误删，但缺少持久化恢复隔离 |
| 3 | `.writing` 创建失败 | ✅ | 创建顺序、异常退出、删除保护及实跑截图相互支持 |
| 4 | 切片轮换完成前立即停止 | 🟡 | 串行结算方向正确，测试仅调用结算器，未执行轮换与停止竞争 |
| 5 | 第一片成功、后续切片失败并立即停止 | 🟡 | 结算器能记录失败，实际跨片错误提示存在遮蔽风险 |
| 6 | 停止后立即开始，旧回调不影响新会话 | ❌ | token 归零后重复使用，当前实现不满足条件 |
| 7 | 旧否定框遇到手机确认 | ✅ | 状态锚点与最新许可双重判断有效 |
| 8 | 完成、移除、取代后的旧操作 | ✅ | 过期锚点和终态均有拒绝逻辑 |
| 9 | 中断恢复失败，停止后重新启动 | 🟡 | tap 清理源码正确，测试未实际执行生命周期 |
| 10 | 临近十分钟中断恢复 | ✅ | 门控计时逻辑及边界测试有效，真实音频待验证 |
| 11 | 部分转写成功后新落账失败 | ✅ | 失败优先级正确，部分转写去重条件已经收窄 |
| 12 | 删除取消、失败、成功及 JSON 保留 | 🟡 | 文件删除策略测试有效，取消测试没有执行任何取消交互 |
| 13 | 两个详情页返回首页并实际停止 | ❌ | 正式源码路径存在，尚无实际或等效交互证据 |
| 14 | 连续英文、最大字号、长日期组合 | 🟡 | 英文首屏通过，组合卡片下半部分未展示 |

**汇总：5 项充分支持，7 项部分覆盖，2 项未达到要求。**

这里的通过仅指对应的源码或现有证据范围，不能解释为独立运行测试通过。

---

# 六、自动化及模拟器证据质量

## 6.1 自动化测试

| 测试 | 开发方报告 | 独立评价 |
|---|---:|---|
| `make watchcheck` | 115 项，0 失败 | 纯逻辑及文件策略覆盖有价值，未覆盖实际引擎生命周期 |
| `make segmentcheck` | 24 项，0 失败 | 真实 AAC 写入与文件系统验证有价值，缺少自动补发及回执链路 |
| `make promises` | 141 项通过 | 采信自测记录，未独立复跑 |
| `make gate` | 边界通过 | 采信自测记录，不能覆盖真实中断与 writer 组合 |
| 手表 Debug | 构建成功 | 开发方记录 |
| 手表 Release | 构建成功 | 开发方记录 |
| 手机构建 | 构建成功 | 开发方记录 |

当前最明显的测试盲区是测试对象与验收目标之间存在距离。

例如 `watchcheck` 实际编译：

```text
Shared/Domain/*.swift
Shared/Transport/*.swift
Sources/UI/WatchCopy.swift
Sources/UI/WatchPolicy.swift
Tests/watch/main.swift
```

因此无法单独证明：

- `AudioCaptureEngine` 的 token 隔离。
- `RecordingController.stop()` 最终反馈。
- `WatchLink.readInfo()` 异常文件隔离。
- `WatchLedger.perform()` 真实持久化失败回滚。
- SwiftUI 导航及确认框行为。

建议下一轮以实际缺陷路径为测试目标，优先补足这些边界，避免仅继续增加纯策略断言数量。

## 6.2 两个详情页返回首页

**正式源码路径基本正确，交互验收仍未完成。**

| 位置 | 行为 |
|---|---|
| `PromiseDetailView.swift:167` | 使用 `RecordingPage` |
| `SegmentDetailView.swift:146` | 使用 `RecordingPage` |
| `RecordingPage.swift:14–22` | 状态条调用 `router.popToRoot()` |
| `WatchRouter.swift:30–33` | 清空导航路径 |
| `RootView.swift:67–68,174–176` | 首页停止按钮调用控制器停止 |

但预览页面仍然存在：

[WatchPreviewScenario.swift:636](Sources/Debug/WatchPreviewScenario.swift#L636)、[第 656 行](Sources/Debug/WatchPreviewScenario.swift#L656)

```swift
RecordingBanner(
    phase: .recording,
    seconds: seconds,
    onReturn: {}
)
```

因此 `promiseDetailRecording.png`、`segmentDetailRecording.png` 只能证明状态条和布局存在。

建议通过实际模拟器点按、XCUITest，或与正式页面共用路由和录音控制动作的隔离交互测试补证。

验收应确认：

1. 从承诺详情返回首页。
2. 从录音详情返回首页。
3. 返回过程中录音不中止，计时不归零。
4. 首页停止按钮可实际执行。
5. 停止只执行一次。
6. 最终保存反馈与真实结果一致。

## 6.3 删除取消

[Tests/watch/main.swift:448–450](Tests/watch/main.swift#L448) 的取消回归只检查文件未经操作后仍存在。

这不能验证用户打开确认框、选择取消、确认框关闭、文件保留的实际流程。

正式界面 [SegmentDetailView.swift:110–124](Sources/UI/SegmentDetailView.swift#L110) 的取消按钮为空操作，静态实现合理。仍需补充交互证据。

---

# 七、既有底层语义回退审查

| 既有能力 | 结论 | 说明 |
|---|---|---|
| 人声门控 | 基本保留 | 未发现核心判定算法被本轮改变 |
| 1.5 秒预录 | 基本保留 | `AudioCaptureEngine.swift:101–108,146–148` |
| 十分钟切片 | 基本保留 | 正常轮换及恢复进度保留 |
| 静音不立即收片 | 保留 | `AudioCaptureEngine.swift:292–298` |
| 中断 tap 清理 | 改善 | 已独立跟踪安装状态 |
| 活动录音保护 | 改善 | 创建标记顺序及最终删除保护有效 |
| 异常文件本地保留 | **存在回退风险** | 无 JSON 残留补发路径重新接纳失败片段 |
| 整轮保存结算 | 改善但未完整 | token 重复，最终错误可能被遮蔽 |
| 回执正字节数核验 | 保留 | `WatchLink.swift:507–515` |
| 回执摘要核验 | 保留 | `WatchLink.swift:516–526` |
| 承诺账本合并 | 未发现指定 UI 改动直接改变合并规则 | 不构成旧版底层全部功能复验 |
| 修订落盘失败回滚 | 保留 | `WatchLedger.swift:226–245` |
| 手机转写管线 | 证据不足 | 本轮未扩大至手机完整管线独立验收 |
| 离线账本快照重推 | 既有风险 | 未激活时返回，恢复主要执行录音补发 |

特别需要继续登记 [WatchLink.swift:467–472](Sources/Link/WatchLink.swift#L467) 的未激活快照推送问题。

录音补发成功不能证明手机已获得最新承诺账本快照。该问题应在真机剧本二单独验证。

v2.3.0 的 H01–H08 同样维持独立遗留状态，本次验收不构成对这些问题的关闭或发布签署。

---

# 八、第四轮提交前最小整改清单

建议 WorkBuddy 保留当前全部视觉设计和主要交互架构，下一轮只集中处理以下事项。

| 优先级 | 整改任务 | 关闭条件 |
|---|---|---|
| P0 | 异常录音持久化隔离 | 超过五分钟、重启、重新连接、自动同步、手动同步、回执清理均不会误处理恢复文件 |
| P1 | 修复重复会话 token | 连续两轮标识不同，旧事件、错误、片段、写盘和合成结束回调全部被拒绝 |
| P1 | 完善收尾成功判定 | 音频不可读、JSON 失败、标记解除失败均有明确结果，不误报完整保存 |
| P1 | 整轮保存错误优先级 | 先失败后成功、失败升级、中断叠加写入失败时，用户获得准确最终反馈 |
| 验收阻断 | 两个详情页实际返回并停止 | 正式页面点按或等效隔离交互回归通过 |
| 验收阻断 | 删除确认及取消 | 实际执行取消、成功、失败，验证文件及 JSON 最终状态 |
| P2 | 最大字号组合补证 | 双尺寸补充滚动后的中文、长日期、改期及操作区域截图 |
| 一般 | 更新交接及实施记录 | 删除「无 JSON 即不会自动发送」等不准确结论，统一当前接口和场景数量 |

交接文档 §5.13 仍存在旧版承诺动作返回 `Bool`、37 个场景等描述，建议与当前 `PromiseActionResult` 及 38 个场景统一。

## 第四轮必须补交的重点回归

1. 部分写入失败，模拟闲置 301 秒后执行同步。
2. 属性读取失败，重新启动后执行同步。
3. 待恢复文件收到匹配字节数及摘要的回执，仍保留本地原件。
4. 历史强杀残留仍能按原策略补发。
5. 连续启动、停止三轮，验证会话标识均不同。
6. 新会话启动后投递旧 `onSegment`、`onError`、`onEvent`。
7. 新会话启动后投递旧写盘任务。
8. 切片轮换任务已入队、主线程回调尚未执行时停止。
9. 首片成功、后片失败、中断错误同时存在时停止。
10. JSON 落盘失败、标记解除失败、非零损坏音频。
11. 两个正式详情页返回首页并停止录音。
12. 删除确认框实际取消及失败后重试。
13. 双尺寸最大字号卡片完整滚动展示。

前十项优先采用可重复自动化或隔离集成测试。真正依赖设备硬件的行为可以继续留待真机。

---

# 九、真机验收与提交裁决

## 真机核心剧本

| 剧本 | 当前状态 | 验证重点 |
|---|---|---|
| 一、日常承诺闭环 | ⚪ 待验证 | 录音、传输、核验、转写、落账、确认、完成、复盘 |
| 二、手机不在身边 | ⚪ 待验证 | 离线保存、承诺操作、重连补发、快照一致性 |
| 三、长时间记录 | ⚪ 待验证 | 门控、预录、切片竞争、AOD、中断及持续采集 |
| 四、修订与异常恢复 | ⚪ 待验证 | 修订版本、UUID、回滚、异常原件及恢复保护 |

真实麦克风授权、磁盘写满、硬件 AOD、VoiceOver、watchOS 10 最低版本兼容性仍需独立验证。

## 提交及发布意见

| 操作 | 第三轮意见 |
|---|---|
| 保留当前视觉与产品设计 | **同意** |
| 继续针对性整改 | **同意** |
| 归档本轮已关闭问题 | 同意 |
| 标记模拟器验收通过 | **不同意** |
| 标记为「待真机验证」候选 | **不同意** |
| 进入验收提交环节 | **暂不批准** |
| 推送远程仓库 | 未授权 |
| 正式发布 | 未授权，且验收未通过 |

即使下一轮技术复验通过，提交、推送和发布仍需遵守用户明确授权边界。

---

## 十、最终签署

> **Athos Apple Watch v2.4.0 / Build 2**
>
> **第三轮独立复验结果：需整改（REJECTED）**
>
> 产品定义、品牌视觉及主要交互架构认可。
>
> 剩余核心技术阻断项为一项 P0、三项 P1，另有必要交互证据缺口。
>
> 当前暂不批准进入「待真机验证」候选及验收提交阶段。

**下一轮最重要的目标是保证异常录音在整个文件生命周期内受到保护，并保证每一轮录音拥有真正独立的会话身份。** 这两项应优先于任何新的视觉优化和功能扩展。
