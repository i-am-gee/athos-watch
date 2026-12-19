# 06 测试结果（0807261219）

执行环境：macOS 主机（arm64，Xcode 27.2 / iOS 27.2 SDK），2026-12-19。

## 1. 回归入口与结果（13:xx 最新一次全量执行，全部 EXIT=0）

| 命令 | 内容 | 结果 |
|---|---|---|
| `make promises` | 承诺引擎（时间解析/改期合并/窗口去重/版本断言） | 通过 316 项 |
| `make topiccheck` | 话题时间线/校验/待办证据/快照 | 通过 176 项 |
| `make clipcheck` | 语音裁剪纯逻辑 | 通过 36 项 |
| `make actioncheck` | 待办覆盖层（真实 `ActionEditStore`） | 通过 46 项 |
| `make comiccheck` | 每日漫画（确定性/来源/优先级/模板/指纹/缓存预算） | 通过 108 项 |
| `make outboxcheck` | 真实 `CommandOutbox` + `ActionEditStore` | 通过 68 项 |
| `make commandcheck` | 协议与手表账本 | 通过 59 项 |
| `make projectioncheck` | 本地承诺投影/状态/去重/resolved 让位/待修复列表/统一展示口径 | 通过 38 项 |
| `make issuecheck` | 活跃问题推导/排序/日志解析/保留策略/脱敏 | 通过 54 项 |
| `make densitycheck` | 密度分级/状态/周与月日期范围/时区 | 通过 32 项 |
| `make feedcheck`（本轮新增） | 按天瀑布流分组/排序/7 天分页/追加/定位补齐/话题倒序 | 通过 24 项 |
| `make topicclipcheck` | 切片键/清单一致性/SHA-256/预算淘汰 | 通过 41 项 |
| `make coordinatorcheck` | 语音裁剪协调器 | 通过 21 项 |
| `make transcriptsharecheck` | 整理稿/原始转写/语料/长文本 | 通过 55 项 |
| `make mediacheck`（macOS AVFoundation） | 合成 440/660/880Hz 真实导出 + PCM 频谱判定 + 来源冻结拦截 | 通过 23 项 |
| `make watchcheck` | 手表端纯逻辑 | 通过 202 项 |
| `make segmentcheck` | 录音写入层（真实 AVAudioFile） | 通过 73 项 |
| `make enginecheck` | 录音引擎会话隔离与保存失败注入 | 通过 14 项 |
| `make gate` | 手表门控/功耗/时长格式/切片边界 | 通过（算法数值自检，不计断言） |
| `make comicrender` | 1/2/3/4 格离屏成图 | 通过（4 张 PNG） |

合计：**18 个计项目标共 1386 项断言全部通过，失败 0 项**（另有 `gate` 与 4 张漫画离屏成图）。
命令：`for t in promises topiccheck clipcheck actioncheck comiccheck outboxcheck commandcheck projectioncheck issuecheck densitycheck feedcheck topicclipcheck coordinatorcheck transcriptsharecheck mediacheck comicrender watchcheck segmentcheck enginecheck gate; do make $t; done`

本轮新增 `Tests/feed/main.swift`（24 项）覆盖：
- 按天分组（10 天数据、天新→旧、天内排序）；
- 默认 7 天、limit 0 / 超限裁剪、`hasMore`、`nextLimit`（7→10、7→20、0→3、14→14）；
- `limitToInclude`（第 1 页内→7、第 8 天→14、不存在→nil、minimum 14→14）；
- `TopicTimelineOrder.newestFirst` 排序与空数组。

## 2. 构建

| 目标 | 命令摘要 | 结果 |
|---|---|---|
| iOS 模拟器 `AthosPhone` | `xcodebuild -project AthosWatch.xcodeproj -scheme AthosPhone -configuration Debug -destination 'platform=iOS Simulator,id=D5F1D7B5-4AC7-4C29-87DC-7BAFF79B4A9A' -derivedDataPath build-phone-sim -clonedSourcePackagesDirPath build-phone-v4/SourcePackages -disableAutomaticPackageResolution -skipMacroValidation -skipPackagePluginValidation -IDEPackageSupportDisableManifestSandbox=YES CODE_SIGNING_ALLOWED=NO ENABLE_USER_SCRIPT_SANDBOXING=NO 'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' build` | `** BUILD SUCCEEDED **`（EXIT=0） |
| watchOS 模拟器 `AthosWatch` | 沿用上一轮 `BUILD SUCCEEDED`（本轮未改手表源码） | 通过（历史） |

本轮最新构建日志：`/tmp/build_phone9.log`（`0807261219`）；已 `xcrun simctl install` 到 iPhone 17e 模拟器并核对 Info.plist 版本为 `0807261219`。

## 3. 未自动化 / 未执行

- 真机 `luna` 未安装 `0807261219`；手表真机未能核对版本（蓝牙隧道超时）。
- 复盘页性能无量化耗时采样（仅结构优化 + 截图验证显示正确）；真机滚动手感未测。
- 录音页空态页脚、话题页绿色对勾、承诺页跨多页追加未单独截图（见 `05-acceptance-checklist.md`）。
- 隔离演示 `localPendingFailed`（`-isolatedDemo` 下 `CommandOutbox` 二次启动后变为失败）已按 R01/R07 加固：构造阶段即指向隔离覆盖层、发送前核对来源 `pendingCommandID`、回滚/标记终态写盘失败时内存强制终态；连续重启复测保持 `waiting`。

## 4. 审查整改后的定向回归（review R01–R14）

- `make feedcheck` 24 项：在原有 20 项上新增 22 个有数据日期的连续追加 `7→14→21→22`、21 天仍可追加、22 天到底。
- `make outboxcheck` 54 项：新增来源待办已删除时 `rejoin` 失败且保留原失败记录、待办等待标记不被错误改写（R07）。
- `make actioncheck` 40 项：新增明确清除截止时间写入 `dueCleared`、重新选择日期后清除标记（R05）。
- 模拟器验证：隔离演示连续重启 4 次后隔离队列记录仍为 `waiting`、`pendingCommandID == commandID`，弹层显示「本机已加入 1」（无 `localPendingFailed`，R01）；承诺页折叠日期条展开月历、选 15 日定位并收起、选无承诺日期提示（R03/R10）；录音详情 2 行折叠与图形按钮回归正常（R06）。
- 全量 19 个目标再次执行全部 EXIT=0（计数见上表，合计 1358 项）。

## 5. Codex 第二轮复核（0803261219）剩余 4 项 P1 整改（0807261219）

- **R01 隔离演示仍读取正式待办数据**：`ActionEditStore` 构造阶段用 `resolvedStoreURL(arguments:documents:caches:)` 直接选定 `Caches/AthosIsolatedDemo`，首次 `load()` 不读正式 `Documents/topic-action-overrides-v1.json`；模拟器写入正式标记文件后以 `-isolatedDemo` 启动，正式文件 mtime/size 未变化、隔离目录未回写正式记录。
- **R05 明确清除的截止时间可能再次恢复**：编辑器再次打开时从 `record.dueCleared` 恢复清除标记；`ActionEditStore.update` 仅改正文时保留原标记、设置日期才清空；`createManual` 支持持久化 `dueCleared`。`make actioncheck` 新增 4 项（只改正文保留标记、手动新增清除/带日期）。
- **R07 重新加入失败后仍可能自动发送**：`rejoin` 回滚失败且标记终态写盘再次失败时，内存强制将该命令置为 `.failed`；`attemptSend` 发送前再次核对来源待办 `pendingCommandID == commandID`，不匹配立即终态不发。`make outboxcheck` 新增 8 项（等待标记缺失不自动发送、回滚/标记连续写盘失败不残留 waiting、恢复后不补发、来源缺失记录启动核对终止）。
- **R13 问题中心告警与修复弹层不一致**：新增 `LocalCommitmentProjectionBuilder.pendingLinkRepairs`，弹层独立展示被正式承诺去重隐藏的 `.needsLink` 记录并提供「重试 / 查看来源」；问题中心 `needsLink` 计数改为与弹层同源的 `projectionSnapshots()`。`make projectioncheck` 新增 8 项（隐藏补回、已展示不重复、仅 needsLink、按命令 ID 去重、统一 display 口径计数一致）。
- 回归：19 个目标全部 EXIT=0，合计 **1374 项**（原 1358 + action 6 + outbox 6 + projection 4）；`make gate`、`make comicrender` 通过；`AthosPhone` 模拟器构建 `BUILD SUCCEEDED`。

## 6. Codex 第三轮复核剩余 2 项 P1 整改（0807261219）

- **R07（P1）**：`attemptSend` 对 `sourceActionID == nil` 的记录此前跳过来源核对；现改为来源缺失或 `pendingCommandID != commandID` 一律置 `.failed(localPendingFailed)` 不发送；`reconcileOnLoad` 将 `sourceActionID` 为空的创建记录直接终止为 `.failed(sourceMissing)`。`make outboxcheck` 新增 2 项：来源缺失记录启动核对终止且能力/前台恢复后均不发送（62 项）。
- **R13（P1）**：问题中心、承诺页顶栏徽标、修复弹层三处口径不一致；新增 `LocalCommitmentProjectionBuilder.display` + `LocalCommitmentDisplay`（`totalCount`、`linkRepairCount`），三处共用同一结果：顶栏徽标 = `totalCount`（含补回项）、问题中心告警 = `linkRepairCount`（活动 needsLink + 隐藏补回）、弹层列表 = `active + attention + repairs`；路由匹配也纳入 `repairs`。`make projectioncheck` 新增 4 项（隐藏补回计数一致、已展示不重复、仅失败不计入、空正文不计入）（38 项）。
- 回归（0805261219）：18 个计项目标全部 EXIT=0，合计 **1380 项**（原 1374 + outbox +2 + projection +4）；`make gate`、`make comicrender` 通过；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone7.log`），模拟器安装 `0805261219`，隔离演示弹层队列保持 `waiting`。

## 7. Codex 第四、五轮复核 R07 收尾（0807261219）

- 第四轮复核指出：`attemptSend` 校验失败后 `commit` 写盘失败会回滚内存；`reconcileOnLoad` 会替 pending/needsRetry 补写 `pendingCommandID`。已修复：校验失败写盘失败时内存强制 `.failed`；启动核对对来源未登记本命令的已发送记录直接 `.failed(localPendingFailed)`（不再补写等待标记，needsLink 仅保留待补写关联不重发）。`outboxcheck` +4（66 项）。
- 第五轮复核指出：`reconcileOnLoad` 核对后 `persist()` 失败回退原队列时会把终态命令恢复成 pending/needsRetry。已修复：回退时合并保留 `kept` 中已判定 `.failed` 的内存态；`outboxcheck` +2（68 项）。**Codex 第五轮复核结论：通过**（仅静态复核）。
- 最终回归：18 个计项目标全部 EXIT=0，合计 **1386 项**；`make gate`、`make comicrender` 通过；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone9.log`）。
