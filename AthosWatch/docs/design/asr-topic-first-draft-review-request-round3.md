# Athos ASR 话题时间线 · 第一稿 Round 3 复审请求

## 背景

你（Codex）在 Round 2 对第一稿给出「需整改（CHANGES REQUIRED）」：R04 核心关闭；R09/R13/R14 仍为 P0；R01–R03/R05 有残留；新增 N01–N05；R06–R08、R10–R12 有缺口；R15 允许下轮；R16–R21 为下轮建议（R17 建议提为 P1）。报告已归档 `docs/design/asr-topic-first-draft-review-round2.md`，请求 `docs/design/asr-topic-first-draft-review-request-round2.md`。

本轮（Round 3 整改）已按报告 A/B 清单修改当前工作区（仍未提交、未推送；仓库另有大量前序未提交改动，请聚焦话题时间线 / ASR V2 第一稿相关文件）。请只读复审当前工作区代码与文档。

## 本轮整改清单（对应 Round 2 编号）

### P0 / 阻断相关

- **R01-A 重复投递提前返回跳过元数据**（`Phone/Services/PhoneLink.swift`）
  - `accept` 的「同文件仍在转写队列」分支：同一文件身份确认后先 `persistSidecar(descriptor, at:)`（合并 + 原子写，失败记 `lastSidecarError`/日志返回 false），失败直接 return 不发回执；成功后 `AudioLibrary.shared.reload()`，再补发 `sendLanded`。
  - 「已转写过」（`!force, already`）分支：同样先 `persistSidecar`，失败不发回执；成功再 `sendLanded`。
- **R01-B 空值/不同内容覆盖已有映射**（`Phone/Data/AudioLibrary.swift` `mergeSidecar`）
  - 两者都有 `digest` 且不等 → 直接返回 incoming（同 ID 不同内容不继承旧映射）。
  - `wallEndedAt` 仅在 `>= existing.startedAt - 0.5` 时覆盖；`timelineSpans` 仅在非空且 `ConversationTimeline(spans:)` 非空时覆盖；`timeZoneID` 仅非空且能被 `TimeZone(identifier:)` 解析时覆盖；`schemaVersion > 0`；`bytes > 0`、`duration > 0`、`sequence >= 0`、`digest` 非空才覆盖。
- **R01-C sidecar 保存失败被忽略**（`PhoneLink.swift` + `AudioLibrary.swift`）
  - `writeSidecar` 改为 `@discardableResult -> String?`（nil 成功，失败返回原因并写 `LinkLog`）。
  - `PhoneLink` 新增 `@Published private(set) var lastSidecarError` 与 `persistSidecar(_:at:)`；主接收路径 `sidecarSaved == false` 时不发落地回执（记日志/`appendLog("收到 …（元数据保存失败）")`）；重复投递/已转写分支同样不发回执。
- **R02-A 同 ID 音频内容替换仍展示旧稿**（`AudioLibrary.swift`、`TopicStore.swift`）
  - `AudioLibrary.Item` 新增 `schemaVersion: Int?`、`sourceDigest: String?`、`recordReplaced: Bool`。
  - `reload()`：读 sidecar `schemaVersion`，计算当前文件 `TranscriptFingerprint.file(at:)`；已存记录有 `sourceDigest` 且与当前不同 → `recordReplaced = true`、不采用旧转写（`record = nil`）、状态回 `.pending` 以重新转写；旧记录无 `sourceDigest` 仍保守视为有效。
  - `TopicStore.makeSentences` 对 `recordReplaced` 返回空；`signature` 含 `sourceDigest/recordReplaced/schemaVersion`。
- **R02-B 删除后派生 digest 仍保留**（`Phone/Data/TopicStore.swift`）
  - 新增 `purgeOrphanDigests()`：某天 `sentencesByDay[dayStart]` 为空时移除该天 `stored` 键并保存（失败回滚并保留原记录）；`availableDays()` 为 `sentencesByDay` 键 ∪ `stored` 键 ∪ 待转写录音日，不再保留空日期。
- **R03-A 旧任务失败时遗弃等待更新**（`TopicStore.swift` `runOrganize`）
  - `catch` 分支在记录失败前再次 `refreshFromLibrary(triggerOrganize: false)` 并检查 `needsReorganize.contains(day) || latestVersion != startVersion`，成立则 `needsReorganize.insert(day); continue` 重跑；不成立才写 `autoFailureVersion`/`dayErrors`/`.failed`。
- **R03-B 同步全库提前消耗其他日期变化**（`TopicStore.swift` `synchronizeIndex`）
  - 对每个变化日期单独累加 `dayVersions[day]`；只在真正属于引用日期（该会话/录音涉及的日期）上记录变化，不再把全库变化算到当前整理日期。
- **R03-C 模型恢复可用缺补偿触发**（`TopicStore.swift`、`TopicTimelineView.swift`）
  - `scheduleAutoOrganize()` 仅对模型可用、非只读、非演示，且 `(digest == nil || digest.isStale(for: list, sessionStatusFingerprint: fp))` 且 `autoFailureVersion[day] != version` 且无任务在跑的日期起任务。
  - `refresh()` 清空 `autoFailureVersion` 后 `refreshFromLibrary(triggerOrganize: true)`；`TopicTimelineView` 在 `onAppear` 与 `UIApplication.willEnterForegroundNotification` 调用 `topics.refresh()`。
- **R04 收尾**（`TopicStore.swift`）
  - `organize` 不再清空全局 `lastError`；新增 `resetCorruptStore() -> Bool`（备份原文件 `.recovery-<ts>` → 清空 `stored/snapshots/statusByDay/dayErrors` → 保存失败则重新置只读；成功清 `lastError` 并 `refreshFromLibrary(triggerOrganize: true)`）；界面 `storageRecoveryCard` 提供「备份并重建话题记录」按钮。
- **R05 真实语义整理闭环**
  - 未接入 Qwen3；真实 Foundation Models 在本机 macOS 与模拟器仍 `deviceNotEligible`。服务层继续以确定性假模型验证（见测试）。
- **N01 跨窗重复句子 ID 崩溃**（`Shared/Domain/TopicDigest.swift`）
  - `merge` 不再使用 `Dictionary(uniqueKeysWithValues:)`；`TopicDigestService.organize` 入口预检重复 ID → `.validation(.duplicateSentence(sentenceID:))`，同时校验句偏移/时长/墙上时间有限且合法、时间不倒退（`.invalidInput`）。
- **N02 共享句子误合不同话题**（`TopicDigest.swift` `merge`）
  - 新句同时命中多个已有话题时视为边界争议 `boundaryConflict = true`，不合并这些话题；新句/待办证据按与原话题的顺序距离就近归入（而非并到某一个）。唯一命中才合并。
- **N03 跨窗合并摘要/证据/撤回丢失**（`TopicDigest.swift`）
  - 唯一命中合并时：句子并入，标题/摘要以后窗为准，`mergeAction` 按正文（去空白）去重并合并 `evidenceSentenceIDs`，期限以后窗为准。
  - 只要存在跨窗话题或 `boundaryConflict`，整篇输入（含 overhead）不超过 `maxConsolidationCharacters`（3600）时把初步窗口结果渲染成短编号清单交模型做**最终语义核定**（`consolidationInstructions`，要求以后文为准、摘要反映最终结论、待办合并全部证据与最终期限、待办必须本人明确）；超长时对每个跨窗话题子集分别核定（`consolidateGroups`）；核定失败且 `boundaryConflict` 时保留拆分结果并在 `reviewNotes` 记录「边界…保留复核」；无冲突时核定失败直接抛错。
- **N04 `maxActionsPerTopic` prefix 静默丢待办**（`TopicDigest.swift` `checkBudget`）
  - 删除 `clampDraft`/prefix 截断：话题数、标题/摘要/待办正文/期限长度、单话题待办数超限均抛 `TopicDigestError.outputBudgetExceeded("…")` 并带进重试反馈（如「第 N 个话题有 7 条待办，超过单话题上限 6，请全部保留并拆分更小的话题」）。
- **N05 重试反馈泄露内部 ID / 预算不完整 / 原话截断**（`TopicDigest.swift`）
  - `describe(_:shortID:)` 把校验/预算错误里的句子 ID 经窗口内位置映射为 `S<n>`（未知 ID 原样）；`TopicDigestServiceError.invalidInput` 新增。
  - `requestOverheadCharacters(notes:budget:) = systemInstructions.count + reservedOutputCharacters(600) + reservedFeedbackCharacters(300) + Σ(note.count + 3)`；`maxLineChars = max(1, maxWindowCharacters - overhead)`；`lineCharacterCount` 按 `yyyy-MM-dd HH:mm:ss + 19 + speaker + text + 换行` 计，**删除 `maxSentenceCharacters = 600` 截断**，输入行保留完整原话。
  - 默认预算：`maxWindowCharacters=3200`、`maxSentencesPerWindow=40`、`overlapSentences=2`、`maxAttempts=3`、`maxWindowCharacters` 含 overhead。
- **R06 句尾跨静默误差/单调性/边界容差**（`Shared/Domain/ConversationTimeline.swift`、`TopicStore.swift`）
  - `wallTime(forMediaOffset:)` 改为精确区间 `[mediaStart, mediaEnd)`，仅最后终点 ±0.001 返回 `last.wallEnd`；`ConversationTimeline.init` 额外丢弃 `span.wallStart < last.wallEnd - 0.001` 的墙上时间倒退 span。
  - 新增 `wallEndTime(forMediaOffset start:duration:)`：句尾恰在 span 终点（±0.001）归该 span `wallEnd`；否则按 `wallTime(for: end)` 定位，落在静默空洞返回之前已结束 span 的 `wallEnd`；否则 nil。
  - `AssembledSession.wallEndTime(for:mediaOffset:duration:) -> (date, isEstimated)`（缺 timeline 退回 `wallTime + duration` 估算）；`TopicStore` 保存独立 `wallEndTime`/`isEndTimeEstimated`。
- **R07 会话聚合按日期截断/提示归属**（`TopicStore.swift`、`Shared/Domain/TopicDigest.swift`）
  - `synchronizeIndex` 对全库按会话聚合一次再投影到涉及日期（有句子用 `daysByItem`，否则 `startOfDay(startedAt)`），不再按单日 descriptor 假设整会话在同一天；`statusesByDay[day]` 按 sessionID 排序；`sessionStatuses(for:)` 直接返回。
  - `TopicSessionStatus.note` 带归属（「旧协议录音：…」/「会话 <id 前 8 位>：…」），`compressed` 把片序压缩为区间（`1–3、5、7–8`）；同一天多会话提示不再合并丢失归属。
- **R08 跨午夜/同一会话上下文/时区**
  - `TopicDigestPrompt` 用句子 `timeZoneID` 格式化 `yyyy-MM-dd HH:mm:ss`，`userPrompt` 列出【采集时区】并说明相对时间按采集时区与日期解释；指纹包含原始 `timeZoneID`。
  - `TopicStore.sameSessionContext(for:)`：找出当日句子所属 sessionID 在其他日期的句子，按墙上时间排序、上限 1200 字，作为只读上下文经 `extraInstructions` 注入（「不要为这些上下文原话生成今天的话题，也不要改变今天原话的句子编号与覆盖范围」）。
  - `TopicStore` 传真实 `schemaVersion` 给 descriptor（不再推测）。
- **R09 低置信度补核未生效/乱序词/候选比较/句时间边界**（`Phone/Services/WhisperTranscription.swift`、`Shared/Domain/TranscriptAudit.swift`、`Phone/Services/LocalTranscriber.swift`、`PhoneLink.swift`）
  - 新增 `RecognitionQuality{hasReliableWordTiming, invalidWordCount, outOfOrderWordCount, lowConfidenceRatio, requiresSecondaryRecognition}`。
  - segment 级：起止有限、非负、`end > start`、`end <= 音频时长 + 0.25`，否则 `invalidTimes += 1; continue`；词级：`start >= lastEnd - 0.001` 才计入 `wordSpans`，乱序词 `outOfOrder += 1; continue`（不作后续基准）；`probability < 0.35` 计低置信度；`reliableTiming = hasWordTiming && invalidTimes == 0 && outOfOrder == 0`；`requiresSecondary = !reliableTiming || lowRatio > 0.4`。
  - `LocalTranscriber.Outcome` 带 `quality`；WhisperKit 结果只有 `audit.isComplete && !requiresSecondaryRecognition` 才直接返回，否则保留候选并继续 Apple 补核；`bestOutcome` 按（complete、reliableTiming、异常数 `invalid + outOfOrder*2`、覆盖率、低置信度、字数）比较；`getRecognition` 的 `complete` 要求 `!requiresSecondaryRecognition`。
  - `PhoneLink.transcribeAndReply`：若 `outcome.requiresSecondaryRecognition` 则 `complete = nil`（不标记完整），记日志。
- **R10 缓存校验与隔离恢复**（`WhisperTranscription.swift`）
  - 必需文件扩为 10 项（`config.json` + 三个 `.mlmodelc` 的 `model.mil/weights/weight.bin/coremldata.bin`），要求常规文件且 `size > 0`。
  - `cacheState(of:)`：有 `athos-model-manifest.json` 时必须可解码、variant/repo 匹配、`files` 每项 `size > 0` 且与磁盘一致；清单损坏 → `.manifestCorrupt`（按损坏处理）；无清单但必需文件全非空 → 认作旧缓存并可补写清单。
  - `cachedModelFolder(quarantineInvalid:)` 直接枚举 `repo` 一级目录（不依赖 `AudioEncoder.mlmodelc`），排除 `.` 前缀与 `.cache`；损坏目录 `quarantine`。
  - `createModelWithRecovery` 只在 `isLikelyCacheDamage(error)`（损坏类关键词/POSIX 非临时项）时隔离并重试一次；临时错误（memory/interrupt/cancel/timeout/busy/temporarily/not enough）不隔离。
  - `quarantine` 移到 `Quarantine/<name>-<ts>`，失败则写 `athos-cache-damaged.marker` 并排除原目录；`downloadModel` 下载到 `Staging-<ts>` → 校验 `.valid` → 移入规范目录（同名存在则改 `recovered-<ts>-<variant>`；移动失败写 UserDefaults `athos.whisper.stagingModelPath` 下次直接用）→ 切换后再校验。
- **R11 页面状态**（`Phone/UI/TopicTimelineView.swift`）
  - 独立整理中卡/失败卡；`storeReadOnly` 恢复卡；`reviewNotes` 通知卡；stale 快照不展示旧内容；`completenessNotes`、pending（「这一天还有录音在等待转写…」）、failed（「…转写失败，可在录音页重试…」）、partial 分别提示。
  - 有可用句子时不被未完成录音阻断；`canOrganize = !isDemoMode && !storeReadOnly && TopicModelProvider.isAvailable`；空快照分支先判断 `!sentences.isEmpty`，再 pending、failed、无话题；`readyDetail()` 安全展开 `unavailableMessage ?? "原因未知"`。
- **R12 演示隔离**（`TopicStore.swift`、`TopicTimelineView.swift`）
  - 演示仅 `-seedTopicDemo` 开启（`-uiScenario topics` 不触发演示，走真实空库 → 真实空态截图）；演示状态完全不读/不订阅真实库。
  - `TopicTimelineView` 删除 `@ObservedObject library = AudioLibrary.shared` 与 `.onReceive(library.$items)`；`play` 在演示模式直接提示不可回听，否则查 `AudioLibrary.shared.items`。
- **R13 语义证据保护**（`Shared/Domain/TopicDigest.swift` `TopicEvidenceGuard`、`TopicStore.seedDemoForPreview`）
  - 增加「不会/不负责/不打算/不准备/没打算/拒绝/撤回/作废/别做/别发/别去/不要/再讨论/再议/再定」等不确定/否定标记。
  - 新增 `completionMarkers`（已经/已发/已交/已做/发完了/做完了/完成了/搞定了/结束了/早就发）与 `isCompleted`：证据表示已完成或已处理 → 拒绝待办。
  - `isSupportive` 必须有第一人称「我」或「咱」，并排除否定/已完成/疑问/肯定词（生产 `speaker = .unknown` 时保守）；`text.contains("我")` 要求证据含非对方支持句；`text.contains("对方")` 且证据无「对方」拒绝。
  - `containsSemanticToken`：数字完整边界（`15` 不匹配 `5`）；`周X` 前有 上/下/本/这 不匹配；中文数字前一位非中文数字/数字。期限与待办 token 用该函数；待办双字 bigram 至少一个出现在 combined（「动作与原话对不上」）。
  - 演示数据第二个话题责任归属改为本人明确承诺（`d8`：`speaker: .me`「我周四前确认付款周期，并让对方重新报价」；待办「周四前确认付款周期」证据 `["d8"]`，期限「周四前」），消除未知说话人下的归属歧义。
- **R14 领域边界/指纹/版本**（`TopicDigest.swift`）
  - 顶层 JSON 为数组（`[{...}]` 或 `[...]`）直接拒绝 `.invalidJSON("顶层必须是 JSON 对象，不能是数组或其他结构")`；`extractFirstObject` 以首个 `{`/`[` 判断结构（删除旧 `clippedText`）。
  - 输入时间顺序倒退校验；`TopicDigestValidator.currentAlgorithmVersion = 2`；`ConversationDigest` 新增 `modelID`（已有）、`sessionStatusFingerprint`、`reviewNotes`；`isStale(for:sessionStatusFingerprint:)` 版本/原话指纹/会话完整性指纹任一变化 → stale。
  - `TranscriptSentence` 指纹加入 `wallEndTime/isEndTimeEstimated/timeZoneID/speaker`。
- **R15 性能（仍未完整）**
  - 本轮只保留并核对已有：按项签名缓存、`dayVersions`、受影响日期重建、`availableDays` 集合化；未做异步归一化/懒加载/全库扫描优化/压测，按 Round 2 允许留待下轮。

## 本轮验证（可复跑命令与结果）

- `make topiccheck` **113 项全过**（原 49 + Round 1 回归 37 + Round 2 回归 27）。
  - 新增回归覆盖：跨静默句尾 10:07:03、句尾恰在静默边界归前段 10:02:00、119.9995 不被 0.001 宽容误判到下段、墙上时间倒退 span 丢弃、无 span 估算；跨窗重复 ID 返回 `.duplicateSentence`；时间倒退 `.invalidInput`；顶层数组拒绝；7 条待办触发预算错误且重试 2 次；超长期限预算错误；重试反馈只含 `S2` 不含 `seg-A#r2#1` 且成功后映射真实 ID；跨窗最终核定（撤回覆盖前窗承诺，调用 3 次，提示含「初步话题」「以后面原话为准」）；边界争议不合并保留两个不同话题（调用 3 次）；核定失败且 `maxAttempts=1` 保留拆分并写 `reviewNotes`；`R13` 五类拒绝（「我不会发名单」「我不负责采购」「我已经发完了」「对方说明天回复」（unknown 说话人）、「我准备开会→提交采购合同」、「下周五再讨论→周五前完成」、「预算是15万→5万」）；会话完整性指纹一致不过期/变化过期/缺片序改变指纹/压缩为「1–3、5、7–8」。
- `make promises` **303 项全过**；`make watchcheck` **202 项全过**；`make enginecheck` **14 项全过**；`make segmentcheck` **73 项全过**；`make gate` 通过。
- 手机模拟器（iPhone 17e，iOS 27.2）`xcodebuild` **BUILD SUCCEEDED**（`PhoneLink.swift` 最终编辑后重新构建并安装）。
- 模拟器 `-whisperProbe topic-test2.m4a`（R09/R10 重写后）：`engine=whisperkit-large-v3 complete=complete gaps=0`，两句时间 `1.38+8.42`、`12.46+7.24`，日志显示模型从缓存目录 `whisperkit-large-v3-v20240930_626MB` 加载；TTS 已知同音字错误仍在（「试点名单→是点名单」「付款周期→付款周七」）。
- 4 张截图用最终构建重拍并查看：`docs/screenshots/v2-topics-first-draft/01-topics-home.png`、`02-topic-expanded-sentences.png`、`03-topic-no-action.png`、`04-empty-state.png`（无演示参数、真实空库空态；`-uiScenario topics` 不触发演示）。
- `docs/HANDOFF.md` §13 已按 Round 2 §6.2 建议修订（区分「代码已实现 / 确定性测试 / 构建冒烟 / 真机未验证」），新增 §13.2 整改记录；Round 2 报告与请求已归档 `docs/design/`。

## 仍未经证据验证 / 已知遗留（如实披露）

1. **真实 Foundation Models 整理**仍无法验证（本机 macOS/模拟器 `deviceNotEligible`）；服务层仅有确定性假模型测试。真实话题分类/标题摘要/待办责任归属质量无真实输出证据。
2. **真实中文人声**（单人/多人/噪声/距离/数字金额日期/承诺撤回期限）与 Whisper 准确率、回听定位未人工对照；`RecognitionQuality` 的「低置信度触发 Apple 补核」「补核仍不可用时不标完整」只有代码/编译证据，无模拟器或真机运行证据。
3. **iOS 侧新增逻辑尚无自动化单测/故障注入**：`AudioLibrary.reload/sidecar`、`PhoneLink.accept` 各分支、`TopicStore`（损坏恢复、写盘失败、删除清理、跨天上下文、自动整理循环）、`WhisperTranscription` 缓存隔离与下载中断均只有代码审阅 + 模拟器构建/冒烟。Round 2 B 清单中「23:57–00:07 跨午夜」「同一会话跨午夜连续片序不误报缺片」「采集时区与手机当前时区不同」「删除唯一待办证据」「JSON 损坏/读取失败/备份失败/编码失败/写盘失败」「清单损坏/截断/缺文件/隔离失败/下载中断」「pending/failed/partial/stale/模型不可用/只读组合」**没有逐项确定性测试或模拟器注入证据**。
4. **手表采集端**是否真实产出 `sessionID/sequence/timelineSpans/timeZoneID/schemaVersion/hash` 未实机确认；跨天同会话上下文注入未在真机整理中观察。
5. **R15** 性能项未完整（全库扫描/主线程归一化/懒加载/压测）；**R16–R21** 未处理（R17 播放状态同步建议提为 P1）。
6. 未提交、未推送、未发布。

## 请你复审并输出

1. **最终裁定**：PASS / 需整改 / REJECTED（以第一稿目标与用户「直接解决根本问题、不要过渡方案、可上架」的长期方向为尺度；诚实考虑上述已披露的真机/测试证据边界，不要因缺少真机设备而要求伪造证据）。
2. Round 2 报告的 R01–R14（含子项 A/B/C）与 N01–N05 逐项是否关闭；特别检查本轮新引入的逻辑是否有新缺陷（重点：`TopicDigestService` 的最终核定/分组核定/边界争议/预算错误反馈；`merge`/`mergeAction`；`TopicEvidenceGuard` 新标记与 bigram 检查是否过严导致真实承诺漏检；`ConversationTimeline.wallEndTime` 与 `TopicStore` 句尾映射；`AudioLibrary.reload/mergeSidecar`；`PhoneLink.persistSidecar` 各分支；`WhisperTranscription` 缓存状态机与 `RecognitionQuality`；`LocalTranscriber.bestOutcome`；`TopicStore` 自动整理循环/清理/恢复）。
3. 对仍只有代码证据的项（尤其 iOS 侧状态机、R09 补核链路、B 清单）给出：是否属于本轮阻断，还是可以带着明确清单进入下一轮；若认为必须补测试，请给出最小可验证测试集。
4. 若能给出 PASS/需整改，请附上下一步最短路径清单。
