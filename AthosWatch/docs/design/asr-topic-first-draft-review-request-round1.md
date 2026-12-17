# Athos ASR 话题时间线 · 第一稿实现审查请求（Round 1）

## 用户确认的目标与本次交付范围

用户已确认 V2 目标态方案（`docs/design/asr-topic-final-design-v2.md`），并要求开始搭建第一稿，明确目标：

1. 录音按**真实聊天话题**分类（不再按 App 端 10 分钟音频文件/停顿硬切展示）；
2. 每一段转写内容准确（本轮把默认本机转写引擎换成 WhisperKit + Whisper large-v3 端侧模型，失败时回退 Apple 端侧识别）；
3. 按话题提炼汇总信息（标题 + 摘要）；
4. **只有待办项的话题才单独罗列待办**（没有待办的话题不显示待办区）；
5. App 端展示完整的话题和时间线，而不是按 10 分钟音频分段；有待办才单列。

## 本轮改动清单（均未提交，仓库另有大量前序未提交改动，请只看以下相关文件）

共享领域层（纯 Swift）：
- 新增 `Shared/Domain/ConversationTimeline.swift`：`MediaTimeSpan` 媒体时间→墙上时间映射、`ConversationTimeline` 双向映射、`AssembledSession`（按 `sessionID` 聚合、`sequence` 排序、旧协议每片独立 `legacy-` 且时间估算）、`ConversationSessionAssembler.assemble / missingSequences`。
- 新增 `Shared/Domain/TopicDigest.swift`：`TranscriptSentence`（稳定 ID = `段ID#句序号`）、`TopicDigestDraft`、`TopicDigestValidator`（所有句子恰好覆盖一次或 ignored；待办必须非空文本且证据句同话题；topic 按最早句排序；指纹 FNV-1a；`isStale`）、`TopicDigestPrompt` 提示词、`parseDraft(from:)`（剥 markdown 代码块/取最外层 `{}`）、`TopicLanguageModel` 协议、`TopicDigestService.organize`、`TopicDigestServiceError`。
- 新增 `Shared/Domain/TopicTimeline.swift`：`TopicDisplayItem`（`showsActionSection = !actionItems.isEmpty`）、`TopicDaySnapshot`、`TopicTimelineLayout.snapshot`（缺句话题跳过、按最早句排序、说话人去重保序、isStale）。
- `Shared/Domain/Utterance.swift`：`Speaker` 改 public。
- `Shared/Transport/LinkProtocol.swift`：`SegmentDescriptor` 新增可选 `sessionID / sequence / wallEndedAt / timelineSpans / timeZoneID / schemaVersion`（旧记录 nil 兼容）。

手机端：
- 新增 `Phone/Services/WhisperTranscription.swift`：WhisperKit 模型（`large-v3-v20240930_626MB`，HuggingFace `argmaxinc/whisperkit-coreml`）下载/缓存（`Application Support/WhisperKit`，防并发重复加载，按 variant 校验缓存目录）、调用 `transcribe(audioPath:audioInputOptions:decodeOptions:)`（incremental 加载、wordTimestamps=true、language=zh、不带 promptTokens）、结果转 `ParagraphGrouper.Sentence`，结果层 `normalizedChinese` 繁→简 + 半角→中文标点规整。
- `Phone/Services/LocalTranscriber.swift`：`transcribe` 归一化后，在「本机转写」模式优先走 WhisperKit（不走系统语音授权），失败/无结果记录日志并回退既有 Apple SpeechAnalyzer/分窗路径；`requestAuthorization()` 延后到 Apple 兜底路径前。
- `Phone/Services/PhoneLink.swift`：转写保存成功后调用 `TopicStore.shared.transcriptionDidChange(for: descriptor.startedAt)`。
- 新增 `Phone/Data/TopicStore.swift`：句子构造（`Item` → `TranscriptSentence`，`speaker: .unknown`）、`conversation-topics-v2.json` 读写（损坏备份 `.corrupt-<ts>` + 只读保护防覆盖）、按天快照、`organize(day:)`（调 `TopicModelProvider.makeDefault` + `TopicDigestService`）、`transcriptionDidChange`（模型可用且缺失/过期时自动整理）、DEBUG `-seedTopicDemo` / `-uiScenario topics` 内存演示 3 个话题（不写盘）。
- 新增 `Phone/Services/FoundationModelsTopicClient.swift`：iOS 26 `FoundationModels` 客户端（`LanguageModelSession(instructions:)` + `session.respond(to:)`）与 `TopicModelProvider` 可用性判断/中文错误文案。
- `Phone/Data/AudioLibrary.swift`：`Item` 新增 `sessionID/sequence/timelineSpans/wallEndedAt` 并在 `reload()` 读取 sidecar；`engineLabel` 新增 `whisperkit-large-v3 → WhisperKit 本机识别`。
- `Phone/Data/AppSettings.swift`、`Phone/UI/SettingsView.swift`：本机转写文案更新为 WhisperKit（620MB 首次下载）。
- 新增 `Phone/UI/TopicTimelineView.swift`：默认首屏话题时间线（按天 chip、话题卡片：时间范围/时长/说话人/标题/摘要、仅 `showsActionSection` 时显示待办区含 deadline、展开原话逐句 + 点击回听定位 `audioOffset`）；整理中/失败重试/过期提示/转写未完成/空态。
- `Phone/App/AthosPhoneApp.swift`：`RootTabView` 改为 4 Tab（话题[默认]/答应了什么/录音/复盘）；`-showAudio`→录音、`-showReview`→复盘、`-showPromises`→答应了什么；新增 DEBUG 专用 `-whisperProbe <文件名>` 自测钩子。
- `project.yml`：加入 `argmaxinc/argmax-oss-swift` from 1.1.1，AthosPhone 依赖 WhisperKit product。
- 新增 `Tests/topics/main.swift` 与 `Makefile` `topiccheck` 目标（49 项）。

文档/证据：
- `docs/HANDOFF.md` 新增 §13；`docs/screenshots/v2-topics-first-draft/` 4 张模拟器截图。

## 已运行验证

- `make topiccheck` 49 项全过；`make promises` 303 项全过；`make watchcheck` 202 项全过；`make enginecheck` 14 项全过；`make segmentcheck` 73 项全过；`make gate` 通过。
- 手机模拟器（iPhone 17e iOS 27.2）带 WhisperKit `xcodebuild` BUILD SUCCEEDED（带 skipPackagePluginValidation 等参数）。
- WhisperKit 模拟器实跑（DEBUG probe）：626MB 模型下载（HF 约 620MB）并加载；8.5s 中文 TTS 输出简体时间戳完整（complete，覆盖 100%）；20s 两段 TTS 输出 2 句、词时间到 19.7s（complete，100%）。已知问题：TTS 里「试点名单」→「是点名单」、「付款周期」→「付款周七」（同音字）；另测 `large-v3_947MB` 时标点全丢且合成一句，已回退 626MB；真实人声未复测。
- 截图已验证：3 个话题（3 条待办）、展开显式原话、第 3 个话题无待办不显示待办区、无话题空态。
- 未验证：Foundation Models 在本机 macOS 报 `unavailable(deviceNotEligible)`、模拟器不可用，`TopicDigestService` 真实 LLM 端到端（含真机 iPhone 可用性）未运行，截图用演示数据；说话人分离未接入（`.unknown`）；新增改动未提交未推送。

## 请你审查（请具体到文件/函数/行，给出阻断/应修/建议分级）

1. 领域层正确性与边界：时间映射（静默缺口、旧协议估算、跨天、缺失 span）、会话聚合/缺片、话题校验（覆盖唯一性、证据句约束、排序、指纹、过期判定）、解析容错（markdown / 前后缀 / 非法输入）；
2. `TopicStore`：句子 ID 稳定性、按天过滤与跨天会话、`transcriptionDidChange` 自动整理竞争/重复触发、落盘失败回滚与损坏文件保护、删除录音后快照/过期行为、演示数据隔离；
3. WhisperKit 集成：模型下载/缓存/换 variant、首次加载并发、时间戳与审计可信度（尤其 `promptTokens` 教训与当前无 prompt 方案）、低置信度/空结果/失败回退、权限延后是否影响既有系统转写模式、Release 构建是否会被 DEBUG 钩子污染、包体积/内存/线程安全；
4. SwiftUI 话题页：状态机穷尽（idle/organizing/failed + snapshot 有无 + stale + unfinished）、回听定位与音频缺失、无障碍、大字号/长文本、Tab 默认切换是否破坏既有截图/参数约定；
5. 是否满足用户第一稿目标，哪些缺口必须此轮补齐、哪些可列为下一轮；文档与证据是否如实。

审查结论请包含：结论（PASS / 需整改 / REJECTED）、阻断/应修/建议清单、每条对应的文件与修复方向。
