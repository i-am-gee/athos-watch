# Athos ASR 话题时间线 · 第一稿 Round 2 复审请求

## 背景

你（Codex）在 Round 1 对第一稿给出「需整改」：阻断 P0 5 项（R01–R05）、应修 P1 10 项（R06–R15）、建议 P2 6 项（R16–R21）。报告已归档 `docs/design/asr-topic-first-draft-review-round1.md`，请求归档 `docs/design/asr-topic-first-draft-review-request-round1.md`。

本轮已按报告整改，请只读复审当前工作区（仍未提交、未推送；仓库另有大量前序未提交改动，请聚焦与话题时间线/ASR V2 第一稿相关文件；Round 1 已通过的实现请保留）。

## 本轮整改清单（对应 Round 1 编号）

### 阻断项 P0
- **R01 重转/接收覆盖 sidecar**
  - `Shared/Transport/LinkProtocol.swift`：`SegmentDescriptor` 的 `id/startedAt/duration/bytes` 改为 `var`。
  - `Phone/Data/AudioLibrary.swift`：新增 `readSidecar(for:)`、`mergeSidecar(existing:incoming:)`（保留已有非空字段；新非空字段覆盖，duration/bytes > 0 才覆盖；`timeZoneID` 等不丢）。
  - `Phone/Services/PhoneLink.swift`：`accept` 写 sidecar 前合并已有 sidecar；`retranscribe(_:)` 用 `mergeSidecar(existing: readSidecar, incoming: 本地重建基础描述)` 构造 preserved 再 `accept(force: true)`。
- **R02 旧摘要/待办错位或残留**
  - `Phone/Data/TopicStore.swift`：句子 ID 改为 `"\(item.id)#r\(item.revision)#\(index)"`（同一转写版本内稳定，重转后变化）；原话指纹含 ID/时间/估算标记/说话人/文本；缺句话题整条跳过；`reason` 口径同步。
  - `Shared/Domain/TopicTimeline.swift`：`digest.isStale(for:)` 时返回空 topics 的 stale 快照（不展示旧摘要与待办）；缺句话题需 `resolved.count == topic.sentenceIDs.count` 才展示。
  - `Phone/Data/TopicStore.swift`：录音库变化/转写变化后刷新索引；模型可用且快照 stale 或缺失时自动重新整理。
- **R03 异步整理丢失更新**
  - `TopicStore`：`organizeTasks` 单飞 + `needsReorganize` 待重跑；模型返回后重新同步索引比对指纹，变化则丢弃旧结果用最新输入重跑（`repeat ... while`）。
- **R04 保存失败仍报成功**
  - `TopicStore.storeDigest` 返回 `Bool`，仅落盘成功才 `.ready`；失败回滚内存并写 `lastError`/失败状态；`loadDigests` 损坏时尝试备份，备份失败如实提示「已暂停写入」；写/编码失败均保留原因。
- **R05 真实语义整理闭环**
  - 本轮仍不强制接入 Qwen3，但补齐服务层闭环（`Shared/Domain/TopicDigest.swift`）：
    - 模型只看到每次输入从 `S1` 开始的短编号，`TopicDigestPrompt.mapDraftIDs` 映射回真实句子 ID；
    - `TopicDigestBudget` + `TopicDigestService.makeWindows`：按字符与句数预算切窗，相邻窗口保留 `overlapSentences` 句重叠；`merge(windowDigests:)` 按共享句子合并跨窗同一话题（标题/摘要取句子多者，待办按文本去重合并证据）；最后对全部句子总校验；
    - 输出预算：标题/摘要/待办/期限按字符截断，话题数/待办数超限截断；
    - 每个窗口解析/校验失败时携带问题说明（`TopicDigestService.describe`）有限次重试，耗尽抛错；
    - `TopicModelProvider` 不可用文案保留，话题页说明转写/回听仍可用与恢复方式（换支持 Apple Intelligence 的设备或开启后自动整理）。
  - **诚实声明**：本机 macOS 与模拟器 `FoundationModels` 均 `deviceNotEligible`，真实 Apple Intelligence 中文整理端到端仍未能在本环境验证；目前以确定性假模型验证服务层结构（短编号映射/窗口/合并/重试/语义保护）。这一点在 `docs/HANDOFF.md` §13/§13.1 与未完成风险中明确披露。请评估：在无法获得可用设备的条件下，是该继续列为阻断，还是接受为已披露的下一轮验收项（本轮不伪造证据）。

### 应修项 P1
- **R06 时间边界/span**：`Shared/Domain/ConversationTimeline.swift`：中间边界归后一个 span 起点、最后终点归最后 span wallEnd；`MediaTimeSpan.isValid` 拒绝负媒体起点；`ConversationTimeline.init` 过滤重叠 span；`ConversationSessionAssembler` 用 `subtractingReportingOverflow` 防溢出。
- **R07 会话聚合与缺片进入生产路径**：`ConversationSessionAssembler` 新增 `integrity(of:)`（缺片含缺首片、重复片序、负序、有会话号缺 sequence、超大跨度/溢出、旧协议 legacy），`missingSequences(in:)` 复用；`TopicStore.sessionStatuses(for:)` 把状态作为 `sessionStatuses` 传入 `TopicDigestService.organize`（完整性提示进入模型提示词），并写入 `TopicDaySnapshot.completenessNotes`；`TopicTimelineView` 显示完整性提示/等待转写/识别缺口提示。
- **R08 跨天与原始时区**：`AudioLibrary.Item` 新增 `timeZoneID` 并从 sidecar 读取；`TopicStore` 按映射后的句子 `wallTime` 分日（跨午夜归正确日期），`availableDays/recordedDays/hasUnfinished/hasPartial` 同步；`TopicStore` 传入 `timeZoneID` 与 `schemaVersion`；录音变化刷新所有受影响日期（含旧日期）。
- **R09 Whisper 词级审计与质量比较**：`Phone/Services/WhisperTranscription.swift` 返回 `TranscriptResult`（句子 + 有效词级 `TranscriptSpan` + 无效/低置信度计数）；逐词校验有限性、非负、顺序、音频边界，无效词剔除且不补 0.05s；`LocalTranscriber.whisperOutcome` 仅用词级 span 审计；不完整/无词时间/低置信度结果保留 `whisperCandidate`，继续走 Apple 端侧补核，`bestOutcome` 按（完整 → 覆盖率 → 文字量）比较选择；Apple 未授权时若已有候选返回候选。
- **R10 模型缓存完整性**：`WhisperTranscription` 下载后写 `athos-model-manifest.json`（variant/repo/文件清单与大小）；`isCompleteCache` 校验必需文件 + 清单大小；旧缓存无清单且必需文件齐全时补写迁移；加载失败隔离到 `WhisperKit/Quarantine/` 并只重下一次；下载/加载失败仍回退 Apple。
- **R11 状态表达**：`TopicTimelineView` 区分整理中/失败（附旧快照说明）/stale（只显示重新整理卡）/空态（无可用日期、等待转写、模型不可用保留转写与恢复方式、部分转写待整理）；已有快照时显示完整性/等待转写/识别缺口提示。
- **R12 演示隔离**：`TopicStore` 在初始化即判定 demo 模式，demo 不 `loadDigests`、不 `observeLibrary`、不重建真实索引/快照；`organize` 在 demo 直接拒绝；演示数据自身经过 `TopicDigestValidator` 校验（不通过则不显示）。
- **R13 语义证据保护/演示数据**：新增 `TopicEvidenceGuard`（否定/未确定/疑问/全部来自对方 → 拒绝待办；待办/期限里的数字与时间表达必须在证据原话出现；标题/摘要不得出现原话没有的数字或时间）；新增错误 `.actionUnsupportedEvidence` / `.summaryUnsupportedToken`；演示数据修订（移除无依据表述、第三话题改为纯闲聊无待办，全部经新校验器通过）。
- **R14 领域边界**：重复输入 ID 显式抛 `duplicateSentence`；全部 ignored 合法空话题；话题连续性检查（中间只允许显式 ignored 的寒暄）；排序后重编 `order/id`；`isStale` 算法版本变化也过期；指纹含 `isTimeEstimated`；严格顶层 JSON 对象提取（字符串感知花括号、多对象取首个完整对象）；`TopicSessionStatus` 提示文案。
- **R15 性能（部分完成）**：`TopicStore` 按 item 签名缓存句子，只重新生成变化项；按日索引并仅重建受影响日期的快照；录音库订阅与手动刷新合并到 `refreshFromLibrary`；**未完成**：主线程上的音频归一化/繁简转换异步化、列表懒加载、长录音内存/耗时压测（请在复审意见中评估是否仍属阻断或可列下轮）。

### P2 建议
- R16–R21 本轮**未处理**（Dynamic Type/VoiceOver 细节、播放/删除状态同步、下载进度 UI、错误类型保真、待办跳转证据句、截图参数文档），已在 HANDOFF §13.1 列为下一轮。

## 主要涉及文件（均未提交）
- `Shared/Domain/TopicDigest.swift`（重写/扩充）、`Shared/Domain/TopicTimeline.swift`、`Shared/Domain/ConversationTimeline.swift`
- `Phone/Data/TopicStore.swift`（重写）、`Phone/Data/AudioLibrary.swift`、`Phone/Services/PhoneLink.swift`、`Phone/Services/WhisperTranscription.swift`（重写）、`Phone/Services/LocalTranscriber.swift`、`Phone/UI/TopicTimelineView.swift`、`Phone/UI/SettingsView.swift`、`Phone/App/AthosPhoneApp.swift`
- `Shared/Transport/LinkProtocol.swift`、`Phone/Services/FoundationModelsTopicClient.swift`
- `Tests/topics/main.swift`、`Makefile`
- `docs/HANDOFF.md` §13/§13.1、`docs/design/asr-topic-first-draft-review-round1.md`、`docs/design/asr-topic-first-draft-review-request-round1.md`、`docs/screenshots/v2-topics-first-draft/` 4 张重拍截图。

## 本轮已运行验证
- `make topiccheck` **86 项全过**（原 49 + 37 项整改回归：时间边界/重叠过滤、异常片序溢出/重复/缺首片/负序/缺 sequence、重复输入 ID、连续性 A-B-A、全 ignored 空话题、算法版本/估算标记过期、语义保护 5 类拒绝 + 合法通过、JSON 嵌套花括号/多对象、短编号映射、字符预算切窗/重叠、超长截断、跨窗合并、解析/校验重试反馈与次数上限）。
- `make promises` 303 项全过；`make watchcheck` 202 项全过；`make enginecheck` 14 项全过；`make segmentcheck` 73 项全过；`make gate` 通过。
- 手机模拟器（iPhone 17e iOS 27.2）带 WhisperKit `xcodebuild` **BUILD SUCCEEDED**（含 `-skipPackagePluginValidation -skipMacroValidation ENABLE_USER_SCRIPT_SANDBOXING=NO -IDEPackageSupportDisableManifestSandbox=YES`）。
- 模拟器 `-whisperProbe topic-test2.m4a`（改造后词级审计）：输出 `complete=complete gaps=0`，2 句 `1.38 +8.42` / `12.46 +7.24`；已知 TTS 同音字错误仍在（「试点名单→是点名单」「付款周期→付款周七」）。
- 4 张截图已用新构建重拍并人工查看：演示提示条、3 话题/3 待办、展开 6 条原话、第三话题无待办不显示待办区、空态。
- 未验证（诚实披露）：真实 Foundation Models 成功整理（设备不可用）；真实人声中文准确率与人工对照；说话人分离/声纹；手表采集端是否真实产出 V2 会话元数据；R10 缓存损坏故障注入（仅代码实现与构建）；R15 完整性能；R16–R21。

## 请你复审并输出
1. 结论：**PASS / 需整改 / REJECTED**（以第一稿目标与用户「直接解决根本问题、不要过渡方案、可上架」的长期方向为尺度，但认可本轮已披露的不可验证项边界）；
2. Round 1 R01–R05 阻断项是否关闭（逐项依据当前代码/测试；R05 请明确区分「结构闭环已补齐」与「真实模型证据仍缺」）；
3. R06–R15 哪些已解决、哪些仍有代码级缺陷（请具体到文件/函数/行并给出修复方向）；
4. 是否引入新阻断/回归（尤其重写后的 `TopicDigestService` 合并/重试/预算、`TopicStore` 缓存/跨天/自动整理、Whisper 候选比较与缓存隔离）；
5. 下一轮必须补齐的验收清单（真实设备模型证据、人声对照、性能、无障碍等）。
