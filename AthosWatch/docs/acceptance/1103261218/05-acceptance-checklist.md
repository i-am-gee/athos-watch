# 05 验收清单核对（对照 Codex 方案 E1–E8）

状态说明：**通过**＝有自动化或截图/构建证据；**部分**＝自动化/逻辑通过但缺模拟器操作或真机人工步骤；**未验证**＝需真机/人工环境未执行。

## E1 本地承诺（P01–P18）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| P01 断开手表点击加入不出现等待/确认弹窗 | 部分 | 源码无阻塞弹窗（`submitJoin` 本地落盘即 toast）；演示模式禁写，未截到点击后的成功态；`projectioncheck` 状态文案断言 |
| P02 本地保存后话题页立即显示“已加入” | 部分 | `actionRow` 读 `outbox.activeRecord` 立即显示状态；`outboxcheck`/`projectioncheck` 通过；未在演示数据截图 |
| P03 承诺页立即显示文字/日期/同步状态 | 通过（逻辑） | `PromiseHomeView.localProjection` + `projectioncheck` 30 项 |
| P04 重复点击 10 次仅一有效命令与一条展示 | 通过 | `projectioncheck` 新增用例；`outboxcheck` 幂等 |
| P05 App 重启后未同步记录仍存在 | 通过（逻辑） | `CommandOutbox` 持久化 + `reconcileOnLoad`；`outboxcheck` |
| P06 同一手表恢复后自动同步，无需再点 | 通过（逻辑） | `CommandOutbox` 自动重试/能力恢复；`outboxcheck`/`commandcheck` |
| P07 未绑定账本不能静默写入首次发现手表 | 通过（逻辑） | `targetLedgerID` 绑定与 `needsBinding` 投影；`outboxcheck` 用例 10 |
| P08 换表后旧命令不能写入新账本 | 通过（逻辑） | `outboxcheck` R3-01 换表用例 |
| P09 手表只读及恢复可写行为 | 通过（逻辑） | `outboxcheck`/`commandcheck` |
| P10 已发送命令不因超时恢复为可取消 | 通过（逻辑） | `outboxcheck` 用例 11/12/13 |
| P11 未发送取消后待办恢复可编辑 | 通过（逻辑） | `outboxcheck` + `ActionEditStore` 保护文案 |
| P12 队列/待办落盘失败不显示成功、不自动补发 | 通过（逻辑） | `outboxcheck` 只读/失败用例 |
| P13 `needsLink` 只补本地关联不重复创建 | 通过（逻辑） | `commandcheck`/`outboxcheck` |
| P14 迟到拒绝回执不覆盖已确认成功 | 通过（逻辑） | `outboxcheck` 用例 5/10 |
| P15 `resolvedCommitmentID` 不同于预分配 ID 不重复展示 | 通过 | `projectioncheck` 新增用例 |
| P16 来源冲突不覆盖正式承诺或丢失本机记录 | 通过（逻辑） | `projectioncheck` 去重/官方接替；`actioncheck` 冲突 |
| P17 未落账投影不提前写 Apple 提醒事项 | 通过（源码） | 提醒事项仅由 `ReminderSync` 依据正式账本/承诺与设置生成，不读投影 |
| P18 本地反馈 P95 ≤300ms | 未验证（真机性能） | 无真机计时样本；本地投影为纯内存/磁盘读，无网络等待 |

## E2 告警和日志（I01–I11）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| I01 正常话题页不展示整块技术状态卡 | 通过（截图） | `01-topic-home.png` |
| I02 多个异常默认只显示一个告警图标 | 通过（截图/逻辑） | 顶栏单图标；`issuecheck` 归一化 |
| I03 展开后数量/分类/时间/严重度准确 | 通过 | `07-issue-center.png`；`issuecheck` 排序与去重 |
| I04 可从问题列表进入日志并返回 | 通过（UI 源码 + 截图） | `IssueCenterView` → `DiagnosticLogView` sheet；`08-log.png` |
| I05 重复告警合并、恢复后自动移出活跃列表 | 通过（逻辑） | `ActiveIssueList.normalize`；`issuecheck` |
| I06 重新整理/重试同步/查看录音/取消加入入口保留 | 通过（源码/逻辑） | `handleIssueAction` + 原操作条保留；`issuecheck` 动作类型断言 |
| I07 日志写入失败不阻断业务 | 通过（源码） | `LinkLog.write`/`pruneIfNeeded` 全部 `try?`，不抛错 |
| I08 超条数/日期/空间预算正确淘汰 | 通过 | `DiagnosticLogRetention`：7 天 / 2000 条 / 2MiB；`issuecheck` 新增用例 |
| I09 清空日志不清业务数据与活跃问题 | 通过（源码） | `LinkLog.clear()` 仅删 `link.log`；活跃问题由业务状态推导 |
| I10 注入敏感文本后日志/文件名/错误中无原文 | 通过（逻辑） | 写入前 `redact`（路径/UUID/长 hex/真实文件名）；`WhisperTranscription` 移除识别文本样本；`issuecheck` 用例 |
| I11 存储只读等严重问题仍能阻止不安全操作并给恢复入口 | 通过（逻辑/源码） | `ActiveIssueCoordinator` critical + `recoverStorage`；`01` 截图存储正常 |

## E3 漫画（C01–C15）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| C01 任意输入不超过 4 格 | 通过 | `comiccheck`；`comicrender` 1–4 格 |
| C02 20 个话题中间高优先话题入选 | 通过 | `comiccheck` 新增用例 |
| C03 相同输入 100 次规划一致 | 通过 | `comiccheck` 确定性断言（同输入重复规划） |
| C04 相同原话/行动不重复占多格 | 通过 | `comiccheck` 新增用例 |
| C05 单话题不强行补满 4 格 | 通过 | `comiccheck` 新增用例；`comic-2-panels.png` |
| C06 无来源不生成漫画 | 通过 | `comiccheck`（无输入返回 nil） |
| C07 部分转写与待整理明确 | 通过 | `comiccheck` 新增部分转写断言；`comic-1-panel.png`「待整理」 |
| C08 所有引用精确映射来源原文 | 通过 | `comiccheck` 引用/来源句 ID 断言 |
| C09 用户编辑即生效、删除不复活 | 通过 | `comiccheck` 编辑/墓碑相关断言 |
| C10 模板版本 2 成图不能作为版本 3 使用 | 通过 | `templateVersion == 3`；指纹含模板版本，`comiccheck` 新增断言 |
| C11 快速切换日期不显示/分享旧日图 | 通过（逻辑） | `ComicRequestPolicy.displayIsCurrent`；`comiccheck` |
| C12 四格 ≥3 姿态、≥3 景别、相邻构图变化 | 通过（成图） | `comic-4-panels.png`：姿态 3 种、景别 3 种、构图 4 种且相邻不同 |
| C13 1/2/3/4 格无文字遮挡/气泡溢出 | 通过（成图人工检查） | 4 张成图检查通过 |
| C14 插画不编造具体人物/地点/真实情绪 | 通过（源码/成图） | 中性矢量角色与抽象道具，无真实人像/品牌 |
| C15 相册保存/权限拒绝/分享 | 未验证（真机） | 复用系统相册/分享能力，未在真机操作 |

## E4 话题切片与语音分享（A01–A18）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| A01 整理完成自动生成切片任务 | 通过（逻辑） | `TopicTimelineView.refreshClipContent` 在状态变化/稳定后延迟预热；`TopicClipCoordinator.prewarm`（≥500MiB 可用） |
| A02 跨三个录音文件最终一个完整 m4a | 通过（真实媒体） | `mediacheck` 跨文件导出；`topicclipcheck` 缓存键覆盖多来源 |
| A03 未选其他话题音频不混入 | 通过（真实媒体） | `mediacheck` 880Hz 泄漏 <5% |
| A04 同来源重叠区间不重复输出 | 通过（真实媒体） | `mediacheck` 重叠合并 1.5s |
| A05 录音 A、B、A 交错仍按真实顺序输出 | 通过（真实媒体） | `mediacheck` 440→880→660Hz |
| A06 相同指纹重复点击只导出一次 | 通过（逻辑） | `TopicClipCoordinator` 单任务/已缓存短路；`topicclipcheck` |
| A07 原件删除/替换/摘要/revision 变化失效 | 通过（逻辑+真实媒体） | `topclipcheck` 缓存键/清单；`mediacheck` 摘要与版本变化拒绝 |
| A08 导出中重转/替换拒绝旧结果提交 | 通过（真实媒体） | `latestSources` 完成前复核 `sourceChanged` |
| A09 预览完成后原件变化，正式分享前拦截 | 通过（真实媒体，导出层） | `revalidate` 拦截；UI 分享面板未真机点击 |
| A10 旧版无来源摘要转写无法直接导出 | 通过（真实媒体） | 计划不可导出 + `freezeSources` 纵深拒绝 `unverifiedTranscript` |
| A11 部分导出需用户明确确认 | 通过（逻辑/源码） | 严格计划默认阻止；`AudioShareSheet` 显式部分模式；演示数据无法截图 |
| A12 取消后不留有效半成品缓存 | 通过（逻辑） | `TopicClipCoordinator.cancel` + `staging` 清理；`topicclipcheck` |
| A13 缓存被系统删除后可按需重建 | 通过（逻辑） | `cachedClip` 缺失/校验失败即 invalidate 重新生成 |
| A14 空间不足不影响原件/业务数据 | 通过（源码） | 低磁盘跳过预热；写失败仅清理 staging，不触碰原件 |
| A15 逐句多选/整段试听/存文件仍可用 | 部分 | 旧逐句 `AudioShareSheet` 保留并编译；话题面板提供「按句子挑选」/试听/存文件；未模拟器手工点击 |
| A16 微信等系统分享目标可接收播放 | 未验证（真机人工） | 走系统 `ShareSheet`，需真机微信 |
| A17 分享临时目录安全清理 | 通过（逻辑） | `ShareFileStore` 独立 job 目录 + 启动清扫；`mediacheck` 失败清理 |
| A18 未确认分享无外部传输 | 通过（源码） | 仅在用户点分享时调用 `ShareSheet`；导出只写本机临时目录 |

## E5 文字稿质量（T01–T12）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| T01 从话题卡进入分享文字稿 | 通过（截图/源码） | `11-transcript-preview.png`；话题三入口「分享文字稿」 |
| T02 整理稿与原始转写分别构建、原始不覆盖 | 通过 | `transcriptsharecheck` |
| T03 整理稿每段有有效来源句 ID | 通过 | `transcriptsharecheck` 32/32 追溯 |
| T04 金额/日期/百分比/单位/否定词不被错改 | 通过 | 32 组语料事实保护 100%；`preservesKeyFacts` 回退 |
| T05 未知说话人不冒充“我”/姓名 | 通过（源码） | 整理稿不输出说话人归属；仅原始句子时间标签 |
| T06 重叠重复可消除、真实强调不误删 | 通过 | `TranscriptMerge` 既有窗口去重 + 用例（`promises`/`transcriptsharecheck`）；重复表达保留 |
| T07 用户补充与原话严格区分 | 通过 | 「后续事项」vs「我的补充」；`transcriptsharecheck` |
| T08 无效模型输出退回确定性结果 | 通过（源码/范围） | 本轮整理稿不接模型输出改写；纯确定性，无需回退路径 |
| T09 低质量新转写不覆盖优质旧版 | 通过（沿用） | `TranscriptDowngradePolicy`；`promises` 316 项 |
| T10 中文/中英混排 txt 分享、复制、存储无乱码 | 部分 | UTF-8 写入且 `transcriptsharecheck` 覆盖混排文本；复制/分享/存文件未真机操作 |
| T11 重转/删除/话题重整后旧稿不能分享 | 通过（逻辑） | `TopicTranscriptPreview` 每次由当前 topic 现算，无持久旧稿；`refreshClipContent` 失效切片 |
| T12 部分转写与估算时间有明确标识 | 通过 | 「（时间估算）」「基于部分转写内容，可能不完整。」`transcriptsharecheck` |

## E6 日期密度（D01–D12）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| D01 0/1/2/3/5/6/9/10/15/16/100 分级准确 | 通过 | `densitycheck` 阈值断言 |
| D02 数量等于有效 `snapshot.topicCount` | 通过 | `TopicStore.density` + `densitycheck` |
| D03 待整理不显示虚假零 | 通过 | 各非 ready 状态 `countText`/`isKnownCount` 断言 |
| D04 今天/选中/空/未来可区分 | 通过（源码/截图） | `WeekDensityStrip` 选中高亮、今天标记；`01`/`09` |
| D05 跨月连续、月份清晰 | 通过（截图/逻辑） | `09-month-calendar.png`；`dayRange`/`centeredDays` 测试 |
| D06 闰年/月末/年末/夏令时 | 通过 | `densitycheck` 闰年/跨年/时区边界 |
| D07 跨午夜按句实际日期归密度 | 通过（沿用） | `TopicStore` 按 wallTime 实际日归属；`topiccheck` 覆盖 |
| D08 选择空日后切 Tab 不自动跳走 | 通过（源码） | `selected` 由 `selectDay` 保持；`AppNavigation` 仅显式路由改日期 |
| D09 复盘/录音/承诺来源跳转正确日期 | 通过（源码/逻辑） | `AppNavigation` 带 `day`；`ReviewView`/`PromiseHomeView` 路由处理；未逐项模拟器点击 |
| D10 320–375pt 小屏可横向滚动无截断 | 未验证 | 未在小屏模拟器截图（当前 iPhone 17e 402pt 宽） |
| D11 大字体与 VoiceOver 识别日期/数量 | 部分 | 密度条/月历提供 `accessibilityLabel`；大字体实际不放大（固定字号，见 08） |
| D12 365 天历史无连续全量扫描/模型启动 | 通过（逻辑） | `densities` 仅读已有快照字典；模型不随日期切换启动 |

## E7 设置与话题首页（S01–S12）

| ID | 结果 | 证据 / 说明 |
|---|---|---|
| S01 话题页不再出现设置齿轮 | 通过（截图） | `01-topic-home.png` |
| S02 录音页保留刷新与设置按钮 | 通过（截图） | `04-audio-library.png` |
| S03 从设置返回后录音页状态保持 | 通过（源码） | `SettingsView` sheet 覆盖，不重建 `AudioLibraryView` |
| S04 原五个持久设置值与行为兼容 | 通过 | `SettingsView` 只改分组/入口，键名不变；`promises` 版本/设置断言通过 |
| S05 模型下载/重试/删除入口可用 | 通过（源码） | `semanticSection` 保留 `localModelActions` |
| S06 提醒事项拒绝/重试/系统设置入口 | 通过（源码，沿用） | `reminderSection` 保留原失败提示与入口；未真机授权操作 |
| S07 关闭自动写入提醒事项不影响手机→手表同步 | 通过（源码） | Toggle 只控 `ReminderSync`，与 `CommandOutbox`/WatchConnectivity 无关 |
| S08 话题首屏能看到核心内容与操作 | 通过（截图） | `01-topic-home.png`：话题、摘要、三入口、待办、密度条 |
| S09 无录音/待转写/模型未安装/整理失败空态 | 部分 | 逻辑/文案保留；仅演示正常态截图，未逐空态注入 |
| S10 旧 `-openSettings`/`-showSettings` 兼容定位录音页设置 | 通过（截图/源码） | `06-settings.png` 由 `-showSettings` 打开 |
| S11 深色/最大辅助字号/减少动态效果可用 | 部分 | 深色截图 `14`/`15` 正常；大字号不放大（固定字号）但无截断（见 08）；减少动态效果未专项验证 |
| S12 清理缓存不删除原件/转写/待办/承诺 | 通过（源码） | 仅 `TopicClipCache.invalidateAll()` + `ShareFileStore.removeAll()`，路径隔离 |

## E8 全量回归与构建门禁

| 要求 | 结果 |
|---|---|
| 既有 11 项 `make` 入口全部运行通过 | 通过（见 06） |
| 新增独立领域入口（projection/issue/density/topicclip/transcriptshare/media/comic 补充） | 通过 |
| 双端 Debug 模拟器构建 | 通过 |
| 总断言数 | 1247（失败 0） |
