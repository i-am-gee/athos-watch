# 02 方案摘要（0807261219）

| # | 需求 | 实现要点 | 主要文件 |
|---|---|---|---|
| 1 | 复盘卡顿 | ① 新增 `ComicRasterView`：直接显示缓存 JPEG，后台异步解码（`Task.detached` → `UIImage(data:)` → `preparingForDisplay()`），`NSCache` 6 张/72MB，不再每次 body 重建 1080×1440 的矢量 `ComicCanvasView`；② `ReviewView.body` 一次计算 `availableDays` 传入各子视图，避免多处重复计算；③ `actionRow` 不再每次 body 调 `isCurrentResult`（仅 `!isLoading`，点击保存/分享时复核）；④ `DailyComicService` 新增 `plannedDay(for:)`，一次构造输入并规划，`planFingerprint` 与 `load` 复用 `PlannedDay`（缓存命中路径与失效语义不变）；⑤ 可访问文本抽为 `ComicAccessibilityText.make(for:)` 供矢量/位图两种视图共用 | `Phone/UI/ComicRasterView.swift`（新）、`Phone/UI/ReviewView.swift`、`Phone/Services/DailyComicService.swift`、`Phone/UI/ComicCanvasView.swift` |
| 2 | 录音详情折叠+图形按钮 | `AudioDetailSheet` 转写默认 `lineLimit(2)`，超过 2 行才显示「展开全文/收起」；操作区改为 `quickActionBar` 图形按钮（分享/话题/重转/提醒/删除），保留完整 `accessibilityLabel`；「写入中」显示进度；技术信息、暂停提醒说明等保留在下方 | `Phone/UI/AudioLibraryView.swift` |
| 3 | 录音倒序 | `AudioLibrary.items(on:)` 与全局 `items` 均按 `startedAt` 降序（最新到最早） | `Phone/Data/AudioLibrary.swift` |
| 4 | 录音页瀑布流分页 | 新增通用 `DayFeedPaging` / `DayFeedGroups`：按天分组、天与天内均降序、默认 7 天、`nextLimit` 每次 +7、`limitToInclude` 定位补齐到整页；录音页面顶部日期条折叠成一行（日历图标+摘要+选择日期/收起），点击才展开 `MonthCalendar`；`feedFooter` 在未加载完时露出即追加下一页，到底显示「没有更早的录音了 · 已显示全部 N 天」；空数据底部显示「暂无录音数据」；跨 Tab 路由到无录音日显示提示 | `Shared/Domain/FeedPaging.swift`（新）、`Phone/UI/AudioLibraryView.swift` |
| 5 | 承诺页同款分页 | `PromiseHomeView` 重写为按天分组瀑布流（天新→旧，天内时间正序），默认 7 天、下滑追加 7 天、页脚同款；筛选收进右上角 `Menu`（进行中/已完成/全部记忆），切换筛选重置为 7 天；保留全部记忆按月归档与原话入口 | `Phone/UI/PromiseHomeView.swift` |
| 6 | 话题页排序/告警/日期选择 | 新增 `TopicTimelineOrder.newestFirst`（按 `startAt`/`endAt`/`id` 降序，不改快照内部时间线），话题页与 DEBUG 钩子统一使用；顶栏告警图标常显：有未处理问题为黄色三角（`Theme.pending`），无问题为绿色对勾（`Color.green`）；`IssueCenterView` 空态为绿色对勾；编辑页截止时间改为日期框按钮（显示已选日期时间或「选择日期与时间」+ 清除），点击弹出 `DueDatePickerSheet`（wheel 样式 DatePicker，日期+小时分钟，取消/确定，确定即写入并 `hasDue = true`） | `Shared/Domain/TopicTimeline.swift`、`Phone/UI/TopicTimelineView.swift`、`Phone/UI/IssueCenterView.swift`、`Phone/UI/TopicActionEditorSheet.swift` |
| 7 | 承诺页未绑定手表信息折叠为图标 | 顶部仅保留标题、筛选 Menu 与右上角 `applewatch` 图标按钮（本机待同步条数 >0 时用 `Theme.pending` 徽标显示数量）；点击弹出 `LocalCommitmentsSheet`（本机已加入 / 需要处理两区，支持查看来源、重新加入、清理记录）；不存在未绑定手表时不再占用整块横向卡片 | `Phone/UI/PromiseHomeView.swift` |

## 验收用 DEBUG 启动参数（仅 DEBUG）

- 录音页：`-openFirstAudio`、`-openCalendar`、`-scrollFeedToEnd`（本轮新增）
- 承诺页：`-showLocalSheet`（本轮新增）、`-selectPreviousDay`
- 编辑页：`-showDatePicker`（本轮新增，需配合 `-editFirstAction`）
- 话题页：`-expandFirstTopic`、`-openIssues`、`-openMonthCalendar`、`-editFirstAction` 等沿用
