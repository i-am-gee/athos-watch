# 01 需求与完成情况映射（1103261218）

- 版本：`1103261218`（`Shared/Domain/AppVersion.swift` 与 `project.yml` 的 `MARKETING_VERSION` 一致）
- 基线：`a0649cd` / `v0900261218`（其上含上一轮 `1102261218` 未提交工作区改动）
- 日期：2026-12-18

| # | 用户需求 | 实现落点 | 状态 | 证据 |
|---|---|---|---|---|
| 1 | 点击「加入承诺」后不显示「等待连接手表」的阻塞态，直接完成本机加入，手表连接后自动同步 | `CommandOutbox.submitCreate`（本地落盘即成功，失败才提示）；`LocalCommitmentProjection` / `LocalCommitmentProjectionBuilder`；`PromiseHomeView`「本机已加入 / 需要处理」区；`TopicTimelineView.submitJoin` 非阻塞 toast；`ActionEditStore` 同步保护文案；`AppNavigation.openPromises(sourceActionID:)` | 已实现，逻辑回归通过 | `projectioncheck` 30 项、`outboxcheck` 45 项、`commandcheck` 59 项、`actioncheck` 38 项；源码检索无「等待连接手表 / 等待手表确认」阻塞文案；模拟器截图 `01/02/03`（演示数据按设计禁止写入，故一键加入反馈无法在演示数据上截图，见 08 已知问题） |
| 2 | 话题页告警收起为单个图标，展开可查看并可跳转日志页 | `ActiveIssue` / `ActiveIssueList` / `ActiveIssueCoordinator`；`IssueCenterView`；`DiagnosticLogView`；`LinkLog` 保留策略与写入前脱敏；`TopicTimelineView` 顶栏单图标 + `showIssues` / `showLog` | 已实现 | `issuecheck` 42 项；截图 `01`（正常仅单图标）、`07-issue-center`、`08-log` |
| 3 | 漫画更灵动活跃、减少呆板；每天最多 4 格，优先挑选并整合最重要内容 | `DailyComic` 2.0：`ComicPose`（6 姿态）/`ComicShot`（4 景别）/`ComicComposition`/`ComicVisualPlan`；重要性评分与 `selectTopics`；`ComicCanvasView` 五配色、奇偶交替构图、姿态/表情/道具/动作线 | 已实现 | `comiccheck` 90 项；离屏成图 `comic-1-panel`～`comic-4-panels`（真实规划器 + 真实 `ComicPage`）；模拟器截图 `05`、`15-comic-dark` |
| 4 | 语音同步到手机后按话题切片（一个话题一段），可分享话题语音或文字稿，并提高文字稿质量 | `TopicClipRules` / `TopicClipManifest`；`TopicClipCache`（256MiB 预算、32MiB 单文件、SHA-256 校验）；`TopicClipCoordinator`（自动预热、导出前/后来源复核、取消与清理）；`TopicShareSheet`；`TopicTranscriptDocument` / `TopicTranscriptBuilder` / `TranscriptTextQuality`；`TopicTranscriptPreview` | 已实现 | `topicclipcheck` 28 项、`transcriptsharecheck` 47 项（32 组语料 + 10 组长文本）、`mediacheck` 23 项（真实 AVFoundation 合成 440/660/880Hz 导出与频谱验证）；截图 `10`（演示数据无音频的拦截提示）、`11-transcript-preview` |
| 5 | 重新设计话题页日期展示，直观看出哪些天话题较多 | `TopicDayDensity` / `TopicDensityRules`；`TopicStore.density(for:)` / `densities(from:through:)`；`WeekDensityStrip`（连续 7 天、柱高+分级+数量/状态）；`MonthDensitySheet`（月历热力 0–5 级、图例、回到今天） | 已实现 | `densitycheck` 28 项；截图 `01`（周密度条）、`09-month-calendar` |
| 6 | 设置集中到独立设置页并从录音页进入；话题页突出核心特点 | `SettingsView` 重写分组（录音与转写 / 识别优化 / 本机语义模型 / 记忆与承诺 / 提醒事项 / 设备与兼容性 / 数据与诊断 / 关于）；`AudioLibraryView` 顶部齿轮入口；`TopicTimelineView` 移除设置齿轮，首屏突出「话题」标题+副标题、看漫画、密度条、每话题三入口（回听/分享语音/分享文字稿）；`AuthosPhoneApp` / `AppNavigation` 路由兼容旧 `-showSettings` | 已实现 | 截图 `04-audio-library`（刷新+设置双按钮）、`06-settings`、`01`/`02`；`promises` 316 项版本断言通过 |

## 分工与交付流程

- Codex（只读顾问）：输出《Athos v1103261218 产品交付设计与架构方案》（A1–A6 / B1–B6 / C / D / E），并对本轮提交做验收 review（未签署前不得视为通过）。
- WorkBuddy：按方案实现、补测试、构建双端、模拟器验证、归档材料并提交 `consult.sh review`，按意见整改。
