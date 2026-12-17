import Foundation

/// 带证据位置的转写句子——话题整理与回听的最小单元。
///
/// `id` 必须可追溯（段 ID + 转写 revision + 句序，由 `TopicStore` 生成），
/// 重转后 revision 变化会让旧 digest 指纹失配并被隐藏，避免旧话题指到语义不同的新句子上。
public struct TranscriptSentence: Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let audioSegmentID: String
    public let audioOffset: Double
    public let audioDuration: Double
    public let text: String
    public let wallTime: Date
    /// 句尾独立映射（跨静默/跨 span 的句子不能简单用句首+媒体时长推算，R06）
    public let wallEndTime: Date?
    /// 句尾映射是否为估算（缺失/跨静默 gap 时退回句首+时长，独立标记不冒充精确）
    public let isEndTimeEstimated: Bool
    /// 时间来自旧录音估算时为 true（不冒充精确）
    public let isTimeEstimated: Bool
    public let speaker: Speaker
    /// 原始采集时区（旧数据/演示为 nil，解释相对日期用，R08）
    public let timeZoneID: String?

    public init(
        id: String,
        audioSegmentID: String,
        audioOffset: Double,
        audioDuration: Double,
        text: String,
        wallTime: Date,
        wallEndTime: Date? = nil,
        isEndTimeEstimated: Bool = false,
        isTimeEstimated: Bool,
        speaker: Speaker,
        timeZoneID: String? = nil
    ) {
        self.id = id
        self.audioSegmentID = audioSegmentID
        self.audioOffset = audioOffset
        self.audioDuration = audioDuration
        self.text = text
        self.wallTime = wallTime
        self.wallEndTime = wallEndTime
        self.isEndTimeEstimated = isEndTimeEstimated
        self.isTimeEstimated = isTimeEstimated
        self.speaker = speaker
        self.timeZoneID = timeZoneID
    }

    public var endWallTime: Date {
        if let wallEndTime, wallEndTime >= wallTime { return wallEndTime }
        return wallTime.addingTimeInterval(max(0, audioDuration))
    }
}

/// 模型输出的一条待办候选；`evidenceSentenceIDs` 必填，不能凭空生成。
public struct TopicActionDraft: Codable, Equatable {
    public var text: String
    public var evidenceSentenceIDs: [String]
    public var deadlineText: String?

    public init(text: String, evidenceSentenceIDs: [String], deadlineText: String? = nil) {
        self.text = text
        self.evidenceSentenceIDs = evidenceSentenceIDs
        self.deadlineText = deadlineText
    }
}

public struct TopicDraft: Codable, Equatable {
    public var title: String
    public var summary: String
    public var sentenceIDs: [String]
    public var actionItems: [TopicActionDraft]?

    public init(title: String, summary: String, sentenceIDs: [String], actionItems: [TopicActionDraft]? = nil) {
        self.title = title
        self.summary = summary
        self.sentenceIDs = sentenceIDs
        self.actionItems = actionItems
    }
}

/// LLM 返回的完整草稿。`ignoredSentenceIDs` 用来显式归类寒暄/语气词，
/// 没覆盖的句子会被校验器拒绝，不允许悄悄丢掉。
public struct TopicDigestDraft: Codable, Equatable {
    public var topics: [TopicDraft]
    public var ignoredSentenceIDs: [String]?

    public init(topics: [TopicDraft], ignoredSentenceIDs: [String]? = nil) {
        self.topics = topics
        self.ignoredSentenceIDs = ignoredSentenceIDs
    }
}

public struct TopicActionItem: Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let text: String
    public let evidenceSentenceIDs: [String]
    public let deadlineText: String?

    public init(id: String, text: String, evidenceSentenceIDs: [String], deadlineText: String? = nil) {
        self.id = id
        self.text = text
        self.evidenceSentenceIDs = evidenceSentenceIDs
        self.deadlineText = deadlineText
    }
}

/// 一个真实聊天话题（一次连续讨论片段）。同一话题中断后再回来是新的时间段，
/// 时间线上保留分段，不把中间的其他话题硬折进来。
public struct ConversationTopic: Codable, Equatable, Hashable, Identifiable {
    public let id: String
    public let order: Int
    public let title: String
    public let summary: String
    public let sentenceIDs: [String]
    public let actionItems: [TopicActionItem]

    public init(
        id: String,
        order: Int,
        title: String,
        summary: String,
        sentenceIDs: [String],
        actionItems: [TopicActionItem]
    ) {
        self.id = id
        self.order = order
        self.title = title
        self.summary = summary
        self.sentenceIDs = sentenceIDs
        self.actionItems = actionItems
    }
}

public enum TopicDigestError: Error, Equatable {
    case emptyTopics
    case emptySentenceIDs(topicIndex: Int)
    case emptyTitle(topicIndex: Int)
    case emptySummary(topicIndex: Int)
    case unknownSentence(topicIndex: Int, sentenceID: String)
    case duplicateSentence(sentenceID: String)
    case unknownIgnoredSentence(sentenceID: String)
    case uncoveredSentences([String])
    case nonContiguousTopic(topicIndex: Int, sentenceID: String)
    case actionWithoutEvidence(topicIndex: Int, actionIndex: Int)
    case actionUnknownEvidence(topicIndex: Int, actionIndex: Int, sentenceID: String)
    case actionEvidenceOutsideTopic(topicIndex: Int, actionIndex: Int, sentenceID: String)
    case actionEmptyText(topicIndex: Int, actionIndex: Int)
    /// 待办证据在语义上不支持该待办（否定/未确定、责任主体不符、期限无依据）。
    case actionUnsupportedEvidence(topicIndex: Int, actionIndex: Int, reason: String)
    /// 标题/摘要里出现原话中不存在的数字或时间表达。
    case summaryUnsupportedToken(topicIndex: Int, token: String)
    /// 模型输出字段/数量超出预算（不静默截断，交给重试或报错，N04）。
    case outputBudgetExceeded(String)
}

/// 模型草稿的语义证据保护（R13）。
///
/// 确定性规则，宁可拦下让模型重试，也不把否定/未确定/已完成/对方的话变成待办，
/// 或把原话里没有的时间/数量写进摘要。
public enum TopicEvidenceGuard {

    /// 否定、撤回、拒绝或明确表示未定：这类句子不能支撑一条待办。
    private static let uncertaintyMarkers = [
        "不一定", "不确定", "还没定", "还没确定", "没确定", "没定", "未确定",
        "先不要", "不用", "没答应", "不答应", "取消", "算了", "再说", "看情况",
        "是否", "能不能", "要不要", "可不可以", "也许", "可能", "大概", "回头说",
        "不会", "不负责", "不打算", "不准备", "没打算", "拒绝", "撤回", "作废",
        "别做", "别发", "别去", "不要", "再讨论", "再议", "再定"
    ]

    /// 已经完成的事不是待办。
    private static let completionMarkers = [
        "已经", "已发", "已交", "已做", "发完了", "做完了", "完成了", "搞定了", "结束了", "早就发"
    ]

    private static let affirmativeMarkers = [
        "可以", "行", "好", "没问题", "我", "会", "负责", "确定", "安排", "确认",
        "发", "给", "回复", "完成", "处理", "准备", "约", "先", "要", "得", "去"
    ]

    private static let chineseNumerals = Set("零一二三四五六七八九十百千万两")

    /// 提取需要原话支撑的数字与时间表达。
    public static func semanticTokens(in text: String) -> [String] {
        let patterns = [
            "\\d+(?:\\.\\d+)?",
            "(?:下周|上周|本周|这周|下个月?|这个?月|上个月?|月底|月初|年底|去年|今年|明年)",
            "(?:下周|上周|本周|这周)?(?:周|礼拜)[一二三四五六日天]",
            "(?:今天|明天|后天|大后天|昨天|前天)",
            "(?:上午|中午|下午|晚上|凌晨|早上|傍晚)",
            "[零一二三四五六七八九十两]+(?:家|个|份|条|次|台|人|元|块|万|千|百|点|天|周|月|年|号)"
        ]
        var seen = Set<String>()
        var tokens: [String] = []
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, options: [], range: full) {
                let token = ns.substring(with: match.range)
                if !token.isEmpty, seen.insert(token).inserted {
                    tokens.append(token)
                }
            }
        }
        return tokens
    }

    /// 原话里是否真的包含这个数字/时间表达：
    /// - 数字按完整数字边界匹配（`5` 不能命中 `15`，`五家` 不能命中 `十五家`）；
    /// - `周五` 不能命中 `下周五`（时间修饰不同）；
    /// - 其余日期/时段词按子串匹配。
    public static func containsSemanticToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = text.startIndex
        while let range = text.range(of: token, range: searchStart..<text.endIndex) {
            searchStart = range.upperBound
            let before = range.lowerBound > text.startIndex
                ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            guard let first = token.first else { return false }
            if chineseNumerals.contains(first) {
                if let before, chineseNumerals.contains(before) || before.isNumber { continue }
                return true
            }
            if first.isASCII && first.isNumber {
                if let before, before.isNumber || before == "." { continue }
                if let after, after.isNumber || after == "." { continue }
                return true
            }
            if first == "周" || first == "礼" {
                if let before, "下上本这".contains(before) { continue }
                return true
            }
            return true
        }
        return false
    }

    public static func isUncertainOrNegative(_ text: String) -> Bool {
        uncertaintyMarkers.contains { text.contains($0) }
    }

    public static func isCompleted(_ text: String) -> Bool {
        completionMarkers.contains { text.contains($0) }
    }

    public static func isQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("？") || trimmed.contains("?") || trimmed.hasSuffix("吗")
    }

    /// 这句话是否像一句明确的本人承诺/安排（不是疑问、否定、已完成或模棱两可）。
    ///
    /// R13：生产链路说话人统一是 `.unknown`，无法只靠 speaker 判断责任主体，
    /// 因此必须有**明确第一人称**（「我/咱」）的承诺表述；「对方说明天回复」这类
    /// 没有本人主语的句子不会被当作本人待办证据。
    public static func isSupportive(_ sentence: TranscriptSentence) -> Bool {
        let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard text.contains("我") || text.contains("咱") else { return false }
        if isUncertainOrNegative(text) || isCompleted(text) || isQuestion(text) { return false }
        return affirmativeMarkers.contains { text.contains($0) }
    }

    /// 去掉日期/数字表达后的中文双字片段，用来检查待办动作/对象与原话是否有对应内容。
    static func contentBigrams(in text: String) -> [String] {
        var stripped = text
        for token in semanticTokens(in: text).sorted(by: { $0.count > $1.count }) {
            stripped = stripped.replacingOccurrences(of: token, with: " ")
        }
        let chars = Array(stripped)
        guard chars.count >= 2 else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        for index in 0..<(chars.count - 1) {
            let a = chars[index]
            let b = chars[index + 1]
            guard isCJK(a), isCJK(b) else { continue }
            let pair = String([a, b])
            if seen.insert(pair).inserted { result.append(pair) }
        }
        return result
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value)
    }

    /// 校验一条待办是否有语义上支持它的证据；返回 nil 表示通过。
    public static func actionEvidenceProblem(
        text: String,
        deadlineText: String?,
        evidence: [TranscriptSentence]
    ) -> String? {
        guard !evidence.isEmpty else { return "待办没有原话证据" }
        if evidence.allSatisfy(\.isOtherSpeaker) {
            return "证据全部来自对方，不能直接当作自己的待办"
        }
        if evidence.contains(where: { isUncertainOrNegative($0.text) }) {
            return "证据里有否定或未确定（含撤回/拒绝）的表达"
        }
        if evidence.contains(where: { isCompleted($0.text) }) {
            return "证据表示已经完成或已处理，不是待办"
        }
        guard evidence.contains(where: isSupportive) else {
            return "证据没有明确答应或安排要做这件事"
        }
        let combined = evidence.map(\.text).joined(separator: " ")
        if text.contains("我") && !combined.contains("我") {
            return "待办写成「我」要做，但证据里没有我的明确承诺"
        }
        if text.contains("我") && combined.contains("对方") {
            return "原话主语是对方，不能记成我的待办"
        }
        if text.contains("对方") && !combined.contains("对方") {
            return "待办写成「对方」要做，但证据里没有对方"
        }
        if text.contains("我") && !evidence.contains(where: { !$0.isOtherSpeaker && isSupportive($0) }) {
            return "待办写成「我」要做，但证据里没有我的明确承诺"
        }
        if let deadlineText, !deadlineText.isEmpty {
            let missing = semanticTokens(in: deadlineText)
                .filter { !containsSemanticToken($0, in: combined) }
            if !missing.isEmpty {
                return "期限「\(deadlineText)」在原话里找不到依据（\(missing.joined(separator: "、"))）"
            }
        }
        let missingInAction = semanticTokens(in: text)
            .filter { !containsSemanticToken($0, in: combined) }
        if !missingInAction.isEmpty {
            return "待办里的时间或数量在原话里找不到依据（\(missingInAction.joined(separator: "、"))）"
        }
        let bigrams = contentBigrams(in: text)
        if !bigrams.isEmpty && !bigrams.contains(where: { combined.contains($0) }) {
            return "待办的动作与原话内容对不上（没有共同表述）"
        }
        return nil
    }

    /// 标题或摘要里的数字/时间必须在话题原话里出现。
    public static func unsupportedSummaryToken(
        title: String,
        summary: String,
        sentences: [TranscriptSentence]
    ) -> String? {
        let combined = sentences.map(\.text).joined(separator: " ")
        let tokens = semanticTokens(in: title) + semanticTokens(in: summary)
        for token in tokens where !containsSemanticToken(token, in: combined) {
            return token
        }
        return nil
    }
}

private extension TranscriptSentence {
    var isOtherSpeaker: Bool {
        if case .other = speaker { return true }
        return false
    }
}

/// 校验模型草稿：所有句子必须被恰好覆盖一次（或显式 ignored），证据必须真实存在且语义支持。
public enum TopicDigestValidator {

    /// 当前算法版本。算法语义变化时递增；旧版本 digest 一律视为过期（R14）。
    public static let currentAlgorithmVersion = 2

    public static func validate(
        draft: TopicDigestDraft,
        sentences: [TranscriptSentence],
        algorithmVersion: Int = currentAlgorithmVersion,
        modelID: String,
        sessionStatusFingerprint: String? = nil,
        reviewNotes: [String] = [],
        contextFingerprint: String? = nil
    ) throws -> ConversationDigest {
        // 重复句子 ID 直接报校验错误，不能用 Dictionary(uniqueKeysWithValues:) 崩溃（R14）
        var sentenceOrder: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() {
            guard sentenceOrder[sentence.id] == nil else {
                throw TopicDigestError.duplicateSentence(sentenceID: sentence.id)
            }
            sentenceOrder[sentence.id] = index
        }
        let validIDs = Set(sentenceOrder.keys)

        var seen = Set<String>()
        let ignored = draft.ignoredSentenceIDs ?? []
        for id in ignored {
            guard validIDs.contains(id) else {
                throw TopicDigestError.unknownIgnoredSentence(sentenceID: id)
            }
            guard seen.insert(id).inserted else {
                throw TopicDigestError.duplicateSentence(sentenceID: id)
            }
        }
        let ignoredSet = Set(ignored)

        // 全部是寒暄/噪声时允许合法的空话题结果（R14）；只有「没有话题也没解释任何句子」才是错误。
        if draft.topics.isEmpty {
            if ignored.isEmpty { throw TopicDigestError.emptyTopics }
            let remaining = sentences.map(\.id).filter { !seen.contains($0) }
            if !remaining.isEmpty { throw TopicDigestError.uncoveredSentences(remaining) }
            return ConversationDigest(
                id: UUID(),
                algorithmVersion: algorithmVersion,
                modelID: modelID,
                topics: [],
                ignoredSentenceIDs: ignored,
                sourceFingerprint: TopicDigestFingerprint.make(sentences),
                createdAt: Date(),
                sessionStatusFingerprint: sessionStatusFingerprint,
                reviewNotes: reviewNotes.isEmpty ? nil : reviewNotes,
                contextFingerprint: contextFingerprint
            )
        }

        var validatedTopics: [ConversationTopic] = []

        for (topicIndex, topic) in draft.topics.enumerated() {
            guard !topic.sentenceIDs.isEmpty else {
                throw TopicDigestError.emptySentenceIDs(topicIndex: topicIndex)
            }
            let title = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw TopicDigestError.emptyTitle(topicIndex: topicIndex) }
            let summary = topic.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else { throw TopicDigestError.emptySummary(topicIndex: topicIndex) }

            // 模型可能乱序给出句子；按原时间顺序归一化
            let sortedIDs = topic.sentenceIDs.sorted { lhs, rhs in
                (sentenceOrder[lhs] ?? Int.max) < (sentenceOrder[rhs] ?? Int.max)
            }
            for id in sortedIDs {
                guard validIDs.contains(id) else {
                    throw TopicDigestError.unknownSentence(topicIndex: topicIndex, sentenceID: id)
                }
                guard seen.insert(id).inserted else {
                    throw TopicDigestError.duplicateSentence(sentenceID: id)
                }
            }

            // 话题必须对应连续时间段：中间只能夹显式 ignored 的寒暄/语气句，
            // 不能把属于别的话题的句子跳过去再拼回来（R14）。
            let indices = sortedIDs.compactMap { sentenceOrder[$0] }
            if indices.count >= 2 {
                for pair in 0..<(indices.count - 1) where indices[pair + 1] > indices[pair] + 1 {
                    for skipped in (indices[pair] + 1)..<indices[pair + 1] {
                        let skippedID = sentences[skipped].id
                        if !ignoredSet.contains(skippedID) {
                            throw TopicDigestError.nonContiguousTopic(
                                topicIndex: topicIndex, sentenceID: skippedID
                            )
                        }
                    }
                }
            }

            let topicSentences = sortedIDs.compactMap { id in
                sentenceOrder[id].map { sentences[$0] }
            }
            if let token = TopicEvidenceGuard.unsupportedSummaryToken(
                title: title, summary: summary, sentences: topicSentences
            ) {
                throw TopicDigestError.summaryUnsupportedToken(topicIndex: topicIndex, token: token)
            }

            let topicIDSet = Set(sortedIDs)
            var actions: [TopicActionItem] = []
            for (actionIndex, action) in (topic.actionItems ?? []).enumerated() {
                let text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    throw TopicDigestError.actionEmptyText(topicIndex: topicIndex, actionIndex: actionIndex)
                }
                guard !action.evidenceSentenceIDs.isEmpty else {
                    throw TopicDigestError.actionWithoutEvidence(topicIndex: topicIndex, actionIndex: actionIndex)
                }
                var evidence: [TranscriptSentence] = []
                for evidenceID in action.evidenceSentenceIDs {
                    guard validIDs.contains(evidenceID) else {
                        throw TopicDigestError.actionUnknownEvidence(
                            topicIndex: topicIndex, actionIndex: actionIndex, sentenceID: evidenceID
                        )
                    }
                    guard topicIDSet.contains(evidenceID) else {
                        throw TopicDigestError.actionEvidenceOutsideTopic(
                            topicIndex: topicIndex, actionIndex: actionIndex, sentenceID: evidenceID
                        )
                    }
                    if let index = sentenceOrder[evidenceID] {
                        evidence.append(sentences[index])
                    }
                }
                let deadline = action.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                if let problem = TopicEvidenceGuard.actionEvidenceProblem(
                    text: text, deadlineText: deadline, evidence: evidence
                ) {
                    throw TopicDigestError.actionUnsupportedEvidence(
                        topicIndex: topicIndex, actionIndex: actionIndex, reason: problem
                    )
                }
                actions.append(TopicActionItem(
                    id: "a-\(topicIndex)-\(actionIndex)-\(action.evidenceSentenceIDs.first ?? "")",
                    text: text,
                    evidenceSentenceIDs: action.evidenceSentenceIDs,
                    deadlineText: deadline
                ))
            }

            let firstID = sortedIDs.first ?? "?"
            validatedTopics.append(ConversationTopic(
                id: "t-\(topicIndex)-\(firstID)",
                order: topicIndex,
                title: title,
                summary: summary,
                sentenceIDs: sortedIDs,
                actionItems: actions
            ))
        }

        let uncovered = sentences.map(\.id).filter { !seen.contains($0) }
        guard uncovered.isEmpty else {
            throw TopicDigestError.uncoveredSentences(uncovered)
        }

        let sorted = validatedTopics.sorted { lhs, rhs in
            let l = lhs.sentenceIDs.compactMap { sentenceOrder[$0] }.min() ?? Int.max
            let r = rhs.sentenceIDs.compactMap { sentenceOrder[$0] }.min() ?? Int.max
            return l < r
        }
        // 排序后重新编号 order/id，避免模型原始顺序与展示顺序不一致（R14）。
        let topics = sorted.enumerated().map { index, topic in
            ConversationTopic(
                id: "t-\(index)-\(topic.sentenceIDs.first ?? "?")",
                order: index,
                title: topic.title,
                summary: topic.summary,
                sentenceIDs: topic.sentenceIDs,
                actionItems: topic.actionItems
            )
        }
        return ConversationDigest(
            id: UUID(),
            algorithmVersion: algorithmVersion,
            modelID: modelID,
            topics: topics,
            ignoredSentenceIDs: ignored,
            sourceFingerprint: TopicDigestFingerprint.make(sentences),
            createdAt: Date(),
            sessionStatusFingerprint: sessionStatusFingerprint,
            reviewNotes: reviewNotes.isEmpty ? nil : reviewNotes,
            contextFingerprint: contextFingerprint
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// 一次话题整理的正式结果。它是派生信息：可以重算、回滚，不修改原始转写与录音。
public struct ConversationDigest: Codable, Equatable, Identifiable {
    public let id: UUID
    public var algorithmVersion: Int
    public var modelID: String
    public var topics: [ConversationTopic]
    public var ignoredSentenceIDs: [String]
    /// 生成时输入句子的指纹；原话被重转/修订后指纹变化 → 话题需要重新整理。
    public var sourceFingerprint: String
    public var createdAt: Date
    /// 生成时的会话完整性指纹：缺失/重复片序变化后旧整理结果也视为过期（R11/R14）。
    public var sessionStatusFingerprint: String?
    /// 语义核定阶段留下的复核提示（例如跨窗口边界争议未能确认，R02/N02）。
    public var reviewNotes: [String]?
    /// 生成时实际使用的跨天/跨会话上下文指纹（X04）：上下文原话变化后旧摘要同样过期。
    public var contextFingerprint: String?

    public init(
        id: UUID = UUID(),
        algorithmVersion: Int = TopicDigestValidator.currentAlgorithmVersion,
        modelID: String,
        topics: [ConversationTopic],
        ignoredSentenceIDs: [String] = [],
        sourceFingerprint: String = "",
        createdAt: Date = Date(),
        sessionStatusFingerprint: String? = nil,
        reviewNotes: [String]? = nil,
        contextFingerprint: String? = nil
    ) {
        self.id = id
        self.algorithmVersion = algorithmVersion
        self.modelID = modelID
        self.topics = topics
        self.ignoredSentenceIDs = ignoredSentenceIDs
        self.sourceFingerprint = sourceFingerprint
        self.createdAt = createdAt
        self.sessionStatusFingerprint = sessionStatusFingerprint
        self.reviewNotes = reviewNotes
        self.contextFingerprint = contextFingerprint
    }

    /// 原话变化或算法版本升级都视为过期；会话完整性变化同样过期（R11）；
    /// 提供跨天上下文指纹时，上下文变化也会过期（X04）。
    /// 模型切换不自动作废（用户可手动重新整理），模型 ID 仍记录在案供追溯。
    public func isStale(
        for sentences: [TranscriptSentence],
        sessionStatusFingerprint: String? = nil,
        contextFingerprint: String? = nil
    ) -> Bool {
        if algorithmVersion != TopicDigestValidator.currentAlgorithmVersion { return true }
        if sourceFingerprint != TopicDigestFingerprint.make(sentences) { return true }
        if let sessionStatusFingerprint, self.sessionStatusFingerprint != sessionStatusFingerprint { return true }
        if let contextFingerprint, self.contextFingerprint != contextFingerprint { return true }
        return false
    }
}

/// 原话集合的稳定指纹（FNV-1a 64 位）。用于判断已有话题结果是否还对应当前转写。
public enum TopicDigestFingerprint {
    public static func make(_ sentences: [TranscriptSentence]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }
        // R14：安全、保留亚秒精度的时间编码，避免 Int(Double) 对非有限/超大值运行时失败（X04）。
        func timeStamp(_ date: Date) -> String {
            let value = date.timeIntervalSince1970
            guard value.isFinite else { return "nan" }
            guard abs(value) < 1e15 else { return value > 0 ? "huge+" : "huge-" }
            return String(format: "%.3f", value)
        }
        for sentence in sentences {
            feed(sentence.id)
            feed("|\(String(format: "%.3f", sentence.audioOffset))|")
            feed("\(String(format: "%.3f", sentence.audioDuration))|")
            feed(timeStamp(sentence.wallTime))
            feed("|")
            feed(sentence.isTimeEstimated ? "est|" : "exact|")
            feed(timeStamp(sentence.endWallTime))
            feed("|")
            feed(sentence.isEndTimeEstimated ? "endest|" : "endexact|")
            feed(sentence.timeZoneID ?? "-")
            feed("|")
            feed(sentence.speaker.displayName)
            feed("|")
            feed(sentence.text.trimmingCharacters(in: .whitespacesAndNewlines))
            feed("\n")
        }
        return String(format: "%016llx", hash)
    }

    /// 会话完整性状态指纹：缺片/重复/旧协议变化会改变指纹（R11/R14）。
    public static func make(statuses: [TopicSessionStatus]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }
        for status in statuses.sorted(by: { $0.sessionID < $1.sessionID }) {
            feed(status.sessionID)
            feed("|\(status.missingSequences.map(String.init).joined(separator: ","))|")
            feed("\(status.duplicateSequences.map(String.init).joined(separator: ","))|")
            feed(status.hasInvalidSequence ? "invalid|" : "ok|")
            feed(status.isLegacy ? "legacy\n" : "v2\n")
        }
        return String(format: "%016llx", hash)
    }
}

/// 会话完整性提示：缺片/重复片序/非法片序要交给模型与界面，不能推断缺失内容。
public struct TopicSessionStatus: Equatable {
    public let sessionID: String
    public let missingSequences: [Int]
    public let duplicateSequences: [Int]
    public let hasInvalidSequence: Bool
    public let isLegacy: Bool

    public init(
        sessionID: String,
        missingSequences: [Int] = [],
        duplicateSequences: [Int] = [],
        hasInvalidSequence: Bool = false,
        isLegacy: Bool = false
    ) {
        self.sessionID = sessionID
        self.missingSequences = missingSequences
        self.duplicateSequences = duplicateSequences
        self.hasInvalidSequence = hasInvalidSequence
        self.isLegacy = isLegacy
    }

    public var hasCompletenessIssue: Bool {
        isLegacy || !missingSequences.isEmpty || !duplicateSequences.isEmpty || hasInvalidSequence
    }

    public var note: String? {
        var parts: [String] = []
        if isLegacy {
            parts.append("有一段旧版录音没有会话编号，无法确认它是否属于同一场对话")
        }
        if !missingSequences.isEmpty {
            parts.append("缺少第 \(Self.compressed(missingSequences)) 片，缺失期间说了什么未知，不要当成没发生或自行补全")
        }
        if !duplicateSequences.isEmpty {
            parts.append("片序 \(Self.compressed(duplicateSequences)) 重复，内容可能重叠或来自不同文件，不要重复计入")
        }
        if hasInvalidSequence {
            parts.append("片序异常（负数、跨度过大或溢出），时间线可能不完整")
        }
        guard !parts.isEmpty else { return nil }
        // 保留会话归属：同一天多个会话的完整性提示不合并成一条（R07/N05）
        let tag = isLegacy ? "旧协议录音" : "会话 \(sessionID.prefix(8))"
        return "\(tag)：\(parts.joined(separator: "；"))"
    }

    /// 大量缺片序号压缩成区间（1–20、23），避免提示词被序号刷爆（N05）。
    static func compressed(_ numbers: [Int]) -> String {
        let sorted = Array(Set(numbers)).sorted()
        guard let first = sorted.first else { return "" }
        var pieces: [String] = []
        var start = first
        var previous = first
        for value in sorted.dropFirst() {
            if value == previous + 1 {
                previous = value
                continue
            }
            pieces.append(start == previous ? "\(start)" : "\(start)–\(previous)")
            start = value
            previous = value
        }
        pieces.append(start == previous ? "\(start)" : "\(start)–\(previous)")
        return pieces.joined(separator: "、")
    }
}

/// 窗口预算：控制单次模型输入/输出规模，长录音按窗口整理再合并（R05）。
public struct TopicDigestBudget: Equatable {
    /// 单个窗口允许的提示词字符预算（原话行 + 时间 + 说话人）
    public var maxWindowCharacters: Int
    /// 单个窗口最多句子数
    public var maxSentencesPerWindow: Int
    /// 相邻窗口重叠句子数，用于识别并合并跨窗口的同一话题
    public var overlapSentences: Int
    /// 每个窗口最多调用模型次数（含首次）
    public var maxAttempts: Int
    public var maxTitleCharacters: Int
    public var maxSummaryCharacters: Int
    public var maxActionCharacters: Int
    public var maxDeadlineCharacters: Int
    public var maxActionsPerTopic: Int
    public var maxTopicsPerWindow: Int
    /// 跨窗口合并后若原话总字符超过该上限，不做整体重整理（退化为保守合并，见 R05/N03）
    public var maxConsolidationCharacters: Int
    /// 单次请求预留：结构化 JSON 输出空间
    public var reservedOutputCharacters: Int
    /// 单次请求预留：校验反馈重试文本空间
    public var reservedFeedbackCharacters: Int

    public init(
        maxWindowCharacters: Int = 3200,
        maxSentencesPerWindow: Int = 40,
        overlapSentences: Int = 2,
        maxAttempts: Int = 3,
        maxTitleCharacters: Int = 24,
        maxSummaryCharacters: Int = 160,
        maxActionCharacters: Int = 60,
        maxDeadlineCharacters: Int = 24,
        maxActionsPerTopic: Int = 6,
        maxTopicsPerWindow: Int = 12,
        maxConsolidationCharacters: Int = 3600,
        reservedOutputCharacters: Int = 600,
        reservedFeedbackCharacters: Int = 300
    ) {
        self.maxWindowCharacters = maxWindowCharacters
        self.maxSentencesPerWindow = maxSentencesPerWindow
        self.overlapSentences = overlapSentences
        self.maxAttempts = maxAttempts
        self.maxTitleCharacters = maxTitleCharacters
        self.maxSummaryCharacters = maxSummaryCharacters
        self.maxActionCharacters = maxActionCharacters
        self.maxDeadlineCharacters = maxDeadlineCharacters
        self.maxActionsPerTopic = maxActionsPerTopic
        self.maxTopicsPerWindow = maxTopicsPerWindow
        self.maxConsolidationCharacters = maxConsolidationCharacters
        self.reservedOutputCharacters = reservedOutputCharacters
        self.reservedFeedbackCharacters = reservedFeedbackCharacters
    }
}

/// 发送给语义模型的提示词（纯逻辑可测试）。
/// 输出契约：严格 JSON `TopicDigestDraft`，句子只能用本次输入里从 `[S1]` 开始的短编号。
public enum TopicDigestPrompt {

    public static let systemInstructions = """
    你是 Athos 的对话整理助手。用户会给你一场聊天（或一天内的录音）按时间顺序排列的原话，每句有唯一编号，从 [S1] 开始连续编号；每次输入都会重新从 S1 编号。
    请把原话按**真实讨论的事情（话题）**分组，并完成：
    1. 给每个话题生成简洁、具体的标题（不超过 20 个汉字，说明讨论了什么，不要「关于某事的讨论」「工作相关」这类空泛标题）。
    2. 写 1–3 句摘要（不超过 120 个汉字），只包含原话能支持的事实；原话里没有的数字、日期、人名不能编造；区分已确定和未确定的事。
    3. 把寒暄、语气词、与任何事项无关的句子放进 ignoredSentenceIDs。
    4. 只为原话里**明确存在的待办/答应要做的事**生成 actionItems；每条必须有非空的 evidenceSentenceIDs 且只能引用同一话题里的句子编号；没有待办的话题不要返回 actionItems 字段或返回空数组。原话是否定、未确定、疑问或对方说的话，不能当成待办；待办正文不超过 40 个汉字。
    5. 所有输入句子必须且只能出现一次：要么在某一个 topic.sentenceIDs 里，要么在 ignoredSentenceIDs 里。不允许多个话题共享句子，也不允许遗漏。
    6. 同一件事中间被打断、之后又继续：作为不同时间段的话题分别列出，不要用不连续句子拼成一个话题。
    7. 如果输入带有【完整性提示】，缺失片段不要推断成已经发生的事，也不要在摘要中补全缺失内容。
    8. 同一话题跨多段原话时，以后面的话为准：后续原话如果修改、撤回、取消或改变了前面的承诺/期限，最终摘要和待办必须反映最新有效结论，不能保留已撤回的待办。
    9. 待办必须是**本人明确答应/安排要做的事**；对方说的话、请求、讨论、已完成的事、否定或未确定的事都不算。摘要与待办中的时间、数量必须来自原话，不得改写数量。
    10. 只输出 JSON，不要 Markdown 代码块或解释。结构：
    {"topics":[{"title":"...","summary":"...","sentenceIDs":["S1","S2"],"actionItems":[{"text":"...","evidenceSentenceIDs":["S2"],"deadlineText":"周五"}]}],"ignoredSentenceIDs":["S3"]}
    """

    /// 本次输入里第 index 句（从 0 开始）对模型展示的短编号。
    public static func shortID(at index: Int) -> String { "S\(index + 1)" }

    /// 提示词单行的近似字符数（用于窗口预算；不再截断单句内容，避免丢语义，N05）。
    public static func lineCharacterCount(for sentence: TranscriptSentence, budget: TopicDigestBudget = TopicDigestBudget()) -> Int {
        let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = sentence.speaker.displayName
        // [S123] yyyy-MM-dd HH:mm:ss 说话人：正文
        return 8 + 19 + speaker.count + 1 + text.count + 1
    }

    /// 单次模型请求的固定开销（系统指令 + 输出预留 + 重试反馈预留 + 完整性提示），
    /// 窗口长度预算按「完整请求」扣掉它，而不是只算原话行（N05）。
    public static func requestOverheadCharacters(
        notes: [String],
        budget: TopicDigestBudget = TopicDigestBudget()
    ) -> Int {
        let notesChars = notes.reduce(0) { $0 + $1.count + 3 }
        return systemInstructions.count
            + max(0, budget.reservedOutputCharacters)
            + max(0, budget.reservedFeedbackCharacters)
            + notesChars
    }

    private static func timeFormatter(for sentence: TranscriptSentence, fallback: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = fallback
        formatter.locale = Locale(identifier: "zh_CN")
        if let zoneID = sentence.timeZoneID, let zone = TimeZone(identifier: zoneID) {
            formatter.timeZone = zone
        } else {
            formatter.timeZone = fallback.timeZone
        }
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    public static func userPrompt(
        sentences: [TranscriptSentence],
        calendar: Calendar = .current,
        completenessNotes: [String] = [],
        feedback: String? = nil,
        extraInstructions: String? = nil,
        budget: TopicDigestBudget = TopicDigestBudget()
    ) -> String {
        let lines = sentences.enumerated().map { index, sentence in
            let speaker = sentence.speaker.displayName
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let stamp = timeFormatter(for: sentence, fallback: calendar).string(from: sentence.wallTime)
            return "[\(shortID(at: index))] \(stamp) \(speaker)：\(text)"
        }
        var sections: [String] = []
        sections.append("以下是需要整理的原话，共 \(sentences.count) 句（时间为各句原始采集时区的完整日期与时刻）：\n" + lines.joined(separator: "\n"))
        let zones = Set(sentences.compactMap(\.timeZoneID)).sorted()
        if !zones.isEmpty {
            sections.append("【采集时区】\(zones.joined(separator: "、"))；原话中的「明天/周五」等相对时间按录音采集时的时区与日期解释。")
        }
        if let extraInstructions, !extraInstructions.isEmpty {
            sections.append("【补充要求】\n\(extraInstructions)")
        }
        if !completenessNotes.isEmpty {
            sections.append("【完整性提示】\n" + completenessNotes.map { "· \($0)" }.joined(separator: "\n"))
        }
        if let feedback, !feedback.isEmpty {
            sections.append("【上次输出问题】\(feedback)\n请修正后只返回符合结构的 JSON。")
        }
        return sections.joined(separator: "\n\n")
    }

    /// 把模型返回的短编号（S1、S2…）映射回内部真实句子 ID；无法识别的编号原样保留，
    /// 交给校验器拒绝并触发重试（不会静默重指）。
    public static func mapDraftIDs(
        _ draft: TopicDigestDraft,
        sentences: [TranscriptSentence]
    ) -> TopicDigestDraft {
        func realID(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("S"), let number = Int(trimmed.dropFirst()),
                  number >= 1, number <= sentences.count else {
                return trimmed
            }
            return sentences[number - 1].id
        }
        let topics = draft.topics.map { topic -> TopicDraft in
            let actions = topic.actionItems?.map { action in
                TopicActionDraft(
                    text: action.text,
                    evidenceSentenceIDs: action.evidenceSentenceIDs.map(realID),
                    deadlineText: action.deadlineText
                )
            }
            return TopicDraft(
                title: topic.title,
                summary: topic.summary,
                sentenceIDs: topic.sentenceIDs.map(realID),
                actionItems: actions
            )
        }
        return TopicDigestDraft(
            topics: topics,
            ignoredSentenceIDs: draft.ignoredSentenceIDs?.map(realID)
        )
    }

    /// 严格顶层对象解析：从说明文字里找到第一个完整、字符串感知的 JSON 对象。
    /// 花括号出现在字符串里或前后有多余内容时不会截错（R14）。
    public static func parseDraft(from raw: String) throws -> TopicDigestDraft {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if let fence = text.range(of: "```", options: .backwards) {
                text = String(text[..<fence.lowerBound])
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let object = try extractFirstObject(from: text)
        guard let data = object.data(using: .utf8) else {
            throw TopicDigestParseError.invalidUTF8
        }
        do {
            return try JSONDecoder().decode(TopicDigestDraft.self, from: data)
        } catch {
            throw TopicDigestParseError.invalidJSON(error.localizedDescription)
        }
    }

    private static func extractFirstObject(from text: String) throws -> String {
        let chars = Array(text)
        // 顶层必须是对象：跳过前面的说明文字后，第一个结构性括号必须是 `{`
        guard let start = chars.firstIndex(where: { $0 == "{" || $0 == "[" }) else {
            throw TopicDigestParseError.invalidJSON("找不到 JSON 对象")
        }
        guard chars[start] == "{" else {
            throw TopicDigestParseError.invalidJSON("顶层必须是 JSON 对象，不能是数组或其他结构")
        }
        var depth = 0
        var inString = false
        var escaped = false
        for index in start..<chars.count {
            let ch = chars[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return String(chars[start...index])
                }
            }
        }
        throw TopicDigestParseError.invalidJSON("JSON 对象没有闭合")
    }
}

public enum TopicDigestParseError: Error, Equatable {
    case invalidUTF8
    case invalidJSON(String)
}

/// 统一语义模型接口：端侧 Foundation Models、Qwen3-4B/MLX 或显式授权的云端
/// 都通过同一「系统指令 + 用户输入 → 原始文本」接口接入，业务侧只依赖本协议。
public protocol TopicLanguageModel {
    var modelID: String { get }
    func complete(system: String, user: String) async throws -> String
}

public enum TopicDigestServiceError: Error, Equatable {
    case unavailable
    case generationFailed(String)
    case validation(TopicDigestError)
    case parsing(TopicDigestParseError)
    /// 输入句子本身不合法（重复 ID 走 validation.duplicateSentence；顺序/时间非法走这里）
    case invalidInput(sentenceID: String, reason: String)
}

/// 从句子生成经过证据校验的话题整理结果。
///
/// 长输入按字符预算切成有重叠的窗口，逐窗调用模型、校验并映射回真实句子 ID，
/// 再按重叠句子合并跨窗口的同一话题，最后对全部句子做一次总校验（R05）。
public enum TopicDigestService {

    public static func organize(
        sentences: [TranscriptSentence],
        sessionStatuses: [TopicSessionStatus] = [],
        model: TopicLanguageModel,
        algorithmVersion: Int = TopicDigestValidator.currentAlgorithmVersion,
        calendar: Calendar = .current,
        budget: TopicDigestBudget = TopicDigestBudget(),
        extraInstructions: String? = nil,
        contextFingerprint: String? = nil
    ) async throws -> ConversationDigest {
        guard !sentences.isEmpty else { throw TopicDigestError.emptyTopics }
        // N01：入口统一校验唯一性与输入合法性，避免跨窗合并时重复键崩溃；同时显式要求时间顺序。
        var seenID = Set<String>()
        var lastWall: Date?
        for sentence in sentences {
            guard seenID.insert(sentence.id).inserted else {
                throw TopicDigestServiceError.validation(.duplicateSentence(sentenceID: sentence.id))
            }
            guard sentence.audioOffset.isFinite, sentence.audioOffset >= 0,
                  sentence.audioDuration.isFinite, sentence.audioDuration > 0 else {
                throw TopicDigestServiceError.invalidInput(sentenceID: sentence.id, reason: "音频偏移或时长非法")
            }
            guard sentence.wallTime.timeIntervalSince1970.isFinite,
                  sentence.endWallTime.timeIntervalSince1970.isFinite else {
                throw TopicDigestServiceError.invalidInput(sentenceID: sentence.id, reason: "墙上时间非法")
            }
            if let lastWall, sentence.wallTime < lastWall.addingTimeInterval(-0.001) {
                throw TopicDigestServiceError.invalidInput(sentenceID: sentence.id, reason: "输入句子时间顺序倒退")
            }
            lastWall = sentence.wallTime
            let derivedEnd = sentence.wallTime.timeIntervalSince1970
                + max(0, sentence.audioDuration)
            guard derivedEnd.isFinite else {
                throw TopicDigestServiceError.invalidInput(sentenceID: sentence.id, reason: "墙体时间溢出")
            }
        }
        let notes = Array(Set(sessionStatuses.compactMap(\.note))).sorted()
        let statusFingerprint = TopicDigestFingerprint.make(statuses: sessionStatuses)
        let windows = makeWindows(sentences: sentences, budget: budget, notes: notes)
        var windowDigests: [ConversationDigest] = []
        for window in windows {
            let digest = try await organizeWindow(
                window,
                allNotes: notes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions
            )
            windowDigests.append(digest)
        }
        let mergeResult = merge(windowDigests: windowDigests, sentences: sentences)
        var reviewNotes: [String] = []
        let needsConsolidation = windowDigests.count > 1
            && (!mergeResult.multiWindowSentenceSets.isEmpty || mergeResult.boundaryConflict)
        if needsConsolidation {
            let fullChars = sentences.reduce(0) { $0 + TopicDigestPrompt.lineCharacterCount(for: $1, budget: budget) }
            let fullRequestChars = fullChars + TopicDigestPrompt.requestOverheadCharacters(notes: notes, budget: budget)
            if fullRequestChars <= max(1, budget.maxConsolidationCharacters) {
                // N03：整体最终语义核定——以全部原话 + 初步窗口结果为输入，重新生成最终结论
                let instructions = consolidationInstructions(
                    draft: mergeResult.draft,
                    boundaryConflict: mergeResult.boundaryConflict,
                    sentences: sentences,
                    extra: extraInstructions,
                    basis: "同一场对话跨多个窗口得到的初步整理结果"
                )
                do {
                    let digest = try await organizeWindow(
                        sentences,
                        allNotes: notes,
                        model: model,
                        algorithmVersion: algorithmVersion,
                        calendar: calendar,
                        budget: budget,
                        extraInstructions: instructions
                    )
                    return ConversationDigest(
                        id: digest.id,
                        algorithmVersion: digest.algorithmVersion,
                        modelID: digest.modelID,
                        topics: digest.topics,
                        ignoredSentenceIDs: digest.ignoredSentenceIDs,
                        sourceFingerprint: digest.sourceFingerprint,
                        createdAt: digest.createdAt,
                        sessionStatusFingerprint: statusFingerprint,
                        reviewNotes: digest.reviewNotes,
                        contextFingerprint: contextFingerprint
                    )
                } catch let error as TopicDigestServiceError {
                    if mergeResult.boundaryConflict {
                        // N02：无法确认边界时保留不同话题并显式提示复核，不强行合并
                        reviewNotes.append("跨窗口话题边界未能通过模型重新确认，已保留不同话题，请复核")
                    } else {
                        throw error
                    }
                }
            } else {
                // 超长输入：对跨窗口话题分组做最终语义核定（原始窗口结果保留为输入）
                do {
                    let consolidated = try await consolidateGroups(
                        draft: mergeResult.draft,
                        groups: mergeResult.multiWindowSentenceSets,
                        sentences: sentences,
                        notes: notes,
                        model: model,
                        algorithmVersion: algorithmVersion,
                        calendar: calendar,
                        budget: budget,
                        extra: extraInstructions
                    )
                    reviewNotes.append("长对话跨窗口话题已分组重新核定")
                    return try validateDraft(
                        consolidated, sentences: sentences, algorithmVersion: algorithmVersion,
                        modelID: model.modelID, sessionStatusFingerprint: statusFingerprint,
                        reviewNotes: reviewNotes, contextFingerprint: contextFingerprint
                    )
                } catch {
                    if mergeResult.boundaryConflict {
                        reviewNotes.append("跨窗口话题边界未能确认，已保留不同话题，请复核")
                    } else {
                        throw error
                    }
                }
            }
        }
        if mergeResult.boundaryConflict {
            reviewNotes.append("跨窗口话题边界存在争议，已保守保留不同话题，请复核")
        }
        return try validateDraft(
            mergeResult.draft, sentences: sentences, algorithmVersion: algorithmVersion,
            modelID: model.modelID, sessionStatusFingerprint: statusFingerprint,
            reviewNotes: reviewNotes, contextFingerprint: contextFingerprint
        )
    }

    private static func validateDraft(
        _ draft: TopicDigestDraft,
        sentences: [TranscriptSentence],
        algorithmVersion: Int,
        modelID: String,
        sessionStatusFingerprint: String?,
        reviewNotes: [String],
        contextFingerprint: String? = nil
    ) throws -> ConversationDigest {
        do {
            return try TopicDigestValidator.validate(
                draft: draft,
                sentences: sentences,
                algorithmVersion: algorithmVersion,
                modelID: modelID,
                sessionStatusFingerprint: sessionStatusFingerprint,
                reviewNotes: reviewNotes,
                contextFingerprint: contextFingerprint
            )
        } catch let error as TopicDigestError {
            throw TopicDigestServiceError.validation(error)
        }
    }

    /// 按**完整请求字符预算**切窗（原话行 + 系统指令 + 完整性提示 + 输出/反馈预留）；
    /// 相邻窗口保留 `overlapSentences` 句重叠，用来识别跨窗话题（N05）。
    public static func makeWindows(
        sentences: [TranscriptSentence],
        budget: TopicDigestBudget,
        notes: [String] = []
    ) -> [[TranscriptSentence]] {
        guard !sentences.isEmpty else { return [] }
        let overhead = TopicDigestPrompt.requestOverheadCharacters(notes: notes, budget: budget)
        let maxLineChars = max(1, budget.maxWindowCharacters - overhead)
        let maxCount = max(1, budget.maxSentencesPerWindow)
        var windows: [[TranscriptSentence]] = []
        var start = 0
        while start < sentences.count {
            var end = start
            var chars = 0
            while end < sentences.count {
                let line = TopicDigestPrompt.lineCharacterCount(for: sentences[end], budget: budget)
                let wouldBe = end == start ? line : chars + line
                if end > start && (wouldBe > maxLineChars || end - start >= maxCount) {
                    break
                }
                chars = wouldBe
                end += 1
            }
            windows.append(Array(sentences[start..<end]))
            if end >= sentences.count { break }
            let overlap = min(max(0, budget.overlapSentences), max(0, end - start - 1))
            let next = end - overlap
            start = next > start ? next : end
        }
        return windows
    }

    private static func organizeWindow(
        _ window: [TranscriptSentence],
        allNotes: [String],
        model: TopicLanguageModel,
        algorithmVersion: Int,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extraInstructions: String? = nil
    ) async throws -> ConversationDigest {
        let maxAttempts = max(1, budget.maxAttempts)
        var feedback: String?
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回结果")
        for attempt in 1...maxAttempts {
            let user = TopicDigestPrompt.userPrompt(
                sentences: window,
                calendar: calendar,
                completenessNotes: allNotes,
                feedback: feedback,
                extraInstructions: extraInstructions,
                budget: budget
            )
            let raw: String
            do {
                raw = try await model.complete(system: TopicDigestPrompt.systemInstructions, user: user)
            } catch {
                lastError = .generationFailed(error.localizedDescription)
                feedback = "上一次生成失败，请严格输出符合结构的 JSON"
                if attempt == maxAttempts { throw lastError }
                continue
            }
            do {
                let parsed = try TopicDigestPrompt.parseDraft(from: raw)
                let mapped = TopicDigestPrompt.mapDraftIDs(parsed, sentences: window)
                // N04：超出预算直接返回结构化错误让模型收敛或显式失败，不静默截断丢弃待办
                try checkBudget(mapped, budget: budget)
                return try TopicDigestValidator.validate(
                    draft: mapped,
                    sentences: window,
                    algorithmVersion: algorithmVersion,
                    modelID: model.modelID
                )
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                #if DEBUG
                let sample = raw.prefix(240).replacingOccurrences(of: "\n", with: "⏎")
                LinkLog.write("话题：模型输出无法解析（\(raw.count) 字，\(error)）开头：\(sample)")
                #endif
                feedback = "输出不是合法 JSON（\(error)），请只返回 JSON"
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                // N05：重试反馈全部转回当前窗口短编号，避免模型同时面对两套编号
                feedback = describe(error, shortID: { shortID(for: $0, in: window) })
                #if DEBUG
                LinkLog.write("话题：模型输出未通过校验（\(raw.count) 字）：\(feedback ?? "")")
                #endif
            }
            if attempt == maxAttempts { throw lastError }
        }
        throw lastError
    }

    private static func shortID(for realID: String, in window: [TranscriptSentence]) -> String {
        if let index = window.firstIndex(where: { $0.id == realID }) {
            return TopicDigestPrompt.shortID(at: index)
        }
        return realID
    }

    /// 输出预算硬约束：超限返回结构化错误（交给重试/显式失败），不截断文本、不丢弃待办（N04）。
    private static func checkBudget(_ draft: TopicDigestDraft, budget: TopicDigestBudget) throws {
        let maxTopics = max(1, budget.maxTopicsPerWindow)
        if draft.topics.count > maxTopics {
            throw TopicDigestError.outputBudgetExceeded("话题数量 \(draft.topics.count) 超过单窗上限 \(maxTopics)")
        }
        for (index, topic) in draft.topics.enumerated() {
            let title = topic.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = topic.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if budget.maxTitleCharacters > 0, title.count > budget.maxTitleCharacters {
                throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 个话题标题超过 \(budget.maxTitleCharacters) 字，请精简表述")
            }
            if budget.maxSummaryCharacters > 0, summary.count > budget.maxSummaryCharacters {
                throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 个话题摘要超过 \(budget.maxSummaryCharacters) 字，请精简表述")
            }
            let actions = topic.actionItems ?? []
            if budget.maxActionsPerTopic > 0, actions.count > budget.maxActionsPerTopic {
                throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 个话题有 \(actions.count) 条待办，超过单话题上限 \(budget.maxActionsPerTopic)，请全部保留并拆分更小的话题")
            }
            for (actionIndex, action) in actions.enumerated() {
                let text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if budget.maxActionCharacters > 0, text.count > budget.maxActionCharacters {
                    throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 个话题第 \(actionIndex + 1) 条待办正文超过 \(budget.maxActionCharacters) 字，请精简且保留完整时间/数量")
                }
                if let deadline = action.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines),
                   budget.maxDeadlineCharacters > 0, deadline.count > budget.maxDeadlineCharacters {
                    throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 个话题第 \(actionIndex + 1) 条待办期限超过 \(budget.maxDeadlineCharacters) 字，请保留完整期限")
                }
            }
        }
    }

    private struct MergeResult {
        var draft: TopicDigestDraft
        /// 由多个窗口共同形成的话题（需要最终语义核定，N03）
        var multiWindowSentenceSets: [[String]]
        /// 有窗口话题同时命中多个已有话题（边界争议，不能直接合并，N02）
        var boundaryConflict: Bool
    }

    private static func indexOrder(_ sentences: [TranscriptSentence]) -> [String: Int] {
        var order: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() where order[sentence.id] == nil {
            order[sentence.id] = index
        }
        return order
    }

    private static func mergeAction(_ actions: inout [TopicActionDraft], _ incoming: TopicActionDraft) {
        let key = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = actions.firstIndex(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == key }) {
            var existing = actions[index]
            var ids = existing.evidenceSentenceIDs
            for id in incoming.evidenceSentenceIDs where !ids.contains(id) {
                ids.append(id)
            }
            existing.evidenceSentenceIDs = ids
            if let deadline = incoming.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines), !deadline.isEmpty {
                existing.deadlineText = deadline
            }
            actions[index] = existing
        } else {
            actions.append(incoming)
        }
    }

    /// 把各窗口结果按共享句子合并：唯一命中时合并为同一话题；
    /// 命中多个已有话题视为**边界争议**，不强行合并（N02），等待最终语义核定或保守拆分。
    private static func merge(
        windowDigests: [ConversationDigest],
        sentences: [TranscriptSentence]
    ) -> MergeResult {
        let order = indexOrder(sentences)
        struct Working {
            var title: String
            var summary: String
            var sentenceIDs: [String]
            var actions: [TopicActionDraft]
            var windowIndices: Set<Int>
        }
        var merged: [Working] = []
        var boundaryConflict = false

        func orderedIDs(_ ids: Set<String>) -> [String] {
            ids.sorted { (order[$0] ?? Int.max) < (order[$1] ?? Int.max) }
        }
        func distance(from position: Int, to group: Working) -> Int {
            group.sentenceIDs.compactMap { order[$0] }.map { abs($0 - position) }.min() ?? Int.max
        }

        for (windowIndex, digest) in windowDigests.enumerated() {
            for topic in digest.topics {
                let incomingIDs = Set(topic.sentenceIDs)
                let incomingActions = topic.actionItems.map {
                    TopicActionDraft(text: $0.text, evidenceSentenceIDs: $0.evidenceSentenceIDs, deadlineText: $0.deadlineText)
                }
                let matchIndices = merged.indices.filter { index in
                    !Set(merged[index].sentenceIDs).isDisjoint(with: incomingIDs)
                }
                if matchIndices.isEmpty {
                    merged.append(Working(
                        title: topic.title,
                        summary: topic.summary,
                        sentenceIDs: topic.sentenceIDs,
                        actions: incomingActions,
                        windowIndices: [windowIndex]
                    ))
                    continue
                }
                if matchIndices.count == 1 {
                    let index = matchIndices[0]
                    var group = merged[index]
                    let union = Set(group.sentenceIDs).union(incomingIDs)
                    group.sentenceIDs = orderedIDs(union)
                    // 后一个窗口看到了更新的上下文（修改/撤回/改期），暂以后窗标题摘要为准，最终由核定阶段重写
                    group.title = topic.title
                    group.summary = topic.summary
                    for action in incomingActions {
                        mergeAction(&group.actions, action)
                    }
                    group.windowIndices.insert(windowIndex)
                    merged[index] = group
                    continue
                }
                // N02：同时命中多个已有话题 → 不合并它们，把新句子按时间距离就近归入，并标记边界争议
                boundaryConflict = true
                let covered = Set(matchIndices.flatMap { merged[$0].sentenceIDs })
                var additions: [Int: [String]] = [:]
                for id in topic.sentenceIDs where !covered.contains(id) {
                    guard let position = order[id] else { continue }
                    let best = matchIndices.min { lhs, rhs in
                        distance(from: position, to: merged[lhs]) < distance(from: position, to: merged[rhs])
                    } ?? matchIndices[0]
                    additions[best, default: []].append(id)
                }
                for index in matchIndices {
                    if let add = additions[index] {
                        let union = Set(merged[index].sentenceIDs).union(add)
                        merged[index].sentenceIDs = union.sorted {
                            (order[$0] ?? Int.max) < (order[$1] ?? Int.max)
                        }
                    }
                    merged[index].windowIndices.insert(windowIndex)
                }
                for action in incomingActions {
                    guard let evidenceID = action.evidenceSentenceIDs.first, let position = order[evidenceID] else { continue }
                    let best = matchIndices.min { lhs, rhs in
                        distance(from: position, to: merged[lhs]) < distance(from: position, to: merged[rhs])
                    } ?? matchIndices[0]
                    mergeAction(&merged[best].actions, action)
                }
            }
        }

        let covered = Set(merged.flatMap(\.sentenceIDs))
        let ignored = sentences.map(\.id).filter { !covered.contains($0) }
        let multiWindow = merged.filter { $0.windowIndices.count > 1 }.map(\.sentenceIDs)
        let topics = merged.map { item in
            TopicDraft(
                title: item.title,
                summary: item.summary,
                sentenceIDs: item.sentenceIDs,
                actionItems: item.actions.isEmpty ? nil : item.actions
            )
        }
        return MergeResult(
            draft: TopicDigestDraft(topics: topics, ignoredSentenceIDs: ignored.isEmpty ? nil : ignored),
            multiWindowSentenceSets: multiWindow,
            boundaryConflict: boundaryConflict
        )
    }

    /// 最终语义核定提示词：保留窗口结果作为可追溯输入，要求模型按完整原话重新给出最终结论（N03）。
    private static func consolidationInstructions(
        draft: TopicDigestDraft,
        boundaryConflict: Bool,
        sentences: [TranscriptSentence],
        extra: String?,
        basis: String
    ) -> String {
        var shortIndex: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() where shortIndex[sentence.id] == nil {
            shortIndex[sentence.id] = index
        }
        func short(_ id: String) -> String {
            shortIndex[id].map { TopicDigestPrompt.shortID(at: $0) } ?? id
        }
        func render(_ actions: [TopicActionDraft]?) -> String {
            guard let actions, !actions.isEmpty else { return "无" }
            return actions.map { action in
                let evidence = action.evidenceSentenceIDs.map(short).joined(separator: "、")
                let deadline = action.deadlineText.map { "，期限 \($0)" } ?? ""
                return "「\(action.text)」（证据 \(evidence)\(deadline)）"
            }.joined(separator: "；")
        }
        var lines: [String] = []
        lines.append("以下是\(basis)。请以全部原话为准，输出**最终**话题划分、标题、摘要与待办（结构必须与之前完全相同，使用本次输入的 S 编号）：")
        for (index, topic) in draft.topics.enumerated() {
            let ids = topic.sentenceIDs.map(short).joined(separator: "、")
            lines.append("- 初步话题 \(index + 1)「\(topic.title)」：\(ids)；摘要：\(topic.summary)；待办：\(render(topic.actionItems))")
        }
        if let ignored = draft.ignoredSentenceIDs, !ignored.isEmpty {
            lines.append("- 初步 ignored：\(ignored.map(short).joined(separator: "、"))")
        }
        lines.append("核定要求：")
        lines.append("1. 同一话题跨多段/多窗口时，以后面原话为准：后文修改、撤回、取消或改期，最终摘要与待办必须反映最新有效结论，不能保留已撤回/作废的待办。")
        lines.append("2. 摘要要概括完整话题的最终结论，不能只复述某一窗口的摘要。")
        lines.append("3. 同一待办去重时合并全部支撑证据编号；期限变更只保留最终有效期限并引用相应原话；证据必须覆盖最终结论。")
        lines.append("4. 待办必须是本人明确答应/安排要做的事；对方、否定、未确定、已完成的话都不算。")
        lines.append("5. 所有原话必须恰好出现一次（话题或 ignored），话题必须对应连续时间段。")
        if boundaryConflict {
            lines.append("6. 边界争议：前面有窗口话题同时命中多个已有话题，不能直接合并。请根据完整原话重新判断真实话题边界：确实属于同一件事才合并，否则保留为不同话题并给出各自正确的句子范围与摘要。")
        }
        if let extra, !extra.isEmpty {
            lines.append("【附加要求】\(extra)")
        }
        return lines.joined(separator: "\n")
    }

    /// 超长输入的分组核定：对每个跨窗口合并的话题单独重新整理（保留原窗口结果为输入）。
    private static func consolidateGroups(
        draft: TopicDigestDraft,
        groups: [[String]],
        sentences: [TranscriptSentence],
        notes: [String],
        model: TopicLanguageModel,
        algorithmVersion: Int,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extra: String?
    ) async throws -> TopicDigestDraft {
        var topics = draft.topics
        var ignored = Set(draft.ignoredSentenceIDs ?? [])
        for group in groups {
            let idSet = Set(group)
            let subset = sentences.filter { idSet.contains($0.id) }
            guard !subset.isEmpty else { continue }
            let intersecting = topics.indices.filter { !Set(topics[$0].sentenceIDs).isDisjoint(with: idSet) }
            // 只处理「完整落在本组内」的话题；与组外句子有交叠的话题无法安全替换，留给总校验兜底。
            let memberIndices = intersecting.filter { Set(topics[$0].sentenceIDs).isSubset(of: idSet) }
            guard !memberIndices.isEmpty, memberIndices.count == intersecting.count else { continue }
            let subsetDraft = TopicDigestDraft(
                topics: memberIndices.map { index in
                    let topic = topics[index]
                    return TopicDraft(
                        title: topic.title,
                        summary: topic.summary,
                        sentenceIDs: topic.sentenceIDs.filter { idSet.contains($0) },
                        actionItems: topic.actionItems?.compactMap { action in
                            let evidence = action.evidenceSentenceIDs.filter { idSet.contains($0) }
                            guard !evidence.isEmpty else { return nil }
                            return TopicActionDraft(
                                text: action.text, evidenceSentenceIDs: evidence, deadlineText: action.deadlineText
                            )
                        }
                    )
                },
                ignoredSentenceIDs: ignored.filter { idSet.contains($0) }.sorted()
            )
            let instructions = consolidationInstructions(
                draft: subsetDraft,
                boundaryConflict: false,
                sentences: subset,
                extra: extra,
                basis: "跨多个窗口合并的同一话题的初步结果"
            )
            let digest = try await organizeWindow(
                subset,
                allNotes: notes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: instructions
            )
            let replacement = digest.topics.map { topic in
                TopicDraft(
                    title: topic.title,
                    summary: topic.summary,
                    sentenceIDs: topic.sentenceIDs,
                    actionItems: topic.actionItems.isEmpty ? nil : topic.actionItems.map {
                        TopicActionDraft(text: $0.text, evidenceSentenceIDs: $0.evidenceSentenceIDs, deadlineText: $0.deadlineText)
                    }
                )
            }
            // X01：先删除全部被替换的旧话题（含第一个），再在最小原位置插入新结果；
            // 同时清掉本组内原有的 ignored，避免重新归入话题的句子仍留在 ignored 造成重复覆盖。
            ignored.subtract(idSet)
            ignored.formUnion(digest.ignoredSentenceIDs)
            let first = memberIndices[0]
            for index in memberIndices.sorted(by: >) {
                topics.remove(at: index)
            }
            topics.insert(contentsOf: replacement, at: min(first, topics.count))
        }
        return TopicDigestDraft(
            topics: topics,
            ignoredSentenceIDs: ignored.isEmpty ? nil : ignored.sorted()
        )
    }

    /// 给模型/界面可读的校验问题（同时用作重试反馈）。
    /// `shortID` 把内部真实句子 ID 转回当前窗口短编号（N05），默认原样保留。
    public static func describe(
        _ error: TopicDigestError,
        shortID: (String) -> String = { $0 }
    ) -> String {
        switch error {
        case .emptyTopics: return "没有返回任何话题"
        case .emptySentenceIDs(let i): return "第 \(i + 1) 个话题没有句子编号"
        case .emptyTitle(let i): return "第 \(i + 1) 个话题标题为空"
        case .emptySummary(let i): return "第 \(i + 1) 个话题摘要为空"
        case .unknownSentence(let i, let id): return "第 \(i + 1) 个话题引用了不存在的编号 \(shortID(id))"
        case .duplicateSentence(let id): return "句子编号 \(shortID(id)) 被重复使用（每个句子只能出现在一个话题或 ignored 中一次）"
        case .unknownIgnoredSentence(let id): return "ignoredSentenceIDs 引用了不存在的编号 \(shortID(id))"
        case .uncoveredSentences(let ids):
            return "遗漏了 \(ids.count) 个句子编号（\(ids.prefix(5).map(shortID).joined(separator: "、"))），所有句子都必须归入话题或 ignoredSentenceIDs"
        case .nonContiguousTopic(let i, let id): return "第 \(i + 1) 个话题跨过了别的话题的句子 \(shortID(id))，同一话题必须对应连续时间段"
        case .actionWithoutEvidence(let i, let a): return "第 \(i + 1) 个话题第 \(a + 1) 条待办没有证据编号"
        case .actionUnknownEvidence(let i, let a, let id): return "第 \(i + 1) 个话题第 \(a + 1) 条待办证据 \(shortID(id)) 不存在"
        case .actionEvidenceOutsideTopic(let i, let a, let id): return "第 \(i + 1) 个话题第 \(a + 1) 条待办证据 \(shortID(id)) 不属于该话题"
        case .actionEmptyText(let i, let a): return "第 \(i + 1) 个话题第 \(a + 1) 条待办正文为空"
        case .actionUnsupportedEvidence(let i, let a, let reason): return "第 \(i + 1) 个话题第 \(a + 1) 条待办证据不成立：\(reason)"
        case .summaryUnsupportedToken(let i, let token): return "第 \(i + 1) 个话题的标题或摘要出现原话没有的「\(token)」"
        case .outputBudgetExceeded(let reason): return "输出超出预算：\(reason)"
        }
    }
}
