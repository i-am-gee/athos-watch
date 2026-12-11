# 真机验证清单 · iPhone 15 Pro Max + Apple Watch Series 8

> 这份清单按**失败概率**排序，不是按功能重要性。越上面的越容易卡，先过前面的，后面才有意义。
> 每项都写了「通过标准」和「不通过说明什么」——没有标准的验收等于没验。

## 0. 前置条件

| 项目 | 要求 | 怎么查 |
|---|---|---|
| iPhone 系统 | iOS 17 或更高 | 设置 → 通用 → 关于本机 |
| 手表系统 | watchOS 10 或更高 | 手表 设置 → 通用 → 关于 |
| 配对关系 | 这块表必须和这台 iPhone 配对 | iPhone 的 Watch App 能看到它 |
| Mac 与 iPhone | 用**数据线**连接（充电线不行） | 接上后 Finder 侧边栏出现设备 |
| 开发者模式 | 两台设备都要开 | 见第 1 步 |
| Apple ID | 免费账号即可，7 天有效期 | Xcode → Settings → Accounts |

`make doctor` 会把上表大部分项自动查一遍，先跑它。

## 1. 装机（五步）

- [ ] **1.1 写入你自己的 Team 与 Bundle ID**

```bash
cd AthosWatch
bash tools/set-team.sh                        # 自动从钥匙串读 10 位 Team ID
# 或手动指定，并换一个属于你的包名：
bash tools/set-team.sh ABCDE12345 com.你的名字.athos
```

> 包名必须改。`com.kakaqiang.athos.phone` 是原作者的，免费账号的 App ID 全局唯一，撞了会报
> "bundle identifier is not available"。手表包名会自动变成 `...phone.watchkitapp`，不要手动改。

- [ ] **1.2 iPhone 开开发者模式**
设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启 → 上滑点「启用」→ 输密码

- [ ] **1.3 手表开开发者模式**（只能在手表上开，iPhone 的 Watch App 里没有这个开关）
手表 设置 → 隐私与安全性 → 滚到底 → 开发者模式 → 打开 → 重启 → 点「开启」→ 点「信任」→ 输密码

> 实测：打开后 `devicectl` 立刻认到设备，不需要先在 Mac 上发起配对。详见 `WATCH-PAIRING.md` 9.1。

- [ ] **1.3b 确认能选到手表 scheme**

```bash
xcodebuild -list -project AthosWatch.xcodeproj   # 要能看到 AthosWatch
```

> Xcode 自动生成的 scheme 藏在 `xcuserdata` 里、不进版本库，`xcodegen generate` 一次就会丢。
> 本仓库已把它写进 `project.yml` 的 `schemes:` 段，落成 `xcshareddata/xcschemes/`。
> 如果 Xcode 里下拉菜单没有 `AthosWatch`，重跑 `xcodegen generate` 并重启 Xcode。

- [ ] **1.4 准备连接状态**
数据线接 iPhone 并解锁；手表戴在手上保持解锁，**放在充电器上**；两台设备连同一个 Wi-Fi。
（手表放充电器不是玄学：watchOS 只在充电时才积极同步 App。）

- [ ] **1.5 装机**

```bash
open AthosWatch.xcodeproj      # scheme 选 AthosPhone，目标选你的 iPhone，⌘R
# 或者纯命令行：
./tools/redeploy.sh --dry-run  # 先看它会做什么
./tools/redeploy.sh            # 正式装
```

- [ ] **1.5b 单独装手表 App**（宿主 App 装完之后）

scheme 切到 `AthosWatch`、目标选**手表本身**，⌘R 一次。

**这一步必须走 GUI，不能用命令行替代。** 免费 Personal Team 注册新设备只对 Xcode 开放，
`xcodebuild -allowProvisioningUpdates` 一律报 `No Accounts`。注册成功的标志是描述文件的
`ProvisionedDevices` 里出现手表 UDID：

```bash
security cms -D -i ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision \
  | plutil -extract ProvisionedDevices json -o - -
# 期望：["00008301-8880B0CE22D3C02E", "00008130-001211900EF8001C"]
```

之后可以完全用命令行复核，不必再开 Xcode：

```bash
W=00008301-8880B0CE22D3C02E
xcrun devicectl device install app -d $W \
  ~/Library/Developer/Xcode/DerivedData/AthosWatch-*/Build/Products/Debug-watchos/Athos.app
xcrun devicectl device process launch -d $W com.kakaqiang.athos.phone.watchkitapp
xcrun devicectl device capture screenshot -d $W --destination /tmp/watch.png
```

- [ ] **1.6 信任开发者证书**
iPhone：设置 → 通用 → VPN 与设备管理 → 你的 Apple ID → 信任
手表：设置 → 通用 → VPN 与设备管理 → 你的 Apple ID → 信任

**通过标准**：iPhone 桌面出现 Athos，手表 App 网格里也出现 Athos（可能延迟 1–2 分钟）。

---

## 2. 验收项

### ① 首启权限

- [ ] iPhone 打开 Athos，允许：麦克风、语音识别、提醒事项（**完全访问**）
- [ ] 手表打开 Athos，允许麦克风

**通过标准**：三个权限都给了，首页顶部没有报错文案。
**不通过**：提醒事项若只给「添加」不给「完全访问」，写入会失败——去设置里改成完全访问。

### ② 连接状态（真机 WCSession）

- [ ] 手表 App 保持在前台，看 iPhone 首页顶部那行字

**通过标准**：显示「手表已连接，音频可以即时传过来」，且连接卡三项全勾。
**不通过**：
- 显示「手表上还没装 Athos」→ 手表 App 没装成功，回 1.5
- 显示「已配对 · 当前未连接」→ 手表 App 退到后台了，这是正常的，把表 App 拉回前台再看

### ③ 录音与门控（真机门控第一次跑真实声音）

- [ ] 手表点中央圆球 → 说「我周五前把报价发给小李」→ 停 3 秒不说话

**通过标准**：
- 说话时圆球变绿、状态「记录中」，静音 2 秒后回到青色「在听」
- 手表「录音」页出现一个新片段，时长 3–6 秒，大小几十 KB
- 说的时候把表摘下来对着安静处，不应产生新片段（门控在拦噪声）

**不通过**：一直「在听」不变绿 → 阈值太高，用 `-sensitivity 8` 启动参数调低（见 README）

### ④ 蓝牙传输与落地即删

- [ ] 手表录完，等几秒，看 iPhone 录音页

**通过标准**：
- iPhone 录音页出现同一段（当天列表第一条）
- 手表「录音」页里那一段**消失了**（手机回执后自动删除）
- 手机上能看到转写文本

**不通过**：手机收到了但手表没删 → 落地回执没送到，`make pull-phone` 看 `link.log` 里有没有「落地回执」

### ⑤ 转写（模拟器上没验成的那一项）

- [ ] 录 3–5 句自然中文，语句之间自然停顿

**通过标准**：
- 状态从「待转写」变「已转写」
- 文本与口述基本一致（专有名词允许错）
- 详情页全文可读、可复制

**怎么看引擎**：`make pull-phone`，`link.log` 里搜 `转写完成`，方括号里是 `on-device` 说明走的本机识别。
出现 `server` 说明系统没提供本机识别（会联网），需要留意隐私边界。

**不通过**：状态是「转写失败」→ 详情页点「重新转写」；仍失败看失败原因（多半是权限或语言资产）。

### ⑥ 承诺闭环 + 提醒事项

- [ ] 说完那句承诺后，看手表「答应了什么」
- [ ] 看 iPhone 首页「待你确认」
- [ ] 点「确认」

**通过标准**：
- 手表出现「等你点头」条目，截止时间显示「周五前」（不是「周五 23:59」）
- iPhone 首页出现同一条，展开能看到原话
- 点确认后，系统「提醒事项」里出现一条，标题带日期、正文是原文
- 行内出现「已写入提醒事项」徽章

**不通过**：解析出的时间不对 → 这是规则引擎的边界，记下来喂给 `make promises` 的用例

### ⑦ 后台录音（第二个模拟器验不了的项）

**代码侧已就位**：`RecordingRuntime` 申请 `WKExtendedRuntimeSession`，
`project.yml` 里加了 `WKBackgroundModes: [physical-therapy]`。

#### 7.1 两个必须知道的硬约束（2026-12-12 实测 + 官方文档）

1. **少了 plist 键，`start()` 当场被拒**。原文报：
   `This application does not have an appropriate Info plist key or entitlement to start a session.`
   补上 `WKBackgroundModes` 后，错误**变成**下一句，说明键已被接受 —— 这是判断
   「键配对没配对」最省事的判据，比翻文档快。
2. **会话必须在 App `active` 且尚未 `resignActive` 时启动**。否则报：
   `The app must be active and before applicationWillResignActive to start or schedule a WKExtendedRuntimeSession.`
   用 `devicectl` 无界面拉起时这条必中（App 起来了，但屏幕没亮、状态不是 active）。
   代码里已改成「排队等下一次 `applicationDidBecomeActive` 补启动」，所以这一条
   不再是缺陷，只是**远程验证做不了**：要验后台录音，必须有人真的在手表上点一下。

#### 7.2 选哪种会话（官方行为表，直接抄自 `Using extended runtime sessions`）

| 类型 | 运行位置 | 可预约 | 时长上限 |
|---|---|---|---|
| self care | **前台**（屏幕可灭） | 否 | **10 分钟** |
| mindfulness | 前台 | 否 | 1 小时 |
| physical therapy | **后台**（用户离开 App 也继续） | 否 | **1 小时** |
| smart alarm | 后台 | 是 | 30 分钟 |

选 `physical-therapy` 的理由：只有它同时满足「手腕放下继续录」和「超过 10 分钟」。
`self-care` 虽然更贴合「前台 + 息屏」的直觉，但 10 分钟上限正好卡在切片长度上，
第 11 分钟必然断流。

**代价（必须说清）**：后台会话意味着 App 不再是最前台 App，抬手看到的是**表盘**，
不是我们的点。所以「表盘上留一个 logo 点」在后台会话下**做不到** —— 表盘上能画东西
的唯一合法途径是 complication（要另开 Widget Extension target）。App 内的极简点
只在 App 自己前台/息屏时可见。

#### 7.3 验收步骤

- [ ] 手表上打开 Athos → 点中央圆球开始 → **放下手腕**让表息屏
- [ ] 中间零星说几句话，撑满 5 分钟（要验 10 分钟切片就撑 11 分钟）
- [ ] 抬手停止

```bash
make export     # 导出录音 + athos-heartbeat.log
```

**通过标准**：
- `athos-heartbeat.log` 里约有 **9–10 行** `frames=...`（每 30 秒一行）
- 最后一行 `frames` 接近 `5 × 60 × 16000 = 4,800,000`
- 首尾时间戳跨满 5 分钟
- `link.log` 有 `后台会话：已运行 到期=…`，且**没有** `后台会话：失效`

**不通过**：行数明显偏少或中途断掉 → **断在第几行就说明第几分钟被挂起了**，
记下这个时刻；同时看 `link.log` 有没有 `后台会话：失效 reason=…`，
reason 会把「系统到期」和「资源超限被杀」区分开。

### ⑧ 中断与恢复

- [ ] 录音中给自己打个电话

**通过标准**：手表弹提示「录音被来电…已保留中断前的内容」，挂断后能继续录。

---

## 3. 最可能卡住的五个点

| 症状 | 原因 | 处置 |
|---|---|---|
| `Unable to install … developer mode disabled` | 设备没开开发者模式 | 回 1.2 / 1.3，开完要重启 |
| `bundle identifier is not available` | 包名被别人注册过 | `bash tools/set-team.sh <TEAM> com.你的名字.athos` |
| 「Preparing watch for development…」卡很久 | 手表没在充电 / 没解锁 | 放充电器，保持解锁，别中断 |
| 手机上「手表上还没装 Athos」 | 手表 App 没同步过去 | 手表放充电器靠近 iPhone 等 2 分钟；仍没有就用 Xcode 的 `AthosWatch` scheme 单独 ⌘R |
| 手表 App 一打开就闪退 | 证书过期（超过 7 天） | `./tools/redeploy.sh` 重签重装 |

## 4. 7 天后

免费账号证书 7 天过期，App 会打不开（图标还在，点开闪退）。重装：

```bash
./tools/redeploy.sh
```

手表 App 随宿主 App 一起更新；如果手表上没跟着更新，回 Xcode 把 scheme 切到 `AthosWatch`、
目标选这只表，⌘R 一次。

---

## 5. 记录表

| 项 | 结果 | 备注 |
|---|---|---|
| ① 首启权限 | 部分通过 | 手表 App 首屏正常渲染，顶部无报错文案（`/tmp/watch-athos.png`，22:51）。麦克风授权弹窗未观察到——`devicectl` 启动不产生用户交互。iPhone 侧三项权限未逐一核对 |
| ② 连接状态 | 通道已通，稳定态待测 | 手表侧 `link.log`：`激活完成 state=2`，`可达性变化 reachable=true` 出现 3 次，每次维持 5–6 秒。手机侧 22:52:48 记录 `手表状态变化 paired=true watchApp=true`（装机后才为真）。手机截图仍显示「已配对 · 当前未连接」——见下方说明 |
| ③ 录音与门控 | 待测 | 需真人抬腕点按，命令行无法注入触摸 |
| ④ 传输与删除 | 待测 | 依赖 ③ |
| ⑤ 转写（引擎） | 待测 | 依赖 ③④ |
| ⑥ 承诺闭环 | 待测 | 依赖 ③⑤ |
| ⑦ 后台心跳行数 | 待测 | |
| ⑧ 中断恢复 | 待测 | |

**② 的说明（重要，不是缺陷）**：`devicectl device process launch` 能把 App 进程拉起来（截图能看到界面），但它不带 UI 会话——手表屏幕没有真正点亮，watchOS 在约 6 秒后把 App 判为后台，`isReachable` 随之变 `false`。手机端那句「App 不在前台」是如实反映，符合 `LinkStatusCard` 的设计意图（这一档刻意不写成「连接失败」，避免用户去重配对）。

**所以 ②③…⑧ 的验证必须靠人**：抬腕点亮、App 停在前台，此时手机那行才会变「已连接」。命令行只能验证到「装得上、启得起、会话能激活」这三层。
