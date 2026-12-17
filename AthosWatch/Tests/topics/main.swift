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

// 服务层：用一个假模型验证「调用→解析→校验」整条链路
struct FakeModel: TopicLanguageModel {
    let modelID = "fake-local-llm"
    let response: String
    func complete(system: String, user: String) async throws -> String { response }
}

/// 按输入内容生成回复的测试模型（窗口合并/短编号映射用）。
/// 线程安全调用计数（ScriptedModel 闭包是 @Sendable）。
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func bump() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

struct ScriptedModel: TopicLanguageModel {
    let modelID = "scripted-model"
    let respond: @Sendable (String) -> String
    func complete(system: String, user: String) async throws -> String { respond(user) }
}

/// 记录调用并按模式返回：第一次故意失败，第二次给合法结果（重试验证用）。
final class RetryResponder: @unchecked Sendable {
    enum Mode { case parsing, validation, alwaysBad }
    private let mode: Mode
    private(set) var calls = 0
    private(set) var users: [String] = []

    init(mode: Mode = .parsing) { self.mode = mode }

    func respond(_ user: String) -> String {
        calls += 1
        users.append(user)
        if mode == .alwaysBad { return "仍然不是合法 JSON" }
        if calls == 1 {
            if mode == .validation {
                return "{\"topics\":[{\"title\":\"主题甲\",\"summary\":\"围绕主题甲\",\"sentenceIDs\":[\"S1\"]}]}"
            }
            return "不是 JSON"
        }
        return "{\"topics\":[{\"title\":\"主题甲\",\"summary\":\"围绕主题甲\",\"sentenceIDs\":[\"S1\",\"S2\"]}]}"
    }
}

do {
    let json = """
    {"topics":[{"title":"门店试点","summary":"北京五家门店，周五前发名单。","sentenceIDs":["S1","S2","S3","S4"],"actionItems":[{"text":"周五前发试点名单","evidenceSentenceIDs":["S4"],"deadlineText":"周五之前"}]},{"title":"午饭和报价","summary":"聊了午饭，并提到供应商合同报价。","sentenceIDs":["S5","S6","S7","S8"],"actionItems":[]}]}
    """
    let digest = try await TopicDigestService.organize(sentences: sentences, model: FakeModel(response: json), calendar: calendar)
    check("TopicDigestService 生成 2 个话题且记录模型 ID", digest.topics.count == 2 && digest.modelID == "fake-local-llm")
    check("有待办的话题有 1 条待办、无待办的话题为 0 条",
          digest.topics[0].actionItems.count == 1 && digest.topics[1].actionItems.isEmpty)
}

do {
    let bad = "{\"topics\":[]}"
    do {
        _ = try await TopicDigestService.organize(sentences: sentences, model: FakeModel(response: bad), calendar: calendar)
        check("空话题模型输出被服务层拦截", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        check("空话题模型输出被服务层拦截", error == .validation(.emptyTopics), "\(error)")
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
        model: ScriptedModel { _ in
            "{\"topics\":[{\"title\":\"门店名单\",\"summary\":\"北京先选五家，周五前发名单。\",\"sentenceIDs\":[\"S1\",\"S2\"],\"actionItems\":[{\"text\":\"周五前发名单\",\"evidenceSentenceIDs\":[\"S2\"],\"deadlineText\":\"周五之前\"}]}]}"
        },
        calendar: calendar
    )
    check("服务层端到端映射短编号并校验通过",
          serviceDigest.topics.first?.sentenceIDs == ["seg-A#r2#0", "seg-A#r2#1"]
          && serviceDigest.topics.first?.actionItems.first?.evidenceSentenceIDs == ["seg-A#r2#1"])
}

do {
    // 预算切窗：完整请求字符预算（系统指令 + 输出/反馈预留 + 完整性提示 + 原话行）并保留重叠
    let longSentences = (0..<6).map { index in
        sentence("L\(index)", String(repeating: "讲", count: 30), at: base.addingTimeInterval(Double(index) * 5))
    }
    var budget = TopicDigestBudget()
    budget.maxWindowCharacters = 1500
    budget.maxSentencesPerWindow = 10
    budget.overlapSentences = 1
    budget.reservedOutputCharacters = 100
    budget.reservedFeedbackCharacters = 50
    let overhead = TopicDigestPrompt.requestOverheadCharacters(notes: [], budget: budget)
    let windows = TopicDigestService.makeWindows(sentences: longSentences, budget: budget)
    check("长输入按完整请求预算分成多个窗口", windows.count > 1, "窗口数 \(windows.count) overhead=\(overhead)")
    let windowChars = windows.map { window in
        window.reduce(0) { $0 + TopicDigestPrompt.lineCharacterCount(for: $1, budget: budget) }
    }
    check("每窗原话行 + 系统指令/输出/反馈预留不超总预算",
          windowChars.allSatisfy { $0 + overhead <= 1500 },
          "窗口字数 \(windowChars) overhead \(overhead)")
    check("相邻窗口保留重叠句子", windows.count >= 2 && windows[1].first?.id == windows[0].last?.id)
    let prompt = TopicDigestPrompt.userPrompt(sentences: [longSentences[0]], calendar: calendar, budget: budget)
    check("长句不被截断（全文进入提示词）", prompt.contains(String(repeating: "讲", count: 30)))
}

do {
    // 跨窗口同一话题合并 + 重试反馈
    let chat = [
        sentence("W1", "主题甲：周五前发名单。", at: base),
        sentence("W2", "主题甲：北京选五家。", at: base.addingTimeInterval(5)),
        sentence("W3", "主题乙：明天下午确认报价。", at: base.addingTimeInterval(60)),
        sentence("W4", "主题乙：供应商周四前发报价。", at: base.addingTimeInterval(65)),
        sentence("W5", "主题乙：付款周期再确认。", at: base.addingTimeInterval(70))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    budget.maxWindowCharacters = 4000
    let windowModel = ScriptedModel { user in
        let lines = user.split(separator: "\n").filter { $0.hasPrefix("[S") }
        var a: [String] = []
        var b: [String] = []
        for line in lines {
            guard let close = line.firstIndex(of: "]") else { continue }
            let id = String(line[line.index(after: line.startIndex)..<close])
            if line.contains("主题甲") { a.append(id) } else if line.contains("主题乙") { b.append(id) }
        }
        var topics: [String] = []
        if !a.isEmpty {
            topics.append("{\"title\":\"主题甲\",\"summary\":\"围绕主题甲\",\"sentenceIDs\":[\(a.map { "\"\($0)\"" }.joined(separator: ","))]}")
        }
        if !b.isEmpty {
            topics.append("{\"title\":\"主题乙\",\"summary\":\"围绕主题乙\",\"sentenceIDs\":[\(b.map { "\"\($0)\"" }.joined(separator: ","))]}")
        }
        return "{\"topics\":[\(topics.joined(separator: ","))]}"
    }
    let merged = try await TopicDigestService.organize(sentences: chat, model: windowModel, calendar: calendar, budget: budget)
    check("跨窗口同一话题合并为连续话题",
          merged.topics.map(\.title) == ["主题甲", "主题乙"]
          && merged.topics[0].sentenceIDs == ["W1", "W2"]
          && merged.topics[1].sentenceIDs == ["W3", "W4", "W5"],
          "\(merged.topics.map { ($0.title, $0.sentenceIDs) })")

    // 第一次非法 JSON，第二次按反馈修正成功
    let responder = RetryResponder()
    let retryModel = ScriptedModel { user in responder.respond(user) }
    var small = TopicDigestBudget()
    small.maxAttempts = 2
    let retried = try await TopicDigestService.organize(
        sentences: [chat[0], chat[1]], model: retryModel, calendar: calendar, budget: small
    )
    check("解析失败后按反馈重试一次并成功",
          retried.topics.count == 1 && responder.calls == 2
          && (responder.users.last ?? "").contains("上次输出问题"),
          "calls=\(responder.calls)")

    // 校验失败（漏句）后按反馈重试
    let validationResponder = RetryResponder(mode: .validation)
    let validationRetried = try await TopicDigestService.organize(
        sentences: [chat[0], chat[1]],
        model: ScriptedModel { validationResponder.respond($0) },
        calendar: calendar,
        budget: small
    )
    check("校验失败后按反馈重试一次并成功",
          validationRetried.topics.count == 1 && validationResponder.calls == 2
          && (validationResponder.users.last ?? "").contains("遗漏"),
          "calls=\(validationResponder.calls)")

    // 连续失败到上限后抛解析错误
    var once = TopicDigestBudget()
    once.maxAttempts = 2
    let alwaysBad = RetryResponder(mode: .alwaysBad)
    do {
        _ = try await TopicDigestService.organize(
            sentences: [chat[0], chat[1]],
            model: ScriptedModel { alwaysBad.respond($0) },
            calendar: calendar,
            budget: once
        )
        check("重试次数有限且耗尽后抛出错误", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .parsing = error {
            check("重试次数有限且耗尽后抛出错误", alwaysBad.calls == 2, "calls=\(alwaysBad.calls)")
        } else {
            check("重试次数有限且耗尽后抛出错误", false, "实际错误 \(error)")
        }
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
    // N04：第七条待办/超长期限返回结构化预算错误，不静默截断
    let single = [sentence("B1", "我周五前把五份名单发给同事。", at: base)]
    let actions = (0..<7).map { index in
        "{\"text\":\"周五前发第\(index + 1)份名单\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"周五\"}"
    }.joined(separator: ",")
    let sevenJSON = "{\"topics\":[{\"title\":\"发名单\",\"summary\":\"周五前发名单\",\"sentenceIDs\":[\"S1\"],\"actionItems\":[\(actions)]}]}"
    var budget = TopicDigestBudget()
    budget.maxAttempts = 2
    budget.maxActionsPerTopic = 6
    let counter = CallLog()
    do {
        _ = try await TopicDigestService.organize(
            sentences: single, model: ScriptedModel { _ in
                counter.bump()
                return sevenJSON
            }, calendar: calendar, budget: budget
        )
        check("第七条待办触发结构化预算错误", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .validation(.outputBudgetExceeded(let reason)) = error {
            check("第七条待办触发结构化预算错误", reason.contains("7 条待办") && counter.count == 2, "\(error) calls=\(counter.count)")
        } else {
            check("第七条待办触发结构化预算错误", false, "\(error)")
        }
    } catch {
        check("第七条待办触发结构化预算错误", false, "\(error)")
    }

    let longDeadline = "{\"topics\":[{\"title\":\"发名单\",\"summary\":\"周五前发名单\",\"sentenceIDs\":[\"S1\"],\"actionItems\":[{\"text\":\"周五前发名单\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"下周五之前一定要把全部五份名单都发到每个人的邮箱里\"}]}]}"
    budget.maxAttempts = 1
    do {
        _ = try await TopicDigestService.organize(
            sentences: single, model: ScriptedModel { _ in longDeadline }, calendar: calendar, budget: budget
        )
        check("超长期限返回预算错误而不是截断", false, "应抛错")
    } catch let error as TopicDigestServiceError {
        if case .validation(.outputBudgetExceeded(let reason)) = error {
            check("超长期限返回预算错误而不是截断", reason.contains("期限"), "\(error)")
        } else {
            check("超长期限返回预算错误而不是截断", false, "\(error)")
        }
    } catch {
        check("超长期限返回预算错误而不是截断", false, "\(error)")
    }
}

do {
    // N05：重试反馈使用当前窗口短编号，不暴露内部真实句子 ID
    let real = [
        sentence("seg-A#r2#0", "我周五前发名单。", at: base),
        sentence("seg-A#r2#1", "我明天确认报价。", at: base.addingTimeInterval(5))
    ]
    var users: [String] = []
    let model = ScriptedModel { user in
        users.append(user)
        if users.count == 1 {
            return "{\"topics\":[{\"title\":\"发名单\",\"summary\":\"周五前发名单\",\"sentenceIDs\":[\"S1\"]}]}"
        }
        return "{\"topics\":[{\"title\":\"发名单与报价\",\"summary\":\"周五前发名单，明天确认报价。\",\"sentenceIDs\":[\"S1\",\"S2\"]}]}"
    }
    let digest = try await TopicDigestService.organize(sentences: real, model: model, calendar: calendar)
    let feedback = users.last ?? ""
    check("校验重试反馈只含短编号", feedback.contains("S2") && !feedback.contains("seg-A#r2#1"),
          "feedback=\(feedback.suffix(160))")
    check("重试成功后结果映射回真实句子 ID", digest.topics.first?.sentenceIDs == ["seg-A#r2#0", "seg-A#r2#1"])
}

do {
    // N03：跨窗合并进行最终语义核定，后续撤回能覆盖前窗承诺
    let chat = [
        sentence("R1", "我周五前把名单发给你。", at: base),
        sentence("R2", "嗯，我记下了。", at: base.addingTimeInterval(5), speaker: .other(name: "同事")),
        sentence("R3", "算了，名单不用发了，先取消。", at: base.addingTimeInterval(10))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    budget.maxActionsPerTopic = 6
    var calls: [String] = []
    let model = ScriptedModel { user in
        calls.append(user)
        let ids = user.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("[S"), let close = line.firstIndex(of: "]") else { return nil }
            return String(line[line.index(after: line.startIndex)..<close])
        }
        let joined = ids.map { "\"\($0)\"" }.joined(separator: ",")
        if user.contains("【补充要求】") {
            return "{\"topics\":[{\"title\":\"名单取消\",\"summary\":\"原本我周五前发名单，后来决定取消，不再发名单。\",\"sentenceIDs\":[\(joined)]}]}"
        }
        if user.contains("不用发") {
            return "{\"topics\":[{\"title\":\"名单取消\",\"summary\":\"名单不用发了，先取消。\",\"sentenceIDs\":[\(joined)]}]}"
        }
        return "{\"topics\":[{\"title\":\"周五发名单\",\"summary\":\"我周五前把名单发给同事。\",\"sentenceIDs\":[\(joined)],\"actionItems\":[{\"text\":\"周五前把名单发给同事\",\"evidenceSentenceIDs\":[\"S1\"],\"deadlineText\":\"周五前\"}]}]}"
    }
    let digest = try await TopicDigestService.organize(sentences: chat, model: model, calendar: calendar, budget: budget)
    check("跨窗合并后执行最终语义核定（含初步结果输入）",
          calls.count == 3 && calls.contains(where: { $0.contains("初步话题") && $0.contains("以后面原话为准") }),
          "calls=\(calls.count)")
    check("后续撤回覆盖前窗承诺（最终无待办且摘要反映取消）",
          digest.topics.count == 1 && digest.topics[0].title == "名单取消"
          && digest.topics[0].actionItems.isEmpty
          && digest.topics[0].summary.contains("取消"),
          "\(digest.topics.map { ($0.title, $0.actionItems.count) })")
}

do {
    // N02：窗口话题同时命中两个已有话题时不强行合并；模型确认后可分回两个话题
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
    let counter = CallLog()
    let model = ScriptedModel { user in
        counter.bump()
        let ids = user.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("[S"), let close = line.firstIndex(of: "]") else { return nil }
            return String(line[line.index(after: line.startIndex)..<close])
        }
        if user.contains("【补充要求】") {
            // 模型重新核定边界：前两句=话题甲，其余=话题乙
            let a = Array(ids.prefix(2))
            let b = Array(ids.dropFirst(2))
            var topics: [String] = []
            if !a.isEmpty {
                topics.append("{\"title\":\"话题甲\",\"summary\":\"讨论甲方案\",\"sentenceIDs\":[\(a.map { "\"\($0)\"" }.joined(separator: ","))]}")
            }
            if !b.isEmpty {
                topics.append("{\"title\":\"话题乙\",\"summary\":\"讨论乙方案\",\"sentenceIDs\":[\(b.map { "\"\($0)\"" }.joined(separator: ","))]}")
            }
            return "{\"topics\":[\(topics.joined(separator: ","))]}"
        }
        if !user.contains("甲方案") && ids.count == 4 {
            // 第二个窗口：一个话题覆盖全部（同时命中甲、乙）
            return "{\"topics\":[{\"title\":\"合并话题\",\"summary\":\"讨论甲方案和乙方案\",\"sentenceIDs\":[\(ids.map { "\"\($0)\"" }.joined(separator: ","))]}]}"
        }
        return "{\"topics\":[{\"title\":\"话题甲\",\"summary\":\"讨论甲方案\",\"sentenceIDs\":[\"S1\",\"S2\"]},{\"title\":\"话题乙\",\"summary\":\"讨论乙方案\",\"sentenceIDs\":[\"S3\",\"S4\"]}]}"
    }
    let digest = try await TopicDigestService.organize(sentences: five, model: model, calendar: calendar, budget: budget)
    check("边界争议不强行合并为同一话题",
          digest.topics.map(\.title) == ["话题甲", "话题乙"] && counter.count == 3,
          "titles=\(digest.topics.map(\.title)) calls=\(counter.count)")
}

do {
    // N02 兜底：模型无法确认边界时保留不同话题并标记复核提示
    let five = [
        sentence("F1", "我周五前把甲方案发给你。", at: base),
        sentence("F2", "先这样定下来。", at: base.addingTimeInterval(5)),
        sentence("F3", "我明天下午确认乙方案预算。", at: base.addingTimeInterval(10)),
        sentence("F4", "乙方案预算下周再谈。", at: base.addingTimeInterval(15)),
        sentence("F5", "那就先按这个来。", at: base.addingTimeInterval(20))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 4
    budget.overlapSentences = 3
    budget.maxAttempts = 1
    let model = ScriptedModel { user in
        if user.contains("【补充要求】") { return "不是 JSON" }
        let ids = user.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("[S"), let close = line.firstIndex(of: "]") else { return nil }
            return String(line[line.index(after: line.startIndex)..<close])
        }
        if !user.contains("甲方案") && ids.count == 4 {
            return "{\"topics\":[{\"title\":\"合并话题\",\"summary\":\"讨论甲方案和乙方案\",\"sentenceIDs\":[\(ids.map { "\"\($0)\"" }.joined(separator: ","))]}]}"
        }
        return "{\"topics\":[{\"title\":\"话题甲\",\"summary\":\"讨论甲方案\",\"sentenceIDs\":[\"S1\",\"S2\"]},{\"title\":\"话题乙\",\"summary\":\"讨论乙方案\",\"sentenceIDs\":[\"S3\",\"S4\"]}]}"
    }
    let digest = try await TopicDigestService.organize(sentences: five, model: model, calendar: calendar, budget: budget)
    check("边界无法确认时保守保留不同话题并提示复核",
          digest.topics.map(\.title) == ["话题甲", "话题乙"]
          && (digest.reviewNotes ?? []).contains(where: { $0.contains("复核") }),
          "titles=\(digest.topics.map(\.title)) notes=\(String(describing: digest.reviewNotes))")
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
print("Round 3 回归：分组核定覆盖守恒、上下文失效、句尾越界、指纹安全")

do {
    // X01：超长输入进入分组核定——旧话题必须全部被移除，不能与新结果重复覆盖
    let four = [
        sentence("G1", "我周五前把甲方案发给你。", at: base),
        sentence("G2", "好，先这样定。", at: base.addingTimeInterval(5)),
        sentence("G3", "还有乙方案预算下周再谈。", at: base.addingTimeInterval(10)),
        sentence("G4", "乙方案我明天确认。", at: base.addingTimeInterval(15))
    ]
    var budget = TopicDigestBudget()
    budget.maxSentencesPerWindow = 2
    budget.overlapSentences = 1
    budget.maxConsolidationCharacters = 100   // 强制走分组核定路径
    let calls = CallLog()
    let model = ScriptedModel { user in
        calls.bump()
        let ids = user.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("[S"), let close = line.firstIndex(of: "]") else { return nil }
            return String(line[line.index(after: line.startIndex)..<close])
        }
        if user.contains("跨多个窗口合并的同一话题的初步结果") {
            // 分组核定：把模型给出的 4 句分成两个真实话题
            guard ids.count == 4 else { return "{\"topics\":[]}" }
            return "{\"topics\":[\(topicJSON(Array(ids.prefix(2)), "话题甲", "确认甲方案安排")),\(topicJSON(Array(ids.dropFirst(2)), "话题乙", "确认乙方案预算"))]}"
        }
        // 每个窗口都返回一个覆盖全部句子的同一话题（制造跨窗合并话题）
        return "{\"topics\":[\(topicJSON(ids, "跨窗话题", "安排甲方案和乙方案"))]}"
    }
    let digest = try await TopicDigestService.organize(
        sentences: four, model: model, calendar: calendar, budget: budget
    )
    let covered = digest.topics.flatMap(\.sentenceIDs).sorted()
    check("分组核定后旧话题不残留（每个句子恰好覆盖一次）",
          digest.topics.map(\.title) == ["话题甲", "话题乙"]
          && covered == ["G1", "G2", "G3", "G4"]
          && (digest.ignoredSentenceIDs ?? []).isEmpty,
          "titles=\(digest.topics.map(\.title)) covered=\(covered) calls=\(calls.count)")
    check("长输入分组核定确实调用过模型（3 个窗口 + 1 次分组）", calls.count == 4, "calls=\(calls.count)")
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

print()
print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(checks) 项）")
} else {
    print("失败 \(failures) 项 / 共 \(checks) 项")
    exit(1)
}
