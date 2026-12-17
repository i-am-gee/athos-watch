# ATHOS 品牌标记规范 · 静山映影（Athos Reflection）

> 版本 1.0 · 2026-12-17
> 设计来源：`docs/design/athos-logo-redesign-v1.md`（Codex 设计提案，三方向评分选定「静山映影」）
> 唯一几何实现：`Shared/UI/AthosMarkGeometry.swift`

## 1. 释义

- 上方一条非对称的圆润山脊，下方一条更短、更浅的倒影：**记录生活的轮廓，在回望中看见自己**。
- 对应 ATHOS·Your Digital Self 的定位：不画字母、不画声波、不画 AI 星芒；只保留「经历」与「回望」两层。
- 三个文化联想（力量与勇气、宁静与沉思、沉稳与忠诚）统一收拢为「山」这一个意象。

## 2. 几何

线形标记在 100×100 网格内定义（原点左上，Y 向下），有效视口 `viewBox="0 20 100 60"`。

### ridge（山脊，主路径）

```
M 5 46 C 11 46 17 39 23 36 Q 28 33 32 34 Q 37 34 41 36 C 46 37 52 32 58 28 Q 61 26 64 26 Q 67 26 70 29 L 88 43 Q 91 46 95 46
```

### reflection（倒影，次路径）

```
M 17 64 C 25 64 34 69 43 71 C 49 73 54 74 58 74 Q 64 74 70 70 Q 77 65 83 64
```

- 两条**独立开放路径**，永不闭合、不相连。
- 线形标记适配任意矩形：`scale = min(w/100, h/60)`，中心对齐，参考描边宽度为 6（相对 100 宽视口）。
- 实心版本使用单独坐标（已做光学校正：横向 ×0.80、纵向 ×1.25，相对网格中心），仅用于图标，不用于产品内。

## 3. 色彩

| 名称 | 值 | 用途 |
|---|---|---|
| Athos Blue | `#8FA3FA` | 品牌主色（沿用 `AthosTheme.brand`，不改动） |
| Athos White | `#F7F9FF` | 图标山体 |
| Deep Indigo | `#283B78` | 手机 Light 图标渐变起点 |
| Midnight | `#10172F` | 手机 Light 图标渐变终点 |
| Night Indigo | `#151E3B` | 手机 Dark 图标渐变起点 |
| Night Black | `#070A13` | 手机 Dark 图标渐变终点 |

图标三态（手机，1024×1024，sRGB）：

| 外观 | 背景（左上→右下） | 山体 | 倒影 |
|---|---|---|---|
| Light | `#283B78` → `#10172F` | `#F7F9FF` | `#8FA3FA` |
| Dark | `#151E3B` → `#070A13` | `#EEF2FF` | `#A2B3FF` |
| Tinted | `#101010` 纯灰 | `#FFFFFF` | `#B8B8B8`（R=G=B） |
| Watch | `#24366D` → `#0D142A` | `#F7F9FF` | `#8FA3FA` |

手表图标与手机同一几何、**不做 1.06 放大**，不预画圆角或圆形蒙版。

## 4. 产品内用法

| 位置 | 尺寸 | 颜色 / 线宽 | 动效 |
|---|---|---|---|
| 手表首页 · 待机 | 58pt（小尺寸 50pt） | 品牌色，3.0pt（50pt 时 2.8pt），带 18% 同色光晕（blur 2.5pt，单层） | 静止 |
| 手表首页 · 活跃（监听/录音/中断） | 38pt | 状态色，2.2pt | 仅录音中呼吸：透明度 1.00↔0.86，单程 1.6s easeInOut |
| 手表 AOD · 非活跃 | 40pt | 品牌色 35%，2.2pt | 静止、无光晕 |
| 手表 AOD · 活跃 | 无 Logo | 保持既有状态点与文字 | 静止 |
| 手机设置页品牌卡 | 28×16pt | 白色，1.8pt | 静止 |

状态色：监听 `#59D1F2`、录音 `#4DEB8C`、中断 `#FFD166`。
减少动态效果开启时，呼吸固定为 1.0。

## 5. 字标与禁用

- 字标 `ATHOS` 全大写，SF Pro Display Semibold，字距 0.08em，正体；横向组合图形高 ≈1.2H、间距 0.55H；纵向组合图形宽 ≈字标宽 80%，定位语 `Your Digital Self.` 为字标字号 40%。**图标与手表首页不加文字。**
- 禁止（X01–X15）：改回对称 A、闭合 O / 画圆环、加 R/N 字母、加星芒或 AI 徽章、加红点、嵌入波形、画雪山/太阳/松树/水纹、镜像或水平翻转倒影、拉伸旋转、玻璃浮雕质感、让山峰随音量跳动、AOD 动画、把文字塞进图标、把圆角/圆形蒙版烘焙进 PNG。

## 6. 文件与生成

- `Shared/UI/AthosMarkGeometry.swift`：线形与实心路径唯一来源（`outlinePath` / `solidPath`）。
- `Shared/UI/AthosMark.swift`：SwiftUI `Shape`，供 `AthosMarkView` 使用。
- `Sources/UI/AthosTheme.swift`：`AthosMarkView(width:color:lineWidth:breathes:glow:)`。
- `Sources/UI/RecordingControlView.swift`、`Sources/UI/DimmedRecordingView.swift`、`Phone/UI/SettingsView.swift`：各场景调用点。
- `tools/make-icon.swift`：编译共享几何后生成预览与资产；`make icon` 输出到本目录并写入：
  - `Phone/Assets.xcassets/AppIcon.appiconset/{AppIcon-1024.png, AppIcon-1024-dark.png, AppIcon-1024-tinted.png, Contents.json}`
  - `Sources/Assets.xcassets/AppIcon.appiconset/{AppIcon-1024.png, Contents.json}`

- `Sources/UI/AthosMarkMotionPolicy.swift`：`AthosMarkView` 与 `watchcheck` 共用的呼吸策略（R02）。
- `Phone/UI/SettingsBrandCard.swift`：设置页品牌卡独立组件，产品设置页与无障碍验证宿主共用（R03-C）。
- `Sources/Debug/AthosMarkMotionProbe.swift`（`#if DEBUG`）：审查探针，按 5s 时间线切换实际 `AthosMarkView` 的呼吸与减少动态效果覆盖环境键（不进入 Release，不触碰真实控制器/账本/麦克风）。

本目录交付物：`mark-outline.svg`、`mark-monochrome.svg`、`mark-solid.svg`、`appicon-phone-1024[-dark|-tinted].png`、`appicon-watch-1024.png`、`appicon-preview-{180,120,80,60,40,32,24}.png`、`appicon-comparison.png`、`watch-mark-sizes.png`、`screenshots/`、`evidence/`（`motion-probe-scan.csv`、8 张代表性探针截图、`mark-motion-probe.mov`、`accessibility-tree.txt`、`axprobe-main.swift`；无障碍宿主含实际 `SettingsBrandCard()` 场景）。

## 7. 验证记录

### 7.1 几何与生成（R01 整改后）

- `Shared/UI/AthosMarkGeometry.swift` 是唯一坐标来源：线形与实心路径各以「设计网格指令」（move / line / quad / cubic / close）保存一次，`CGPath`（SwiftUI / CoreGraphics）与 SVG `d` 字符串（`svgPathData`）由同一批指令生成；`tools/make-icon.swift` 不再包含任何路径坐标。
- R01 整改后重新生成：`mark-outline.svg`、`mark-monochrome.svg`、`mark-solid.svg` 与整改前逐字节一致（`cmp` 无差异）；四张 1024 官方图标与整改前逐字节一致（`cmp` 无差异）。
- 连续两次 `make icon` 后对全部 `appicon-*.png`、`*.svg` 与两端 `AppIcon.appiconset` PNG 做 SHA-256 比对：无差异。

### 7.2 图标颜色（实测）

- PIL 像素抽样（sRGB，整改前测过一次；生成器 `drawIcon` 与色值本轮未改，图标文件逐字节未变）：Light 背景左上 (40,59,120) → 右下 (16,23,47)、山体 (247,249,255)；Dark (21,30,59) → (7,10,19)、山体 (238,242,255)；Tinted (16,16,16) / (255,255,255)，非灰像素 0；Watch (36,54,109) → (13,20,42)、山体 (247,249,255)。

### 7.3 工程与自检

- `make gen` 后 `AthosMarkGeometry.swift` 进入工程（pbxproj 6 处引用）。
- 整改后重建：手表模拟器 Debug、手表 Release 模拟器、手机模拟器 `AthosPhone` 均 `BUILD SUCCEEDED`。
- 自检：`promises` 141 项；`watchcheck` 178 项（新增 8 项标记呼吸/减少动态效果切换用例）；`segmentcheck` 73 项；`enginecheck` 14 项；`gate` 全部通过。`enginecheck` / `segmentcheck` 等属先前未提交的手表/转写改动，本轮只确认未被 Logo 改动破坏。

### 7.4 模拟器截图（实测）

- 42mm / 46mm：`screenshots/idle.png`、`46-idle.png`、`listening.png`、`46-listening.png`、`recording.png`、`46-recording.png`、`interrupted.png`、`46-interrupted.png`、`idle-dimmed.png`、`46-idle-dimmed.png`、`listening-dimmed.png`、`46-listening-dimmed.png`；手机 `screenshots/phone-settings.png`（`-seedDemo -openSettings`）。
- 目检：两条路径在 38pt 与 AOD 40pt 下均可分辨；待机光晕轻微且未填充两路径之间的负空间；手机设置页白色标记位于 44×44pt 渐变底板上。
- 评审板：`appicon-comparison.png`、`watch-mark-sizes.png` 已按 R04 重绘——纯几何样本（A 组）与真实场景样本（B 组）分开标注；设置页样本为真实 44×44pt 圆角 12pt 渐变底板 + 白色 28×16pt 1.8pt 描边；待机样本含 18% 同色、线宽 +5、Gaussian blur 2.5pt 光晕；状态样本使用监听 / 录音 / 中断状态色。

### 7.5 对比度（WCAG 相对亮度，标注计算性质）

| 组合 | 值 | 性质 |
|---|---|---|
| Athos Blue `#8FA3FA` 对黑底 | 8.80:1 | 理论计算 |
| 白色描边对设置页渐变最亮端 `#7087F7`（`0.44, 0.53, 0.97`） | 3.22:1 | 理论计算（最保守端点，达到 3:1 目标） |
| 白色描边对设置页渐变最暗端 `#475CD6`（`0.28, 0.36, 0.84`） | 5.57:1 | 理论计算 |
| 启动态品牌色 55% 对黑底（sRGB 分量混合估算） | 约 3.15:1 | 理论估算，接近阈值，无启动态截图实测 |
| 监听 / 录音 / 中断状态色对黑底 | 11.83 / 13.58 / 14.56:1 | 理论计算 |
| AOD 非活跃标记（品牌色 35% 对黑底） | 约 1.86:1 | 刻意的低亮度状态，按 C10 单独验收，不套用常亮度 3:1 门槛 |

以上均为静态公式计算，未对截图逐像素测量描边覆盖区；设置页 C05 以最亮端 `#7087F7` 的 3.22:1 为结论依据（此前的 10.04:1 误用了图标背景 `#283B78`，已作废）。

### 7.6 减少动态效果（R02 整改后，运行期实测）

- `AthosMarkView` 以 `shouldBreathe = breathes && !reduceMotion` 为生效条件，用 `onChange(of: shouldBreathe)` 同时响应录音开始/停止与「减少动态效果」的运行时变化；不允许呼吸时用 `Transaction(disablesAnimations: true)` 复位到 1.0；允许时从 1.0 重新开始 0.86～1.00、单程 1.6s 的往返。`AthosMarkMotionPolicy`（`Sources/UI/AthosMarkMotionPolicy.swift`）供视图与 `make watchcheck` 共用；系统值来自 `@Environment(\.accessibilityReduceMotion)`，仅 DEBUG 探针通过环境键 `athosReduceMotionOverride` 覆盖（生产不设置，默认 nil）。
- **策略回归**：`make watchcheck` 178 项全过（场景 13 共 8 项，含「保持开启不重复复位」对 `resets` 不变的断言）。
- **实际组件渲染实测**（`Sources/Debug/AthosMarkMotionProbe.swift`，42mm 模拟器，对真实 `AthosMarkView(width: 38, color: AthosTheme.recording, lineWidth: 2.2, breathes:)` 渲染）：
  - 启动 `-uiScenario markMotionProbe`，探针按 5s 一段切换：0–5s 呼吸（breathes=true, reduceMotion=false）→ 5–10s 减少动态效果开启（breathes=true, reduceMotion=true）→ 10–15s 关闭减少动态效果（breathes=true, reduceMotion=false）→ 15–20s 停止录音（breathes=false）。
  - 从启动起以约 0.15–1.2s 间隔连续截屏 71 张（23.7s），测量标记中心区域绿色峰值（满亮度 235）与裁剪 MD5，记录为 `evidence/motion-probe-scan.csv`：
    - 0.76–5.41s：峰值在 201↔235 间往返（201/235 ≈ 0.855，与 0.86 目标一致；裁剪 MD5 随相位变化），周期约 3.2s；
    - 5.55–9.03s 共 4 个采样点（5.55 / 6.70 / 7.86 / 9.03s）：峰值恒为 235、裁剪摘要 `94c6cf0d` 一致，跨度 3.48s 超过一个完整呼吸周期（3.2s）→ 开启减少动态效果后静止在 1.0（5.41s 为 204，为切换前最后一帧）；
    - 10.20s 恢复阶段首个采样值为 234（摘要 `507b5970`），随后恢复正常往返：12.06s 与 15.26s 两次谷值均为 201，12.94s 回到 235 → 关闭减少动态效果后从满亮度附近恢复呼吸；15.56s 已进入停止后的静态段，不作为恢复阶段自然峰值的证据；
    - 15.56–23.71s 共 8 个采样点（15.56 / 16.70 / 17.85 / 19.01 / 20.19 / 21.36 / 22.53 / 23.71s）：峰值恒 235、裁剪摘要恒为 `94c6cf0d` → 停止录音后静态（跨度 8.15s）。
  - 另以 `simctl io recordVideo` 录得 `evidence/mark-motion-probe.mov`（约 17s，前两段切换可见），并保留 8 张代表性截图（`evidence/phase1-*.png`、`phase2-*.png`、`phase3-*.png`、`phase4-*.png`）。
  - 说明：环境值通过组件级环境键覆盖注入；未在真机系统设置里实时切换，也未做真机录屏（仍列为未验证）。

### 7.7 无障碍语义（R03 整改后，运行期元素树实测）

- `AthosMarkView` 根部保持 `.accessibilityHidden(true)`：标记在所有场景都是装饰性图形。
- AOD 非活跃分支：`ZStack { AthosMarkView(...) }.accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText).accessibilityLabel("未录音")`；语义由外层容器承担。
- 手机设置页品牌卡已提取为独立组件 `Phone/UI/SettingsBrandCard.swift`（`SettingsView.brandCard` 直接返回 `SettingsBrandCard()`，视觉参数与提取前逐字一致）；卡内 `AthosMark()` 显式 `.accessibilityHidden(true)`，品牌语义由同卡片 `Athos` 文字承担。
- **运行期无障碍元素树实测**（macOS 宿主 `NSHostingView` 编译实际 `DimmedRecordingContent` / `AthosMarkView` / `AthosMark` 源码，通过 `AXUIElement` 读取自身进程 AX 树，`AXIsProcessTrusted: true`；探针源码 `evidence/axprobe-main.swift`，输出 `evidence/accessibility-tree.txt`）：
  - AOD 非活跃（`phase: .idle`）：`AXGroup → AXStaticText value="未录音"`（仅此一个语义元素，无图形元素）；
  - AOD 活跃（`phase: .recording, seconds: 328`）：`AXGroup → AXStaticText value="正在录音，5 分钟"`（保持既有合并文本语义）；
  - 单独渲染 `AthosMarkView(width: 40, color: .white, lineWidth: 2.2)`：`AXGroup` 无子元素（装饰图形对辅助技术不可见）；
  - 手机设置页品牌卡（实际产品组件 `SettingsBrandCard()`，宿主仅提供 `Theme` 颜色替身）：`AXGroup → AXStaticText value="Athos"`、`AXStaticText value="v2.4.0"`、`AXImage label="Padlock In A Shield"`（既有 `lock.shield` 图标）、`AXStaticText value="录音在手表上采集，文字在这台手机上转写"`、`AXStaticText value="本机处理"`——品牌名 `Athos` 可获取且只出现一次，Logo 没有任何独立图形节点，不存在重复朗读。
  - 说明：这是 SwiftUI 实际渲染树的 macOS 宿主测量，不是 watchOS/iPhone 真机 VoiceOver 朗读；真机朗读仍列为未验证。

## 8. 未验证 / 待补

- A08 五人无提示品牌识别测试：需真人执行，未做。
- 真机显示、真机低亮度 AOD、watchOS 真机 VoiceOver 实际朗读：未做（组件级渲染与 AX 元素树见 §7.6 / §7.7）。
- 在真机系统设置中实时切换「减少动态效果」并用真机录屏：未做（组件级环境值运行期切换见 §7.6）。
- 手表 / 手机主屏上的图标实拍：未做（图标外观以 1024 资产与多尺寸预览核验）。
- 独立字标（横版 / 纵版组合）资产：未交付，按设计稿归入后续品牌物料阶段。
- 新旧页面级并排对照图未生成；`appicon-comparison.png` 只包含新图形（Light / Dark / Tinted / Watch），**不含旧 AO 标记**。旧标记对照以 `docs/screenshots/v2.4.0-watch/` 历史截图与 git 历史为准（历史目录按 E10 保留，不覆盖）。
- 启动态（品牌色 55%）截图未补；iPhone Release 构建、真机签名与正式 Archive 资源编译未在本轮验证。
