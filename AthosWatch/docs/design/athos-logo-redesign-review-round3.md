# ATHOS Logo 重设计 · Round 3 独立复审报告

**最终结论：REJECTED（仍需补充一项运行期证据）**

R02 可以关闭。R03 的手表 AOD 部分可以关闭，但手机设置页尚未满足 Round 2 明确规定的运行期验收条件。

**未发现新增的阻断性实现缺陷。「静山映影 · Athos Reflection」视觉方案维持批准。**

本轮无需重新设计 Logo，也无需重写呼吸动画。

---

## 一、复审结果总览

| 编号 | 严重度 | 审查事项 | Round 3 裁定 | 阻断 |
|---|---|---|---|---|
| R01 | P1 | SVG 单一几何来源 | 维持 CLOSED | 否 |
| R02 | P1 | 减少动态效果运行时切换 | **CLOSED** | 否 |
| R03-A | P2 | AOD 非活跃状态语义 | **CLOSED** | 否 |
| R03-B | P2 | 录音状态及装饰图形隐藏 | **CLOSED（组件级）** | 否 |
| R03-C | P2 | 手机设置页品牌文字及图形语义 | **证据不足** | 是 |
| R04 | P2 | 评审板尺寸与真实场景 | 维持 CLOSED | 否 |
| R05 | P2 | 对比度与交付记录 | 维持 CLOSED | 否 |
| 新发现 | P3 | 动画采样记录描述不准确 | 建议修正 | 否 |

### 审查边界

- 已确认仓库 HEAD 为 `bca183b`。
- 独立核对 Round 2 报告、相关产品源码、探针源码、测试用例源码、Xcode 工程配置、71 条采样记录、8 张代表截图及 AX 元素树。
- 未独立解码 MOV 或重新计算截图像素、MD5。
- 构建和测试结果沿用提交方记录，未独立执行。
- 全程只读，未修改文件、读取密钥、执行测试或调用外部服务。
- 非 Logo 业务变更不纳入结论。

以下文件位置均相对于 `AthosWatch/`。

---

## 二、R02 — 减少动态效果运行时切换

**裁定：CLOSED｜P1 已关闭**

Round 2 要求的实际 SwiftUI 组件运行期验证已经得到实质性补充。

### 2.1 源码核对

| 验收条件 | 文件位置 | 结果 |
|---|---|---|
| 默认使用系统减少动态效果设置 | `Sources/UI/AthosTheme.swift:62–70、85–90` | 通过 |
| 仅录音状态允许呼吸 | `Sources/UI/RecordingControlView.swift:90–96` | 通过 |
| 同时响应录音状态及环境值变化 | `Sources/UI/AthosTheme.swift:104–115` | 通过 |
| 禁止动画时恢复 1.0 | `Sources/UI/AthosTheme.swift:104、118–124` | 通过 |
| 允许时启动 0.86～1.00 往返动画 | `Sources/UI/AthosTheme.swift:125–128` | 通过 |
| 共享策略拆分 | `Sources/UI/AthosMarkMotionPolicy.swift:10–29` | 通过 |
| 真实组件运行期探针 | `Sources/Debug/AthosMarkMotionProbe.swift:15–45` | 通过 |
| 不重复复位断言 | `Tests/watch/main.swift:754–757` | 通过 |

探针直接实例化产品使用的 `AthosMarkView`，并通过 SwiftUI 环境值驱动变化，覆盖了实际的 `.onChange`、`Transaction`、`withAnimation` 和 `.opacity` 渲染路径。

这满足 Round 2 对组件级运行期验证的要求。

### 2.2 原始采样数据独立核对

原始证据为 `docs/brand/athos-reflection/evidence/motion-probe-scan.csv`。

| 阶段 | CSV 行号 | 实际采样结果 | 裁定 |
|---|---|---|---|
| 正常呼吸 | 6–37 | 绿色峰值 201～235，往返变化 | 通过 |
| 开启减少动态效果 | 37–38 | 5.41s 为 204，5.55s 为 235 | 通过 |
| 保持开启 | 38–41 | 连续 4 个采样点均为 235，裁剪摘要一致 | 通过 |
| 关闭减少动态效果 | 42–64 | 从接近满亮度恢复往返变化，两次达到 201 | 通过 |
| 停止录音 | 65–72 | 连续 8 个采样点均为 235，裁剪摘要一致 | 通过 |

#### 正常呼吸范围

\[
\frac{201}{235}=0.8553
\]

与设计目标 0.86 基本一致。考虑截图颜色量化，未发现超出设计范围的实质性偏差。

#### 开启减少动态效果

| 采样时间 | max_green | 裁剪摘要 |
|---:|---:|---|
| 5.41s | 204 | `e60b8ebd` |
| 5.55s | 235 | `94c6cf0d` |
| 6.70s | 235 | `94c6cf0d` |
| 7.86s | 235 | `94c6cf0d` |
| 9.03s | 235 | `94c6cf0d` |

静态采样跨度为 3.48 秒，超过一个完整呼吸周期的 3.2 秒。

结合源码中的无动画复位逻辑和实际截图，可以支持开启后停止呼吸、恢复满亮度的结论。采样精度不足以证明逐帧零延迟，因此不作该项扩大认定。

#### 关闭减少动态效果

| 采样时间 | max_green |
|---:|---:|
| 10.20s | 234 |
| 11.14s | 225 |
| 12.06s | 201 |
| 12.94s | 235 |
| 15.26s | 201 |

两次谷值相距 3.20 秒，与设计完整周期一致。

结合此前稳定满亮度及复位源码，支持从满亮度附近恢复正常呼吸。未发现持续静止、动画无法恢复或明显周期异常。

#### 停止录音

15.56～23.71 秒共 8 个采样点，跨度 8.15 秒，全部为满亮度且裁剪摘要一致。

满足停止后保持静态的要求。

### 2.3 测试精度问题

`Tests/watch/main.swift:754–757`

已增加：

```swift
let resetsWhileReduce = harness.resets
```

并在断言中检查：

```swift
harness.resets == resetsWhileReduce
```

Round 2 指出的断言遗漏已经修复。

### 2.4 新发现 — 采样描述存在两处偏差

**严重度：P3，非阻断。**

涉及文件：

- `docs/brand/athos-reflection/specification.md:133–134`
- `docs/HANDOFF.md:518`

| 当前描述 | 原始 CSV |
|---|---|
| 5.55～9.03s 连续 5 张一致 | 实际为 4 张 |
| 10.20s 从 235 开始 | 实际为 234，摘要为 `507b5970` |

此外，15.56s 已进入停止后的静态段，不宜同时将其作为恢复呼吸阶段自然达到峰值的独立证据。

建议统一改写为：

> 5.55～9.03s 共 4 个采样点，绿色峰值均为 235，裁剪摘要一致，覆盖一个完整呼吸周期。10.20s 首个恢复阶段采样值为 234，随后恢复正常呼吸，12.06s 与 15.26s 两次谷值均为 201。15.56s 起恢复静态满亮度。

这些记录偏差不改变 R02 的组件级验收结论。

---

## 三、R03 — 无障碍语义

**裁定：部分关闭｜P2 仍有一项证据不足**

### 3.1 macOS AX 探针的有效性

核对文件：

- `docs/brand/athos-reflection/evidence/axprobe-main.swift:5–20、28–38、47–84`
- `docs/brand/athos-reflection/evidence/accessibility-tree.txt:1–22`
- `Sources/UI/WatchPresentation.swift:5–24`

探针确实使用 `NSHostingView` 承载 SwiftUI 视图，通过 `AXUIElement` 读取运行期元素树。

补充的 `RecordingPhase` 枚举与产品中本次涉及的状态及 `isActive` 判断一致。

**接受该方法作为 SwiftUI 组件级无障碍证据。**

macOS 与 watchOS 的平台差异仍然存在，结论不延伸至真机 VoiceOver 的具体朗读顺序或行为。

### 3.2 AOD 非活跃状态

**裁定：CLOSED**

`Sources/UI/DimmedRecordingView.swift:49–57`

```swift
ZStack {
    AthosMarkView(width: 40,
                  color: AthosTheme.brand.opacity(0.35),
                  lineWidth: 2.2)
}
.accessibilityElement(children: .ignore)
.accessibilityAddTraits(.isStaticText)
.accessibilityLabel("未录音")
```

实际元素树位于 `accessibility-tree.txt:1–6`。

```text
AXWindow
  AXGroup
    AXStaticText value="未录音"
```

核对结果：

- 状态文本可以被获取。
- 容器只暴露一个状态语义元素。
- 内部装饰图形没有独立 AX 节点。
- 新增 `.isStaticText` 符合非交互状态信息的用途。

未发现语义冲突或新增交互误导。

### 3.3 录音状态与装饰图形

**裁定：CLOSED（组件级）**

`accessibility-tree.txt:7–17` 显示：

```text
AXGroup
  AXStaticText value="正在录音，5 分钟"
```

单独渲染 `AthosMarkView` 得到：

```text
AXGroup
```

没有额外图形子元素。

结合以下产品源码：

| 文件位置 | 核对结果 |
|---|---|
| `Sources/UI/AthosTheme.swift:109` | 标记根部隐藏无障碍语义 |
| `Sources/UI/DimmedRecordingView.swift:19–25、47–48` | 录音状态及分钟时长合并暴露 |
| `Sources/UI/RecordingControlView.swift:90–100` | 标记与状态区域独立 |
| `Sources/UI/RecordingControlView.swift:133–149` | 状态区域提供无障碍标签，独立计时文本隐藏 |

现有证据足以支持录音状态可访问、装饰组件不产生额外语义的组件级结论。

完整手表录音首页的实际 VoiceOver 遍历顺序仍未验证。

### 3.4 手机设置页

**裁定：证据不足｜P2 阻断**

这是本轮唯一剩余的阻断项。

Round 2 报告 `docs/design/athos-logo-redesign-review-round2.md:222` 明确要求：

> 手机设置页：品牌文字可获取，Logo 不产生重复朗读。

实际产品源码 `Phone/UI/SettingsView.swift:81–114` 包含：

- 渐变底板。
- `.accessibilityHidden(true)` 的 `AthosMark`。
- `Text("Athos")`。
- 版本号及品牌说明文字。

但本轮 `axprobe-main.swift:52–60` 实际渲染的是：

```swift
ZStack {
    Color.black
    AthosMark()
        .stroke(Color.white, style: ...)
        .frame(width: 28, height: 16)
        .accessibilityHidden(true)
}
```

该场景没有包含 `Text("Athos")`，也没有包含真实品牌卡的父级布局和相邻文字。

因此，`accessibility-tree.txt:18–22` 中的空 `AXGroup` 只能支持装饰图形单独隐藏成功。

| 验收条件 | 当前证据 | 裁定 |
|---|---|---|
| 设置页 Logo 在源码中隐藏 | 产品源码 | 通过 |
| 同款图形修饰链不产生 AX 节点 | 实际 AX 树 | 通过 |
| 品牌文字 Athos 在运行期可获取 | 未渲染该文字 | **证据不足** |
| 品牌卡组合后没有额外图形朗读 | 未渲染组合视图 | **证据不足** |

目前没有证据表明手机设置页实际存在无障碍缺陷。但上一轮要求的运行期正向验证仍然缺失。

不能仅凭一个空元素树，同时推导出品牌文字能够正常获取。

---

## 四、本轮新增实现风险复核

### 4.1 环境覆盖键的生产安全性

**PASS｜附 P3 防御性建议**

`Sources/UI/AthosTheme.swift:62–70、85–90`

```swift
private var reduceMotion: Bool {
    reduceMotionOverride ?? systemReduceMotion
}
```

已确认：

- 默认值为 `nil`。
- 当前生产代码没有设置覆盖键。
- 唯一核实到的写入点位于 DEBUG 探针。
- 正常产品路径继续使用系统无障碍设置。

当前实现不存在已确认的生产行为回归。

不过，环境键本身仍会编译进入 Release，未来模块内部其他视图仍有能力显式覆盖系统偏好。

建议后续将覆盖键及其读取逻辑一并限制在 `#if DEBUG`，使 Release 直接读取系统值。此建议属于防御性增强，不阻断本轮。

### 4.2 DEBUG 探针是否被 Release 排除

**PASS（源码及工程配置级）**

| 文件位置 | 核对结果 |
|---|---|
| `Sources/Debug/AthosMarkMotionProbe.swift:1–46` | 整文件受 `#if DEBUG` 保护 |
| `Sources/Debug/WatchPreviewScenario.swift:1、876` | 整文件受 DEBUG 保护 |
| `WatchPreviewScenario.swift:18、273–274、441–442` | 枚举及调用点均位于保护范围 |
| `AthosWatch.xcodeproj/project.pbxproj:789` | Debug 配置定义 DEBUG |
| `AthosWatch.xcodeproj/project.pbxproj:725` | 对应 Release 配置未定义 DEBUG |

探针文件列入 Sources 编译阶段属于正常配置。条件编译可以使其实现及入口在 Release 中被排除。

未独立检查 Release 二进制符号。

### 4.3 `.isStaticText` 语义

**PASS**

AOD 非活跃状态没有点击行为，表达的是「未录音」这一状态信息。

静态文本特性与当前用途一致，实际宿主 AX 树也已显示为 `AXStaticText`。无需调整可见布局。

### 4.4 策略拆文件后的工程一致性

**PASS（源码及配置级）**

| 文件位置 | 核对结果 |
|---|---|
| `Sources/UI/AthosMarkMotionPolicy.swift:10–29` | 独立策略定义 |
| `Sources/UI/AthosTheme.swift:114、119` | 产品引用共享策略 |
| `Tests/watch/main.swift:705、719、724` | 测试引用相同策略 |
| `Makefile:39` | watchcheck 编译列表已加入新文件 |
| `AthosWatch.xcodeproj/project.pbxproj:30、149、298、541` | 策略文件引用及构建阶段完整 |
| `AthosWatch.xcodeproj/project.pbxproj:64、139、242、542` | 探针文件引用及构建阶段完整 |

未发现策略重复定义、测试与产品引用不同实现，或 Xcode 编译列表遗漏。

---

## 五、最后一次最小整改清单

考虑到最多还剩一次整改机会，建议严格控制范围。

### 必须完成 — P2

**只补手机设置页品牌卡的运行期无障碍证据。**

优先采用以下任一方法。

| 方案 | 操作 | 证据充分性 |
|---|---|---|
| A，推荐 | iPhone 模拟器打开实际设置页，通过 Accessibility Inspector 读取品牌卡元素树 | 充分 |
| B | 使用实际 iPhone 设置页进行 VoiceOver 遍历，保留朗读记录 | 充分 |
| C | 将实际品牌卡提取为产品和宿主共用的独立 SwiftUI 组件，渲染完整品牌卡并导出 AX 树 | 可作为组件级依据 |

优先选择方案 A，可以避免为验证目的修改产品结构。

最低关闭条件：

- [ ] 实际品牌卡的可访问文本中包含 `Athos`。
- [ ] Logo 没有独立的图形朗读节点。
- [ ] 品牌卡内不会因为装饰 Logo 重复输出品牌名称。
- [ ] 保留元素树或 VoiceOver 记录，并注明验证平台与场景。

允许 SwiftUI 将品牌名称与版本信息合并为一个合理的语义元素，无需强制出现独立的 `AXStaticText("Athos")`。

### 建议同时完成 — P3

1. 将静态采样数量从 5 张更正为 4 张。
2. 将 10.20s 的绿色峰值更正为 234。
3. 明确区分恢复呼吸阶段与停止后的 15.56s 静态采样。

无需重新生成 Logo、重录整套动画、调整 AOD 布局或重新开展几何验收。

---

## 六、仍未验证及非阻断遗留项

以下事项继续保留原有验收边界，不认定为已通过。

| 项目 | 状态 |
|---|---|
| A08 五人无提示品牌识别 | 未验证 |
| watchOS 真机 VoiceOver 朗读 | 未验证 |
| 真机系统设置切换减少动态效果 | 未验证 |
| 完整手表录音首页 AX 遍历 | 未验证 |
| 真机显示与低亮度 AOD | 未验证 |
| 手机及手表主屏图标实拍 | 未验证 |
| 启动态品牌色 55% 截图 | 未验证 |
| iPhone Release 构建 | 未验证 |
| 正式 Archive | 未验证 |
| 独立字标及组合资产 | 未交付 |
| 新旧页面级并排对照图 | 未交付 |
| 本轮构建及测试独立复现 | 采用提交方记录 |

---

## 七、最终裁决

> **Round 3：REJECTED。R02 正式关闭，R03 仅剩手机设置页品牌卡运行期无障碍证据。视觉方案继续批准。**

本轮已解决最重要的 P1 动态效果验证问题，没有发现新的阻断性实现错误。

保留 REJECTED 的唯一原因，是 Round 2 明确要求验证手机设置页品牌文字可获取，而当前 AX 探针没有渲染该品牌文字。该条件属于已有验收要求，本轮没有增加新的验收门槛。

**最后一次整改只需补齐手机品牌卡的实际无障碍证据，并顺手更正采样记录。若结果符合预期，即可关闭 R03，签署本次 Logo 重设计范围内的 PASS。**
