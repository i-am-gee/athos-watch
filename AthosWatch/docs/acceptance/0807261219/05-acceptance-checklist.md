# 05 验收清单（0807261219）

| 编号 | 验收点 | 实现位置 | 证据 | 状态 |
|---|---|---|---|---|
| A1 | 切换到复盘页不再因每次 body 重建矢量漫画而卡顿 | `ComicRasterView`（缓存 JPEG + 后台解码）、`ReviewView` 单次 `availableDays`、`DailyComicService.plannedDay` | 源码；`make comicrender`；模拟器 `-showReview` 截图 `10-review-cached-comic.png`；首次生成仍有异步占位 ProgressView | 已验证（源码+模拟器；真机手感受限未测） |
| A2 | 复盘页缓存命中/失效语义不变 | `DailyComicService.load/produce` 仅复用规划结果，指纹、模板版本、缓存目录未改 | `make comiccheck` 108 项 | 通过 |
| B1 | 录音详情默认只显示前 2 行转写，其余折叠 | `AudioDetailSheet.transcriptBlock`：`lineLimit(transcriptExpanded ? nil : 2)` + `transcriptNeedsExpansion` | 截图 `02-audio-detail-collapsed-actions.png`（长文本显示前 2 行 + 「展开全文」，短文本不显示按钮） | 通过 |
| B2 | 分享等功能为图形按钮，不占空间且第一屏可见 | `quickActionBar`：分享/话题/重转/提醒/删除 5 个图标按钮 | 截图 `02-audio-detail-collapsed-actions.png` | 通过 |
| C1 | 录音列表按时间从最新到最早 | `AudioLibrary.items` 与 `items(on:)` 降序 | 截图 `01-audio-feed-7days.png`（08:32 → 08:10 → 昨日 19:40 …）；`make feedcheck` 排序断言 | 通过 |
| D1 | 录音页默认加载 7 天，下滑每次再加载 7 天更早日期 | `DayFeedPaging`（`defaultPageSize = 7`）+ `feedFooter.onAppear` 调 `nextLimit` | `make feedcheck` 24 项；截图 `01`（首屏 7 天内日期）、`04-audio-feed-end-paging.png`（12 天数据经追加全部显示到 12/7） | 通过 |
| D2 | 录音页无数据时底部提示 | `feedSection` 空态卡片 + 「暂无录音数据」 | 源码；`feedcheck` 空分组用例；本轮未单独截空态（模拟器注入了 20 条合成录音） | 源码已验证，截图未覆盖 |
| D3 | 顶部日历默认折叠，需要时展开；日期展示占空间缩小 | `dateHeader` 单行胶囊（图标+摘要+选择日期/收起），`showCalendar` 才渲染 `MonthCalendar` | 截图 `01`（折叠）、`03-audio-calendar-expanded.png`（展开带日期圆点） | 通过 |
| E1 | 承诺页采用相同加载与折叠交互 | `PromiseHomeView` 按天分组 + 7 天分页 + 页脚 + 筛选 Menu + 折叠日期条/月历 | 截图 `05`、`11-promise-calendar-expanded.png`、`12-promise-pick-day15.png`；`make feedcheck` 24 项；`make promises` 316 项 | 通过（12 天以上演示承诺数据未在模拟器造数，分页由单测覆盖） |
| F1 | 话题页按时间从最新到最早 | `TopicTimelineOrder.newestFirst` 用于 ForEach 与 DEBUG 钩子 | 截图 `07-topics-newest-first-yellow-issue.png`（19:05 话题在 14:20 之前）；`make feedcheck` 排序断言 | 通过 |
| F2 | 报错处理完图标变绿色对勾；有新报错提示黄色 | 顶栏图标常显：`hasIssues` → `exclamationmark.triangle.fill` + `Theme.pending`；无问题 → `checkmark.circle.fill` + `Color.green`；`IssueCenterView` 空态绿色对勾 | 截图 `07`（黄色三角）；绿色对勾由源码 + `make issuecheck` 54 项（活跃问题为空）覆盖，截图未覆盖 | 黄色已截图；绿色源码+单测 |
| F3 | 编辑状态日期框调用日期与时间选择器 | 日期框按钮 → `DueDatePickerSheet`（`DatePicker` date+hourAndMinute，wheel，取消/确定） | 截图 `08-topic-edit-date-box.png`、`09-topic-edit-date-picker.png` | 通过 |
| G1 | 承诺页顶部未绑定手表信息折叠为右上角图标，仅展示条数 | `topBar` 右侧 `applewatch` 图标胶囊 + 条数徽标；`LocalCommitmentsSheet` 承载详情与操作 | 截图 `05`（右上角图标 + 徽标 1）、`06-promises-local-sheet.png`（弹层：需要处理 1，查看来源/重新加入/清理记录） | 通过 |

## 未验证 / 限制

- 真机 `luna` 当前安装 `1103261218`，本轮 `0807261219` 尚未推送（待授权）；手表真机版本未能核对（蓝牙隧道超时）。
- 绿色对勾状态、录音空态页脚、承诺页多页追加的模拟器截图未覆盖，分别由源码审查 + `issuecheck` / `feedcheck` 覆盖。
- 模拟器数据为注入的合成录音（20 条 / 12 天）与 `-seedTopicDemo -seedDemo -isolatedDemo` 演示数据，无真实录音内容。
- 隔离演示 `localPendingFailed` 已按复核 R01/R07 加固（见 `08-known-issues.md`），真机未复验。

## 审查（Codex 第二轮）整改核对

| 编号 | 发现 | 整改 | 验证 |
|---|---|---|---|
| R01 | 隔离演示初始化顺序可能核对/污染正式队列 | `CommandOutbox.init` 在构造阶段识别 `-isolatedDemo`：直接切隔离目录、不读正式能力游标、不在 init 核对；由 `activateIsolatedDemo` 在两边切换后统一核对 | 模拟器连续重启 4 次队列状态保持 waiting（截图 13）；源码 |
| R02 | 隔离演示仍可能向真实手表发送 create | `PromiseStore` 隔离模式按演示处理（不恢复正式快照/不激活 PhoneLink）；`CommandOutbox.attemptSend` 隔离时仅本机 hold；`PhoneLink.send(command)` DEBUG 隔离拦截 | 模拟器隔离队列 `note=已加入 · 仅本机（隔离演示）` 且无发送；源码/构建 |
| R03 | 承诺页缺少需求 5 要求的折叠日历 | `PromiseHomeView` 增加折叠日期条 + 按需展开 `MonthCalendar` + 选日定位/空日提示 | 截图 11/12 |
| R04 | 日期选择器取消仍改写 due | `DueDatePickerSheet` 使用内部 `draft`，仅「确定」写回；取消/下滑丢弃 | 源码；截图 09 正常 |
| R05 | 清除截止时间后加入承诺会重新解析日期提示 | `ActionOverrideRecord` 新增可选 `dueCleared`；编辑器清除时持久化；`submitJoin` 对 `dueCleared == true` 不再回填 | `actioncheck` 46 项 |
| R06 | 转写展开入口依赖屏幕宽度估算 | 用 `GeometryReader` 取实际文本容器宽度并保守测量；`transcriptExpanded` 时始终可收起 | 截图 02；源码 |
| R07 | 失败记录重新加入失败会丢失原记录 | `rejoin` 先校验来源存在/未删除；新命令与移除旧记录同一事务；`setPending` 失败回滚恢复旧记录；`submitCreate` 同样事务替换 | `outboxcheck` 60 项 |
| R08 | 复盘位图解码失败持续 loading / 强制重生成旧内存缓存 | `ComicRasterView` 增加失败态与重试；服务写新图后淘汰内存缓存；`reloadToken` 驱动同路径重新解码 | 源码/构建 |
| R09 | 主线程仍重复规划 | `DailyComicService` 按（话题修订/待办修订）缓存 `plannedDay`；`ReviewView.availableDays` 去掉重复排序 | 源码；`comiccheck` 108 |
| R10 | 重复选同一天不触发定位；空日提示残留 | `MonthCalendar.onSelect` 直接回调 `focusDay`；提示按最新分组自动隐藏；`focusDay` 改用 `limitToInclude` | 源码；截图 11/12 |
| R11 | 分页仍每次 body 全量分组排序 | 录音页与承诺页缓存 `DayFeedGroups`（录音条目/筛选+账本+记忆时段变化才重建），天内列表改 `LazyVStack`；`feedcheck` 补 22 天连续追加 | `feedcheck` 24；源码 |
| R12 | 归档行未使用；指定日期路由被静默消费 | 全部记忆下历史状态改用 `MemoryArchiveRow` 并补状态下徽标；`handleNavigation` 承诺 ID 优先、找不到明确提示；日期回落全部记忆仍无则提示 | 源码 |
| R13 | 正式承诺到达后问题中心可能误显绿色；图标偏橙；查看承诺不带弹层 | `attentionCommitments` 取队列 `needsLink` 计数与投影较大值；新增 `Theme.warningYellow` 用于告警三角；`Route.opensLocalCommitments` 使「查看承诺」直接打开本机弹层 | 源码/构建 |
| R14 | 点击区偏小、日历无辅助描述、滚轮弹层仅 medium | 两个图标按钮点击区 44×44；日历日格补完整年月日/有无录音/今天/已选中辅助描述与选中 trait；`DueDatePickerSheet` 改为 ScrollView + `[.medium, .large]` | 源码 |

## 第二轮复核剩余 4 项 P1 整改核对（0807261219）

| 编号 | 问题 | 整改 | 验证 |
|---|---|---|---|
| R01 | 隔离演示构造时先读正式待办覆盖层再切换 | `ActionEditStore.init` 用 `resolvedStoreURL(arguments:documents:caches:)` 构造阶段直选 `Caches/AthosIsolatedDemo`，首次 `load()` 不触碰 Documents | `actioncheck` 3 项（路径解析/隔离构造不加载正式记录）；模拟器写入正式标记文件后 `-isolatedDemo` 启动，正式文件 mtime/size 不变、隔离弹层仍显示「本机已加入 1」 |
| R05 | 重新打开编辑器丢失 `dueCleared`，再次保存/新建后清除可能恢复日期 | 编辑器初始化恢复 `record.dueCleared`；`update` 仅改正文保留原标记、设置日期清空；`createManual` 持久化 `dueCleared` | `actioncheck` 新增 4 项（只改正文保留、手动新增清除/带日期等）；既有清除/重设测试通过 |
| R07 | `rejoin` 回滚与标记终态连续写盘失败时新命令以 `waiting` 留内存，后续可能自动发送 | 最终回滚失败时内存强制 `.failed`；`attemptSend` 发送前核对来源 `pendingCommandID == commandID`，不匹配立即终态不发 | `outboxcheck` 新增 6 项：等待标记缺失能力恢复不发送、回滚+标记连续写盘失败内存无 waiting/pending、恢复后不补发 |
| R13 | 问题中心统计 `.needsLink`，但弹层被正式承诺去重过滤可能显示空态 | 新增 `pendingLinkRepairs` 独立补回被隐藏的 `.needsLink`；弹层提供「重试/查看来源」；告警计数改用 `projectionSnapshots()` 与弹层同源 | `projectioncheck` 新增 4 项（隐藏补回/已展示不重复/仅 needsLink/命令 ID 去重）；`issuecheck` 54 项通过 |

回归合计：**18 个计项目标共 1380 项全部通过**（较上版 1358 增加 action +6、outbox +8、projection +8）；`make gate`、`make comicrender` 通过；`AthosPhone` 模拟器构建 `BUILD SUCCEEDED`；模拟器隔离演示复核保持 `waiting`。

## 第三轮复核剩余 2 项 P1 整改核对（0807261219）

| 编号 | 问题 | 整改 | 验证 |
|---|---|---|---|
| R07 | `sourceActionID == nil` 的记录跳过等待标记核对，启动核对也保留记录 | `attemptSend` 来源缺失/不匹配一律 `.failed(localPendingFailed)` 不发送；`reconcileOnLoad` 对 `sourceActionID == nil` 直接 `.failed(sourceMissing)` | `outboxcheck` 新增 2 项（62 项）：来源缺失记录启动核对终止、能力/前台恢复均不发送 |
| R13 | 问题中心、顶栏徽标、弹层三处计数口径不一致 | 新增 `LocalCommitmentProjectionBuilder.display` / `LocalCommitmentDisplay`（`totalCount`/`linkRepairCount`）；顶栏徽标、问题中心告警、弹层与路由匹配共用同一结果，含隐藏 `.needsLink` 补回项 | `projectioncheck` 新增 4 项（38 项）：隐藏补回计数一致、已展示不重复、仅失败/空正文不计入 |

回归（0805261219）：**18 个计项目标共 1380 项全部通过**；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone7.log`）；模拟器版本 `0805261219`；隔离演示队列 `waiting`、弹层「本机已加入 1」。

## 第四、五轮复核 R07 收尾核对（0807261219）

| 轮次 | 问题 | 整改 | 验证 |
|---|---|---|---|
| 第四轮 | 发送前校验失败时 `commit` 写盘失败会回滚可发送态；启动核对替 pending/needsRetry 补写等待标记 | 校验失败写盘失败时内存强制 `.failed`；`reconcileOnLoad` 来源未登记本命令的已发送记录直接 `.failed(localPendingFailed)`，needsLink 仅保留待补写关联不重发 | `outboxcheck` +4（66 项）覆盖写盘失败内存终态、启动核对终止 pending 不补发 |
| 第五轮 | 启动核对写盘失败回退原队列会把终态命令恢复为 pending/needsRetry | 回退时合并保留 `kept` 中已判定 `.failed` 的内存态 | `outboxcheck` +2（68 项）：写盘失败内存保持 failed、后续不补发 |

**Codex 最终复核结论：通过**（静态复核范围：R07 写盘失败回退、内存终态保持与后续不补发逻辑及新增用例；未执行测试）。最终回归：**18 个计项目标共 1386 项全部通过**；`make gate`、`make comicrender` 通过；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone9.log`）。
