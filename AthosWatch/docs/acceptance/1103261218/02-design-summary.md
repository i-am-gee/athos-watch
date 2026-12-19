# 02 方案摘要与实际实现差异（1103261218）

## 采用的架构

1. **本地优先承诺（B1）**：不新建第二份本地承诺账本；展示投影完全由既有 `CommandOutbox` 持久命令派生（`LocalCommitmentProjectionBuilder.make(records:officialCommitmentIDs:)`），官方承诺 ID 到达后投影让位；未绑定账本显示「仅本机」；失败归入「需要处理」；同来源多种残留命令防御性去重。
2. **告警与日志（B2）**：活跃问题由业务状态实时推导（`ActiveIssueCoordinator.issues(for:now:)`），历史日志只作诊断；`DiagnosticLogParser` 解析 + 脱敏 + 分级分类；`DiagnosticLogRetention` 保留 7 天 / 2000 条 / 2 MiB；`LinkLog.write` 强制脱敏、超 64KB 自动裁剪，全部尽力而为不阻断业务。
3. **漫画 2.0（B3）**：`DailyComicPlanner` 纯规则优先选重要话题（决策词、行动证据、编辑/手动待办、链接承诺），最多 4 格且不强行补满；`templateVersion = 3`；每格确定性 `ComicVisualPlan`（姿态/景别/构图/配色/道具）；`ComicCanvasView` 重绘角色姿态与表情、左右交替分区、五套配色、背景纹理和动作线。
4. **话题切片与文字稿（B4）**：`Shared/Domain/TopicClip.swift` 定义缓存键（仅覆盖来源身份：句 ID/偏移/时长/revision/sourceDigest/mediaDuration/verified，不含标题摘要）；`TopicClipCache` LRU 淘汰；`TopicClipCoordinator` 单任务串行、严格/部分模式、导出后读取最新录音库复核；`AudioClipExporter` 导出完成前再核对最新来源；文字稿以确定性清理为主（`TopicTranscriptDocument`），原始转写逐字保留，整理稿分节呈现（摘要/主要内容/后续事项/我的补充）。
5. **日期密度（B5）**：两级可视化：连续自然周密度条（固定阈值 0/1–2/3–5/6–9/10–15/≥16 → 0–5 级）+ 月历热力弹层；状态（待整理/失败/过期/空）不伪造数量。
6. **设置集中（B6）**：`SettingsView` 独立 sheet，仅从录音页齿轮进入；移除话题页设置入口；旧 DEBUG 参数兼容转到录音页设置。
7. **版本**：`AppVersion.current = "1103261218"` 与 `project.yml` `MARKETING_VERSION` 一致。

## 与方案的差异 / 收敛说明

- **ASR 层未改模型与识别参数**：文字稿质量提升只做「第二层：话题整理稿」的确定性清理与校验（不动原文、关键事实保护、失败回退原文），未改 Whisper/术语表识别路径；`TranscriptMerge` 沿用既有窗口重叠去重与保守策略。
- **日志隐私收敛方式**：除新增 `LinkLog.write` 写入前强制脱敏（路径、UUID、长 hex、常见真实文件名）外，移除了 `WhisperTranscription` 诊断日志中的识别文本样本（`「%@」` 与解码 token 文本），仅保留计数/时间/概率指标。其余 200+ 处历史日志调用未逐一改写为结构化事件，依赖写入前脱敏兜底（见 08 已知问题）。
- **演示数据限制**：`-seedTopicDemo` 为只读预览（`CommandOutbox.demoMode` 禁止写入、`canEditActions` 为 false），因此「点击加入承诺」「话题语音分享面板」无法在演示数据上截图，需真实录音数据/真机；已用单元测试与真实媒体离屏测试补足。
- **1 格漫画来源**：方案要求任意输入不超过 4 格；实际 1 格场景仅出现在无可用话题的待整理简版（1 句真实原话），单话题至少含开场格；`comicrender` 已覆盖 1/2/3/4 格。
- **“加入承诺”本地反馈**：成功 toast 文案「已加入承诺 · 同步中 / 手表连接后自动同步 / 已加入 · 仅本机」等均不含阻塞动词；队列状态映射与去重由 `projectioncheck` 覆盖。
- **未新增模型辅助断句**：`TopicTranscriptBuilder` 未接 Qwen 输出改写，保持确定性可验证。
