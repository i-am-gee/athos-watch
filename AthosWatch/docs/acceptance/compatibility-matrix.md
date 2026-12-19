# 兼容矩阵（版本 0807261219）

> 本轮未修改 `LinkProtocol` / 承诺账本格式 / 队列持久化字段；协议与账本相关结论沿用前版验证（见下表前六行，回归 1374 项全过复核）。本轮新增兼容项见末尾「0807261219 增量兼容」。

> 证据口径：本表严格区分「自动化测试通过」「源码/协议编解码推断」与「未用旧包/真机实测」。

| 组合 | 相关协议/字段 | 设计行为 | 验证方式与证据范围 | 状态 |
|---|---|---|---|---|
| 新手机 × 新手表 | `LinkCommand.create` + `CreateCommitmentPayload` + `targetLedgerID`/`protocolVersion`；快照 `supportedCommandActions` 含 `create`、`commandProtocolVersion = 2`、`ledgerWritable`；`CommandReceipt.resolvedCommitmentID/reasonCode` | 允许从待办创建手动承诺；手表强制校验协议版本与目标账本；来源映射持久去重；只读/写失败回执并允许重试；手机队列先落盘再发送；已发送（`lastSentAt != nil`）命令不可取消、能力/只读变化时保持 `pending` 仅冷却重试不降级；`needsLink` 只吸收成功类回执且补关联前再次校验目标账本；同序号能力快照由独立 `CapabilityCursor` 防回退并持久化 | `make commandcheck`（59 项：协议编解码、账本创建/去重/关联后完成重放/换表/只读/同序号回执门控/`CapabilityRefreshGate` 乱序/账本/退役）；`make outboxcheck`（45 项：真实 `CommandOutbox` + `ActionEditStore`，协议版本发送前校验、回执账本隔离、终态吸收、独立超时重发、只读恢复补发、已发送保持 `pending`/不可取消、`needsLink` 吸收迟到失败回执与换表 `ledgerChanged`、能力游标乱序与冷启动持久恢复、等待标记登记核对）；`xcodebuild` 双 Target 编译成功 | 协议、账本与手机队列（桩 `PhoneLink`）自动化通过；真机 WatchConnectivity 联调未验证 |
| 新手机 × 旧手表（快照缺能力字段） | 旧 `LedgerSnapshot` 无 `supportedCommandActions/commandProtocolVersion/ledgerWritable` | 解码为 `nil`；`CommandOutbox` 不发送 create：从未发送保持 `waiting`（可取消）并提示等待连接/升级，已发送保持 `pending`（不可取消、冷却后重试）；旧动作（drop/complete）不受影响 | `commandcheck` 旧快照/旧命令解码；`outboxcheck` 旧协议版本（`commandProtocolVersion=1`）与能力降级后已发送记录保持 `pending` 且不可取消、恢复后同 `commandID` 补发 | 协议解码与手机能力校验自动化通过；旧版 App 实例未实测 |
| 旧手机 × 新手表 | 新快照新增字段全部可选；`CommandReceipt` 新字段可选；手表对旧动作 `drop/complete` 保持原语义，`confirm` 仅解码不执行 | 旧手机忽略新增字段；新手表不会收到旧手机不存在的 create 命令 | `commandcheck` 旧命令/旧快照解码；`xcodebuild` 编译；旧手机端解码行为未用旧版本二进制运行 | 协议兼容为源码/单测推断，未用旧包实测 |
| 新手机 × 换表/重装（账本实例变化） | `ledger.json` 中 `ledgerID` 变化；创建命令强制携带旧 `targetLedgerID` | 手表校验 `targetLedgerID == ledgerInstanceID`，缺失或不是当前账本均拒绝（`missingTargetLedger` / `expired ledgerChanged`），不写入新账本；手机识别变化后标 `failed` 并提示重新加入（等待/`needsLink` 记录同样终止，不补关联旧账本承诺）；旧实例回执快照不更新当前能力/账本身份；新账本能力游标重置 | `commandcheck` 双账本/重启/目标校验/`CapabilityRefreshGate` 用例；`outboxcheck` 换表后 `needsLink` 不补关联、恢复可写重试转 `failed/ledgerChanged`、同序号旧快照不回退 | 自动化通过（手表账本+门控+手机队列桩）；真机双端换表联调未验证 |
| 新手机 × 旧版 `ledger.json` / 旧转写记录 / 旧 digest | 解码字段均可选；旧格式迁移逻辑保留；`ActionOverrideRecord.deadlineEdited` 为可选新增字段；旧转写 `sourceDigest == nil` | 旧记录可读；旧覆盖层文件缺 `deadlineEdited` 时按「未编辑」处理，截止提示回退模型值；新文件不触碰旧数据；历史无摘要转写可阅读但不可按句裁剪分享（`unverifiedTranscript`，提示重新转写） | 既有 `make watchcheck/segmentcheck/promises/topiccheck` 回归；`actioncheck` 显式清空/未编辑路径；`clipcheck` 未校验来源阻止与部分导出用例；未用完整旧版本数据集实测 | 领域回归通过；旧数据迁移未做完整数据样本验证 |
| 新手机 × 相册权限 | `NSPhotoLibraryAddUsageDescription`；首次保存才申请 `.addOnly` | 拒绝/失败时提示，仍可用系统分享面板保存文件 | 代码审查 + 模拟器空态运行；真机授权弹窗/拒绝路径未测 | 未验证（真机） |

## 1103261218 增量兼容

| 组合 | 相关格式/键 | 设计行为 | 验证方式与证据范围 | 状态 |
|---|---|---|---|---|
| 旧漫画模板（v2）缓存成图 × 新版本（v3） | `ComicCache` `DailyComics/v1/<dayKey>/<fingerprint>.jpg`；指纹显式含 `templateVersion` | 模板版本 2 的指纹与版本 3 不同，旧缓存不会命中，按新规划重建 | `comiccheck` 模板 2/3 指纹不同断言；`DailyComicService` 按当前指纹查找 | 自动化通过 |
| 旧 `link.log`（无毫秒/历史格式）× 新日志页与保留策略 | 日志行 `ISO8601(带/不带小数秒) + 两个空格 + 消息` | 解析兼容带/不带毫秒；无时间戳行不被误删；超 64KB 触发 7 天/2000 条/2MiB 裁剪；展示与写入均脱敏 | `issuecheck` 解析/裁剪/脱敏用例 | 自动化通过 |
| 旧持久设置键 × 新设置页 | `autoSyncCommitments` 等 5 个键名不变 | 仅调整分组与标题（「自动写入提醒事项」），读写同一存储键，不迁移不丢失 | `promises` 设置/版本断言；`SettingsView` 源码 | 回归通过 |
| 旧 DEBUG 启动参数 `-showSettings` / `-openSettings` | 无持久影响 | 初始 Tab 定位录音页并打开设置 sheet | 模拟器 `-showSettings` 截图 `06-settings.png` | 通过 |
| 旧待办/话题/转写数据 × 新话题页/漫画 2.0 | `conversation-topics-v2.json`、`topic-action-overrides-v1.json`、`transcripts.json` 不变 | 只读原格式；漫画基于当前话题/待办重建；切片缓存为新增派生目录 `Library/Caches/TopicClips/v1/`，删除可重建，不影响原数据 | `topiccheck`/`actioncheck`/`comiccheck`/`topicclipcheck` | 回归通过 |
| 旧逐句分享 × 新话题切片分享 | 旧 `AudioShareSheet` 保留；新 `TopicShareSheet` 增加「按句子挑选」入口 | 旧逐句/多选分享继续可用；话题面板独立缓存与临时目录，互不覆盖 | `clipcheck` 36 项 + `mediacheck` 23 项 + 源码 | 自动化/编译通过；真机未测 |

## 协议版本说明

- `LinkCapability.currentProtocolVersion = 2`（新增 create 能力）。手表 `applyCreate` 要求 `protocolVersion == 2` 且 `targetLedgerID == ledgerInstanceID`；缺失返回 `rejected/missingTargetLedger`，版本不符返回 `rejected/protocolUnsupported`。
- 手表声明支持动作：`drop`、`complete`、`create`。
- 手机仅在快照 `supportedCommandActions` 显式包含 `create`、`commandProtocolVersion == 2` 且 `ledgerWritable` 时下发创建命令；命令入队绑定已知账本，未绑定命令只在用户明确重试时绑定；同账本同序号较新快照可刷新能力并触发只读恢复补发（业务游标前置门控，`CapabilityCursor` + `CapabilityRefreshGate` 最终拒绝乱序旧快照并持久化到 `athos.outbox.capabilityState.v2`）；回执须目标账本 = 回执来源账本 = 当前账本才应用，终态 `failed` 不再接受回执；`needsLink` 只吸收 `success/alreadyHandled` 回执并在补关联前再次校验目标账本；已发送命令保持 `pending` 不可取消，从未发送的 `waiting` 可取消；`cancel` 在只读/状态不符/标记不一致时返回 false 并写 `lastError`。
- 拒绝/失效原因码：`ledgerChanged`、`missingTargetLedger`、`protocolUnsupported`、`sourceConflict`、`identityConflict`、`similarExisting`、`invalidPayload`；回执核对恢复使用 `reconciled`。

## 0807261219 增量兼容

| 组合 | 相关格式/键 | 设计行为 | 验证方式与证据范围 | 状态 |
|---|---|---|---|---|
| 旧录音库/转写记录 × 新录音页瀑布流 | `transcripts.json`、`Received/*.m4a` 与 `.json` sidecar 不变 | 只读原格式；按 `startedAt` 重排与按天分组纯展示层；分页状态仅内存 `@State`，不落盘 | 注入 20 条 / 12 天合成录音（sidecar + `transcripts.json`）在模拟器实际加载并截图 `01`/`04`；`feedcheck` 24 项 | 通过（模拟器 + 单测） |
| 旧漫画缓存（JPEG） × 新 `ComicRasterView` | `DailyComics/v1/<dayKey>/<fingerprint>.jpg` 路径与指纹规则不变 | 直接读缓存 JPEG；`ComicImageCache` 仅内存 `NSCache`（6 张/72MB），冷启动后按需异步解码，不写新格式、不删除旧文件 | `comiccheck` 108 项；模拟器 `-showReview` 截图 `10` | 通过 |
| 旧话题/待办数据 × 新话题排序与日期选择器 | `conversation-topics-v2.json`、`topic-action-overrides-v1.json` 不变 | 排序仅在视图层（`TopicTimelineOrder.newestFirst`），不改快照存储；日期选择器写回原有 `due` 字段 | `topiccheck`/`actioncheck` 回归；模拟器截图 `07`/`08`/`09` | 通过 |
| 旧本机加入记录 × 新承诺页图标与弹层 | `CommandOutbox` / `ActionEditStore` 持久化字段不变 | 只把原顶部信息区收敛为右上角图标 + 弹层；继续通过既有投影与 `outbox.actionStore.record(localID:)` 读取来源 | `projectioncheck` 34 / `outboxcheck` 60；模拟器截图 `05`/`06`/`13` | 通过 |
| 旧 DEBUG 启动参数 × 新页面 | 无持久影响 | 既有参数保留，新增 `-scrollFeedToEnd`、`-showLocalSheet`、`-showDatePicker`（仅 DEBUG） | 模拟器截图 `04`/`06`/`09` | 通过 |

| 旧待办覆盖层 × 新增 `dueCleared` | `ActionOverrideRecord.dueCleared` 可选字段 | 旧文件缺该字段解码为 nil，行为与旧版一致（按未显式清除处理）；仅用户明确清除后写 `true`，重新选日期写 nil | `actioncheck` 46 项（清除/重设）；`topiccheck`/`promises` 回归 | 通过 |
| 隔离演示 × 正式数据/真实手表 | 仅 DEBUG `-isolatedDemo` | 构造阶段即切到 `Caches/AthosIsolatedDemo`，不读正式能力游标/正式快照，不激活 PhoneLink，`attemptSend` 仅本机 hold，`PhoneLink.send(command)` 拦截 | 模拟器连续重启 4 次队列保持 waiting（截图 13）；源码/构建；真实手表零发送未在真机验证 | 通过（模拟器）；真机发送未测 |
