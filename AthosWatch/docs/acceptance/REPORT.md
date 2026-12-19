# 验收报告（实现方自测，待 Codex 验收）

- 当前版本：`0807261219`（2026-12-19；历史：`1000261218` → `1100261218` → `1101261218` → `1102261218` → `1103261218` → `0800261219` → 本版）
- 基线：`a0649cd` / `v0900261218`（其上工作区含上一轮 `1103261218` 未提交改动）
- 设备：iPhone 17e 模拟器（iOS 27.2，UDID `D5F1D7B5-4AC7-4C29-87DC-7BAFF79B4A9A`）；真机 `luna` 当前安装 `1103261218`（本轮 `0807261219` 待授权推送）；macOS 主机回归
- 详细材料：`docs/acceptance/0807261219/`（01 需求、02 方案摘要、03 基准、04 文件清单、05 验收清单、06 测试结果、07 设备与截图、08 已知问题）

## 1. 本轮七项需求

| # | 需求 | 交付 | 状态 |
|---|---|---|---|
| 1 | 复盘页切换卡顿优化 | `ComicRasterView`（缓存位图 + 后台解码）+ `ComicImageCache`；`ReviewView` 单次计算 `availableDays`；`actionRow` 不再每次 body 复核；`DailyComicService.plannedDay` 复用规划结果 | 已实现；`comiccheck` 108 项、`comicrender` 通过；截图 10 |
| 2 | 录音项详情默认 2 行折叠；分享等改图形按钮且首屏可见 | `AudioDetailSheet` 2 行折叠 + 展开/收起；`quickActionBar` 5 个图标按钮（分享/话题/重转/提醒/删除） | 已实现；截图 02 |
| 3 | 录音列表最新到最早 | `AudioLibrary.items(on:)` 降序 | 已实现；`feedcheck` 排序断言；截图 01 |
| 4 | 录音页瀑布流 7 天分页、底部提示、日历默认折叠 | `DayFeedPaging`/`DayFeedGroups` + `AudioLibraryView` 重写（折叠日期条、按需展开月历、页脚加载/到底/空态） | 已实现；`feedcheck` 24 项；截图 01/03/04 |
| 5 | 承诺页同款加载与折叠交互 | `PromiseHomeView` 按天瀑布流分页 + 筛选 Menu + 页脚 | 已实现；`feedcheck` + `promises` 316 项；截图 05 |
| 6 | 话题页最新到最早；告警处理完变绿勾、有新报错黄色；编辑日期框用日期时间选择器 | `TopicTimelineOrder.newestFirst`；顶栏常显图标（黄三角/绿勾）；`DueDatePickerSheet`（日期+时间 wheel） | 已实现；截图 07/08/09；`issuecheck` 54 项 |
| 7 | 承诺页未绑定手表信息折叠为右上角图标仅显条数 | 右上角 `applewatch` 图标 + 条数徽标；`LocalCommitmentsSheet` 弹层 | 已实现；截图 05/06 |

### 上一轮（1103261218）整改状态

上一轮六项需求及 Codex 第一轮意见 R01–R14 的源码整改已包含在当前工作区：隔离可写演示环境（`IsolatedDemoAudio`）、话题切片与文字稿分享、 densidad/密度日历、问题中心与日志脱敏、漫画 2.0、设置集中页及 `coordinatorcheck` 等；回归全绿。遗留：隔离演示 `localPendingFailed` 根因未定位（见 `0807261219/08-known-issues.md`）。

## 2. 验证摘要

- 回归：**18 个计项目标共 1386 项断言全部通过，失败 0 项**（另有 `make gate` 数值自检与 `make comicrender` 4 张离屏成图）；明细见 `0807261219/06-test-results.md`、`regression-results.md`。
- 本轮新增 `make feedcheck`（`Tests/feed/main.swift`，24 项）：按天分组/排序、7 天分页、追加、`limitToInclude` 定位补齐、话题倒序。
- 构建：`xcodebuild` `AthosPhone`（Debug iOS 模拟器）`** BUILD SUCCEEDED **`，版本 `0807261219`，已安装到 iPhone 17e 模拟器并截图。
- 截图：`docs/acceptance/screenshots/0807261219/` 共 13 张本轮模拟器截图 + 4 张漫画离屏成图（注入 20 条 / 12 天合成录音验证分页、折叠与详情）。
- 清单：逐项核对见 `0807261219/05-acceptance-checklist.md`。

## 3. 未验证与已知限制

- 真机 `luna` 未安装 `0807261219`；真机/真表人工场景（微信真实接收、相册权限、离线/换表、P95、VoiceOver）未执行；手表真机版本因蓝牙超时未核对。
- 复盘性能为结构优化 + 截图验证，无真机量化采样。
- 绿色对勾、录音空态页脚、承诺页多页追加未单独截图，由源码 + `issuecheck`/`feedcheck` 覆盖。
- 隔离演示 `localPendingFailed` 已按复核 R01/R07 加固（模拟器复测 `waiting`，真机未复验）；日志脱敏为兜底式收敛；文字稿质量仅展示层整理。

## 4. 待办

- 已提交 `consult.sh review` 完成 Codex 第二轮复核，剩余 4 项 P1 已整改（见 §6）。
- 待用户授权后 `git commit`（`v0807261219` 开头）并 `git push origin main`；授权后可推送 `0807261219` 到真机 `luna`。

## 5. Codex 第二轮审查（0807261219 整改）

- 审查结论：需整改（P0×2、P1×5、P2×6、P3×1，编号 R01–R14）。
- 已全部整改并复测（详见 `0807261219/05-acceptance-checklist.md` 末节与 `06-test-results.md` §4）：
  - P0：R01 隔离演示初始化不触碰正式队列（构造阶段切隔离目录、不读正式能力游标、不在 init 核对）；R02 隔离演示不恢复正式快照/不激活真实传输，`attemptSend` 仅本机 hold，`PhoneLink.send(command)` 隔离拦截。模拟器连续重启 4 次隔离队列保持 `waiting`，弹层显示「本机已加入 1」。
  - P1：R03 承诺页补折叠日期条+月历定位（截图 11/12）；R04 日期滚轮内部草稿，取消/下滑不改 due；R05 `dueCleared` 持久化，清除后加入承诺不再解析日期提示；R06 转写展开入口用实际容器宽度保守测量；R07 失败记录重新加入改为事务替换+回滚恢复（`outboxcheck` 54）。
  - P2：R08 位图失败态+重试+内存缓存淘汰；R09 `plannedDay` 修订版本缓存、去掉重复排序；R10 日历显式 `onSelect` 回调与空日提示自动隐藏；R11 两页分组缓存 + `LazyVStack` + 22 天连续分页测试；R12 归档行恢复与路由优先级；R13 问题中心纳入队列 `needsLink` 计数、黄色告警色、查看承诺直达本机弹层。
  - P3：R14 图标点击区 44×44、日历辅助描述、滚轮弹层 `[.medium, .large]` + ScrollView。
- 回归：19 个目标全部 EXIT=0，合计 **1358 项**（`actioncheck` 40、`outboxcheck` 54、`feedcheck` 24）。
- 仍未验证：真机 `luna`/手表、真实微信/相册/离线/换表、真实手表零发送（仅源码拦截）、复盘性能量化 P50/P95、绿色对勾/录音空态/承诺多页追加截图。

## 6. Codex 第二轮复核（0803261219）剩余 4 项 P1 整改（0807261219）

- 复核结论：需整改（剩余 P1×4：R01、R05、R07、R13）。
- 整改：
  - **R01 隔离演示仍读取正式待办数据**：`ActionEditStore` 构造阶段即解析隔离路径（`-isolatedDemo` → `Caches/AthosIsolatedDemo/topic-action-overrides-v1.json`），首次 `load()` 不读正式 `Documents` 覆盖层；`actioncheck` 新增 3 项；模拟器写入正式标记文件后以隔离模式启动，正式文件 mtime/size 未变化。
  - **R05 明确清除的截止时间可能再次恢复**：编辑器初始化恢复 `record.dueCleared`；`ActionEditStore.update` 仅改正文保留原标记、设置日期才清空；`createManual` 支持 `dueCleared` 持久化；`actioncheck` 新增 4 项。
  - **R07 重新加入失败后仍可能自动发送**：`rejoin` 最终回滚失败（含标记终态写盘再失败）时内存强制 `.failed`；`attemptSend` 发送前核对来源 `pendingCommandID == commandID`，不匹配立即终态不发；新增 `testWillFailPersist` 故障注入测试 `outboxcheck` 6 项。
  - **R13 问题中心告警与修复弹层不一致**：新增 `LocalCommitmentProjectionBuilder.pendingLinkRepairs`，弹层独立展示被正式承诺去重隐藏的 `.needsLink` 记录并提供「重试 / 查看来源」；问题中心计数改用 `projectionSnapshots()` 与弹层同源；`projectioncheck` 新增 4 项。
- 回归：18 个计项目标全部 EXIT=0，合计 **1374 项**（较 1358 +16：action +6、outbox +6、projection +4）；`make gate`、`make comicrender` 通过；`AthosPhone` 模拟器构建 `BUILD SUCCEEDED`（`/tmp/build_phone6.log`），模拟器已安装并核对版本 `0804261219`，隔离演示弹层显示「本机已加入 1」、队列保持 `waiting`。
- 仍未验证：真机 `luna`/手表、真实微信/相册/离线/换表、复盘性能量化 P50/P95、绿色对勾/录音空态/承诺多页追加截图（同 §3）。

## 7. Codex 第三轮复核剩余 2 项 P1 整改（0807261219）

- 复核结论：需整改（剩余 P1×2：R07 来源缺失记录绕过发送核对、R13 三处计数口径不一致）。
- 整改：
  - **R07**：`attemptSend` 改为来源缺失或来源 `pendingCommandID != commandID` 一律 `.failed(localPendingFailed)` 不发送；`reconcileOnLoad` 将 `sourceActionID == nil` 的创建记录直接 `.failed(sourceMissing)`。`outboxcheck` 62 项（+2：来源缺失启动核对终止、能力/前台恢复仍不发送）。
  - **R13**：新增 `LocalCommitmentProjectionBuilder.display` / `LocalCommitmentDisplay`（`totalCount`、`linkRepairCount`）；承诺页顶栏徽标、问题中心告警、修复弹层与路由匹配全部共用该口径，含被正式承诺去重隐藏的 `.needsLink` 补回项。`projectioncheck` 38 项（+4：统一口径计数一致、已展示不重复、仅失败/空正文不计入）。
- 回归：18 个计项目标全部 EXIT=0，合计 **1380 项**（较 1374 +6）；`make gate`、`make comicrender` 通过；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone7.log`），模拟器核对版本 `0805261219`，隔离演示队列 `waiting`、弹层「本机已加入 1」。

## 8. Codex 第四、五轮复核 R07 收尾与最终结论（0807261219）

- 第四轮：`attemptSend` 校验失败写盘失败回退（改为内存强制 `.failed`）；`reconcileOnLoad` 替已发送命令补写等待标记（改为来源未登记直接 `.failed(localPendingFailed)`，needsLink 只保留待补写关联不重发）。`outboxcheck` 66 项。
- 第五轮：`reconcileOnLoad` 核对后 `persist()` 失败回退原队列会恢复 pending/needsRetry（改为回退时合并保留已判定 `.failed` 的内存态）。`outboxcheck` 68 项。
- **Codex 最终结论：通过**（静态复核范围：R07 写盘失败回退、内存终态保持与后续不补发逻辑及新增用例；未执行测试）。
- 最终回归：18 个计项目标全部 EXIT=0，合计 **1386 项**；`make gate`、`make comicrender` 通过；`AthosPhone` 构建 `BUILD SUCCEEDED`（`/tmp/build_phone9.log`），模拟器安装 `0807261219`。
