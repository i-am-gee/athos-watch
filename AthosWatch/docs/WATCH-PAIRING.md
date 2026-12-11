# 让 Xcode 认出 Apple Watch（watchOS 26.5 / Series 8）

> 记录时间：2026-12-11　环境：Xcode 27.2 (27B52) / macOS Tahoe / iPhone 15 Pro Max (iOS 26.5.2, `luna`) / Apple Watch Series 8 (watchOS 26.5)

## 九、实测结论（2026-12-11 晚）

前面八节的方法论在真机上验证后，有一处判断被推翻，卡点也换了位置。记录下来，免得下次重走。

### 9.1 手表开发者模式可以直接开

**推翻**第二节的推断。那一节写的是「首次配对时手表上的开发者模式菜单不出现，必须先在 Device Hub 发起配对」。

实际是：**在手表上直接打开开发者模式就够了**。打开之后 `devicectl` 立刻认到设备：

```
Luna的Apple Watch   00008301-8880B0CE22D3C02E   Apple Watch Series 8 (Watch6,15)   physical
```

`xcodebuild -showdestinations` 也同步出现：

```
{ platform:watchOS, arch:arm64_32, id:00008301-8880B0CE22D3C02E, name:Luna的Apple Watch }
```

所以手表侧的开关可以主动开，不必等 Mac 发起配对。

### 9.2 第二个卡点是描述文件缺手表 UDID

```
Provisioning profile "iOS Team Provisioning Profile: com.kakaqiang.athos.phone.watchkitapp"
doesn't include the currently selected device "Luna的Apple Watch"
```

本机两个 profile（团队 `CORE MAFIA` / `UAXGUNTFU8`）的 `ProvisionedDevices` 都只有 iPhone 的 `00008130-001211900EF8001C`。

`xcodebuild` 想自动注册设备时还报 `No Accounts` —— 命令行读不到 Xcode 的账号，iPhone 能构建是因为它早已在 profile 里，不需要新建任何东西。免费 Personal Team 只能在 Xcode 里注册设备，开发者网站的设备管理页不对免费账号开放。

### 9.3 第三个卡点（**判断有误，结论见 9.5**）：网络不可达

手表进了设备列表，但隧道建不起来：

```
ERROR: A connection to this device could not be established. (CoreDeviceError 4000)
       Timed out while attempting to establish tunnel using negotiated network parameters.
       (RemotePairingError 1001)
```

`Transport Type` 是 `localNetwork` —— **直连局域网，不经 iPhone 的 USB 中继**。所以 Mac 和手表必须同一个可互通的二层网络。

实测：局域网里查 `_remotepairing._tcp` 只有 Mac 自己的一个实例，**手表的广播到不了 Mac**。临时关掉有线、只留 Wi-Fi 再测，结果一样，排除了多网卡路由冲突。

于是 `prepare` 卡了 10 分钟，`~/Library/Developer/Xcode/watchOS DeviceSupport/` 始终没被创建，设备状态从 `available (paired)` 退回 `connecting`。

### 9.4 待确认与对策

首选确认项：**手表有没有连 Wi-Fi**。Apple Watch 平时只靠蓝牙连 iPhone，Wi-Fi 是独立开关；没连上就在局域网里不存在。

- 手表控制中心看 Wi-Fi 图标是否蓝色；设置 → Wi-Fi 看已连网络名。
- 与 Mac 连同一个网络。
- 密码别用手表小键盘输，用 iPhone 的 Watch App → 通用 → Wi-Fi。

若手表已连 Wi-Fi 仍不通，则是该网络开了客户端隔离或过滤组播（本机 Wi-Fi 网关 `10.0.109.254` 连 ICMP 都不应答，属典型企业网特征）。对策是让 Mac 开「互联网共享」自建热点，手表连热点，见 4.1 选项 2。

### 9.5 三个卡点全部清除（2026-12-11 22:50）

**9.3 的「网络不可达」判断被推翻。** 网络是通的，失联的真正原因是**手表休眠**。整条链路走通，App 已装进手表并成功启动。

判据取 `ddiServices` —— 它正是 9.3 里报 `RemotePairingError 1001` 的那一步：

```
$ xcrun devicectl device info ddiServices --device 00008301-8880B0CE22D3C02E
  • DTDeveloperDiskImageSupport-14.0.0
  • isUsable: true
  • isCryptexDDI: true
  耗时 5.0s
```

`isCryptexDDI: true` 顺带解释了 9.3 里「`watchOS DeviceSupport` 目录始终没被创建」的疑问：Xcode 26 起 DDI 改走 cryptex 挂载，**那个目录本来就不再创建**，它不是失败信号。之前把它当验收标准，属于看错了指标。

同理 `dns-sd -B _remotepairing._tcp` 只看到 Mac 自己的实例，也不能当作「手表不在线」的证据 —— 该实例是 iPhone 经 USB 隧道广播的，手表走 `localNetwork`，本来就不参与这条广播。

**可复用的成功路径**（每一步都在本机实测过）：

| 步骤 | 命令 | 实测结果 |
|---|---|---|
| 1 确认隧道 | `devicectl device info ddiServices -d <watch-udid>` | 5.0 秒返回，`isUsable: true` |
| 2 GUI 注册设备 | Xcode → scheme `AthosWatch` → 目标选表 → ⌘R | 新生成 profile `12f7f72d…`，`ProvisionedDevices` = `["00008301-…22D3C02E","00008130-…0EF8001C"]` |
| 3 装机 | `devicectl device install app -d <watch-udid> <…/Debug-watchos/Athos.app>` | `App installed`，落盘 `Application/0A1259A1-92A8-4521-937E-D6C0FB9E4960/` |
| 4 启动 | `devicectl device process launch -d <watch-udid> com.kakaqiang.athos.phone.watchkitapp` | `Launched application` |
| 5 截屏验收 | `devicectl device capture screenshot -d <watch-udid> --destination out.png` | 396×484，界面正常 |

第 2 步省不掉。免费 Personal Team 的设备注册只对 Xcode GUI 开放，`xcodebuild -allowProvisioningUpdates` 必报 `No Accounts` —— 这与「账号有没有登进 Xcode」无关，是免费团队的路径限制，用开发者网站的 API Key 也绕不过。

`capture screenshot` 的路径参数是 `--destination`，不是位置参数；写成 `capture screenshot -d <udid> /tmp/x.png` 会报 `Unknown option '--device'`，报错信息具有误导性。

**教训**：watchOS 真机连接卡住时，第一动作是唤醒手表，第二才查网络。手表息屏进低功耗后隧道会静默失败，而 1001 / 4000 的错误文案一律写「网络参数协商超时」，看起来完全像网络故障 —— 本次为此绕了两小时并误判为客户端隔离。

## 一、先摆事实

下面每一条都是在本机实测或从 Apple 官方文档直接取得的，不是推测。

| 检查项 | 实测结果 | 说明 |
|---|---|---|
| iPhone 连接方式 | `transportType: wired` | 走 USB，不是无线，线没问题 |
| iPhone 状态 | `connected` / `paired` / 开发者模式已开 | App 已装、已信任、已能启动 |
| 手表与 iPhone | `pairingState: paired` | 配对本身没问题 |
| `devicectl list devices` | 只有 `luna` + 3 台模拟器，**无手表** | Mac 侧从未登记过这块表 |
| `~/Library/Developer/Xcode/watchOS DeviceSupport` | **目录不存在** | Xcode 从未给真手表准备过运行库 |
| `~/Library/Developer/CoreDevice/DeviceFS` | 只有 1 条配对记录（luna） | 没有手表足迹 |
| `xcodebuild -showdestinations` | 只有 `Any watchOS Device` 占位 | 同上 |
| watchOS 版本是否受支持 | **支持** | Xcode 27.2 官方支持表：真机调试 watchOS 10 及以上 |
| 手表 App 描述文件 | `ProvisionedDevices` 只含 iPhone UDID | 手表 UDID 未注册 → 装不上 |

结论：**版本不旧、配对没断、线缆没坏、iPhone 侧全部正常。卡点只有一个——Mac 从未与手表握手。**

## 二、为什么手表上没有「开发者模式」

这不是漏了设置，是顺序反了。Apple 官方文档（Device Hub 章节）原文：

> 对于首次配对的设备，开发者模式设置可能不会显示在设备上，**直到你在设备中心中开始配对**。
> 若要配对 Apple Watch，请**在搭配使用的 iPhone 和 Apple Watch 上都启用开发者模式**。

两句话合起来是一个鸡生蛋：手表要开开发者模式才能被配对，而开发者模式菜单要等配对被发起才出现。**打破它的动作是「主动发起一次配对」，不是「在设备窗口里等」。**

社区实测（Xcode 27.1 + watchOS 27.2、Xcode 27.2 + watchOS 27.2 两例）都指向同一句话：*simply waiting in Device Hub did nothing. Starting the pairing process on the Watch moved it forward.*

另外，Apple Developer Forums **thread 854878** 的症状与本机**一字不差**（Xcode 27 + iPhone 15 Pro Max + watchOS 26.x + 没有 watchOS DeviceSupport 目录 + devicectl 永远看不到表），提问者把常规手段全试过仍无解。**这是 Xcode 27 的普遍回归，不要再怀疑自己的操作。**

## 三、方案 A：从手表侧发起配对（**前提：手表上已有开发者模式**）

⚠️ **2026-12-11 复盘修正：这条路对「从未连过 Mac 的手表」走不通。** 见下一节。

走 USB + iPhone 蓝牙中继，不依赖局域网，所以不受公司 Wi-Fi 客户端隔离影响。

1. Xcode → **Window → Device Hub**（独立入口也可：`/Applications/Xcode.app/Contents/Applications/DeviceHub.app`）
2. 左下 **`+` → Pair Nearby Device → Apple Watch**
3. **配对窗口保持打开，别关**
4. 手表：**设置 → 隐私与安全性**，此时「开发者模式」应已出现 → 打开
5. 手表上选 **「与 <这台 Mac 的名字> 配对」**
6. Mac 上出现六位码 → **在手表上输入**
7. 手表保持解锁，直到准备完成（进度条走完）
8. 验证三件事：
   - `~/Library/Developer/Xcode/watchOS DeviceSupport/` 目录被创建
   - `xcrun devicectl list devices` 多出一行手表
   - 手表 设置 → 隐私与安全性 里「开发者模式」稳定存在

成功后重新构建手表 App，描述文件里的 `ProvisionedDevices` 才会带上手表 UDID。

## 三之二、更正：首次配对必须走局域网

方案 A 执行无效后追加的实测与推理，推翻了上一节的优先级。

**实测证据**

```
dns-sd -B _remotepairing._tcp local.
→ 只有 1 个实例 5DCE78E3-...（出现在 en8 与 utun6，即 iPhone 的 USB 隧道）
```

iPhone 侧 `remotepairingd` 在跑（PID 7137），iPhone 的 `Developer Mode Status: Enabled (1)`，`Transport Type: wired`，服务连接正常。**但广播里没有第二个实例——手表从未被 iPhone 中继出来。**

**推理链**

1. 手表上的「开发者模式」菜单由 Mac 发起配对后才生成（Apple 官方原文）。
2. 手表要发起「与 Mac 配对」，前提是这个菜单已存在。
3. 用户的手表从未连过 Mac → 菜单不存在 → **手表侧发起这条路物理上不可用**。
4. 社区那两个成功案例（cenriqueortiz、gr-solutions）的手表**都曾经配过 Mac**，所以菜单存在，他们的方法不适用于首次配对。
5. Apple 对首次配对的机制是「在设备中心开始配对」→ Device Hub 主动**在局域网上**发现手表 → 手表才长出菜单。
6. `+` 菜单里只有 iPhone/iPad、Apple TV、Vision Pro 而**没有 Apple Watch**，原因就是此刻网络上看不到任何手表——该选项是动态出现的，不是固定项。

**结论**：iPhone 的蓝牙中继是「配过之后」才成立的通道，首次配对必须让 Mac 在局域网上直接看见手表。下一节方案 B 因此不是备选，而是**唯一入口**。

## 四、方案 B：让手表走 Wi-Fi，绕开 iPhone 蓝牙中继（**首次配对的唯一路径**）

1. iPhone → **设置 → 蓝牙** → 关掉（必须在设置里关，控制中心关不掉）
2. 手表 开发者模式 **关→开**（会重启手表）
3. 手表控制中心确认 **Wi-Fi 图标已点亮**，且是手表自己连的 Wi-Fi
4. 手表 设置 → 隐私与安全性 → 开发者模式 → 拉到最底部，应出现 **「正在查找设备」**
5. Device Hub → `+` → Pair Nearby Device → 手表弹出配对码
6. 配对成功后把 iPhone 蓝牙打开

> **⚠️ 本机有一处硬障碍**：Mac 的 Wi-Fi 在 `10.0.108.62`，网关 `10.0.109.254`，同网段还挂着 `10.0.102/103` 多个 VLAN，另有多张虚拟网卡（en3/en4/en5/en7/en8）和 6 个 utun 接口。这是典型的企业级大网段 Wi-Fi，**极可能开启客户端隔离并阻断组播**，手表的 Bonjour 广播到不了 Mac。

### 四之一、制造一个受控局域网（推荐）

既然必须局域网可见，就不能赌公司 Wi-Fi 的客户端隔离。两个选项，按成本从低到高。

**选项 1：换到一台普通家用路由器**（如果有）

1. Mac **拔掉有线**，连该路由器的 Wi-Fi（让它成为唯一在线的接口）
2. 手表 → 设置 → Wi-Fi → 连同一个 SSID
3. 手表控制中心确认 Wi-Fi 图标点亮
4. Device Hub → `+` → 此时应出现 **Pair Nearby Device / Apple Watch**
5. 选中后手表弹出配对码

**选项 2：Mac 自己开热点**（没有可用路由器时）

Mac 现在有线（en7）在上外网，Wi-Fi（en0）闲置，正好拿来做 AP。

1. 系统设置 → 通用 → **共享** → 互联网共享
2. 共享来源选 **AX88179A (en7 有线)**
3. 共享目标勾 **Wi-Fi** → Wi-Fi 选项里设名称与密码
4. 打开共享（Mac 自身继续走有线，不受影响）
5. 手表 → 设置 → Wi-Fi → 连这个热点
6. Device Hub → `+` → **Pair Nearby Device**
7. 手表输入 Mac 上的六位码

自建热点下 Mac 是 AP、手表是 client，同一二层且无客户端隔离，**mDNS 一定通**，这是本机条件下最可控的做法。

> 注意：iOS 个人热点默认对客户端开启隔离，不适合做这条路。

**判定标准**：`+` 菜单出现 Apple Watch 选项，就说明网络这一关过了。

## 四之二、Mac 用有线网络行不行

**行。方案 A 完全不碰网卡。** 而且本机现在就已经是有线优先，配对照样卡住，说明网络不是这次的变量。

实测拓扑（2026-12-11）：

| 项目 | 实测值 |
|---|---|
| 有线网卡 | `en7` = AX88179A（USB 千兆），IP `10.0.103.62`，网关 `10.0.103.254` |
| Wi-Fi | `en0`，IP `10.0.108.62`，网关 `10.0.109.254` |
| 默认路由 | `default → 10.0.103.254 (en7)` 为主，`10.0.109.254 (en0)` 标 `I`（仅 scope 内） |
| 服务优先级 | (1) AX88179A → (2) Thunderbolt Bridge → (3) Wi-Fi → (4) agilenaas03 (L2TP) |
| iPhone 的 USB 隧道 | `en8`，`169.254.43.35`，`status: active`，`100baseTX full-duplex` |

`en8` 存在且 active，就是 **USB 隧道已经通了**的硬证据——这条链路走的是设备通道，不经过任何 IP 网卡。

两条方案的依赖差别：

| | 依赖什么 | 有线影响 |
|---|---|---|
| 方案 A（iPhone 蓝牙中继） | Mac ↔USB(`en8`)↔ iPhone ↔蓝牙↔ Watch | **无影响**。Apple 官方仅对 Series 5 及更早机型要求「Mac 与手表连同一 Bonjour Wi-Fi」 |
| 方案 B（手表走 Wi-Fi） | Mac 与手表在**同一广播域**且能通 mDNS 组播 | 不要求有线/无线，但要求二层可达、无客户端隔离 |

本机若试方案 B 的具体风险：有线在 `10.0.103.x`、Wi-Fi 在 `10.0.108/109.x`，是两个网段；手表连 Wi-Fi 会落在 `10.0.108/109` 这边，与有线不在同一广播域。多网卡同时 up 时 mDNS 在各接口分别广播，只有单边通就会出现「发现了一半」。另有 6 个 utun 与一个 L2TP 配置（`agilenaas03`），会进一步干扰多播路由。

**处置**：做方案 A 时网络一个字都不用改。若一定要试方案 B，先做减法——拔掉有线或关掉 Wi-Fi，只留一条通往手表所连 Wi-Fi 的路径。

补充一点反直觉的：**有线比无线更稳**。Wi-Fi 侧的风险来自「私有 Wi-Fi 地址」和企业网的客户端隔离，有线两者都没有。

## 五、两条都不行时：抓日志定性

开一个终端窗口跑这条，然后去 Device Hub 点 `Pair Nearby Device`：

```sh
log stream --predicate 'subsystem CONTAINS "remotepairing" OR subsystem CONTAINS "CoreDevice" OR subsystem CONTAINS "DTDeviceKit"' --info --debug
```

看输出分两种结局，处置完全不同：

| 看到什么 | 含义 | 下一步 |
|---|---|---|
| 关于手表的记录**一条都没有** | Mac 根本没收到中继广播 | 查网络（方案 B 的障碍）；试关掉 iCloud 私人中继 |
| 有手表的 UDID，但停在握手/鉴权 | 收到了，被拒 | 删 `~/Library/Developer/CoreDevice/` 重新信任（需重做 iPhone 信任） |

顺手确认两个物理条件：手表**保持解锁**（抬腕输入密码就行，不必摘下来）；手表**电量 > 20%**（低电模式会断蓝牙）。

## 六、兜底：并行装一个 Xcode 26.6

按 Apple 官方支持表，**Xcode 26.6** 带 watchOS 26.5 SDK，真机调试支持 watchOS 8 及以上——与本机手表完全对口。若 27.2 这条链彻底不通，用 26.6 完成手表配对与首次安装，再回 27.2 开发（配对记录写在系统层，跨 Xcode 版本通常可复用；这条未在本机验证）。

代价：约 10 GB 下载 + 30 分钟。

## 七、记录表

| 步骤 | 结果 | 时间 |
|---|---|---|
| 方案 A：Device Hub `+` → Pair Nearby Device | | |
| 手表上出现开发者模式 | | |
| 手表输入六位码 | | |
| `watchOS DeviceSupport` 目录被创建 | | |
| `devicectl` 列出手表 | | |
| Watch App 安装成功 | | |
| 手表 App 启动成功 | | |

## 八、参考来源

- Apple 官方：*在「设备中心」中管理模拟和物理设备*（开发者模式条件显示、Apple Watch 配对须两端均开开发者模式）
- Apple 官方：*SDKs and system requirements*（Xcode 27.2 真机调试支持 watchOS 10+）
- Apple Developer Forums，thread 854878（Xcode 27 手表完全不出现的同症状报告）
- `weblog.cenriqueortiz.com/?p=8629`（从手表发起配对，Xcode 27.1 + watchOS 27.2 验证通过，同时解决反复掉线）
- `gr-solutions.org/.../pairing-your-apple-watch-with-xcode-27-device-hub-r5`（关 iPhone 蓝牙 + 手表走 Wi-Fi，iOS 27.2 + watchOS 27.2 验证通过）
