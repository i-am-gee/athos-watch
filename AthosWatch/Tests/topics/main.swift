import Foundation

var checks = 0
var failures = 0

func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if condition {
        print("  PASS  \(name)")
    } else {
        failures += 1
        let suffix = detail().isEmpty ? "" : "   ← \(detail())"
        print("  FAIL  \(name)\(suffix)")
    }
}

func close(_ lhs: Double, _ rhs: Double, tolerance: Double = 0.0001) -> Bool {
    abs(lhs - rhs) <= tolerance
}

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
}

func sentence(
    _ id: String,
    _ text: String,
    at wall: Date,
    speaker: Speaker = .me,
    segment: String = "seg-1",
    offset: Double = 0,
    duration: Double = 2
) -> TranscriptSentence {
    TranscriptSentence(
        id: id, audioSegmentID: segment, audioOffset: offset, audioDuration: duration,
        text: text, wallTime: wall, isTimeEstimated: false, speaker: speaker
    )
}

func topicJSON(_ ids: [String], _ title: String, _ summary: String) -> String {
    let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
    return "{\"title\":\"\(title)\",\"summary\":\"\(summary)\",\"sentenceIDs\":[\(list)]}"
}

print("---------------------------------------------")
print("时间轴映射与会话拼接（ConversationTimeline）")

do {
    let t0 = date(2026, 12, 17, 10, 0)
    let span1 = MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t0)
    // 10:00–10:02 有声音；静默 3 分钟不写盘；10:05 又开始写，媒体偏移从 120 接上
    let span2 = MediaTimeSpan(mediaStart: 120, mediaEnd: 300, wallStart: date(2026, 12, 17, 10, 5))
    let timeline = ConversationTimeline(spans: [span2, span1])

    check("span 按媒体起点排序", timeline.spans.map(\.mediaStart) == [0, 120], "\(timeline.spans)")
    let mapped130 = timeline.wallTime(forMediaOffset: 130)
    check("静默后偏移按第二段映射到 10:05:10 而非 10:02:10",
          mapped130 == date(2026, 12, 17, 10, 5, 10), "\(String(describing: mapped130))")
    check("第一段内偏移映射正确", timeline.wallTime(forMediaOffset: 119.5) == t0.addingTimeInterval(119.5),
          "\(String(describing: timeline.wallTime(forMediaOffset: 119.5)))")
    check("媒体时间落到静默空洞（不应存在）返回 nil", timeline.wallTime(forMediaOffset: -1) == nil)
    check("反向：墙上 10:05:30 映射媒体 150",
          timeline.mediaOffset(forWallTime: date(2026, 12, 17, 10, 5, 30)).map { close($0, 150) } == true,
          "\(String(describing: timeline.mediaOffset(forWallTime: date(2026, 12, 17, 10, 5, 30))))")
    check("时间轴覆盖完整媒体时长 300s", timeline.covers(mediaDuration: 300))
    check("时间轴有缺口时不算完整覆盖",
          !ConversationTimeline(spans: [span1, MediaTimeSpan(mediaStart: 140, mediaEnd: 300, wallStart: date(2026, 12, 17, 10, 5))]).covers(mediaDuration: 300))
    check("非法 span 被过滤", ConversationTimeline(spans: [
        MediaTimeSpan(mediaStart: 5, mediaEnd: 5, wallStart: t0),
        MediaTimeSpan(mediaStart: 0, mediaEnd: 10, wallStart: t0)
    ]).spans.count == 1)
}

do {
    let sid = UUID()
    let t = date(2026, 12, 17, 9, 32)
    let second = SegmentDescriptor(
        id: "seg-2.m4a", startedAt: t.addingTimeInterval(600), duration: 120, bytes: 1000,
        digest: "b", sessionID: sid, sequence: 1,
        wallEndedAt: t.addingTimeInterval(720),
        timelineSpans: [MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t.addingTimeInterval(600))],
        timeZoneID: "Asia/Shanghai", schemaVersion: 2
    )
    let first = SegmentDescriptor(
        id: "seg-1.m4a", startedAt: t, duration: 300, bytes: 900,
        digest: "a", sessionID: sid, sequence: 0,
        wallEndedAt: t.addingTimeInterval(600),
        timelineSpans: [
            MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t),
            MediaTimeSpan(mediaStart: 120, mediaEnd: 300, wallStart: t.addingTimeInterval(240))
        ],
        timeZoneID: "Asia/Shanghai", schemaVersion: 2
    )
    let gap = SegmentDescriptor(
        id: "seg-3.m4a", startedAt: t.addingTimeInterval(1200), duration: 30, bytes: 300,
        digest: "c", sessionID: sid, sequence: 3
    )
    let legacy = SegmentDescriptor(id: "seg-legacy.m4a", startedAt: t, duration: 20, bytes: 200, digest: "d")

    let sessions = ConversationSessionAssembler.assemble([second, legacy, gap, first])
    let session = sessions.first { $0.sessionID == sid }
    let legacySession = sessions.first { $0.isLegacy }
    check("同 sessionID 归到一起且按 sequence 排序", sessions.count == 2
          && session?.segments.map(\.id) == ["seg-1.m4a", "seg-2.m4a", "seg-3.m4a"],
          "\(sessions.map { $0.segments.map(\.id) })")
    check("旧协议切片独立成会话", legacySession?.segments.map(\.id) == ["seg-legacy.m4a"])
    check("会话缺片检测出序号 2", session.map { ConversationSessionAssembler.missingSequences(in: $0) == [2] } ?? false,
          "\(String(describing: session.map { ConversationSessionAssembler.missingSequences(in: $0) }))")
    check("有 span 的片按精确时间映射（静默不占位）",
          session?.wallTime(segmentID: "seg-1.m4a", mediaOffset: 130) == t.addingTimeInterval(250),
          "\(String(describing: session?.wallTime(segmentID: "seg-1.m4a", mediaOffset: 130)))")
    check("没有 span 的片退回 startedAt + offset 且标记估算",
          AssembledSession.wallTime(for: gap, mediaOffset: 12).date == gap.startedAt.addingTimeInterval(12)
          && AssembledSession.wallTime(for: gap, mediaOffset: 12).isEstimated)
    check("旧协议没有 spans 也能拼时间线（估算）",
          AssembledSession.wallTime(for: legacy, mediaOffset: 5).isEstimated)
}

print()
print("---------------------------------------------")
print("话题整理校验与证据约束（TopicDigest）")

let base = date(2026, 12, 17, 9, 32)
let sentences: [TranscriptSentence] = [
    sentence("S1", "门店名单你确定了吗？", at: base, speaker: .other(name: "同事A")),
    sentence("S2", "北京先选五家。", at: base.addingTimeInterval(5)),
    sentence("S3", "那周五能发给我吗？", at: base.addingTimeInterval(10), speaker: .other(name: "同事A")),
    sentence("S4", "可以，我周五之前发过去。", at: base.addingTimeInterval(15)),
    sentence("S5", "中午吃什么？", at: base.addingTimeInterval(60), speaker: .other(name: "同事B")),
    sentence("S6", "楼下新开了一家面馆。", at: base.addingTimeInterval(65), speaker: .other(name: "同事A")),
    sentence("S7", "对了，供应商合同下周要确认报价。", at: base.addingTimeInterval(120), speaker: .other(name: "同事A")),
    sentence("S8", "我明天下午确认最终报价。", at: base.addingTimeInterval(125))
]

let validDraft = TopicDigestDraft(
    topics: [
        TopicDraft(
            title: "北京门店试点名单与发出时间",
            summary: "确定北京先选五家门店，我周五之前把名单发给同事A。",
            sentenceIDs: ["S1", "S2", "S3", "S4"],
            actionItems: [TopicActionDraft(text: "周五前把试点名单发给同事A", evidenceSentenceIDs: ["S3", "S4"], deadlineText: "周五之前")]
        ),
        TopicDraft(
            title: "供应商报价确认",
            summary: "供应商合同下周要确认报价，我明天下午先确认最终报价。",
            sentenceIDs: ["S7", "S8"],
            actionItems: [TopicActionDraft(text: "明天下午确认最终报价", evidenceSentenceIDs: ["S8"], deadlineText: "明天下午")]
        )
    ],
    ignoredSentenceIDs: ["S5", "S6"]
)

do {
    let digest = try TopicDigestValidator.validate(draft: validDraft, sentences: sentences, modelID: "fake-model")
    check("合法草稿生成 2 个话题并覆盖全部句子", digest.topics.count == 2
          && digest.topics.flatMap(\.sentenceIDs).count + digest.ignoredSentenceIDs.count == sentences.count)
    check("话题按最早句子排序", digest.topics.map(\.title) == ["北京门店试点名单与发出时间", "供应商报价确认"],
          "\(digest.topics.map(\.title))")
    check("待办只保留有证据的", digest.topics.allSatisfy { $0.actionItems.allSatisfy { !$0.evidenceSentenceIDs.isEmpty } })
    check("无待办的话题待办为空数组", digest.topics.allSatisfy { !$0.actionItems.isEmpty } || digest.topics.contains { $0.actionItems.isEmpty })
    check("指纹在句子不变时稳定", digest.sourceFingerprint == TopicDigestFingerprint.make(sentences))
    let changed = sentences.map { s in
        TranscriptSentence(id: s.id, audioSegmentID: s.audioSegmentID, audioOffset: s.audioOffset,
                           audioDuration: s.audioDuration, text: s.text + "（修订）", wallTime: s.wallTime,
                           isTimeEstimated: s.isTimeEstimated, speaker: s.speaker)
    }
    check("原话被重转修订后话题标记为过期", digest.isStale(for: changed))
}

func expectValidationError(_ name: String, _ draft: TopicDigestDraft, _ expected: TopicDigestError) {
    do {
        _ = try TopicDigestValidator.validate(draft: draft, sentences: sentences, modelID: "m")
        check(name, false, "应抛出 \(expected)")
    } catch let error as TopicDigestError {
        check(name, error == expected, "实际 \(error)")
    } catch {
        check(name, false, "非预期错误 \(error)")
    }
}

expectValidationError("没有话题被拒绝", TopicDigestDraft(topics: []), .emptyTopics)
expectValidationError("空标题被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: " ", summary: "摘要", sentenceIDs: sentences.map(\.id))
]), .emptyTitle(topicIndex: 0))
expectValidationError("空摘要被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "标题", summary: "", sentenceIDs: sentences.map(\.id))
]), .emptySummary(topicIndex: 0))
expectValidationError("未知句子 ID 被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "标题", summary: "摘要", sentenceIDs: ["S1", "S999"])
]), .unknownSentence(topicIndex: 0, sentenceID: "S999"))
expectValidationError("同一句出现在两个话题被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: ["S1", "S2"]),
    TopicDraft(title: "B", summary: "b", sentenceIDs: ["S2", "S3"])
]), .duplicateSentence(sentenceID: "S2"))
expectValidationError("漏掉的句子被拒绝（不允许悄悄丢）", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: ["S1"])
]), .uncoveredSentences(["S2", "S3", "S4", "S5", "S6", "S7", "S8"]))
expectValidationError("待办没有证据被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: sentences.map(\.id),
               actionItems: [TopicActionDraft(text: "周五发名单", evidenceSentenceIDs: [])])
]), .actionWithoutEvidence(topicIndex: 0, actionIndex: 0))
expectValidationError("待办引用话题外的句子被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: ["S1", "S2"],
               actionItems: [TopicActionDraft(text: "发名单", evidenceSentenceIDs: ["S8"])]),
    TopicDraft(title: "B", summary: "b", sentenceIDs: Array(sentences.dropFirst(2).map(\.id)))
]), .actionEvidenceOutsideTopic(topicIndex: 0, actionIndex: 0, sentenceID: "S8"))
expectValidationError("待办证据是未知句子被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: sentences.map(\.id),
               actionItems: [TopicActionDraft(text: "发名单", evidenceSentenceIDs: ["SX"])])
]), .actionUnknownEvidence(topicIndex: 0, actionIndex: 0, sentenceID: "SX"))
expectValidationError("待办正文为空被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: sentences.map(\.id),
               actionItems: [TopicActionDraft(text: "  ", evidenceSentenceIDs: ["S4"])])
]), .actionEmptyText(topicIndex: 0, actionIndex: 0))
expectValidationError("ignored 里出现未知句子被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: sentences.map(\.id))
], ignoredSentenceIDs: ["S404"]), .unknownIgnoredSentence(sentenceID: "S404"))
expectValidationError("同一句既在话题又 ignored 被拒绝", TopicDigestDraft(topics: [
    TopicDraft(title: "A", summary: "a", sentenceIDs: sentences.map(\.id))
], ignoredSentenceIDs: ["S1"]), .duplicateSentence(sentenceID: "S1"))

do {
    let reversed = TopicDigestDraft(topics: [
        TopicDraft(title: "第二件事", summary: "稍后发生", sentenceIDs: ["S7", "S8"]),
        TopicDraft(title: "第一件事", summary: "先发生", sentenceIDs: ["S4", "S1", "S3", "S2"])
    ], ignoredSentenceIDs: ["S5", "S6"])
    let digest = try TopicDigestValidator.validate(draft: reversed, sentences: sentences, modelID: "m")
    check("模型乱序返回时话题和句内顺序都按时间归一",
          digest.topics.map(\.title) == ["第一件事", "第二件事"]
          && digest.topics.first?.sentenceIDs == ["S1", "S2", "S3", "S4"])
    check("没有待办的话题待办列表为空",
          digest.topics.allSatisfy { $0.actionItems.isEmpty })
}

do {
    let fenced = """
    ```json
    {"topics":[{"title":"题目","summary":"摘要","sentenceIDs":["S1"]}],"ignoredSentenceIDs":[]}
    ```
    """
    let draft = try TopicDigestPrompt.parseDraft(from: fenced)
    check("解析带 Markdown 代码块的 JSON", draft.topics.first?.title == "题目" && draft.topics.first?.actionItems == nil)
    let noisy = "好的，结果如下：{\"topics\":[{\"title\":\"T\",\"summary\":\"S\",\"sentenceIDs\":[\"S1\"],\"actionItems\":[]}]} 以上。"
    check("解析前后带说明文字的 JSON", (try? TopicDigestPrompt.parseDraft(from: noisy))?.topics.count == 1)
    check("非法 JSON 抛出解析错误", {
        do { _ = try TopicDigestPrompt.parseDraft(from: "not json"); return false }
        catch { return true }
    }())
}

do {
    let prompt = TopicDigestPrompt.userPrompt(sentences: sentences, calendar: calendar)
    check("提示词包含所有句子编号", sentences.allSatisfy { prompt.contains("[\($0.id)]") })
    check("提示词标明说话人区分我和其他人", prompt.contains("我：") && prompt.contains("同事A："))
}

// 服务层：两阶段整理（逐句标签分段 → 单话题内容）。假模型按 user 提示词里的阶段标记分流。
struct FakeModel: TopicLanguageModel {
    let modelID = "fake-local-llm"
    let response: String
    func complete(system: String, user: String) async throws -> String { response }
}

/// 按输入内容生成回复的测试模型（旧接口，只返回固定 user 的响应）。
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var items: [String] = []

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var recorded: [String] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    func bump() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    func record(_ text: String) {
        lock.lock()
        value += 1
        items.append(text)
        lock.unlock()
    }
}

struct ScriptedModel: TopicLanguageModel {
    let modelID = "scripted-model"
    let respond: @Sendable (String) -> String
    func complete(system: String, user: String) async throws -> String { respond(user) }
}

/// 两阶段假模型：按提示词阶段标记分流；可选记录收到的 schema 以便断言约束解码接入。
final class SchemaCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(stage: String, schema: String?)] = []
    func add(stage: String, schema: String?) {
        lock.lock()
        entries.append((stage, schema))
        lock.unlock()
    }
    var all: [(stage: String, schema: String?)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

struct TwoStageModel: TopicLanguageModel {
    let modelID = "two-stage-fake"
    /// 分段阶段：user 提示 → {"labels":[...]} 文本
    let segment: @Sendable (String) -> String
    /// 内容阶段：user 提示 → {"title","summary","actionItems"} 文本
    let content: @Sendable (String) -> String
    var capture: SchemaCapture? = nil

    func complete(system: String, user: String) async throws -> String {
        try await complete(system: system, user: user, jsonSchema: nil)
    }

    func complete(system: String, user: String, jsonSchema: String?) async throws -> String {
        let isSegment = user.hasPrefix(TopicDigestPrompt.segmentationMarker)
        capture?.add(stage: isSegment ? "segment" : "content", schema: jsonSchema)
        if isSegment { return segment(user) }
        return content(user)
    }
}

/// 从提示词里按 "[S1]" 形式提取短编号（保持顺序）。
func promptShortIDs(_ user: String) -> [String] {
    var ids: [String] = []
    for line in user.split(separator: "\n") where line.hasPrefix("[S") {
        guard let close = line.firstIndex(of: "]") else { continue }
        let id = String(line[line.index(after: line.startIndex)..<close])
        if !ids.contains(id) { ids.append(id) }
    }
    return ids
}

func labelsJSON(_ labels: [String]) -> String {
    "{\"labels\":[\(labels.map { "\"\($0)\"" }.joined(separator: ","))]}"
}

func contentJSON(title: String, summary: String, actions: [String] = []) -> String {
    let list = actions.isEmpty ? "[]" : "[" + actions.joined(separator: ",") + "]"
    return "{\"title\":\"\(title)\",\"summary\":\"\(summary)\",\"actionItems\":\(list)}"
}

do {
    let capture = SchemaCapture()
    let model = TwoStageModel(
        segment: { user in
            // 8 句：S1–S4 话题甲（S5/S6 午饭寒暄忽略），S7–S8 话题乙
            let count = promptShortIDs(user).count
            let base = ["N", "K", "K", "K", "I", "I", "N", "K"]
            let labels = count == base.count ? base : Array(repeating: count > 0 ? "N" : "K", count: count)
            return labelsJSON(labels)
        },
        content: { user in
            if user.contains("门店名单") {
                return contentJSON(
                    title: "门店试点名单",
                    summary: "北京五家门店，周五前发名单。",
                    actions: ["{\"text\":\"周五前发名单\",\"evidenceSentenceIDs\":[\"S4\"],\"deadlineText\":\"周五之前\"}"]
                )
            }
            return contentJSON(title: "午饭和报价", summary: "聊了午饭，并提到供应商合同报价。")
        },
        capture: capture
    )
    let digest = try await TopicDigestService.organize(sentences: sentences, model: model, calendar: calendar)
    check("TopicDigestService 同一场连续对话只生成 1 个话题并记录模型 ID",
          digest.topics.count == 1 && digest.modelID == "two-stage-fake"
          && digest.topics.first?.title == "门店试点名单",
          "topics=\(digest.topics.map(\.title))")
    check("同一话题内的 1 条待办保留；有实词的句子即使模型标 I 也留在话题里",
          digest.topics.first?.actionItems.count == 1
          && digest.topics.first?.sentenceIDs == sentences.map(\.id)
          && (digest.ignoredSentenceIDs ?? []).isEmpty,
          "actions=\(String(describing: digest.topics.first?.actionItems.count)) ids=\(String(describing: digest.topics.first?.sentenceIDs)) ignored=\(String(describing: digest.ignoredSentenceIDs))")
    let captured = capture.all
    check("保留/忽略阶段每个窗口都传入约束 schema（固定长度标签数组，仅 K/I）",
          captured.filter { $0.stage == "segment" }.allSatisfy { ($0.schema ?? "").contains("\"minItems\": 8") && ($0.schema ?? "").contains("\"enum\": [\"K\", \"I\"]") },
          "\(captured.map { $0.stage })")
    check("内容阶段传入固定内容 schema",
          captured.filter { $0.stage == "content" }.count == 1
          && captured.filter { $0.stage == "content" }.allSatisfy { ($0.schema ?? "").contains("\"actionItems\"") && ($0.schema ?? "").contains("\"evidenceSentenceIDs\"") })
}

do {
    // 全部句子标 I：纯寒暄才真的忽略；含实词的句子由确定性兜底保留，不把内容丢掉
    let log = CallLog()
    let contentLog = CallLog()
    let model = TwoStageModel(
        segment: { user in
            log.record(user)
            let count = promptShortIDs(user).count
            return labelsJSON(Array(repeating: "I", count: count))
        },
        content: { user in
            contentLog.record(user)
            return contentJSON(title: "安排", summary: "这是一个话题。")
        }
    )
    do {
        let filler = [sentence("F1", "嗯。", at: base), sentence("F2", "好的，谢谢！", at: base.addingTimeInterval(5))]
        let digest = try await TopicDigestService.organize(sentences: filler, model: model, calendar: calendar)
        check("全 I 且都是纯寒暄：全部忽略且不生成内容",
              log.count == 1 && contentLog.count == 0
              && digest.topics.isEmpty
              && Set(digest.ignoredSentenceIDs ?? []) == Set(["F1", "F2"]),
              "seg=\(log.count) content=\(contentLog.count) ignored=\(digest.ignoredSentenceIDs ?? [])")
    } catch {
        check("全 I 且都是纯寒暄：全部忽略且不生成内容", false, "\(error)")
    }
    do {
        let contentLog2 = CallLog()
        let model2 = TwoStageModel(
            segment: { user in labelsJSON(Array(repeating: "I", count: promptShortIDs(user).count)) },
            content: { user in
                contentLog2.record(user)
                return contentJSON(title: "门店试点", summary: "北京先选五家门店。")
            }
        )
        let digest = try await TopicDigestService.organize(sentences: [sentences[0], sentences[1]], model: model2, calendar: calendar)
        check("全 I 但句子含实词：确定性保留为同一话题并生成内容",
              contentLog2.count == 1 && digest.topics.count == 1
              && digest.topics.first?.sentenceIDs == [sentences[0].id, sentences[1].id]
              && (digest.ignoredSentenceIDs ?? []).isEmpty,
              "content=\(contentLog2.count) topics=\(digest.topics.map(\.sentenceIDs)) ignored=\(String(describing: digest.ignoredSentenceIDs))")
    } catch {
        check("全 I 但句子含实词：确定性保留为同一话题并生成内容", false, "\(error)")
    }

    // 分段标签数量不对：一直重试到上限后抛解析错误
    let badLog = CallLog()
    var small = TopicDigestBudget()
    small.maxAttempts = 2
    let badLabels = TwoStageModel(
        segment: { user in
            badLog.record(user)
            return labelsJSON(["N"])
        },
        content: { _ in contentJSON(title: "T", summary: "S") }
    )
    // 窗口里含纯寒暄候选（「嗯。」）才会真正调模型，验证标签数量不符的重试上限
    let badSentences = sentences + [sentence("F0", "嗯。", at: base.addingTimeInterval(130))]
    do {
        _ = try await TopicDigestService.organize(sentences: badSentences, model: badLabels, calendar: calendar, budget: small)
        check("分段标签数量不符重试耗尽后抛解析错误", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .parsing = error {
            check("分段标签数量不符重试耗尽后抛解析错误", badLog.count == 2, "calls=\(badLog.count)")
        } else {
            check("分段标签数量不符重试耗尽后抛解析错误", false, "实际 \(error)")
        }
    } catch {
        check("分段标签数量不符重试耗尽后抛解析错误", false, "\(error)")
    }
}

do {
    // 不再有「空话题草稿」路径；空输入在入口就被拒绝
    do {
        _ = try await TopicDigestService.organize(sentences: [], model: FakeModel(response: "{}"), calendar: calendar)
        check("空输入被服务层拦截", false, "应抛错")
    } catch let error as TopicDigestError {
        check("空输入被服务层拦截", error == .emptyTopics, "\(error)")
    } catch {
        check("空输入被服务层拦截", false, "\(error)")
    }
}

print()
print("---------------------------------------------")
print("话题时间线展示（TopicTimelineLayout）")

do {
    let digest = try TopicDigestValidator.validate(draft: validDraft, sentences: sentences, modelID: "m")
    let day = date(2026, 12, 17, 0, 0)
    let snapshot = TopicTimelineLayout.snapshot(for: day, sentences: sentences, digest: digest, calendar: calendar)
    check("时间线展示 2 个话题", snapshot.topics.count == 2, "\(snapshot.topics.count)")
    check("话题统计只数自己承诺式待办项", snapshot.topicCount == 2 && snapshot.actionCount == 2,
          "topics=\(snapshot.topicCount) actions=\(snapshot.actionCount)")
    check("话题起止时间按句子的真实时间",
          snapshot.topics.first?.startAt == base && snapshot.topics.first?.endAt == base.addingTimeInterval(17),
          "\(String(describing: snapshot.topics.first))")
    check("有待办的话题都显示待办区", snapshot.topics.allSatisfy(\.showsActionSection)
          && snapshot.topics[1].actionItems.first?.text == "明天下午确认最终报价")
    let noActionDraft = TopicDigestDraft(topics: [
        TopicDraft(title: "只有闲聊", summary: "没有待办", sentenceIDs: sentences.map(\.id))
    ])
    let noActionDigest = try TopicDigestValidator.validate(draft: noActionDraft, sentences: sentences, modelID: "m")
    let noActionSnapshot = TopicTimelineLayout.snapshot(for: day, sentences: sentences, digest: noActionDigest, calendar: calendar)
    check("确实没有待办时不显示待办区", noActionSnapshot.actionCount == 0
          && noActionSnapshot.topics.allSatisfy { !$0.showsActionSection })
    check("说话人去重保序", snapshot.topics[0].speakers == ["同事A", "我"], "\(snapshot.topics[0].speakers)")

    // 损坏的旧 digest：某话题句子全部找不到 → 不硬拼、标记过期
    let partial = ConversationDigest(modelID: "m", topics: [
        ConversationTopic(id: "t-old", order: 0, title: "旧话题", summary: "旧摘要", sentenceIDs: ["S-OLD"], actionItems: [])
    ], sourceFingerprint: "different")
    let partialSnapshot = TopicTimelineLayout.snapshot(for: day, sentences: sentences, digest: partial, calendar: calendar)
    check("找不到句子的话题不凭空展示", partialSnapshot.topics.isEmpty && partialSnapshot.isStale)
}

// MARK: - Round 1 整改回归（R05/R06/R07/R09/R13/R14）

print()
print("---------------------------------------------")
print("整改回归：时间边界、异常片序、语义证据、窗口合并")

do {
    let t0 = date(2026, 12, 17, 10, 0)
    let span1 = MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t0)
    let span2 = MediaTimeSpan(mediaStart: 120, mediaEnd: 300, wallStart: date(2026, 12, 17, 10, 5))
    let timeline = ConversationTimeline(spans: [span1, span2])
    check("静默恢复句首恰在边界120s归后一段10:05",
          timeline.wallTime(forMediaOffset: 120) == date(2026, 12, 17, 10, 5),
          "\(String(describing: timeline.wallTime(forMediaOffset: 120)))")
    check("最后终点300s归最后一段 wallEnd 10:08",
          timeline.wallTime(forMediaOffset: 300) == date(2026, 12, 17, 10, 8))
    check("第一段内部119.9s仍在10:01:59.9",
          close(timeline.wallTime(forMediaOffset: 119.9)?.timeIntervalSince(t0) ?? -1, 119.9))
    check("负媒体起点被过滤",
          ConversationTimeline(spans: [
            MediaTimeSpan(mediaStart: -5, mediaEnd: 5, wallStart: t0),
            span1
          ]).spans.count == 1)
    check("重叠 span 被过滤",
          ConversationTimeline(spans: [
            span1,
            MediaTimeSpan(mediaStart: 110, mediaEnd: 200, wallStart: t0.addingTimeInterval(110))
          ]).spans.count == 1)
}

do {
    let sid = UUID()
    let t = date(2026, 12, 17, 9, 0)
    func seg(_ id: String, _ seq: Int?) -> SegmentDescriptor {
        SegmentDescriptor(id: id, startedAt: t, duration: 10, bytes: 100, sessionID: sid, sequence: seq)
    }
    let dup = AssembledSession(key: "k", sessionID: sid, segments: [seg("a", 0), seg("b", 0), seg("c", 1)])
    let dupIntegrity = ConversationSessionAssembler.integrity(of: dup)
    check("重复片序被报告且不崩溃", dupIntegrity.duplicates == [0] && dupIntegrity.hasIssue,
          "\(dupIntegrity)")
    let missingFirst = AssembledSession(key: "k", sessionID: sid, segments: [seg("a", 2), seg("b", 3)])
    check("缺首片（从2开始）报告缺0、1",
          ConversationSessionAssembler.missingSequences(in: missingFirst) == [0, 1],
          "\(ConversationSessionAssembler.missingSequences(in: missingFirst))")
    let neg = AssembledSession(key: "k", sessionID: sid, segments: [seg("a", -1), seg("b", 0)])
    check("负片序标记异常", ConversationSessionAssembler.integrity(of: neg).hasInvalidOrder)
    let huge = AssembledSession(key: "k", sessionID: sid, segments: [seg("a", 0), seg("b", Int.max)])
    check("超大跨度/溢出标记异常且无崩溃", ConversationSessionAssembler.integrity(of: huge).hasInvalidOrder)
    let noSeq = AssembledSession(key: "k", sessionID: sid, segments: [seg("a", nil), seg("b", 0)])
    check("有会话号却缺 sequence 标记异常", ConversationSessionAssembler.integrity(of: noSeq).hasInvalidOrder)
    let status = dup.topicSessionStatus()
    check("会话状态转成完整性提示", status.hasCompletenessIssue && (status.note ?? "").contains("重复"),
          "\(String(describing: status.note))")
    let legacy = AssembledSession(key: "l", sessionID: nil, segments: [SegmentDescriptor(id: "x", startedAt: t, duration: 1, bytes: 1)])
    check("旧协议标记 legacy 并生成提示", legacy.topicSessionStatus().isLegacy && legacy.topicSessionStatus().note != nil)
}

do {
    // 输入句子 ID 重复：明确抛错，不崩
    let dupSentences = [
        sentence("DUP", "我周五发名单。", at: base),
        sentence("DUP", "我周六发名单。", at: base.addingTimeInterval(5))
    ]
    do {
        _ = try TopicDigestValidator.validate(
            draft: TopicDigestDraft(topics: [TopicDraft(title: "名单", summary: "讨论发名单", sentenceIDs: ["DUP"])]),
            sentences: dupSentences, modelID: "m"
        )
        check("重复输入句子 ID 抛出可处理错误", false, "应抛错")
    } catch let error as TopicDigestError {
        check("重复输入句子 ID 抛出可处理错误", error == .duplicateSentence(sentenceID: "DUP"), "\(error)")
    }

    // 非连续话题 A、B、A 被拒绝
    do {
        _ = try TopicDigestValidator.validate(
            draft: TopicDigestDraft(topics: [
                TopicDraft(title: "第一件", summary: "讨论第一件", sentenceIDs: ["S1", "S3"]),
                TopicDraft(title: "第二件", summary: "讨论第二件", sentenceIDs: ["S2"])
            ], ignoredSentenceIDs: ["S4", "S5", "S6", "S7", "S8"]),
            sentences: sentences, modelID: "m"
        )
        check("跳开别的话题的句子拼话题被拒绝", false, "应抛错")
    } catch let error as TopicDigestError {
        check("跳开别的话题的句子拼话题被拒绝",
              error == .nonContiguousTopic(topicIndex: 0, sentenceID: "S2"), "\(error)")
    }

    // 全部是寒暄：合法空话题
    do {
        let mint = try TopicDigestValidator.validate(
            draft: TopicDigestDraft(topics: [], ignoredSentenceIDs: sentences.map(\.id)),
            sentences: sentences, modelID: "m"
        )
        check("全部句子都是寒暄时允许空话题", mint.topics.isEmpty && mint.ignoredSentenceIDs.count == sentences.count)
    } catch {
        check("全部句子都是寒暄时允许空话题", false, "\(error)")
    }

    // 算法版本 / 估算标记进入过期判定
    let baseDigest = try TopicDigestValidator.validate(draft: validDraft, sentences: sentences, modelID: "m")
    let oldAlgorithm = ConversationDigest(
        algorithmVersion: 99, modelID: "m", topics: baseDigest.topics,
        ignoredSentenceIDs: baseDigest.ignoredSentenceIDs,
        sourceFingerprint: baseDigest.sourceFingerprint
    )
    check("算法版本变化视为过期", oldAlgorithm.isStale(for: sentences))
    let estimated = sentences.map { s in
        TranscriptSentence(id: s.id, audioSegmentID: s.audioSegmentID, audioOffset: s.audioOffset,
                           audioDuration: s.audioDuration, text: s.text, wallTime: s.wallTime,
                           isTimeEstimated: true, speaker: s.speaker)
    }
    check("估算时间标记变化让指纹失效", baseDigest.isStale(for: estimated))
    check("排序后话题 order 与 id 重新编号",
          baseDigest.topics.enumerated().allSatisfy { $0.element.order == $0.offset }
          && baseDigest.topics[0].id.hasPrefix("t-0-"))
}

do {
    // R13：否定/未确定、对方主体、疑问证据、期限/摘要无依据
    func rejectAction(_ name: String, _ sentences: [TranscriptSentence], _ action: TopicActionDraft,
                      summary: String = "讨论这件事", mustContain: String) {
        let draft = TopicDigestDraft(topics: [
            TopicDraft(title: "这件事", summary: summary, sentenceIDs: sentences.map(\.id), actionItems: [action])
        ])
        do {
            _ = try TopicDigestValidator.validate(draft: draft, sentences: sentences, modelID: "m")
            check(name, false, "应抛 actionUnsupportedEvidence")
        } catch let error as TopicDigestError {
            if case .actionUnsupportedEvidence(_, _, let reason) = error {
                check(name, reason.contains(mustContain), "实际原因：\(reason)")
            } else {
                check(name, false, "实际错误：\(error)")
            }
        } catch {
            check(name, false, "非预期错误：\(error)")
        }
    }

    let neg = [sentence("N1", "我周五不一定能发。", at: base)]
    rejectAction("否定/未确定原话不能生成待办", neg,
                 TopicActionDraft(text: "周五前发名单", evidenceSentenceIDs: ["N1"], deadlineText: "周五"),
                 mustContain: "否定或未确定")

    let other = [sentence("O1", "对方说明天回复报价。", at: base, speaker: .other(name: "张总"))]
    rejectAction("对方的话不能记成我的待办", other,
                 TopicActionDraft(text: "明天回复报价", evidenceSentenceIDs: ["O1"], deadlineText: "明天"),
                 mustContain: "对方")

    let question = [sentence("Q1", "周五能发名单吗？", at: base, speaker: .me)]
    rejectAction("只有疑问句不能当承诺", question,
                 TopicActionDraft(text: "周五前发名单", evidenceSentenceIDs: ["Q1"], deadlineText: "周五"),
                 mustContain: "没有明确答应")

    let ok = [sentence("K1", "可以，我周五之前发名单。", at: base, speaker: .me)]
    rejectAction("期限在原话找不到依据被拒绝", ok,
                 TopicActionDraft(text: "周五前发名单", evidenceSentenceIDs: ["K1"], deadlineText: "下周三"),
                 mustContain: "期限")

    let summaryCase = [sentence("M1", "我周五之前发名单。", at: base, speaker: .me)]
    do {
        _ = try TopicDigestValidator.validate(draft: TopicDigestDraft(topics: [
            TopicDraft(title: "发名单", summary: "下周三再提醒一次", sentenceIDs: ["M1"])
        ]), sentences: summaryCase, modelID: "m")
        check("摘要里原话没有的时间被拒绝", false, "应抛错")
    } catch let error as TopicDigestError {
        check("摘要里原话没有的时间被拒绝",
              error == .summaryUnsupportedToken(topicIndex: 0, token: "下周"), "\(error)")
    }

    // 合法待办仍然通过
    do {
        let digest = try TopicDigestValidator.validate(draft: TopicDigestDraft(topics: [
            TopicDraft(title: "发名单", summary: "周五之前发名单", sentenceIDs: ["K1"],
                       actionItems: [TopicActionDraft(text: "周五前发名单", evidenceSentenceIDs: ["K1"], deadlineText: "周五之前")])
        ]), sentences: ok, modelID: "m")
        check("有明确承诺且期限有据的待办仍通过", digest.topics.first?.actionItems.count == 1)
    } catch {
        check("有明确承诺且期限有据的待办仍通过", false, "\(error)")
    }
}

do {
    // 严格 JSON 解析：字符串内的花括号、多对象/尾随说明
    let nested = "说明 {\"topics\":[{\"title\":\"A } B\",\"summary\":\"含 } 和 \\\" 引号的摘要\",\"sentenceIDs\":[\"S1\"]}]} 结束"
    let nestedDraft = try TopicDigestPrompt.parseDraft(from: nested)
    check("字符串内的花括号不影响 JSON 提取", nestedDraft.topics.first?.title == "A } B")
    let multiple = "{\"topics\":[{\"title\":\"T1\",\"summary\":\"s\",\"sentenceIDs\":[\"S1\"]}]} {\"topics\":[]}"
    let first = try TopicDigestPrompt.parseDraft(from: multiple)
    check("多个 JSON 对象只取第一个完整对象", first.topics.first?.title == "T1")
}

do {
    // 短编号 S1… 与真实句子 ID 的映射
    let real = [
        sentence("seg-A#r2#0", "北京先选五家。", at: base),
        sentence("seg-A#r2#1", "可以，我周五之前发给你。", at: base.addingTimeInterval(5))
    ]
    let prompt = TopicDigestPrompt.userPrompt(sentences: real, calendar: calendar)
    check("提示词使用短编号 S1/S2 且不暴露真实 ID",
          prompt.contains("[S1]") && prompt.contains("[S2]") && !prompt.contains("seg-A#r2#0"))
    let draft = try TopicDigestPrompt.parseDraft(from: """
    {"topics":[{"title":"门店名单","summary":"北京先选五家，周五前发名单。","sentenceIDs":["S1","S2"],"actionItems":[{"text":"周五前发名单","evidenceSentenceIDs":["S2"],"deadlineText":"周五之前"}]}]}
    """)
    let mapped = TopicDigestPrompt.mapDraftIDs(draft, sentences: real)
    check("短编号映射回真实句子 ID",
          mapped.topics.first?.sentenceIDs == ["seg-A#r2#0", "seg-A#r2#1"]
          && mapped.topics.first?.actionItems?.first?.evidenceSentenceIDs == ["seg-A#r2#1"])
    let serviceDigest = try await TopicDigestService.organize(
        sentences: real,
        model: TwoStageModel(
            segment: { _ in labelsJSON(["N", "K"]) },
            content: { _ in
                contentJSON(
                    title: "门店名单",
                    summary: "北京先选五家，周五前发名单。",
                    actions: ["{\"text\":\"周五前发名单\",\"evidenceSentenceIDs\":[\"S2\"],\"deadlineText\":\"周五之前\"}"]
                )
            }
        ),
        calendar: calendar
    )
    check("服务层端到端把短编号映射回真实句子 ID，再生成并校验内容",
          serviceDigest.topics.first?.sentenceIDs == ["seg-A#r2#0", "seg-A#r2#1"]
          && serviceDigest.topics.first?.actionItems.first?.evidenceSentenceIDs == ["seg-A#r2#1"],
          "\(String(describing: serviceDigest.topics.first))")
}

do {
    // 2026-12-21 提速回归：无纯寒暄候选的窗口跳过模型；含纯寒暄候选的窗口仍交给模型裁决
    let mixed = [
        sentence("B1", "我周五前把名单发给你。", at: base),
        sentence("B2", "嗯。", at: base.addingTimeInterval(5))
    ]
    let minLog = CallLog()
    let contentLog = CallLog()
    let minModel = TwoStageModel(
        segment: { user in
            minLog.record(user)
            return labelsJSON(Array(repeating: "I", count: promptShortIDs(user).count))
        },
        content: { user in
            contentLog.record(user)
            return contentJSON(title: "发名单", summary: "我周五前把名单发给你。")
        }
    )
    let minDigest = try await TopicDigestService.organize(sentences: mixed, model: minModel, calendar: calendar)
    check("含纯寒暄候选的窗口仍调模型，且只忽略纯寒暄、保留有内容句",
          minLog.count == 1 && contentLog.count == 1
          && minDigest.topics.first?.sentenceIDs == ["B1"]
          && minDigest.ignoredSentenceIDs == ["B2"],
          "seg=\(minLog.count) content=\(contentLog.count) topics=\(minDigest.topics.map(\.sentenceIDs)) ignored=\(String(describing: minDigest.ignoredSentenceIDs))")

    // 预算默认值调整后：120 句×90 字的长输入在默认预算下分窗/分段数量应远小于旧口径（旧口径 120 句要 30+ 段）
    var fastBudget = TopicDigestBudget()
    check("默认窗口/内容预算改为 4000 与 360/180",
          fastBudget.maxWindowCharacters == 4000
          && fastBudget.reservedOutputCharacters == 360
          && fastBudget.reservedFeedbackCharacters == 180)
    let bulk = (0..<120).map { index in
        sentence("L\(index)", String(repeating: "讲", count: 90), at: base.addingTimeInterval(Double(index) * 5))
    }
    let fastWindows = TopicDigestService.makeWindows(sentences: bulk, budget: fastBudget)
    let fastChunks = TopicDigestService.contentChunks(sentences: bulk, notes: [], budget: fastBudget)
    check("120 句长输入默认预算下分窗与内容分段均 ≤ 7",
          fastWindows.count <= 7 && fastChunks.count <= 7,
          "windows=\(fastWindows.count) chunks=\(fastChunks.count)")
}

do {
    // 预算切窗：完整请求字符预算（系统指令 + 输出/反馈预留 + 完整性提示 + 原话行）并保留重叠
    let longSentences = (0..<6).map { index in
        sentence("L\(index)", String(repeating: "讲", count: 30), at: base.addingTimeInterval(Double(index) * 5))
    }
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 10
    budget.overlapSentences = 1
    budget.reservedOutputCharacters = 100
    budget.reservedFeedbackCharacters = 50
    let overhead = TopicDigestPrompt.requestOverheadCharacters(notes: [], budget: budget)
    // 给 2 行原话留出空间：总预算 = 固定开销 + 130，单行 60 字 → 每窗 2 句
    let totalBudget = overhead + 130
    budget.maxWindowCharacters = totalBudget
    let windows = TopicDigestService.makeWindows(sentences: longSentences, budget: budget)
    check("长输入按完整请求预算分成多个窗口", windows.count > 1, "窗口数 \(windows.count) overhead=\(overhead)")
    let windowChars = windows.map { window in
        window.reduce(0) { $0 + TopicDigestPrompt.lineCharacterCount(for: $1, budget: budget) }
    }
    check("每窗原话行 + 系统指令/输出/反馈预留不超总预算",
          windowChars.allSatisfy { $0 + overhead <= totalBudget },
          "窗口字数 \(windowChars) overhead \(overhead) total \(totalBudget)")
    check("相邻窗口保留重叠句子", windows.count >= 2 && windows[1].first?.id == windows[0].last?.id)
    let prompt = TopicDigestPrompt.userPrompt(sentences: [longSentences[0]], calendar: calendar, budget: budget)
    check("长句不被截断（全文进入提示词）", prompt.contains(String(repeating: "讲", count: 30)))
}

do {
    // 跨窗口同一话题合并：共享重叠句的话题并成一个，按合并后的全部原话生成一份内容
    let chat = [
        sentence("W1", "主题甲：周五前发名单。", at: base),
        sentence("W2", "主题甲：北京选五家。", at: base.addingTimeInterval(5)),
        sentence("W3", "主题乙：明天下午确认报价。", at: base.addingTimeInterval(1200)),
        sentence("W4", "主题乙：供应商周四前发报价。", at: base.addingTimeInterval(1205)),
        sentence("W5", "主题乙：付款周期再确认。", at: base.addingTimeInterval(1210))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    budget.maxWindowCharacters = 4000
    let segLog = CallLog()
    let contentLog = CallLog()
    let windowModel = TwoStageModel(
        segment: { user in
            segLog.record(user)
            let lines = user.split(separator: "\n").filter { $0.hasPrefix("[S") }
            var labels: [String] = []
            var previousKind: String?
            for line in lines {
                let kind = line.contains("主题甲") ? "甲" : (line.contains("主题乙") ? "乙" : "其他")
                labels.append(kind == previousKind ? "K" : "N")
                previousKind = kind
            }
            return labelsJSON(labels)
        },
        content: { user in
            contentLog.record(user)
            if user.contains("主题甲") {
                return contentJSON(title: "主题甲", summary: "围绕主题甲作出安排。")
            }
            return contentJSON(title: "主题乙", summary: "围绕主题乙确认报价。")
        }
    )
    let merged = try await TopicDigestService.organize(sentences: chat, model: windowModel, calendar: calendar, budget: budget)
    check("同一场对话跨窗口仍归并为 1 个连续话题；间隔超过阈值才拆成另一场对话",
          merged.topics.map(\.title) == ["主题甲", "主题乙"]
          && merged.topics[0].sentenceIDs == ["W1", "W2"]
          && merged.topics[1].sentenceIDs == ["W3", "W4", "W5"],
          "\(merged.topics.map { ($0.title, $0.sentenceIDs) })")
    check("无纯寒暄候选时跳过识别模型，逐话题各生成一次内容且只带本话题原话",
          segLog.count == 0 && contentLog.count == 2
          && (contentLog.recorded.first ?? "").contains("主题甲：周五前发名单")
          && (contentLog.recorded.first ?? "").contains("主题甲：北京选五家")
          && !(contentLog.recorded.first ?? "").contains("主题乙"),
          "seg=\(segLog.count) content=\(contentLog.count)")
    check("跨窗话题的内容提示包含前后两个窗口的原话",
          (contentLog.recorded.last ?? "").contains("主题乙：明天下午确认报价")
          && (contentLog.recorded.last ?? "").contains("主题乙：付款周期再确认"),
          "content=\(contentLog.recorded.last?.suffix(120) ?? "")")

    // 内容首次输出不是合法 JSON → 带反馈重试一次后成功
    let parseLog = CallLog()
    var small = TopicDigestBudget()
    small.maxAttempts = 2
    let retryModel = TwoStageModel(
        segment: { _ in labelsJSON(["N", "K"]) },
        content: { user in
            parseLog.record(user)
            if parseLog.count == 1 { return "不是 JSON" }
            return contentJSON(title: "主题甲", summary: "讨论周五前发名单。")
        }
    )
    let retried = try await TopicDigestService.organize(
        sentences: [chat[0], chat[1]], model: retryModel, calendar: calendar, budget: small
    )
    check("内容解析失败后按反馈重试一次并成功",
          retried.topics.count == 1 && retried.topics[0].title == "主题甲"
          && parseLog.count == 2
          && (parseLog.recorded.last ?? "").contains("上次输出问题"),
          "calls=\(parseLog.count)")

    // 内容首次摘要出现原话没有的时间 → 证据校验失败，带反馈重试一次后成功
    let validationLog = CallLog()
    let validationModel = TwoStageModel(
        segment: { _ in labelsJSON(["N", "K"]) },
        content: { user in
            validationLog.record(user)
            if validationLog.count == 1 {
                return contentJSON(title: "主题甲", summary: "约定下周三发名单。")
            }
            return contentJSON(title: "主题甲", summary: "约定周五前发名单。")
        }
    )
    let validationRetried = try await TopicDigestService.organize(
        sentences: [chat[0], chat[1]], model: validationModel, calendar: calendar, budget: small
    )
    check("内容校验失败后按反馈重试一次并成功",
          validationRetried.topics.count == 1
          && validationRetried.topics[0].summary == "约定周五前发名单。"
          && validationLog.count == 2
          && (validationLog.recorded.last ?? "").contains("上次输出问题")
          && (validationLog.recorded.last ?? "").contains("原话没有"),
          "calls=\(validationLog.count)")

    // 内容始终不合格（非 JSON）且从未解析成功 → 耗尽重试后抛出解析错误
    var once = TopicDigestBudget()
    once.maxAttempts = 2
    let alwaysBadLog = CallLog()
    let alwaysBad = TwoStageModel(
        segment: { _ in labelsJSON(["N", "K"]) },
        content: { user in
            alwaysBadLog.record(user)
            return "仍然不是合法 JSON"
        }
    )
    do {
        _ = try await TopicDigestService.organize(
            sentences: [chat[0], chat[1]], model: alwaysBad, calendar: calendar, budget: once
        )
        check("重试次数有限且耗尽后抛出错误", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .parsing = error {
            check("重试次数有限且耗尽后抛出错误", alwaysBadLog.count == 2, "calls=\(alwaysBadLog.count)")
        } else {
            check("重试次数有限且耗尽后抛出错误", false, "实际错误 \(error)")
        }
    } catch {
        check("重试次数有限且耗尽后抛出错误", false, "\(error)")
    }
}

// MARK: - Round 2 整改回归（N01–N05 / R06 / R09 / R13 / R14 / R01–R03）

print()
print("---------------------------------------------")
print("整改回归：句尾映射、输入校验、预算、跨窗核定、语义保护")

do {
    // R06：句子结尾独立映射（跨静默句尾不能句首+时长）
    let t0 = date(2026, 12, 17, 10, 0)
    let span1 = MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t0)
    let span2 = MediaTimeSpan(mediaStart: 120, mediaEnd: 180, wallStart: date(2026, 12, 17, 10, 7))
    let timeline = ConversationTimeline(spans: [span1, span2])
    check("跨静默句子结尾按第二段映射到 10:07:03",
          timeline.wallEndTime(forMediaOffset: 118, duration: 5) == date(2026, 12, 17, 10, 7, 3),
          "\(String(describing: timeline.wallEndTime(forMediaOffset: 118, duration: 5)))")
    check("句尾恰在静默开始边界归前一段终点 10:02:00",
          timeline.wallEndTime(forMediaOffset: 115, duration: 5) == date(2026, 12, 17, 10, 2, 0),
          "\(String(describing: timeline.wallEndTime(forMediaOffset: 115, duration: 5)))")
    check("边界前 0.0005s 不被 0.001 宽容区误判到下一段",
          timeline.wallTime(forMediaOffset: 119.9995) == t0.addingTimeInterval(119.9995),
          "\(String(describing: timeline.wallTime(forMediaOffset: 119.9995)))")
    let reversedWall = MediaTimeSpan(mediaStart: 120, mediaEnd: 180, wallStart: date(2026, 12, 17, 9, 50))
    check("墙上时间倒退的 span 被丢弃",
          ConversationTimeline(spans: [span1, reversedWall]).spans.count == 1)
    let estimatedEnd = AssembledSession.wallEndTime(
        for: SegmentDescriptor(id: "e", startedAt: t0, duration: 10, bytes: 1),
        mediaOffset: 2, duration: 1
    )
    check("缺 span 的句尾退回估算并标记", estimatedEnd.isEstimated && estimatedEnd.date == t0.addingTimeInterval(3))
}

do {
    // N01：跨窗口重复句子 ID 在服务入口就被拒绝，不进入合并崩溃
    let dup = [
        sentence("A", "我周五发名单。", at: base),
        sentence("B", "我周六整理方案。", at: base.addingTimeInterval(5)),
        sentence("C", "我周日确认报价。", at: base.addingTimeInterval(10)),
        sentence("A", "我周一发合同。", at: base.addingTimeInterval(15))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 0
    do {
        _ = try await TopicDigestService.organize(
            sentences: dup, model: ScriptedModel { _ in "{\"topics\":[]}" },
            calendar: calendar, budget: budget
        )
        check("跨窗重复 ID 返回可处理错误而不崩溃", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        check("跨窗重复 ID 返回可处理错误而不崩溃",
              error == .validation(.duplicateSentence(sentenceID: "A")), "\(error)")
    } catch {
        check("跨窗重复 ID 返回可处理错误而不崩溃", false, "非预期 \(error)")
    }

    // R14：输入时间顺序显式校验
    let reversed = [
        sentence("T1", "我周五发名单。", at: base.addingTimeInterval(30)),
        sentence("T2", "我周六整理方案。", at: base)
    ]
    do {
        _ = try await TopicDigestService.organize(
            sentences: reversed, model: ScriptedModel { _ in "{\"topics\":[]}" }, calendar: calendar
        )
        check("输入时间顺序倒退被拒绝", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .invalidInput(let id, let reason) = error {
            check("输入时间顺序倒退被拒绝", id == "T2" && reason.contains("顺序"), "\(error)")
        } else {
            check("输入时间顺序倒退被拒绝", false, "\(error)")
        }
    } catch {
        check("输入时间顺序倒退被拒绝", false, "\(error)")
    }
}

do {
    // R14：顶层 JSON 必须是对象，顶层数组不能被提取内部对象
    do {
        _ = try TopicDigestPrompt.parseDraft(from: "[{\"topics\":[],\"ignoredSentenceIDs\":[\"S1\"]}]")
        check("顶层 JSON 数组被拒绝", false, "应抛错")
    } catch let error as TopicDigestParseError {
        if case .invalidJSON(let message) = error {
            check("顶层 JSON 数组被拒绝", message.contains("顶层必须是 JSON 对象"), "\(message)")
        } else {
            check("顶层 JSON 数组被拒绝", false, "\(error)")
        }
    } catch {
        check("顶层 JSON 数组被拒绝", false, "\(error)")
    }
}

do {
    // N04：待办数量超上限/期限超长 → 先重试，仍超限则降级保留可用部分并写入复核提示
    let single = [sentence("B1", "我周五前把五份名单发给同事。", at: base)]
    let actions = (0..<7).map { _ in
        "{\"text\":\"周五前把名单发给同事\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"周五前\"}"
    }.joined(separator: ",")
    let sevenJSON = contentJSON(title: "发名单", summary: "周五前发名单。", actions: [actions])
    var budget = TopicDigestBudget()
    budget.maxAttempts = 2
    budget.maxActionsPerTopic = 6
    let counter = CallLog()
    let sevenModel = TwoStageModel(
        segment: { user in
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { _ in
            counter.bump()
            return sevenJSON
        }
    )
    let sevenDigest = try await TopicDigestService.organize(
        sentences: single, model: sevenModel, calendar: calendar, budget: budget
    )
    check("第七条待办超上限时先重试再降级保留前六条",
          counter.count == 2
          && sevenDigest.topics.first?.actionItems.count == 6
          && (sevenDigest.reviewNotes ?? []).contains(where: { $0.contains("超过单话题数量上限") }),
          "calls=\(counter.count) actions=\(sevenDigest.topics.first?.actionItems.count ?? -1) notes=\(String(describing: sevenDigest.reviewNotes))")

    let longDeadlineAction = "{\"text\":\"周五前发名单\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"下周五之前一定要把全部五份名单都发到每个人的邮箱里\"}"
    let longDeadlineJSON = contentJSON(title: "发名单", summary: "周五前发名单。", actions: [longDeadlineAction])
    budget.maxAttempts = 1
    let longModel = TwoStageModel(
        segment: { _ in labelsJSON(["N"]) },
        content: { _ in longDeadlineJSON }
    )
    let longDigest = try await TopicDigestService.organize(
        sentences: single, model: longModel, calendar: calendar, budget: budget
    )
    check("超长期限不被截断而是去掉期限表述并保留待办",
          longDigest.topics.first?.actionItems.count == 1
          && longDigest.topics.first?.actionItems.first?.deadlineText == nil
          && (longDigest.reviewNotes ?? []).contains(where: { $0.contains("去掉期限表述") }),
          "actions=\(String(describing: longDigest.topics.first?.actionItems)) notes=\(String(describing: longDigest.reviewNotes))")
}

do {
    // N05：重试反馈只含当前话题的短编号，不暴露内部真实句子 ID；成功后证据映射回真实 ID
    let real = [
        sentence("seg-A#r2#0", "我周五前发名单。", at: base),
        sentence("seg-A#r2#1", "我明天确认报价。", at: base.addingTimeInterval(5))
    ]
    var users: [String] = []
    let model = TwoStageModel(
        segment: { _ in labelsJSON(["N", "K"]) },
        content: { user in
            users.append(user)
            if users.count == 1 {
                return contentJSON(
                    title: "发名单",
                    summary: "周五前发名单。",
                    actions: ["{\"text\":\"明天确认报价\",\"evidenceSentenceIDs\":[\"S5\"]}"]
                )
            }
            return contentJSON(
                title: "发名单与报价",
                summary: "周五前发名单，明天确认报价。",
                actions: ["{\"text\":\"明天确认报价\",\"evidenceSentenceIDs\":[\"S2\"],\"deadlineText\":\"明天\"}"]
            )
        }
    )
    let digest = try await TopicDigestService.organize(sentences: real, model: model, calendar: calendar)
    let feedback = users.last ?? ""
    check("校验重试反馈只含短编号，不暴露真实句子 ID",
          feedback.contains("S5") && !feedback.contains("seg-A#r2"),
          "feedback=\(feedback.suffix(160))")
    check("重试成功后句子与待办证据映射回真实句子 ID",
          digest.topics.first?.sentenceIDs == ["seg-A#r2#0", "seg-A#r2#1"]
          && digest.topics.first?.actionItems.first?.evidenceSentenceIDs == ["seg-A#r2#1"])
}

do {
    // N03：跨窗合并后只生成一次内容，内容阶段看到的是合并后的全部原话（含后文撤回）
    let chat = [
        sentence("R1", "我周五前把名单发给你。", at: base),
        sentence("R2", "嗯，我记下了。", at: base.addingTimeInterval(5), speaker: .other(name: "同事")),
        sentence("R3", "算了，名单不用发了，先取消。", at: base.addingTimeInterval(10))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    budget.maxActionsPerTopic = 6
    let segLog = CallLog()
    let contentLog = CallLog()
    let model = TwoStageModel(
        segment: { user in
            segLog.record(user)
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { user in
            contentLog.record(user)
            if user.contains("先取消") {
                return contentJSON(title: "名单取消", summary: "原本我周五前发名单，后来决定取消，不再发名单。")
            }
            return contentJSON(title: "周五发名单", summary: "我周五前把名单发给你。")
        }
    )
    let digest = try await TopicDigestService.organize(sentences: chat, model: model, calendar: calendar, budget: budget)
    check("跨窗合并后内容阶段只调用一次且收到合并后的全部原话",
          segLog.count == 0 && contentLog.count == 1
          && (contentLog.recorded.first ?? "").contains("我周五前把名单发给你")
          && (contentLog.recorded.first ?? "").contains("名单不用发了，先取消"),
          "seg=\(segLog.count) content=\(contentLog.count)")
    check("后续撤回覆盖前窗承诺（最终无待办且摘要反映取消）",
          digest.topics.count == 1 && digest.topics[0].title == "名单取消"
          && digest.topics[0].actionItems.isEmpty
          && digest.topics[0].summary.contains("取消")
          && digest.topics[0].sentenceIDs == ["R1", "R2", "R3"],
          "\(digest.topics.map { ($0.title, $0.actionItems.count, $0.sentenceIDs) })")
}

do {
    // v4：模型把一场连续对话标成多个「新话题」也仍然归并为 1 个话题（谈 3 个问题也只算 1 个）
    let five = [
        sentence("M1", "我周五前把甲方案发给你。", at: base),
        sentence("M2", "先这样定下来。", at: base.addingTimeInterval(5)),
        sentence("M3", "我明天下午确认乙方案预算。", at: base.addingTimeInterval(10)),
        sentence("M4", "乙方案预算下周再谈。", at: base.addingTimeInterval(15)),
        sentence("M5", "那就先按这个来。", at: base.addingTimeInterval(20))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 4
    budget.overlapSentences = 3
    let segLog = CallLog()
    let contentLog = CallLog()
    let model = TwoStageModel(
        segment: { user in
            segLog.record(user)
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 % 2 == 0 ? "N" : "K" })
        },
        content: { user in
            contentLog.record(user)
            return contentJSON(title: "甲方案与乙方案安排", summary: "讨论甲方案发名单与乙方案预算确认。")
        }
    )
    let digest = try await TopicDigestService.organize(sentences: five, model: model, calendar: calendar, budget: budget)
    check("同一场连续对话即使模型逐句标 N 也归并为 1 个话题并只生成一次内容",
          digest.topics.count == 1
          && digest.topics[0].sentenceIDs == ["M1", "M2", "M3", "M4", "M5"]
          && digest.topics[0].title == "甲方案与乙方案安排"
          && contentLog.count == 1 && segLog.count == 0
          && (digest.reviewNotes ?? []).isEmpty,
          "topics=\(digest.topics.map { ($0.title, $0.sentenceIDs) }) seg=\(segLog.count) content=\(contentLog.count) notes=\(String(describing: digest.reviewNotes))")
}

do {
    // 内容多次校验不过（摘要编造时间 + 待办证据编号无效）→ 降级：标题/该保留的待办沿用，
    // 摘要改为原话摘录、无效待办略去，并在复核提示里写明，不让整天卡在失败
    let single = [sentence("X1", "我周五前发名单。", at: base)]
    var budget = TopicDigestBudget()
    budget.maxAttempts = 2
    let counter = CallLog()
    let model = TwoStageModel(
        segment: { user in
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { _ in
            counter.bump()
            return """
            {"title":"发名单","summary":"约定下周三把名单发出去。","actionItems":[{"text":"周五前发名单","evidenceSentenceIDs":["S1"],"deadlineText":"周五前"},{"text":"周六整理合同","evidenceSentenceIDs":["S2"]}]}
            """
        }
    )
    let digest = try await TopicDigestService.organize(sentences: single, model: model, calendar: calendar, budget: budget)
    let notes = digest.reviewNotes ?? []
    check("内容多次不过时摘要降级为原话摘录、无效待办略去、可用的待办保留",
          counter.count == 2
          && digest.topics.count == 1
          && digest.topics[0].title == "发名单"
          && digest.topics[0].summary == "我周五前发名单。"
          && digest.topics[0].actionItems.count == 1
          && digest.topics[0].actionItems[0].text == "周五前发名单",
          "summary=\(digest.topics.first?.summary ?? "") actions=\(String(describing: digest.topics.first?.actionItems))")
    check("降级内容写入复核提示",
          notes.contains(where: { $0.contains("原话摘录") })
          && notes.contains(where: { $0.contains("已略去") }),
          "notes=\(notes)")
}

do {
    // R13 补漏：否定/不负责/已完成/未知说话人无第一人称/动作对象不一致/数字边界/时间上下文
    func reject(_ name: String, _ text: String, action: TopicActionDraft, summary: String = "讨论安排",
                speaker: Speaker = .unknown, mustContain: String, deadlineCheck: Bool = true) {
        let list = [sentence("X1", text, at: base, speaker: speaker)]
        let draft = TopicDigestDraft(topics: [
            TopicDraft(title: "安排", summary: summary, sentenceIDs: ["X1"], actionItems: [action])
        ])
        do {
            _ = try TopicDigestValidator.validate(draft: draft, sentences: list, modelID: "m")
            check(name, false, "应抛错")
        } catch let error as TopicDigestError {
            if case .actionUnsupportedEvidence(_, _, let reason) = error {
                check(name, reason.contains(mustContain), "实际原因：\(reason)")
            } else {
                check(name, false, "实际错误：\(error)")
            }
        } catch {
            check(name, false, "\(error)")
        }
    }
    reject("「我不会发名单」不能生成发名单待办", "我不会发名单。",
           action: TopicActionDraft(text: "发名单", evidenceSentenceIDs: ["X1"]), mustContain: "否定或未确定")
    reject("「我不负责采购」不能生成采购待办", "我不负责采购。",
           action: TopicActionDraft(text: "负责采购", evidenceSentenceIDs: ["X1"]), mustContain: "否定或未确定")
    reject("「我已经发完了」不能生成待办", "我已经发完了。",
           action: TopicActionDraft(text: "发名单", evidenceSentenceIDs: ["X1"]), mustContain: "已经完成")
    reject("未知说话人「对方说明天回复」不能算我的待办", "对方说明天回复。",
           action: TopicActionDraft(text: "我明天回复", evidenceSentenceIDs: ["X1"], deadlineText: "明天"),
           speaker: .unknown, mustContain: "没有明确答应")
    reject("动作与原话不一致不能生成待办", "我准备开会。",
           action: TopicActionDraft(text: "提交采购合同", evidenceSentenceIDs: ["X1"]), mustContain: "对不上")
    reject("「下周五」不能当「周五」期限依据", "我下周五把方案发给你。",
           action: TopicActionDraft(text: "周五前发方案", evidenceSentenceIDs: ["X1"], deadlineText: "周五"),
           mustContain: "期限")

    let list = [sentence("N1", "预算是15万。", at: base)]
    do {
        _ = try TopicDigestValidator.validate(draft: TopicDigestDraft(topics: [
            TopicDraft(title: "预算", summary: "预算是5万。", sentenceIDs: ["N1"])
        ]), sentences: list, modelID: "m")
        check("「15万」不能作为「5万」摘要依据", false, "应抛错")
    } catch let error as TopicDigestError {
        check("「15万」不能作为「5万」摘要依据",
              error == .summaryUnsupportedToken(topicIndex: 0, token: "5"), "\(error)")
    }
}

do {
    // R11/R14：会话完整性指纹变化让 digest 过期
    let digest = try TopicDigestValidator.validate(
        draft: validDraft, sentences: sentences, modelID: "m", sessionStatusFingerprint: "fp-a"
    )
    check("会话完整性指纹一致时不过期", !digest.isStale(for: sentences, sessionStatusFingerprint: "fp-a"))
    check("会话完整性指纹变化时过期", digest.isStale(for: sentences, sessionStatusFingerprint: "fp-b"))
    let fingerprintA = TopicDigestFingerprint.make(statuses: [
        TopicSessionStatus(sessionID: "s1", missingSequences: [2])
    ])
    let fingerprintB = TopicDigestFingerprint.make(statuses: [
        TopicSessionStatus(sessionID: "s1", missingSequences: [2, 5])
    ])
    check("缺失片序变化改变会话完整性指纹", fingerprintA != fingerprintB)
    check("缺失片序压缩为区间", TopicSessionStatus.compressed([1, 2, 3, 5, 7, 8]) == "1–3、5、7–8",
          TopicSessionStatus.compressed([1, 2, 3, 5, 7, 8]))
}

// MARK: - Round 3 整改回归（X01 / X04 / R06 / R14）

print()
print("---------------------------------------------")
print("Round 3 回归：话题分组覆盖守恒、上下文失效、句尾越界、指纹安全")

do {
    // 跨窗重叠句拼接：三个窗口各自看到部分句子，重叠句把话题串成一个，覆盖守恒（每句恰好一次）
    let four = [
        sentence("G1", "我周五前把甲方案发给你。", at: base),
        sentence("G2", "好，先这样定。", at: base.addingTimeInterval(5)),
        sentence("G3", "还有乙方案预算下周再谈。", at: base.addingTimeInterval(10)),
        sentence("G4", "乙方案我明天确认。", at: base.addingTimeInterval(15))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    let segLog = CallLog()
    let contentLog = CallLog()
    let model = TwoStageModel(
        segment: { user in
            segLog.record(user)
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { user in
            contentLog.record(user)
            return contentJSON(title: "跨窗话题", summary: "讨论甲方案与乙方案安排。")
        }
    )
    let digest = try await TopicDigestService.organize(
        sentences: four, model: model, calendar: calendar, budget: budget
    )
    let covered = digest.topics.flatMap(\.sentenceIDs).sorted()
    check("跨窗拼接后每个句子恰好覆盖一次且话题唯一",
          digest.topics.map(\.title) == ["跨窗话题"]
          && covered == ["G1", "G2", "G3", "G4"]
          && (digest.ignoredSentenceIDs ?? []).isEmpty
          && digest.topics[0].actionItems.isEmpty,
          "titles=\(digest.topics.map(\.title)) covered=\(covered)")
    check("三个窗口无纯寒暄候选时跳过模型，合并后只生成一次内容",
          segLog.count == 0 && contentLog.count == 1
          && (contentLog.recorded.first ?? "").contains("乙方案我明天确认")
          && (contentLog.recorded.first ?? "").contains("我周五前把甲方案发给你"),
          "seg=\(segLog.count) content=\(contentLog.count)")
}

do {
    // X04：跨天上下文指纹参与过期判定
    let digest = try TopicDigestValidator.validate(
        draft: validDraft, sentences: sentences, modelID: "m",
        sessionStatusFingerprint: "fp-a", contextFingerprint: "ctx-a"
    )
    check("上下文指纹一致时不过期",
          !digest.isStale(for: sentences, sessionStatusFingerprint: "fp-a", contextFingerprint: "ctx-a"))
    check("跨天上下文变化时旧摘要过期",
          digest.isStale(for: sentences, sessionStatusFingerprint: "fp-a", contextFingerprint: "ctx-b"))
}

do {
    // R06：句尾超出整个时间轴覆盖范围不能伪装成精确映射
    let t0 = date(2026, 12, 17, 10, 0)
    let timeline = ConversationTimeline(spans: [
        MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t0),
        MediaTimeSpan(mediaStart: 120, mediaEnd: 180, wallStart: date(2026, 12, 17, 10, 7))
    ])
    check("句尾远超最后一段终点返回 nil（交由估算）",
          timeline.wallEndTime(forMediaOffset: 150, duration: 50) == nil,
          "\(String(describing: timeline.wallEndTime(forMediaOffset: 150, duration: 50)))")
    let fallback = AssembledSession.wallEndTime(
        for: SegmentDescriptor(
            id: "far", startedAt: t0, duration: 180, bytes: 1,
            timelineSpans: [
                MediaTimeSpan(mediaStart: 0, mediaEnd: 120, wallStart: t0),
                MediaTimeSpan(mediaStart: 120, mediaEnd: 180, wallStart: date(2026, 12, 17, 10, 7))
            ]
        ),
        mediaOffset: 150, duration: 50
    )
    check("越界句尾退回估算并标记 isEstimated",
          fallback.isEstimated && fallback.date == date(2026, 12, 17, 10, 7).addingTimeInterval(30 + 50),
          "\(fallback)")
}

do {
    // R14：指纹保留亚秒精度且对极端时间不崩溃
    let early = TranscriptSentence(
        id: "Z1", audioSegmentID: "s", audioOffset: 0, audioDuration: 2,
        text: "我明天确认。", wallTime: base, isTimeEstimated: false, speaker: .me
    )
    let late = TranscriptSentence(
        id: "Z1", audioSegmentID: "s", audioOffset: 0, audioDuration: 2,
        text: "我明天确认。", wallTime: base.addingTimeInterval(0.4), isTimeEstimated: false, speaker: .me
    )
    check("亚秒级墙上时间变化改变原话指纹",
          TopicDigestFingerprint.make([early]) != TopicDigestFingerprint.make([late]))
    let far = TranscriptSentence(
        id: "Z2", audioSegmentID: "s", audioOffset: 0, audioDuration: 2,
        text: "极端时间。", wallTime: Date(timeIntervalSince1970: 1e17), isTimeEstimated: false, speaker: .me
    )
    check("超大但有限的时间可安全生成指纹",
          !TopicDigestFingerprint.make([far]).isEmpty)
}

// MARK: - v3 两阶段整理纯逻辑回归

print()
print("---------------------------------------------")
print("两阶段整理：标签解析、确定性分段/合并、内容校验与降级")

do {
    // 语义 token 同义归一化：模型把原话的「礼拜五」概括成「周五」、把「六个」写成「6个」不算编造
    check("礼拜五/星期五 等价于 周五",
          TopicEvidenceGuard.containsSemanticToken("周五", in: "礼拜五找小张开会")
          && TopicEvidenceGuard.containsSemanticToken("周五", in: "星期五下午开会")
          && TopicEvidenceGuard.containsSemanticToken("下周五", in: "下礼拜五碰头"))
    check("时间修饰不同仍不命中",
          !TopicEvidenceGuard.containsSemanticToken("周五", in: "下礼拜五碰头")
          && !TopicEvidenceGuard.containsSemanticToken("周六", in: "礼拜五找小张开会"))
    check("周天等价于周日", TopicEvidenceGuard.containsSemanticToken("周日", in: "周天一起吃饭"))
    check("下周一/下礼拜一 是完整时间 token，不被截成周一误判",
          TopicEvidenceGuard.semanticTokens(in: "下周一整理合同").contains("下周一")
          && TopicEvidenceGuard.containsSemanticToken("下周一", in: "我下周一整理合同。")
          && !TopicEvidenceGuard.containsSemanticToken("周一", in: "我下周一整理合同。")
          && TopicEvidenceGuard.containsSemanticToken("下周一", in: "我下礼拜一整理合同。"))
    check("中文数字与阿拉伯数字互通",
          TopicEvidenceGuard.containsSemanticToken("6个", in: "六个人要开会")
          && TopicEvidenceGuard.containsSemanticToken("六个", in: "6个人要开会")
          && TopicEvidenceGuard.containsSemanticToken("12", in: "十二点开始")
          && TopicEvidenceGuard.containsSemanticToken("十二点", in: "12点开始"))
    check("数字边界仍然严格",
          !TopicEvidenceGuard.containsSemanticToken("6", in: "十六个人")
          && !TopicEvidenceGuard.containsSemanticToken("五家", in: "十五家门店"))
    let realDay = [
        sentence("R1", "礼拜五找小张开会。", at: base),
        sentence("R2", "我礼拜六跟麦克碰头。", at: base.addingTimeInterval(5))
    ]
    check("「周五」「周六」摘要不再被误判为原话没有的时间",
          TopicEvidenceGuard.unsupportedSummaryToken(title: "周五开会与周六碰头", summary: "约定周五找小张，周六见麦克。", sentences: realDay) == nil)
    check("修复后保留含同义日期的分句",
          TopicEvidenceGuard.repairedText("周五找小张开会，6个议题要确认", limit: 40, sentences: realDay) == "周五找小张开会")
}

do {
    let ok = try TopicDigestPrompt.parseSegmentation(from: "{\"labels\":[\"k\",\" i \",\"K\"]}", expectedCount: 3)
    check("标签解析归一化大小写与空白", ok == ["K", "I", "K"], "\(ok)")
    check("旧标签 N 按保留 K 兼容解析",
          (try? TopicDigestPrompt.parseSegmentation(from: "{\"labels\":[\"N\",\"K\"]}", expectedCount: 2)) == ["K", "K"])
    for bad in ["{\"labels\":[\"K\",\"I\"]}", "{\"labels\":[\"K\",\"X\",\"I\"]}", "{\"labels\":\"K\"}", "[]", "not json"] {
        do {
            _ = try TopicDigestPrompt.parseSegmentation(from: bad, expectedCount: 3)
            check("非法标签输出被拒绝: \(bad)", false, "应抛错")
        } catch is TopicDigestParseError {
            check("非法标签输出被拒绝: \(bad)", true)
        } catch {
            check("非法标签输出被拒绝: \(bad)", false, "\(error)")
        }
    }
    let schema = TopicDigestPrompt.segmentationJSONSchema(count: 4)
    check("分段 schema 固定长度并限定保留/忽略两种标签",
          schema.contains("\"minItems\": 4") && schema.contains("\"maxItems\": 4")
          && schema.contains("\"enum\": [\"K\", \"I\"]") && schema.contains("\"required\": [\"labels\"]"))
    check("内容 schema 必填 title/summary/actionItems 且待办证据必填",
          TopicDigestPrompt.contentJSONSchema.contains("\"required\": [\"title\", \"summary\", \"actionItems\"]")
          && TopicDigestPrompt.contentJSONSchema.contains("\"required\": [\"text\", \"evidenceSentenceIDs\"]"))
    check("分段与内容提示词都标出阶段标记",
          TopicDigestPrompt.segmentationUserPrompt(sentences: sentences, calendar: calendar).hasPrefix(TopicDigestPrompt.segmentationMarker)
          && TopicDigestPrompt.contentUserPrompt(sentences: sentences, calendar: calendar).hasPrefix(TopicDigestPrompt.contentMarker))
    let content = try TopicDigestPrompt.parseContent(from: "```json\n{\"title\":\"T\",\"summary\":\"S\",\"actionItems\":[{\"text\":\"发名单\",\"evidenceSentenceIDs\":[\"S1\"]}]}\n```")
    check("内容解析支持代码块且 actionItems 可解码", content.title == "T" && content.actionItems?.count == 1)
}

do {
    // 同一场连续对话 = 1 个话题：窗口并集不重不漏，保留句按静默间隔确定性归并；纯寒暄被忽略不打断话题
    let list = (0..<6).map { sentence("T\($0)", "句子\($0)", at: base.addingTimeInterval(Double($0) * 5)) }
    let first = TopicDigestService.topicBlocks(
        sentences: list,
        partitions: [[["T0", "T2"]], [["T2", "T3", "T5"]]],
        maxGapSeconds: 900
    )
    check("保留句并集归并为单个连续话题，重叠句不重复，未保留句进入 ignored",
          first.groups == [["T0", "T2", "T3", "T5"]] && first.ignored == ["T1", "T4"],
          "\(first)")

    let spaced = [
        sentence("A", "第一场：合同条款。", at: base),
        sentence("B", "第一场：付款周期。", at: base.addingTimeInterval(5)),
        sentence("C", "第二场：招聘安排。", at: base.addingTimeInterval(1000)),
        sentence("D", "第二场：面试时间。", at: base.addingTimeInterval(1005))
    ]
    let split = TopicDigestService.topicBlocks(
        sentences: spaced, partitions: [[["A", "B", "C", "D"]]], maxGapSeconds: 900
    )
    check("同一场会议多个议题只算 1 个话题，静默超过阈值才开新话题",
          split.groups == [["A", "B"], ["C", "D"]] && split.ignored.isEmpty,
          "\(split)")
    let boundary = TopicDigestService.topicBlocks(
        sentences: [
            sentence("E1", "第一场。", at: base, duration: 2),
            sentence("E2", "恰好等于阈值仍算同一场。", at: base.addingTimeInterval(902), duration: 2)
        ],
        partitions: [[["E1", "E2"]]],
        maxGapSeconds: 900
    )
    check("间隔恰好等于阈值仍归入同一话题", boundary.groups == [["E1", "E2"]], "\(boundary)")
    let empty = TopicDigestService.topicBlocks(sentences: list, partitions: [], maxGapSeconds: 900)
    check("全部未保留时没有话题，全部句子进入 ignored",
          empty.groups.isEmpty && empty.ignored == list.map(\.id), "\(empty)")

    // 纯寒暄判定：只有能完全由寒暄短语拼出的短句才算可忽略，带数字/实词/连续动词的保留
    check("纯寒暄短句可忽略",
          ["嗯。", "好的，谢谢！", "哈哈哈", "收到", "对的对的", "稍等"].allSatisfy { TopicEvidenceGuard.isIgnorableFiller($0) })
    check("含实词/数字/动作的句子不被当寒暄丢掉",
          ["好的，继续吧", "36.40", "去某家店", "周五四个人开会", "嗯，这个先这样定", "账户现在是可以经常去"].allSatisfy { !TopicEvidenceGuard.isIgnorableFiller($0) })

    // 长话题按内容输入预算分段：不重不漏、每段总请求不超预算、每段至少一句
    var chunkBudget = TopicDigestBudget()
    // 提示词随 v5 补充了汇总/清单约束后变长，预算仍须容得下至少一句原文再验证分段
    chunkBudget.maxWindowCharacters = 2400
    chunkBudget.reservedOutputCharacters = 200
    chunkBudget.reservedFeedbackCharacters = 100
    let long = (0..<30).map { index in
        sentence("L\(index)", String(repeating: "讲", count: 30), at: base.addingTimeInterval(Double(index) * 5))
    }
    let chunks = TopicDigestService.contentChunks(sentences: long, budget: chunkBudget)
    let flat = chunks.flatMap { $0.map(\.id) }
    let overhead = TopicDigestPrompt.contentSystemInstructions.count
        + chunkBudget.reservedOutputCharacters + chunkBudget.reservedFeedbackCharacters + 160
    let withinBudget = chunks.allSatisfy { chunk in
        overhead + chunk.reduce(0) { $0 + TopicDigestPrompt.contentLineCharacterCount(for: $1) } <= chunkBudget.maxWindowCharacters
    }
    check("长话题按内容预算分段：不重不漏、每段不超预算",
          chunks.count > 1 && flat == long.map(\.id) && withinBudget && chunks.allSatisfy { !$0.isEmpty },
          "chunks=\(chunks.count) flat=\(flat.count) within=\(withinBudget)")
}

do {
    // v4 长话题：整场会议 1 个话题 → 按输入预算分段提炼 → 汇总总标题/总摘要；待办跨段合并去重
    let longChat = [
        sentence("C1", "我周五前把名单发给你。", at: base),
        sentence("C2", "我明天下午确认报价。", at: base.addingTimeInterval(5)),
        sentence("C3", "北京先选五家门店。", at: base.addingTimeInterval(10)),
        sentence("C4", "我周四前回复付款周期。", at: base.addingTimeInterval(15)),
        sentence("C5", "我下周一整理合同。", at: base.addingTimeInterval(20)),
        sentence("C6", "我周三前发给法务。", at: base.addingTimeInterval(25))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerContentChunk = 2
    let chunkLog = CallLog()
    let synthLog = CallLog()
    func longModel(chunk: CallLog? = nil, synth: CallLog? = nil, segLog: CallLog? = nil) -> TwoStageModel {
        let chunkCounter = chunk ?? chunkLog
        let synthCounter = synth ?? synthLog
        return TwoStageModel(
            segment: { user in
                segLog?.record(user)
                return labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count))
            },
            content: { user in
                if user.hasPrefix(TopicDigestPrompt.synthesisMarker) {
                    synthCounter.record(user)
                    return #"{"title":"名单、报价与合同安排","summary":"我周五前发名单，明天下午确认报价；北京先选五家门店，周四前回复付款周期；下周一整理合同，周三前发给法务。"}"#
                }
                chunkCounter.record(user)
                if user.contains("周五前把名单") || user.contains("明天下午确认报价") {
                    return contentJSON(title: "发名单与确认报价", summary: "我周五前发名单，明天下午确认报价。", actions: [
                        #"{"text":"周五前发名单","evidenceSentenceIDs":["S1"],"deadlineText":"周五"}"#
                    ])
                }
                if user.contains("北京先选五家门店") || user.contains("周四前回复付款周期") {
                    return contentJSON(title: "门店数量与付款周期", summary: "北京先选五家门店，我周四前回复付款周期。", actions: [
                        #"{"text":"周四前回复付款周期","evidenceSentenceIDs":["S2"],"deadlineText":"周四"}"#
                    ])
                }
                return contentJSON(title: "合同整理与法务", summary: "我下周一整理合同，周三前发给法务。", actions: [
                    #"{"text":"下周一整理合同","evidenceSentenceIDs":["S1"],"deadlineText":"下周一"}"#
                ])
            }
        )
    }
    let progressBox = CallLog()
    let longDigest = try await TopicDigestService.organize(
        sentences: longChat, model: longModel(), calendar: calendar, budget: budget,
        progress: { progressBox.record($0) }
    )
    check("长话题（同一场对话）分段提炼 3 段、汇总 1 次，最终只产生 1 个话题",
          longDigest.topics.count == 1 && chunkLog.count == 3 && synthLog.count == 1
          && longDigest.topics[0].sentenceIDs == longChat.map(\.id)
          && longDigest.topics[0].title == "名单、报价与合同安排"
          && longDigest.topics[0].summary.contains("付款周期"),
          "topics=\(longDigest.topics.map(\.title)) chunks=\(chunkLog.count) synth=\(synthLog.count)")
    check("每段内容提示只带本段原话并标明分段；汇总提示只带各段标题/摘要",
          (chunkLog.recorded.first ?? "").contains("我周五前把名单发给你")
          && !(chunkLog.recorded.first ?? "").contains("周四前回复付款周期")
          && chunkLog.recorded.allSatisfy { $0.contains("【分段整理】") }
          && (synthLog.recorded.first ?? "").contains("[P1]") && (synthLog.recorded.first ?? "").contains("[P3]")
          && !(synthLog.recorded.first ?? "").contains("我周五前把名单发给你"),
          "chunk=前缀 \((chunkLog.recorded.first ?? "").prefix(80))")
    check("跨段待办合并回真实句子 ID，去重/限额后 3 条都在",
          longDigest.topics[0].actionItems.count == 3
          && longDigest.topics[0].actionItems.map(\.evidenceSentenceIDs) == [["C1"], ["C4"], ["C5"]]
          && (longDigest.reviewNotes ?? []).isEmpty,
          "actions=\(String(describing: longDigest.topics[0].actionItems.map(\.evidenceSentenceIDs))) notes=\(String(describing: longDigest.reviewNotes))")
    check("长话题进度回报分段与汇总",
          progressBox.recorded.contains(where: { $0.contains("第 1/3 段") })
          && progressBox.recorded.contains(where: { $0.contains("汇总总标题与摘要") }),
          "\(progressBox.recorded)")

    // 长话题分段断点：已完成 2 段后中断，续跑只补第 3 段 + 汇总，结果与一次跑完一致
    final class ChunkCheckpointBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TopicDigestService.OrganizeCheckpoint] = []
        func add(_ checkpoint: TopicDigestService.OrganizeCheckpoint) {
            lock.lock(); items.append(checkpoint); lock.unlock()
        }
        var all: [TopicDigestService.OrganizeCheckpoint] {
            lock.lock(); defer { lock.unlock() }; return items
        }
    }
    let box = ChunkCheckpointBox()
    _ = try await TopicDigestService.organize(
        sentences: longChat, model: longModel(), calendar: calendar, budget: budget,
        onCheckpoint: { box.add($0) }
    )
    if let partial = box.all.first(where: { $0.chunks.count == 2 && $0.topics.isEmpty }) {
        let resumeChunkLog = CallLog()
        let resumeSynthLog = CallLog()
        let resumeSegLog = CallLog()
        let resumed = try await TopicDigestService.organize(
            sentences: longChat,
            model: longModel(chunk: resumeChunkLog, synth: resumeSynthLog, segLog: resumeSegLog),
            calendar: calendar, budget: budget,
            checkpoint: partial,
            onCheckpoint: nil
        )
        check("长话题分段断点续跑：跳过已完成的窗口与 2 段，只补第 3 段并重新汇总，结果一致",
              resumed.topics == longDigest.topics && resumed.reviewNotes == longDigest.reviewNotes
              && resumeSegLog.count == 0 && resumeChunkLog.count == 1 && resumeSynthLog.count == 1,
              "resumed=\(resumed.topics.map(\.title)) seg=\(resumeSegLog.count) chunks=\(resumeChunkLog.count) synth=\(resumeSynthLog.count)")
    } else {
        check("长话题分段断点续跑结果与一次跑完一致", false, "缺少 2 段后的断点")
    }

    // 汇总校验失败（编造原话没有的时间）→ 重试一次仍不过 → 摘要降级为各段摘要合并并写复核提示
    let badSynthLog = CallLog()
    let badSynthModel = TwoStageModel(
        segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
        content: { user in
            if user.hasPrefix(TopicDigestPrompt.synthesisMarker) {
                badSynthLog.record(user)
                return #"{"title":"工作安排","summary":"约定下周三开会处理完全部事项。"}"#
            }
            if user.contains("周五前把名单") || user.contains("明天下午确认报价") {
                return contentJSON(title: "发名单与确认报价", summary: "我周五前发名单，明天下午确认报价。")
            }
            if user.contains("北京先选五家门店") || user.contains("周四前回复付款周期") {
                return contentJSON(title: "门店数量与付款周期", summary: "北京先选五家门店，我周四前回复付款周期。")
            }
            return contentJSON(title: "合同整理与法务", summary: "我下周一整理合同，周三前发给法务。")
        }
    )
    let badSynth = try await TopicDigestService.organize(
        sentences: longChat, model: badSynthModel, calendar: calendar, budget: budget
    )
    check("汇总编造时间时重试一次并降级为各段摘要合并、写入复核提示",
          badSynthLog.count == 2 && badSynth.topics.count == 1
          && badSynth.topics[0].title == "工作安排"
          && badSynth.topics[0].summary.contains("周五前发名单")
          && badSynth.topics[0].summary.contains("周四前回复付款周期")
          && badSynth.topics[0].summary.contains("下周一整理合同")
          && (badSynth.reviewNotes ?? []).contains(where: { $0.contains("总摘要未通过校验") && $0.contains("各段摘要合并") }),
          "summary=\(badSynth.topics.first?.summary ?? "") notes=\(String(describing: badSynth.reviewNotes)) synth=\(badSynthLog.count)")
    check("汇总重试带上次输出问题反馈",
          (badSynthLog.recorded.last ?? "").contains("上次输出问题")
          && (badSynthLog.recorded.last ?? "").contains("原话没有"),
          "last=\((badSynthLog.recorded.last ?? "").suffix(120))")

    // 分层汇总：超过单批上限时先分批汇总再合并（请求始终只含少量段摘要）
    var hierarchicalBudget = budget
    hierarchicalBudget.maxOverviewBatchSize = 2
    let hierLog = CallLog()
    let hierModel = TwoStageModel(
        segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
        content: { user in
            if user.hasPrefix(TopicDigestPrompt.synthesisMarker) {
                hierLog.record(user)
                if user.contains("发名单与确认报价") && user.contains("门店数量与付款周期") {
                    return #"{"title":"名单与门店安排","summary":"我周五前发名单，明天下午确认报价；北京先选五家门店，周四前回复付款周期。"}"#
                }
                return #"{"title":"名单、报价与合同安排","summary":"我周五前发名单，明天下午确认报价；北京先选五家门店，周四前回复付款周期；下周一整理合同，周三前发给法务。"}"#
            }
            if user.contains("周五前把名单") || user.contains("明天下午确认报价") {
                return contentJSON(title: "发名单与确认报价", summary: "我周五前发名单，明天下午确认报价。", actions: [
                    #"{"text":"周五前发名单","evidenceSentenceIDs":["S1"],"deadlineText":"周五"}"#
                ])
            }
            if user.contains("北京先选五家门店") || user.contains("周四前回复付款周期") {
                return contentJSON(title: "门店数量与付款周期", summary: "北京先选五家门店，我周四前回复付款周期。", actions: [
                    #"{"text":"周四前回复付款周期","evidenceSentenceIDs":["S2"],"deadlineText":"周四"}"#
                ])
            }
            return contentJSON(title: "合同整理与法务", summary: "我下周一整理合同，周三前发给法务。", actions: [
                #"{"text":"下周一整理合同","evidenceSentenceIDs":["S1"],"deadlineText":"下周一"}"#
            ])
        }
    )
    let hierarchical = try await TopicDigestService.organize(
        sentences: longChat, model: hierModel, calendar: calendar, budget: hierarchicalBudget
    )
    check("分段数超过单批上限时分层汇总：每层输入不超过上限，最终标题摘要覆盖全部段",
          hierLog.count == 2
          && hierLog.recorded.allSatisfy { $0.components(separatedBy: "标题：").count - 1 <= 2 }
          && hierarchical.topics.count == 1
          && hierarchical.topics[0].title == "名单、报价与合同安排"
          && hierarchical.topics[0].summary.contains("周三前发给法务")
          && hierarchical.topics[0].actionItems.count == 3
          && (hierarchical.reviewNotes ?? []).isEmpty,
          "synth=\(hierLog.count) title=\(hierarchical.topics.map(\.title)) notes=\(String(describing: hierarchical.reviewNotes))")
}

do {
    // 降级修复：去掉带无依据 token 的分句；按分句截断；摘录只含原话
    let topic = [
        sentence("D1", "我周五前发名单。", at: base),
        sentence("D2", "算了，名单不用发了，先取消。", at: base.addingTimeInterval(5))
    ]
    let repaired = TopicEvidenceGuard.repairedText(
        "确定名单，共11人参加。", limit: 40, sentences: topic
    )
    check("修复时去掉含原话没有数字的分句，保留其余分句",
          repaired == "确定名单", "\(String(describing: repaired))")
    check("分句超长时按完整分句截断而不切数字",
          TopicEvidenceGuard.repairedText("共11人参加，周五前发名单，另外安排培训", limit: 12, sentences: topic) == "周五前发名单",
          "\(String(describing: TopicEvidenceGuard.repairedText("共11人参加，周五前发名单，另外安排培训", limit: 12, sentences: topic)))")
    check("全部可行分句都不在原话依据内时修复失败返回 nil",
          TopicEvidenceGuard.repairedText("共11人参加，约在下周三", limit: 40, sentences: topic) == nil)
    let excerpt = TopicEvidenceGuard.excerpt(from: topic, limit: 160)
    check("原话摘录按顺序拼接且不超过上限",
          excerpt == "我周五前发名单。 算了，名单不用发了，先取消。", "\(excerpt)")
    let shortExcerpt = TopicEvidenceGuard.excerpt(from: topic, limit: 6)
    check("原话摘录截断不产生原句里没有的数字/时间 token",
          shortExcerpt.count <= 6
          && TopicEvidenceGuard.semanticTokens(in: shortExcerpt).allSatisfy {
              TopicEvidenceGuard.containsSemanticToken($0, in: topic.map(\.text).joined(separator: " "))
          },
          "\(shortExcerpt)")

    let mapped = TopicDigestService.MappedTopicContent(
        title: "下周三计划",
        summary: "周五前发名单。",
        actions: [
            TopicActionDraft(text: "周五前发名单", evidenceSentenceIDs: ["D1"], deadlineText: "周五"),
            TopicActionDraft(text: "取消发名单", evidenceSentenceIDs: ["D2"]),
            TopicActionDraft(text: "周六发合同", evidenceSentenceIDs: ["D404"])
        ]
    )
    let salvaged = TopicDigestService.salvageContent(
        mapped, sentences: topic, ordinal: 2, budget: TopicDigestBudget()
    )
    check("降级修复：标题回退原话摘录、摘要去掉无依据分句、仅保留通过证据校验的待办",
          salvaged.content.title == "我周五前发名单。 算了，名单不用发了，先取消。"
          && salvaged.content.summary == "周五前发名单"
          && salvaged.content.actions.count == 1
          && salvaged.content.actions[0].text == "周五前发名单"
          && salvaged.notes.contains(where: { $0.contains("第 2 个话题") && $0.contains("原话摘录") })
          && salvaged.notes.contains(where: { $0.contains("已略去") }),
          "content=\(salvaged.content) notes=\(salvaged.notes)")
}

do {
    // 进度回报：分段、整理话题、校验各阶段都会回报
    final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ text: String) { lock.lock(); items.append(text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }
    let box = ProgressBox()
    let model = TwoStageModel(
        segment: { user in
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { _ in contentJSON(title: "安排", summary: "讨论安排。") }
    )
    _ = try await TopicDigestService.organize(
        sentences: [sentence("P1", "我周五前发名单。", at: base), sentence("P2", "好。", at: base.addingTimeInterval(5), speaker: .other(name: "同事"))],
        model: model, calendar: calendar,
        progress: { box.add($0) }
    )
    let stages = box.all
    check("整理过程回报识别原话/整理话题/校验进度",
          stages.contains(where: { $0.contains("识别原话") })
          && stages.contains(where: { $0.contains("整理话题（1/1）") })
          && stages.contains(where: { $0.contains("校验") }),
          "\(stages)")
}

do {
    // 整理断点：分段按窗口、内容按话题保存；续跑只补没做完的部分，结果与一次性跑完一致
    let chat = [
        sentence("K1", "主题甲：我周五前把名单发给你。", at: base),
        sentence("K2", "主题甲：北京先选五家门店。", at: base.addingTimeInterval(5)),
        sentence("K3", "主题乙：明天下午确认报价。", at: base.addingTimeInterval(1200)),
        sentence("K4", "主题乙：我周四前回复付款周期。", at: base.addingTimeInterval(1205)),
        sentence("K5", "主题乙：付款周期再确认。", at: base.addingTimeInterval(1210))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 3
    budget.overlapSentences = 1
    budget.maxWindowCharacters = 4000
    func makeModel(_ segLog: CallLog, _ contentLog: CallLog) -> TwoStageModel {
        TwoStageModel(
            segment: { user in
                segLog.record(user)
                let lines = user.split(separator: "\n").filter { $0.hasPrefix("[S") }
                var labels: [String] = []
                var previousKind: String?
                for line in lines {
                    let kind = line.contains("主题甲") ? "甲" : "乙"
                    labels.append(kind == previousKind ? "K" : "N")
                    previousKind = kind
                }
                return labelsJSON(labels)
            },
            content: { user in
                contentLog.record(user)
                if user.contains("主题甲") {
                    return contentJSON(title: "主题甲", summary: "围绕主题甲作出安排。")
                }
                return contentJSON(title: "主题乙", summary: "围绕主题乙确认报价。")
            }
        )
    }
    let baseSeg = CallLog()
    let baseContent = CallLog()
    let fullDigest = try await TopicDigestService.organize(
        sentences: chat, model: makeModel(baseSeg, baseContent), calendar: calendar, budget: budget
    )
    let windowCount = TopicDigestService.makeWindows(sentences: chat, budget: budget).count
    let topicCount = baseContent.count
    check("断点测试基线：多窗口两场对话",
          windowCount == 2 && topicCount == 2 && baseSeg.count == 0
          && fullDigest.topics.map(\.title) == ["主题甲", "主题乙"],
          "windows=\(windowCount) topics=\(topicCount) seg=\(baseSeg.count) titles=\(fullDigest.topics.map(\.title))")

    final class CheckpointBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TopicDigestService.OrganizeCheckpoint] = []
        func add(_ checkpoint: TopicDigestService.OrganizeCheckpoint) {
            lock.lock(); items.append(checkpoint); lock.unlock()
        }
        var all: [TopicDigestService.OrganizeCheckpoint] {
            lock.lock(); defer { lock.unlock() }; return items
        }
    }
    let box = CheckpointBox()
    let captureSeg = CallLog()
    let captureContent = CallLog()
    _ = try await TopicDigestService.organize(
        sentences: chat, model: makeModel(captureSeg, captureContent), calendar: calendar, budget: budget,
        onCheckpoint: { box.add($0) }
    )
    let checkpoints = box.all
    check("每个分段窗口与每个话题完成后都回报断点",
          checkpoints.count == windowCount + topicCount
          && checkpoints.contains(where: { $0.partitions.count == 1 && $0.topics.isEmpty })
          && checkpoints.contains(where: { $0.partitions.count == windowCount && $0.topics.count == 1 }),
          "checkpoints=\(checkpoints.count)")

    // 场景 A：第 1 窗分段后中断 → 续跑只分段剩余窗口，内容全部重做
    if let afterFirstWindow = checkpoints.first(where: { $0.partitions.count == 1 && $0.topics.isEmpty }) {
        let segLog = CallLog()
        let contentLog = CallLog()
        let resumed = try await TopicDigestService.organize(
            sentences: chat, model: makeModel(segLog, contentLog), calendar: calendar, budget: budget,
            checkpoint: afterFirstWindow
        )
        check("从分段断点续跑：跳过已完成窗口（无候选窗口不再调模型）、内容仍逐个生成且结果一致",
              segLog.count == 0 && contentLog.count == topicCount
              && resumed.topics.map(\.title) == fullDigest.topics.map(\.title)
              && resumed.topics.map(\.sentenceIDs) == fullDigest.topics.map(\.sentenceIDs),
              "seg=\(segLog.count) content=\(contentLog.count)")
    } else {
        check("从分段断点续跑：缺少首个窗口断点样本", false)
    }

    // 场景 B：分段全部完成、第 1 个话题内容完成后中断 → 续跑不再分段、不再生成第 1 个话题
    if let afterFirstTopic = checkpoints.first(where: { $0.partitions.count == windowCount && $0.topics.count == 1 }) {
        let segLog = CallLog()
        let contentLog = CallLog()
        let resumed = try await TopicDigestService.organize(
            sentences: chat, model: makeModel(segLog, contentLog), calendar: calendar, budget: budget,
            checkpoint: afterFirstTopic
        )
        check("从内容断点续跑：不再分段、只生成剩余话题且结果一致",
              segLog.count == 0 && contentLog.count == topicCount - 1
              && resumed.topics == fullDigest.topics
              && resumed.reviewNotes == fullDigest.reviewNotes,
              "seg=\(segLog.count) content=\(contentLog.count)")
    } else {
        check("从内容断点续跑：缺少首个话题断点样本", false)
    }

    // 场景 C：断点里的分段引用了不存在的句子 → 丢弃整份断点，从头整理
    let bad = TopicDigestService.OrganizeCheckpoint(
        partitions: [[["NOT_A_REAL_ID"]]],
        topics: [.init(sentenceIDs: ["K1", "K2"], draft: TopicDraft(title: "坏断点", summary: "坏断点", sentenceIDs: ["K1", "K2"]), notes: [])]
    )
    let segLog = CallLog()
    let contentLog = CallLog()
    let resumed = try await TopicDigestService.organize(
        sentences: chat, model: makeModel(segLog, contentLog), calendar: calendar, budget: budget,
        checkpoint: bad
    )
    check("非法断点被丢弃：窗口与话题全部重算（无候选窗口不调模型）且不混入坏内容",
          segLog.count == 0 && contentLog.count == topicCount
          && resumed.topics.map(\.title) == fullDigest.topics.map(\.title),
          "seg=\(segLog.count) content=\(contentLog.count) titles=\(resumed.topics.map(\.title))")
}

do {
    // v4.1：待办证据不成立时不再整段重试（重试几乎不会改出合格待办，只空耗 25–30 秒），
    // 直接由降级路径略去无效待办并写入复核提示
    let single = [sentence("Q1", "我周五前发名单。", at: base)]
    var budget = TopicDigestBudget()
    budget.maxAttempts = 3
    let counter = CallLog()
    let model = TwoStageModel(
        segment: { user in
            let count = promptShortIDs(user).count
            return labelsJSON((0..<count).map { $0 == 0 ? "N" : "K" })
        },
        content: { _ in
            counter.bump()
            return contentJSON(
                title: "发名单",
                summary: "周五前发名单。",
                actions: ["{\"text\":\"周六整理合同\",\"evidenceSentenceIDs\":[\"S1\"]}"]
            )
        }
    )
    let digest = try await TopicDigestService.organize(sentences: single, model: model, calendar: calendar, budget: budget)
    check("待办证据不成立时跳过整段重试并直接降级略去",
          counter.count == 1
          && digest.topics.count == 1
          && (digest.topics.first?.actionItems.isEmpty ?? false)
          && (digest.reviewNotes ?? []).contains(where: { $0.contains("已略去") }),
          "calls=\(counter.count) actions=\(String(describing: digest.topics.first?.actionItems)) notes=\(String(describing: digest.reviewNotes))")
}

do {
    // v5：「下个礼拜三」与「下周三」等价（真机原话「下个礼拜三」曾被期限证据校验误拒），
    // 3 条明确事项一条不丢地保留为 3 条待办。
    let spoken = sentence("W1", "我下个礼拜三要去上海植物园，下个礼拜四开会，下个礼拜五前要讨论岗位空缺顶替并提前准备、收集资料。", at: base)
    check("星期口语写法与周几期限等价",
          TopicEvidenceGuard.actionEvidenceProblem(
              text: "去上海植物园参加新馆落成仪式",
              deadlineText: "下周三",
              evidence: [spoken]
          ) == nil,
          "\(String(describing: TopicEvidenceGuard.actionEvidenceProblem(text: "去上海植物园参加新馆落成仪式", deadlineText: "下周三", evidence: [spoken])))")
    check("提示词明确要求保留周次限定、不能把下周三简写成周三",
          TopicDigestPrompt.contentSystemInstructions.contains("不能简写成「周三」")
          && TopicDigestPrompt.contentSystemInstructions.contains("不能把「下周三」简写成「周三」"))
    let otherDay = sentence("W2", "下个礼拜四开会。", at: base)
    check("期限与证据日期不符仍被拒绝",
          TopicEvidenceGuard.actionEvidenceProblem(text: "参加会议", deadlineText: "下周三", evidence: [otherDay]) != nil)
    // 真机曾因「下个礼拜三」被抽出「礼拜三」→「周三」（缺「下」），照抄原话的摘要摘录也被判无依据，
    // 导致该话题每次整理都失败并卡在断点里
    let nextWeekPhrase = sentence("W0", "我下个礼拜三去上海植物园。", at: base)
    check("摘要照抄「下个礼拜三」不会因周次前缀被误判无依据",
          TopicEvidenceGuard.unsupportedSummaryToken(
              title: "上海植物园",
              summary: "我下个礼拜三去上海植物园。",
              sentences: [nextWeekPhrase]
          ) == nil
          && TopicEvidenceGuard.semanticTokens(in: "我下个礼拜三去上海植物园。").contains("下个礼拜三"))

    var defaults = TopicDigestBudget()
    defaults.maxAttempts = 2
    check("默认预算允许 15 条待办与 280 字汇总",
          defaults.maxActionsPerTopic == 15 && defaults.maxSummaryCharacters == 280)
    check("整理算法版本升到 6", TopicDigestValidator.currentAlgorithmVersion == 6)
    check("内容提示词要求逐项汇总与明确清单一项一条",
          TopicDigestPrompt.contentSystemInstructions.contains("需要跟进的明确清单")
          && TopicDigestPrompt.contentSystemInstructions.contains("一项一条")
          && TopicDigestPrompt.contentSystemInstructions.contains("分号"))

    let model = TwoStageModel(
        segment: { _ in labelsJSON(["N"]) },
        content: { _ in
            contentJSON(
                title: "上海植物园访问与岗位安排",
                summary: "下周三去上海植物园参加新馆落成仪式；下周四开会；下周五前讨论岗位空缺顶替并提前准备、收集资料。",
                actions: [
                    "{\"text\":\"去上海植物园参加新馆落成仪式\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"下周三\"}",
                    "{\"text\":\"开会\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"下周四\"}",
                    "{\"text\":\"讨论岗位空缺顶替并提前准备、收集资料\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"下周五前\"}"
                ]
            )
        }
    )
    let digest = try await TopicDigestService.organize(
        sentences: [spoken], model: model, calendar: calendar, budget: defaults
    )
    check("三条明确事项全部保留为三项待办且无略去提示",
          digest.topics.first?.actionItems.count == 3
          && digest.topics.first?.actionItems.map(\.deadlineText) == ["下周三", "下周四", "下周五前"]
          && !(digest.reviewNotes ?? []).contains(where: { $0.contains("已略去") }),
          "actions=\(String(describing: digest.topics.first?.actionItems)) notes=\(String(describing: digest.reviewNotes))")
}

do {
    // v6.1 跨输入内容缓存：原话追加/变化导致整日输入指纹变化时，未受影响的分段与话题直接复用，
    // 只生成新增部分，避免当天每来一条新录音就把整天重新跑一遍模型。
    let a1 = sentence("I1", "主题甲：我周五前把名单发给你。", at: base)
    let a2 = sentence("I2", "主题甲：北京先选五家门店。", at: base.addingTimeInterval(5))
    let b1 = sentence("I3", "主题乙：明天下午确认报价。", at: base.addingTimeInterval(1200))
    let b2 = sentence("I4", "主题乙：我周四前回复付款周期。", at: base.addingTimeInterval(1205))
    let cacheBudget = TopicDigestBudget()

    // 缓存键：同输入稳定；补充要求、完整性提示、段序号、是否分段任一变化都必须 miss
    let keyBase = TopicDigestFingerprint.makeChunkCacheKey(
        sentences: [a1], index: 1, segmented: false, algorithmVersion: 6,
        modelID: "m", extraInstructions: nil, notes: []
    )
    check("内容缓存键：同输入稳定",
          keyBase == TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: false, algorithmVersion: 6,
              modelID: "m", extraInstructions: nil, notes: []
          ))
    check("内容缓存键：补充要求/完整性提示/段序号/是否分段/版本/模型变化都会变化",
          keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: false, algorithmVersion: 6,
              modelID: "m", extraInstructions: "跨天上下文", notes: []
          )
          && keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: false, algorithmVersion: 6,
              modelID: "m", extraInstructions: nil, notes: ["缺第 3 片"]
          )
          && keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 2, segmented: false, algorithmVersion: 6,
              modelID: "m", extraInstructions: nil, notes: []
          )
          && keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: true, algorithmVersion: 6,
              modelID: "m", extraInstructions: nil, notes: []
          )
          && keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: false, algorithmVersion: 7,
              modelID: "m", extraInstructions: nil, notes: []
          )
          && keyBase != TopicDigestFingerprint.makeChunkCacheKey(
              sentences: [a1], index: 1, segmented: false, algorithmVersion: 6,
              modelID: "other-model", extraInstructions: nil, notes: []
          ))

    final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [TopicDigestService.OrganizeCheckpoint] = []
        func add(_ checkpoint: TopicDigestService.OrganizeCheckpoint) {
            lock.lock(); items.append(checkpoint); lock.unlock()
        }
        var last: TopicDigestService.OrganizeCheckpoint? {
            lock.lock(); defer { lock.unlock() }; return items.last
        }
    }
    let firstContent = CallLog()
    let firstModel = TwoStageModel(
        segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
        content: { user in
            firstContent.record(user)
            if user.contains("名单") || user.contains("门店") {
                return contentJSON(title: "主题甲", summary: "我周五前把名单发给你，北京先选五家门店。")
            }
            return contentJSON(title: "主题乙", summary: "明天下午确认报价，我周四前回复付款周期。")
        }
    )
    let cacheBox = CacheBox()
    let firstRun = try await TopicDigestService.organize(
        sentences: [a1, a2, b1, b2], model: firstModel, calendar: calendar, budget: cacheBudget,
        onCheckpoint: { cacheBox.add($0) }
    )
    if let cacheSource = cacheBox.last {
        check("缓存基线：两个短话题各带内容键与单段缓存",
              firstRun.topics.map(\.title) == ["主题甲", "主题乙"]
              && firstContent.count == 2
              && cacheSource.topics.count == 2 && cacheSource.topics.allSatisfy { $0.key != nil }
              && cacheSource.chunks.count == 2 && cacheSource.chunks.allSatisfy { $0.key != nil },
              "topics=\(cacheSource.topics.count) chunks=\(cacheSource.chunks.count) content=\(firstContent.count)")

        // 追加一场新会话（主题丙）：前两个话题内容键完全未变 → 直接复用，不调用模型
        let c1 = sentence("I5", "主题丙：我周一上午整理合同。", at: base.addingTimeInterval(3000))
        let appendContent = CallLog()
        let appendModel = TwoStageModel(
            segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
            content: { user in
                appendContent.record(user)
                return contentJSON(title: "主题丙", summary: "我周一上午整理合同。")
            }
        )
        let appended = try await TopicDigestService.organize(
            sentences: [a1, a2, b1, b2, c1],
            model: appendModel,
            calendar: calendar,
            budget: cacheBudget,
            cachedChunks: cacheSource.chunks,
            cachedTopics: cacheSource.topics
        )
        check("追加新会话后旧话题直接复用内容缓存，只为新增会话调用一次模型",
              appended.topics.map(\.title) == ["主题甲", "主题乙", "主题丙"]
              && appended.topics[0] == firstRun.topics[0]
              && appended.topics[1] == firstRun.topics[1]
              && appendContent.count == 1
              && (appendContent.recorded.first ?? "").contains("主题丙"),
              "titles=\(appended.topics.map(\.title)) content=\(appendContent.count)")

        // 补充要求变化 → 内容键失效，旧话题不能复用
        let contextContent = CallLog()
        let contextModel = TwoStageModel(
            segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
            content: { user in
                contextContent.record(user)
                if user.contains("名单") || user.contains("门店") {
                    return contentJSON(title: "主题甲", summary: "周五前把名单发给你，北京先选五家门店。")
                }
                return contentJSON(title: "主题乙", summary: "明天下午确认报价，我周四前回复付款周期。")
            }
        )
        let contextChanged = try await TopicDigestService.organize(
            sentences: [a1, a2, b1, b2],
            model: contextModel,
            calendar: calendar,
            budget: cacheBudget,
            extraInstructions: "前一天遗留事项",
            cachedChunks: cacheSource.chunks,
            cachedTopics: cacheSource.topics
        )
        check("补充要求变化时内容缓存失效并重新生成",
              contextChanged.topics.count == 2 && contextContent.count == 2,
              "content=\(contextContent.count)")
    } else {
        check("内容缓存基线断点存在", false, "未收到断点")
    }

    // 长话题追加新段：前面各段按「段序号 + 是否分段」命中缓存，只生成新段并重新汇总
    let l1 = sentence("L1", "我周五前把名单发给你。", at: base)
    let l2 = sentence("L2", "北京先选五家门店。", at: base.addingTimeInterval(5))
    let l3 = sentence("L3", "我周四前回复付款周期。", at: base.addingTimeInterval(10))
    let l4 = sentence("L4", "下周一整理合同。", at: base.addingTimeInterval(15))
    var growBudget = TopicDigestBudget()
    growBudget.maxSentencesPerContentChunk = 2
    growBudget.maxOverviewBatchSize = 8
    let growBox = CacheBox()
    let growModel = TwoStageModel(
        segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
        content: { user in
            if user.hasPrefix(TopicDigestPrompt.synthesisMarker) {
                return #"{"title":"名单与合同安排","summary":"我周五前把名单发给你；北京先选五家门店；我周四前回复付款周期；下周一整理合同。"}"#
            }
            if user.contains("下周一整理合同") {
                return contentJSON(title: "合同整理", summary: "下周一整理合同。")
            }
            if user.contains("周四前回复付款周期") {
                return contentJSON(title: "付款周期", summary: "我周四前回复付款周期。")
            }
            return contentJSON(title: "名单与门店", summary: "我周五前把名单发给你，北京先选五家门店。")
        }
    )
    let growFirst = try await TopicDigestService.organize(
        sentences: [l1, l2, l3, l4], model: growModel, calendar: calendar, budget: growBudget,
        onCheckpoint: { growBox.add($0) }
    )
    if let growCache = growBox.last {
        check("长话题基线：切成 2 段并汇总",
              growFirst.topics.count == 1 && growCache.chunks.count == 2 && growCache.topics.count == 1
              && growCache.topics[0].key != nil,
              "chunks=\(growCache.chunks.count) topics=\(growCache.topics.count)")

        let l5 = sentence("L5", "周二上午复盘。", at: base.addingTimeInterval(20))
        let growCalls = CallLog()
        let growModel2 = TwoStageModel(
            segment: { user in labelsJSON(Array(repeating: "K", count: promptShortIDs(user).count)) },
            content: { user in
                growCalls.record(user)
                if user.hasPrefix(TopicDigestPrompt.synthesisMarker) {
                    return #"{"title":"名单、付款与合同","summary":"我周五前把名单发给你；北京先选五家门店；我周四前回复付款周期；下周一整理合同；周二上午复盘。"}"#
                }
                return contentJSON(title: "复盘安排", summary: "周二上午复盘。")
            }
        )
        let grew = try await TopicDigestService.organize(
            sentences: [l1, l2, l3, l4, l5],
            model: growModel2,
            calendar: calendar,
            budget: growBudget,
            cachedChunks: growCache.chunks,
            cachedTopics: growCache.topics
        )
        check("长话题追加新段：旧段命中缓存，只调用 1 次新段 + 1 次汇总",
              growCalls.count == 2
              && growCalls.recorded.contains(where: { $0.contains("【分段整理】") && $0.contains("周二上午复盘") })
              && growCalls.recorded.contains(where: { $0.hasPrefix(TopicDigestPrompt.synthesisMarker) && $0.contains("[P3]") })
              && grew.topics.count == 1 && grew.topics[0].summary.contains("复盘"),
              "calls=\(growCalls.count) summary=\(grew.topics.first?.summary ?? "")")
    } else {
        check("长话题内容缓存基线断点存在", false, "未收到断点")
    }
}

print()
print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(checks) 项）")
} else {
    print("失败 \(failures) 项 / 共 \(checks) 项")
    exit(1)
}
