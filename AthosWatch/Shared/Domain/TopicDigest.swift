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

/// 阶段二（按单个话题生成内容）的模型输出：标题 / 摘要 / 待办。
/// 句子归属由阶段一的逐句标签 + 确定性归一化决定，不再由这里一次性给出句子编号。
public struct TopicContentDraft: Codable, Equatable {
    public var title: String
    public var summary: String
    public var actionItems: [TopicActionDraft]?

    public init(title: String, summary: String, actionItems: [TopicActionDraft]? = nil) {
        self.title = title
        self.summary = summary
        self.actionItems = actionItems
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

    /// 强否定 / 撤回 / 取消 / 明确未定：出现在同一句里时，该句不能作为待办证据。
    private static let hardNegativeMarkers = [
        "不一定", "不确定", "还没定", "还没确定", "没确定", "没定", "未确定",
        "先不要", "不用", "没答应", "不答应", "取消", "算了", "不会", "不负责",
        "不打算", "不准备", "没打算", "拒绝", "撤回", "作废", "别做", "别发", "别去",
        "不要", "再讨论", "再议", "再定"
    ]

    /// 语气上的不确定（可能/大概/看情况）：该分句不算明确承诺，但同一句里另有干净承诺分句时不影响。
    private static let softUncertaintyMarkers = [
        "再说", "看情况", "也许", "可能", "大概", "回头说"
    ]

    /// 弱疑问标记：「确认一下是否…」「问问能不能…」里的「是否/能不能」是在描述要做的事，
    /// 不是对承诺本身的否定；只有没有被「确认/看看/判断…」这类探究动词支配时才算未确定。
    private static let weakInterrogatives = [
        "是否", "能不能", "要不要", "可不可以", "会不会", "有没有", "是不是"
    ]

    private static let inquiryVerbs = [
        "确认", "核实", "检查", "了解", "问问", "问一下", "问下", "看一下", "看看", "看下",
        "排查", "核对", "对一下", "查一下", "查下", "咨询", "探讨", "讨论", "研究", "商量",
        "判断", "评估"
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

    /// 日期说法归一化：礼拜五 / 星期五 → 周五、「周天」→「周日」。
    /// 模型把原话里的「礼拜五」概括成「周五」是合法的同义改写，不应被判成「原话没有的时间」。
    static func normalizedDateWords(_ text: String) -> String {
        text.replacingOccurrences(of: "礼拜", with: "周")
            .replacingOccurrences(of: "星期", with: "周")
            .replacingOccurrences(of: "周天", with: "周日")
    }

    /// 数字 token 的同义写法：中文数字 ↔ 阿拉伯数字（「六个」↔「6个」、「12」↔「十二」）。
    static func numberEquivalentTokens(for token: String) -> [String] {
        var variants = [token]
        var prefix = ""
        var rest = ""
        for ch in token {
            let isDigit = ch.isASCII && ch.isNumber
            if rest.isEmpty && (isDigit || chineseNumerals.contains(ch)) {
                prefix.append(ch)
            } else {
                rest.append(ch)
            }
        }
        guard !prefix.isEmpty else { return variants }
        if prefix.allSatisfy({ $0.isASCII && $0.isNumber }) {
            if let value = Int(prefix), let cn = chineseNumeral(value) {
                let candidate = cn + rest
                if candidate != token { variants.append(candidate) }
            }
        } else if let value = arabicNumber(prefix) {
            let candidate = String(value) + rest
            if candidate != token { variants.append(candidate) }
        }
        return variants
    }

    private static func digitValue(_ ch: Character) -> Int? {
        switch ch {
        case "零": return 0
        case "一": return 1
        case "二", "两": return 2
        case "三": return 3
        case "四": return 4
        case "五": return 5
        case "六": return 6
        case "七": return 7
        case "八": return 8
        case "九": return 9
        default: return nil
        }
    }

    private static func arabicNumber(_ text: String) -> Int? {
        var total = 0
        var section = 0
        var number = 0
        var sawAny = false
        for ch in text {
            if let d = digitValue(ch) {
                number = number * 10 + d
                sawAny = true
            } else if ch == "十" || ch == "百" || ch == "千" {
                let unit = ch == "十" ? 10 : (ch == "百" ? 100 : 1000)
                section += (number == 0 ? 1 : number) * unit
                number = 0
                sawAny = true
            } else if ch == "万" {
                section += number
                total += (section == 0 ? 1 : section) * 10000
                section = 0
                number = 0
                sawAny = true
            } else {
                return nil
            }
        }
        return sawAny ? total + section + number : nil
    }

    private static func chineseNumeral(_ value: Int) -> String? {
        guard value >= 0, value <= 99999 else { return nil }
        if value == 0 { return "零" }
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        let units = ["", "十", "百", "千", "万"]
        var v = value
        var parts: [String] = []
        var unitIndex = 0
        var needZero = false
        while v > 0 {
            let d = v % 10
            if d != 0 {
                if needZero && !parts.isEmpty { parts.insert("零", at: 0) }
                parts.insert(digits[d] + units[unitIndex], at: 0)
                needZero = false
            } else if !parts.isEmpty {
                needZero = true
            }
            v /= 10
            unitIndex += 1
        }
        var result = parts.joined()
        if result.hasPrefix("一十") { result.removeFirst() }
        return result
    }

    /// 原话里是否真的包含这个数字/时间表达：
    /// - 数字按完整数字边界匹配（`5` 不能命中 `15`，`五家` 不能命中 `十五家`）；
    /// - `周五` 不能命中 `下周五`（时间修饰不同）；
    /// - 同义写法视为包含：`礼拜五`/`星期五` 等同 `周五`，中文数字与阿拉伯数字互通；
    /// - 其余日期/时段词按子串匹配。
    public static func containsSemanticToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        let haystack = normalizedDateWords(text)
        let normalizedToken = normalizedDateWords(token)
        for variant in numberEquivalentTokens(for: normalizedToken) {
            if containsNormalizedToken(variant, in: haystack) { return true }
        }
        return false
    }

    private static func containsNormalizedToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = text.startIndex
        while let range = text.range(of: token, range: searchStart..<text.endIndex) {
            searchStart = range.upperBound
            let before = range.lowerBound > text.startIndex
                ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            guard let first = token.first else { return false }
            if chineseNumerals.contains(first) {
                // 「周六」「周日」里的数字是星期，不是数量（如摘要写「6 个」不能被「周六」支撑）
                if let before, chineseNumerals.contains(before) || before.isNumber || before == "周" { continue }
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

    private static func maskedWeakInterrogatives(_ text: String) -> String {
        var result = text
        for weak in weakInterrogatives {
            result = result.replacingOccurrences(of: weak, with: String(repeating: "□", count: weak.count))
        }
        return result
    }

    /// 句子里是否存在没有被探究动词支配的弱疑问标记（如「我能不能发」里的「能不能」）。
    private static func hasUngovernedWeakInterrogative(in text: String) -> Bool {
        for weak in weakInterrogatives {
            var searchStart = text.startIndex
            while let range = text.range(of: weak, range: searchStart..<text.endIndex) {
                let prefix = String(text[text.startIndex..<range.lowerBound])
                let governed = inquiryVerbs.contains { prefix.contains($0) }
                if !governed { return true }
                searchStart = range.upperBound
            }
        }
        return false
    }

    /// 单句判定：能否支撑一条待办；不能支撑时是「否定/未确定」还是「已完成」。
    /// 规则从「整句只要出现任何标记就否决」收紧到按分句判断：
    ///   - 强否定/撤回/取消/已完成 出现在句子里（任何分句）→ 整句不能作证据；
    ///   - 弱疑问标记只有未被探究动词支配时才是否定（「确认是否…」是承诺，「能不能…？」是疑问）；
    ///   - 明确第一人称承诺分句（含「我/咱」+ 肯定表述、无否定/已完成/软不确定）才算支撑；
    ///   - 整句是疑问句（带问号或以「吗」结尾）不算承诺。
    private static func sentenceVerdict(_ raw: String) -> (supportive: Bool, uncertain: Bool, completed: Bool) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (false, false, false) }
        let question = isQuestion(text)
        let masked = maskedWeakInterrogatives(text)
        let clauses = splitClauses(masked)
        let hardNegative = clauses.contains { clause in
            hardNegativeMarkers.contains { clause.contains($0) }
        }
        let completed = clauses.contains { clause in
            completionMarkers.contains { clause.contains($0) }
        }
        let ungovernedWeak = hasUngovernedWeakInterrogative(in: text)
        let supportive = !question && !hardNegative && !completed && !ungovernedWeak && clauses.contains { clause in
            (clause.contains("我") || clause.contains("咱"))
                && !softUncertaintyMarkers.contains { clause.contains($0) }
                && affirmativeMarkers.contains { clause.contains($0) }
        }
        if supportive { return (true, false, false) }
        if hardNegative || ungovernedWeak { return (false, true, false) }
        if completed { return (false, false, true) }
        return (false, false, false)
    }

    /// 整句层面是否含否定/未确定/软不确定（供外部判断，语义比旧版更少误伤「确认是否…」这类嵌套）。
    public static func isUncertainOrNegative(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let masked = maskedWeakInterrogatives(trimmed)
        let clauses = splitClauses(masked)
        if clauses.contains(where: { clause in
            hardNegativeMarkers.contains { clause.contains($0) }
                || softUncertaintyMarkers.contains { clause.contains($0) }
        }) { return true }
        return hasUngovernedWeakInterrogative(in: trimmed)
    }

    public static func isCompleted(_ text: String) -> Bool {
        let masked = maskedWeakInterrogatives(text)
        return splitClauses(masked).contains { clause in
            completionMarkers.contains { clause.contains($0) }
        }
    }

    public static func isQuestion(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("？") || trimmed.contains("?") || trimmed.hasSuffix("吗")
    }

    /// 这句话是否有明确的本人承诺/安排分句（不是疑问、否定、已完成或模棱两可）。
    ///
    /// R13：生产链路说话人统一是 `.unknown`，无法只靠 speaker 判断责任主体，
    /// 因此必须有**明确第一人称**（「我/咱」）的承诺分句；「对方说明天回复」这类
    /// 没有本人主语的句子不会被当作本人待办证据。
    public static func isSupportive(_ sentence: TranscriptSentence) -> Bool {
        sentenceVerdict(sentence.text).supportive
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
        let verdicts = evidence.map { sentenceVerdict($0.text) }
        if verdicts.contains(where: { $0.uncertain }) {
            return "证据里有否定或未确定（含撤回/拒绝）的表达"
        }
        if verdicts.contains(where: { $0.completed }) {
            return "证据表示已经完成或已处理，不是待办"
        }
        guard verdicts.contains(where: { $0.supportive }) else {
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

    // MARK: - 降级修复（模型内容多次校验不过时保留可用部分）

    /// 把模型文本按分句拆开（保留词序，去掉空白）。
    static func splitClauses(_ text: String) -> [String] {
        let separators = CharacterSet(charactersIn: "，。；;！!？?,\n")
        return text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// 修复一段模型文本，使其满足「非空、不超过 limit、其中的数字/时间 token 都能在原话找到」：
    /// 1. 先丢掉含无依据 token 的分句（不修改原句中的数量/日期）；
    /// 2. 超长时按完整分句累加截断（不把数字从中间切断）；
    /// 3. 修不出来返回 nil，由调用方改用原话摘录。
    public static func repairedText(_ text: String, limit: Int, sentences: [TranscriptSentence]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let effective = max(1, limit)
        let clauses = splitClauses(trimmed).filter {
            unsupportedSummaryToken(title: $0, summary: "", sentences: sentences) == nil
        }
        guard !clauses.isEmpty else { return nil }
        var joined = ""
        for clause in clauses {
            let candidate = joined.isEmpty ? clause : joined + "，" + clause
            if candidate.count <= effective {
                joined = candidate
            } else if joined.isEmpty {
                return nil
            } else {
                break
            }
        }
        guard !joined.isEmpty,
              unsupportedSummaryToken(title: joined, summary: "", sentences: sentences) == nil else {
            return nil
        }
        return joined
    }

    /// 原话摘录：按顺序拼接原句，总长不超过 limit（第一句就超长时按 token 安全前缀截取）。
    /// 摘录只含原话文字，必然能通过「摘要不得出现原话没有的数字/时间」校验。
    public static func excerpt(from sentences: [TranscriptSentence], limit: Int) -> String {
        let effective = max(1, limit)
        var result = ""
        for sentence in sentences {
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let candidate = result.isEmpty ? text : result + " " + text
            if candidate.count <= effective {
                result = candidate
                continue
            }
            if result.isEmpty {
                let prefix = tokenSafePrefix(of: text, limit: effective)
                result = prefix.isEmpty ? "（原话略）" : prefix
            }
            break
        }
        return result.isEmpty ? "（原话略）" : result
    }

    /// 截取不超过 limit 的前缀，且截出来的数字/时间 token 不能在原句边界上改变含义
    /// （例如「15万」不能截成「1」后被当成原话里没有的数字）。
    static func tokenSafePrefix(of text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        var length = min(limit, text.count)
        while length > 0 {
            let prefix = String(text.prefix(length))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty,
               semanticTokens(in: prefix).allSatisfy({ containsSemanticToken($0, in: text) }) {
                return prefix
            }
            length -= 1
        }
        return ""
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
    /// v3：两阶段整理（逐句标签分段 → 逐话题生成内容），单次整篇草稿的输出契约作废。
    public static let currentAlgorithmVersion = 3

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
        // 真机实测：窗口/话题原话提示到 6000 字级时 KV cache 显著增长（peak > 3GB）被系统 signal 9 回收；
        // 3200 时每窗约 10 句、提示 ~1500 字、peak ≈ 2.8–3.0GB，可在手机上稳定完成。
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
        // 两阶段整理每次请求只带「分段」或「单话题内容」其中一套系统指令，取较长者计入预算（N05）。
        let systemChars = max(segmentationSystemInstructions.count, contentSystemInstructions.count)
        return systemChars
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

    // MARK: - 两阶段整理提示词（v3）

    /// 用户提示词中的阶段标记：便于测试/假模型与日志区分「逐句分段」与「单话题内容」。
    public static let segmentationMarker = "【任务：逐句标注话题归属】"
    public static let contentMarker = "【任务：为这个话题生成标题、摘要与待办】"

    /// 阶段一系统指令：每句只给一个标签（N 新话题 / K 继续 / I 忽略）。
    /// 3 个单字母标签的受约束输出让「连续、不重不漏」成为结构保证，而不是靠模型一次性写长 JSON 编号。
    public static let segmentationSystemInstructions = """
    你是 Athos 的对话整理助手。用户会给出一场聊天按时间顺序排列的原话，每句都有唯一编号 [S1]、[S2]…，每次输入都从 S1 重新编号。
    你的唯一任务：给每一句标注它在话题上的归属，每句恰好一个标签：
    - "N"：开启一个新话题。这句话开始一件新的事情（新的目标、对象、决定或安排），或者前面的话题已经结束、现在谈到另一件事。
    - "K"：继续前一个话题。这句话仍在讨论同一件具体事情：补充信息、回答、确认、修改、撤回、改期、延续安排都算继续。
    - "I"：忽略。寒暄、问候、语气词、单纯附和（嗯、好的、收到）、玩笑、与任何事项无关的闲话。
    判断规则：
    1. 标签数量必须等于输入句子数，按句子顺序一一对应，不能遗漏、重复或调换顺序。
    2. 第一句如果已在谈正事就标 "N"；话题开始前若只有寒暄可标 "I"。
    3. 同一件具体事情连续讨论只算一个话题：不要因为换了说话人、中间夹了「嗯/好的/行」或把一件事分几步说就标 "N"。
    4. 同一件事被别的事情打断、之后又回来继续：回来后标 "N"（作为新时段的新话题）。
    5. 宁可将同一目标下的相关安排合在一个话题，也不要每句都开新话题；但不同对象、不同目标的两件事不要合并。
    6. 判断某句是继续还是新话题，看它是否在推进同一件具体事情；单纯回应、确认前一句用 "K"，纯附和可用 "I"。
    只输出符合 JSON Schema 的 JSON，不要解释或 Markdown。
    """

    /// 阶段二系统指令：只针对一个小话题生成标题、摘要、待办。
    public static let contentSystemInstructions = """
    你是 Athos 的对话整理助手。用户会给你一个话题对应的连续原话，每句有唯一编号 [S1]、[S2]…（每次输入从 S1 重新编号）。请为这个话题生成标题、摘要与待办：
    1. title：简洁、具体的标题（不超过 20 个汉字），说明这个话题实际谈了什么，不要「关于某事的讨论」这类空泛标题。
    2. summary：1–3 句摘要（不超过 120 个汉字），只写这些原话能支持的事实。原话里没有出现的数字、日期、数量、人名一律不写、不推算、不统计；只写原话正文里说过的时间（如「明天下午三点」「周五之前」），不要写录音日期或时间戳；区分已确定和未确定的事。
    3. actionItems：只列本人（「我/咱」）明确答应或安排要做、且尚未完成的事。对方说的话、提问、请求、否定、撤回、取消、未确定、已完成的事都不是待办；没有待办就输出空数组 []。对方明确答应的事不要写成本人的待办。
       - text：待办正文（不超过 40 个汉字），尽量沿用原话里的说法，主体是本人时用「我」，不要改写时间或数量；
       - evidenceSentenceIDs：支撑这条待办的原话编号（只能引用本次输入里的编号）；
       - deadlineText：原话正文里明确说出的期限（没有就不写这个字段），照抄原话正文里的时间说法（如「周五」「明天下午三点」）；不要用任何日期时间戳或自行推断的日期。
    4. 同一件事后文修改、撤回、取消或改期时，以后面的话为准：不保留已撤回或已取消的待办，摘要反映最新结论。
    5. 如果给了【补充要求】，它仅用于理解上下文（例如跨天承接、修改或撤回）；不要为其中的原话生成待办，也不要把其中未在本话题原话出现的内容写进摘要。
    6. 只输出符合 JSON Schema 的 JSON，不要输出解释或 Markdown 代码块。
    """

    /// 阶段二 JSON Schema：标题、摘要、待办数组（每项必须有正文与证据编号；期限可选）。
    public static let contentJSONSchema = """
    {
      "type": "object",
      "properties": {
        "title": {"type": "string"},
        "summary": {"type": "string"},
        "actionItems": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "text": {"type": "string"},
              "evidenceSentenceIDs": {"type": "array", "items": {"type": "string"}},
              "deadlineText": {"type": "string"}
            },
            "required": ["text", "evidenceSentenceIDs"]
          }
        }
      },
      "required": ["title", "summary", "actionItems"]
    }
    """

    /// 阶段一 JSON Schema：固定长度的标签数组，元素只能是 N / K / I。
    public static func segmentationJSONSchema(count: Int) -> String {
        let n = max(0, count)
        return """
        {
          "type": "object",
          "properties": {
            "labels": {
              "type": "array",
              "items": {"type": "string", "enum": ["N", "K", "I"]},
              "minItems": \(n),
              "maxItems": \(n)
            }
          },
          "required": ["labels"]
        }
        """
    }

    private static func numberedLines(
        for sentences: [TranscriptSentence],
        calendar: Calendar,
        includeTimestamp: Bool = true
    ) -> String {
        sentences.enumerated().map { index, sentence in
            let speaker = sentence.speaker.displayName
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if includeTimestamp {
                let stamp = timeFormatter(for: sentence, fallback: calendar).string(from: sentence.wallTime)
                return "[\(shortID(at: index))] \(stamp) \(speaker)：\(text)"
            }
            return "[\(shortID(at: index))] \(speaker)：\(text)"
        }.joined(separator: "\n")
    }

    private static func commonSections(
        sentences: [TranscriptSentence],
        extraInstructions: String?,
        completenessNotes: [String],
        feedback: String?
    ) -> [String] {
        var sections: [String] = []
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
            sections.append("【上次输出问题】\(feedback)\n请修正后只输出符合要求的 JSON。")
        }
        return sections
    }

    /// 阶段一用户提示：原话 + 明确要求输出恰好 N 个标签。
    public static func segmentationUserPrompt(
        sentences: [TranscriptSentence],
        calendar: Calendar = .current,
        completenessNotes: [String] = [],
        feedback: String? = nil,
        extraInstructions: String? = nil
    ) -> String {
        var sections: [String] = []
        sections.append(
            "\(segmentationMarker)\n共 \(sentences.count) 句，请按顺序给出恰好 \(sentences.count) 个标签（\"N\" 新话题开始 / \"K\" 继续前一个话题 / \"I\" 忽略寒暄或语气）：\n"
                + numberedLines(for: sentences, calendar: calendar)
        )
        sections.append(contentsOf: commonSections(
            sentences: sentences,
            extraInstructions: extraInstructions,
            completenessNotes: completenessNotes,
            feedback: feedback
        ))
        return sections.joined(separator: "\n\n")
    }

    /// 阶段二用户提示：只给本话题的原话（短编号从 S1 重新开始）。
    public static func contentUserPrompt(
        sentences: [TranscriptSentence],
        calendar: Calendar = .current,
        completenessNotes: [String] = [],
        feedback: String? = nil,
        extraInstructions: String? = nil
    ) -> String {
        var sections: [String] = []
        // 内容阶段只给说话人与原话正文，不给每行的日期时间戳：
        // 否则小模型会把提示行开头的时间当成「期限」抄进 deadlineText（原话里并不存在）。
        sections.append(
            "\(contentMarker)\n共 \(sentences.count) 句原话：\n"
                + numberedLines(for: sentences, calendar: calendar, includeTimestamp: false)
        )
        sections.append(contentsOf: commonSections(
            sentences: sentences,
            extraInstructions: extraInstructions,
            completenessNotes: completenessNotes,
            feedback: feedback
        ))
        return sections.joined(separator: "\n\n")
    }

    private struct SegmentationDraft: Codable {
        var labels: [String]
    }

    /// 解析逐句标签并做确定性校验：数量必须与句子数一致，取值只能是 N / K / I（归一化大写）。
    public static func parseSegmentation(from raw: String, expectedCount: Int) throws -> [String] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let object: String
        do {
            object = try extractFirstObject(from: text)
        } catch let error as TopicDigestParseError {
            throw error
        } catch {
            throw TopicDigestParseError.invalidJSON("无法读取 JSON 对象")
        }
        let decoded: SegmentationDraft
        do {
            decoded = try JSONDecoder().decode(SegmentationDraft.self, from: Data(object.utf8))
        } catch {
            throw TopicDigestParseError.invalidJSON("缺少 labels 数组")
        }
        let labels = decoded.labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        guard labels.count == expectedCount else {
            throw TopicDigestParseError.invalidJSON(
                "labels 数量 \(labels.count) 与句子数 \(expectedCount) 不一致"
            )
        }
        for label in labels where !["N", "K", "I"].contains(label) {
            throw TopicDigestParseError.invalidJSON("出现未知标签 \(label)")
        }
        return labels
    }

    /// 解析阶段二输出（标题 / 摘要 / 待办）。
    public static func parseContent(from raw: String) throws -> TopicContentDraft {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            var body = text
            if let firstNewline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: firstNewline)...])
            }
            if let fence = body.range(of: "```", options: .backwards) {
                body = String(body[..<fence.lowerBound])
            }
            return try parseContent(from: body.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let object = try extractFirstObject(from: text)
        do {
            return try JSONDecoder().decode(TopicContentDraft.self, from: Data(object.utf8))
        } catch {
            throw TopicDigestParseError.invalidJSON("话题内容缺少 title/summary/actionItems 或字段类型不符")
        }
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
    /// 原始文本生成（兼容旧的一次性草稿接口与测试假模型）。
    func complete(system: String, user: String) async throws -> String
    /// 带 JSON Schema 的生成：`jsonSchema` 非 nil 时，输出必须符合该 Schema。
    /// 支持约束解码的客户端（本机 MLX）据此保证结构合法；其余客户端可忽略 Schema。
    func complete(system: String, user: String, jsonSchema: String?) async throws -> String
}

public extension TopicLanguageModel {
    /// 默认忽略 Schema，退化为普通生成（Foundation Models、测试假模型）。
    func complete(system: String, user: String, jsonSchema: String?) async throws -> String {
        try await complete(system: system, user: user)
    }
}

public enum TopicDigestServiceError: Error, Equatable {
    case unavailable
    case generationFailed(String)
    case validation(TopicDigestError)
    case parsing(TopicDigestParseError)
    /// 输入句子本身不合法（重复 ID 走 validation.duplicateSentence；顺序/时间非法走这里）
    case invalidInput(sentenceID: String, reason: String)
}

/// 从句子生成经过证据校验的话题整理结果（v3 两阶段整理）。
///
/// 为什么不再「一次生成整篇结构化草稿」：
/// 4B 级端侧模型同时完成「分段 + 标题 + 摘要 + 待办 + 全局句子编号」时，任何一个局部失误
/// （重复编号、跨段、写错一个数字）都会让整篇结果被校验拒绝；而整篇失败后每次都从头重试，
/// 长录音永远停留在「正在整理」。
///
/// 现在的做法把结构决策和语义内容拆开：
///   阶段一（逐句分段）：模型只对每一句输出一个单字母标签（N 新话题 / K 继续 / I 忽略），
///     配合 JSON Schema 约束解码与确定性归一化，**连续性、不重不漏由构造保证**；
///   阶段二（单话题内容）：对每个话题只用该话题的原话生成标题、摘要与待办，
///     逐话题校验，个别不合格只影响该话题（重试 → 保留可用部分 / 原话摘录降级）。
/// 跨窗口合并只做确定性的按重叠句并组；不再调用模型做「整体/分组核定」。
public enum TopicDigestService {

    /// 整理进度回报（阶段 + 计数），供界面显示当前在做什么。
    public typealias ProgressHandler = @Sendable (String) -> Void

    /// 单话题内容的中间形态（证据编号已映射回真实句子 ID）。
    struct MappedTopicContent {
        var title: String
        var summary: String
        var actions: [TopicActionDraft]
    }

    struct PartitionMergeResult: Equatable {
        var groups: [[String]]
        var boundaryConflict: Bool
    }

    /// 整理断点：本机模型整理一天可能数分钟，期间 App 被挂起/回收时从已完成的部分继续，
    /// 不把整天的分段与内容生成重做一遍。调用方按「日期 + 输入指纹 + 算法版本 + 模型」决定是否采用。
    public struct OrganizeCheckpoint: Codable, Equatable {
        public struct Topic: Codable, Equatable {
            public var sentenceIDs: [String]
            public var draft: TopicDraft
            public var notes: [String]

            public init(sentenceIDs: [String], draft: TopicDraft, notes: [String]) {
                self.sentenceIDs = sentenceIDs
                self.draft = draft
                self.notes = notes
            }
        }

        /// 已完成的窗口分段结果（窗口顺序）
        public var partitions: [[[String]]]
        /// 已完成的话题内容（按合并后的分组 `sentenceIDs` 对应）
        public var topics: [Topic]

        public init(partitions: [[[String]]] = [], topics: [Topic] = []) {
            self.partitions = partitions
            self.topics = topics
        }
    }

    public typealias CheckpointHandler = @Sendable (OrganizeCheckpoint) -> Void

    public static func organize(
        sentences: [TranscriptSentence],
        sessionStatuses: [TopicSessionStatus] = [],
        model: TopicLanguageModel,
        algorithmVersion: Int = TopicDigestValidator.currentAlgorithmVersion,
        calendar: Calendar = .current,
        budget: TopicDigestBudget = TopicDigestBudget(),
        extraInstructions: String? = nil,
        contextFingerprint: String? = nil,
        progress: ProgressHandler? = nil,
        checkpoint: OrganizeCheckpoint? = nil,
        onCheckpoint: CheckpointHandler? = nil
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

        // 阶段一：逐窗逐句标注（N / K / I）。结构由约束解码 + 确定性归一化保证。
        // 断点：只采用与当前窗口 id 集合一致、不重不漏的已完成分段；任一段不合法就丢弃它及其后的断点。
        var saved = OrganizeCheckpoint()
        if let checkpoint {
            let attempted = min(checkpoint.partitions.count, windows.count)
            for index in 0..<attempted {
                let window = windows[index]
                let groups = checkpoint.partitions[index]
                let windowIDs = Set(window.map(\.id))
                let flat = groups.flatMap { $0 }
                let valid = !groups.contains(where: { $0.isEmpty })
                    && flat.allSatisfy { windowIDs.contains($0) }
                    && Set(flat).count == flat.count
                guard valid else { break }
                saved.partitions.append(groups)
            }
            // 分段断点被截断过（或不完整）：之前基于旧分段生成的话题内容可能对不上合并结果，一律不用
            if saved.partitions.count == attempted && attempted > 0 {
                saved.topics = checkpoint.topics
            }
        }
        let resumedPartitionCount = saved.partitions.count
        let resumedTopics = saved.topics
        progress?("正在切分话题：共 \(windows.count) 段原话")
        for (index, window) in windows.enumerated() {
            if index < resumedPartitionCount { continue }
            progress?("正在切分话题（\(index + 1)/\(windows.count)）")
            let groups = try await segmentWindow(
                window,
                allNotes: notes,
                model: model,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions
            )
            saved.partitions.append(groups)
            onCheckpoint?(saved)
        }
        let partitions = saved.partitions

        // 确定性合并：共享重叠句的话题并成一个；边界争议时保守保留并提示复核。
        progress?("正在合并跨段时间线")
        let merged = mergePartitions(sentences: sentences, partitions: partitions)
        var reviewNotes: [String] = []
        if merged.boundaryConflict {
            reviewNotes.append("跨段话题边界存在争议，已按时间就近保留不同话题，请复核")
        }

        // 阶段二：每个话题独立生成内容、独立校验、独立降级。
        var topicDrafts: [TopicDraft] = []
        let total = merged.groups.count
        for (index, ids) in merged.groups.enumerated() {
            // 断点复用：合并分组与已完成话题的句子 id 完全一致（且内容曾通过单话题校验）
            if let done = resumedTopics.first(where: { $0.sentenceIDs == ids }) {
                reviewNotes.append(contentsOf: done.notes)
                topicDrafts.append(done.draft)
                continue
            }
            progress?("正在整理话题（\(index + 1)/\(total)）")
            let group = orderedSentences(ids, in: sentences)
            let (draft, topicNotes) = try await makeTopic(
                group,
                ordinal: index + 1,
                allNotes: notes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions
            )
            reviewNotes.append(contentsOf: topicNotes)
            topicDrafts.append(draft)
            saved.topics.append(OrganizeCheckpoint.Topic(sentenceIDs: ids, draft: draft, notes: topicNotes))
            onCheckpoint?(saved)
        }

        let covered = Set(merged.groups.flatMap { $0 })
        let ignored = sentences.map(\.id).filter { !covered.contains($0) }
        let finalDraft = TopicDigestDraft(
            topics: topicDrafts,
            ignoredSentenceIDs: ignored.isEmpty ? nil : ignored
        )
        progress?("正在校验整理结果")
        return try validateDraft(
            finalDraft,
            sentences: sentences,
            algorithmVersion: algorithmVersion,
            modelID: model.modelID,
            sessionStatusFingerprint: statusFingerprint,
            reviewNotes: reviewNotes,
            contextFingerprint: contextFingerprint
        )
    }

    // MARK: - 阶段一：逐句分段

    private static func segmentWindow(
        _ window: [TranscriptSentence],
        allNotes: [String],
        model: TopicLanguageModel,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extraInstructions: String?
    ) async throws -> [[String]] {
        let maxAttempts = max(1, budget.maxAttempts)
        let schema = TopicDigestPrompt.segmentationJSONSchema(count: window.count)
        var feedback: String?
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回话题标签")
        for attempt in 1...maxAttempts {
            let user = TopicDigestPrompt.segmentationUserPrompt(
                sentences: window,
                calendar: calendar,
                completenessNotes: allNotes,
                feedback: feedback,
                extraInstructions: extraInstructions
            )
            let raw: String
            do {
                raw = try await model.complete(
                    system: TopicDigestPrompt.segmentationSystemInstructions,
                    user: user,
                    jsonSchema: schema
                )
            } catch {
                lastError = .generationFailed(error.localizedDescription)
                feedback = "上一次生成失败，请按格式输出恰好 \(window.count) 个标签的 JSON"
                if attempt == maxAttempts { throw lastError }
                continue
            }
            do {
                let labels = try TopicDigestPrompt.parseSegmentation(from: raw, expectedCount: window.count)
                // 全为 I 是合法的「这一窗全是寒暄/噪声」：这些句子进入 ignoredSentenceIDs（R14 允许空话题），
                // 不能因此让整天失败。真机 12/15 曾有窗口被模型全标 I，重试 3 次整日判失败。
                let topics = try topicGroups(from: labels, window: window, budget: budget)
                #if DEBUG
                let covered = topics.reduce(0) { $0 + $1.count }
                LinkLog.write("话题：分段完成 \(window.count) 句 → \(topics.count) 个话题（忽略 \(window.count - covered) 句，第 \(attempt) 次通过）")
                #endif
                return topics
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                feedback = "上一次的标签不符合要求：请为这 \(window.count) 句按顺序各给一个标签（\"N\"/\"K\"/\"I\"），标签数量必须等于句子数"
                #if DEBUG
                let sample = raw.prefix(160).replacingOccurrences(of: "\n", with: "⏎")
                LinkLog.write("话题：分段输出不符（\(raw.count) 字，\(error)）开头：\(sample)")
                #endif
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                feedback = describe(error, shortID: { shortID(for: $0, in: window) })
            }
            if attempt == maxAttempts { throw lastError }
        }
        throw lastError
    }

    /// 把逐句标签确定性归一化为话题分组（结构保证：每个话题是按时间连续的一段，句子不重不漏）：
    ///   - `N` 开启新话题（若前面没有话题则直接开始）；`K` 延续当前话题（前面还没有话题时视为开启）；
    ///   - `I` 忽略该句（不进入任何话题；话题遇到 `I` 后继续用 `K` 仍属于同一话题，中间被忽略的句子
    ///     在校验器里允许作为寒暄跳过）；
    ///   - 话题数超过 `maxTopicsPerWindow` 时，把相邻句数最少的一对合并，直到不超上限。
    static func topicGroups(
        from labels: [String],
        window: [TranscriptSentence],
        budget: TopicDigestBudget
    ) throws -> [[String]] {
        guard labels.count == window.count else {
            throw TopicDigestParseError.invalidJSON("labels 数量 \(labels.count) 与句子数 \(window.count) 不一致")
        }
        var groups: [[String]] = []
        var current: [String] = []
        for (index, rawLabel) in labels.enumerated() {
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let id = window[index].id
            switch label {
            case "N":
                if !current.isEmpty {
                    groups.append(current)
                    current = []
                }
                current = [id]
            case "K":
                if current.isEmpty {
                    current = [id]
                } else {
                    current.append(id)
                }
            case "I":
                continue
            default:
                throw TopicDigestParseError.invalidJSON("出现未知标签 \(rawLabel)")
            }
        }
        if !current.isEmpty { groups.append(current) }

        let cap = max(1, budget.maxTopicsPerWindow)
        while groups.count > cap {
            var bestIndex = 0
            var bestCount = Int.max
            for index in 0..<(groups.count - 1) {
                let count = groups[index].count + groups[index + 1].count
                if count < bestCount {
                    bestCount = count
                    bestIndex = index
                }
            }
            groups[bestIndex].append(contentsOf: groups[bestIndex + 1])
            groups.remove(at: bestIndex + 1)
        }
        return groups
    }

    /// 把各窗口的分段结果合并为全局话题分组。
    ///
    /// 相邻窗口有重叠句：两个话题只要有共享的句子就视为同一话题并合并；若某个窗口的话题同时命中
    /// 多个已有话题（边界争议），不强行合并它们，只把未覆盖的新句子按与原话题的时间距离就近归入，
    /// 并置 `boundaryConflict`。最后做一次确定性修复：若某话题的句子之间夹着别的话题的句子，
    /// 按断点把该话题拆开（被忽略的句子不算断点），保证最终分组一定连续。
    static func mergePartitions(
        sentences: [TranscriptSentence],
        partitions: [[[String]]]
    ) -> PartitionMergeResult {
        var order: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() where order[sentence.id] == nil {
            order[sentence.id] = index
        }
        let idByPosition = sentences.map(\.id)
        struct Group {
            var ids: Set<String>
            var first: Int
            var last: Int
        }
        var groups: [Group] = []
        var boundaryConflict = false

        func span(of ids: Set<String>) -> (Int, Int) {
            let positions = ids.compactMap { order[$0] }
            return (positions.min() ?? Int.max, positions.max() ?? -1)
        }
        func distance(from position: Int, to group: Group) -> Int {
            if position < group.first { return group.first - position }
            if position > group.last { return position - group.last }
            return 0
        }

        for topics in partitions {
            for topicIDs in topics where !topicIDs.isEmpty {
                let incoming = Set(topicIDs)
                let matches = groups.indices.filter { !groups[$0].ids.isDisjoint(with: incoming) }
                if matches.isEmpty {
                    let (first, last) = span(of: incoming)
                    groups.append(Group(ids: incoming, first: first, last: last))
                    continue
                }
                if matches.count == 1 {
                    let index = matches[0]
                    groups[index].ids.formUnion(incoming)
                    let (first, last) = span(of: groups[index].ids)
                    groups[index].first = first
                    groups[index].last = last
                    continue
                }
                // N02：一个话题同时命中多个已有话题 → 不强行合并，未覆盖句子按时间距离就近归入
                boundaryConflict = true
                var covered = Set<String>()
                for index in matches { covered.formUnion(groups[index].ids) }
                for id in topicIDs where !covered.contains(id) {
                    guard let position = order[id] else { continue }
                    let best = matches.min {
                        distance(from: position, to: groups[$0]) < distance(from: position, to: groups[$1])
                    } ?? matches[0]
                    groups[best].ids.insert(id)
                }
                for index in matches {
                    let (first, last) = span(of: groups[index].ids)
                    groups[index].first = first
                    groups[index].last = last
                }
            }
        }

        // 安全修复：某话题的句子之间若夹着别的话题的句子，按断点拆成多个连续话题（忽略句不算断点）
        var owner: [Int: Int] = [:]
        for (index, group) in groups.enumerated() {
            for id in group.ids {
                if let position = order[id] { owner[position] = index }
            }
        }
        var finalGroups: [[String]] = []
        for (index, group) in groups.enumerated() {
            let positions = group.ids.compactMap { order[$0] }.sorted()
            guard !positions.isEmpty else { continue }
            var run: [Int] = [positions[0]]
            func flush() {
                guard !run.isEmpty else { return }
                finalGroups.append(run.map { idByPosition[$0] })
                run = []
            }
            for position in positions.dropFirst() {
                let previous = run.last ?? position
                if position > previous + 1 {
                    var blockedByOtherTopic = false
                    for middle in (previous + 1)..<position
                    where owner[middle] != nil && owner[middle] != index {
                        blockedByOtherTopic = true
                        break
                    }
                    if blockedByOtherTopic {
                        flush()
                        boundaryConflict = true
                    }
                }
                run.append(position)
            }
            flush()
        }
        let ordered = finalGroups
            .map { ids -> ([String], Int) in
                (ids, ids.compactMap { order[$0] }.min() ?? Int.max)
            }
            .sorted { $0.1 < $1.1 }
            .map { $0.0 }
        return PartitionMergeResult(groups: ordered, boundaryConflict: boundaryConflict)
    }

    // MARK: - 阶段二：单话题内容

    static func orderedSentences(_ ids: [String], in sentences: [TranscriptSentence]) -> [TranscriptSentence] {
        let set = Set(ids)
        return sentences.filter { set.contains($0.id) }
    }

    private static func makeTopic(
        _ group: [TranscriptSentence],
        ordinal: Int,
        allNotes: [String],
        model: TopicLanguageModel,
        algorithmVersion: Int,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extraInstructions: String?
    ) async throws -> (TopicDraft, [String]) {
        let maxAttempts = max(1, budget.maxAttempts)
        var feedback: String?
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回话题内容")
        var lastMapped: MappedTopicContent?

        for attempt in 1...maxAttempts {
            let user = TopicDigestPrompt.contentUserPrompt(
                sentences: group,
                calendar: calendar,
                completenessNotes: allNotes,
                feedback: feedback,
                extraInstructions: extraInstructions
            )
            let raw: String
            do {
                raw = try await model.complete(
                    system: TopicDigestPrompt.contentSystemInstructions,
                    user: user,
                    jsonSchema: TopicDigestPrompt.contentJSONSchema
                )
            } catch {
                lastError = .generationFailed(error.localizedDescription)
                feedback = "上一次生成失败，请按格式输出包含 title、summary、actionItems 的 JSON"
                if attempt == maxAttempts {
                    if lastMapped == nil { throw lastError }
                    break
                }
                continue
            }
            do {
                let parsed = try TopicDigestPrompt.parseContent(from: raw)
                let mapped = mapContent(parsed, sentences: group)
                lastMapped = mapped
                try checkContentBudget(mapped, budget: budget)
                let draft = makeTopicDraft(mapped, sentences: group)
                _ = try validateSingle(
                    draft,
                    sentences: group,
                    algorithmVersion: algorithmVersion,
                    modelID: model.modelID
                )
                #if DEBUG
                if attempt > 1 {
                    LinkLog.write("话题：第 \(ordinal) 个话题第 \(attempt) 次生成通过校验")
                }
                #endif
                return (draft, [])
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                feedback = "输出不是符合要求的 JSON：请只输出包含 title、summary、actionItems 的 JSON 对象"
                #if DEBUG
                let sample = raw.prefix(200).replacingOccurrences(of: "\n", with: "⏎")
                LinkLog.write("话题：第 \(ordinal) 个话题内容无法解析（\(raw.count) 字，\(error)）开头：\(sample)")
                #endif
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                let message = describe(error, shortID: { shortID(for: $0, in: group) })
                feedback = message
                #if DEBUG
                LinkLog.write("话题：第 \(ordinal) 个话题内容未通过校验（\(raw.count) 字）：\(message)")
                #endif
                // 校验类问题最多重试一次（第 2 次仍不过就进入降级修复），不再用 3 次整段重试空耗时间
                if attempt >= min(2, maxAttempts) {
                    break
                }
            }
            if attempt == maxAttempts { break }
        }

        // 解析成功但多次校验仍不过：保留能通过证据校验的部分，其余降级为原话摘录，不让整天卡在失败
        if let mapped = lastMapped {
            let salvaged = salvageContent(mapped, sentences: group, ordinal: ordinal, budget: budget)
            let draft = makeTopicDraft(salvaged.content, sentences: group)
            #if DEBUG
            LinkLog.write("话题：第 \(ordinal) 个话题降级完成：\(salvaged.notes.joined(separator: "；"))")
            #endif
            return (draft, salvaged.notes)
        }
        throw lastError
    }

    private static func makeTopicDraft(_ content: MappedTopicContent, sentences: [TranscriptSentence]) -> TopicDraft {
        TopicDraft(
            title: content.title.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: content.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            sentenceIDs: sentences.map(\.id),
            actionItems: content.actions.isEmpty ? nil : content.actions
        )
    }

    static func mapContent(_ content: TopicContentDraft, sentences: [TranscriptSentence]) -> MappedTopicContent {
        func realID(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("S"), let number = Int(trimmed.dropFirst()),
                  number >= 1, number <= sentences.count else {
                return trimmed
            }
            return sentences[number - 1].id
        }
        let actions = (content.actionItems ?? []).map { action in
            TopicActionDraft(
                text: action.text,
                evidenceSentenceIDs: action.evidenceSentenceIDs.map(realID),
                deadlineText: action.deadlineText
            )
        }
        return MappedTopicContent(title: content.title, summary: content.summary, actions: actions)
    }

    /// 输出预算硬约束（N04）：超限抛结构化错误交给重试；重试仍超限时由降级路径保留可用部分。
    private static func checkContentBudget(_ content: MappedTopicContent, budget: TopicDigestBudget) throws {
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = content.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if budget.maxTitleCharacters > 0, title.count > budget.maxTitleCharacters {
            throw TopicDigestError.outputBudgetExceeded("标题超过 \(budget.maxTitleCharacters) 字，请精简表述")
        }
        if budget.maxSummaryCharacters > 0, summary.count > budget.maxSummaryCharacters {
            throw TopicDigestError.outputBudgetExceeded("摘要超过 \(budget.maxSummaryCharacters) 字，请精简表述")
        }
        if budget.maxActionsPerTopic > 0, content.actions.count > budget.maxActionsPerTopic {
            throw TopicDigestError.outputBudgetExceeded("这个话题有 \(content.actions.count) 条待办，超过单话题上限 \(budget.maxActionsPerTopic) 条")
        }
        for (index, action) in content.actions.enumerated() {
            let text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if budget.maxActionCharacters > 0, text.count > budget.maxActionCharacters {
                throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 条待办正文超过 \(budget.maxActionCharacters) 字，请精简且保留完整时间/数量")
            }
            if let deadline = action.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines),
               budget.maxDeadlineCharacters > 0, deadline.count > budget.maxDeadlineCharacters {
                throw TopicDigestError.outputBudgetExceeded("第 \(index + 1) 条待办期限超过 \(budget.maxDeadlineCharacters) 字，请保留完整期限")
            }
        }
    }

    private static func validateSingle(
        _ draft: TopicDraft,
        sentences: [TranscriptSentence],
        algorithmVersion: Int,
        modelID: String
    ) throws {
        _ = try TopicDigestValidator.validate(
            draft: TopicDigestDraft(topics: [draft], ignoredSentenceIDs: nil),
            sentences: sentences,
            algorithmVersion: algorithmVersion,
            modelID: modelID
        )
    }

    /// 降级修复：模型输出多次校验不过时，保留其中能通过证据校验的标题/摘要/待办，
    /// 不合格的标题或摘要改为原话摘录，不合格的待办直接略去，并在复核提示里写明改了什么。
    /// 返回值保证能通过 `TopicDigestValidator` 的单话题校验。
    static func salvageContent(
        _ content: MappedTopicContent,
        sentences: [TranscriptSentence],
        ordinal: Int,
        budget: TopicDigestBudget
    ) -> (content: MappedTopicContent, notes: [String]) {
        var notes: [String] = []
        let maxTitle = budget.maxTitleCharacters > 0 ? budget.maxTitleCharacters : Int.max
        let maxSummary = budget.maxSummaryCharacters > 0 ? budget.maxSummaryCharacters : Int.max
        let maxAction = budget.maxActionCharacters > 0 ? budget.maxActionCharacters : Int.max
        let maxDeadline = budget.maxDeadlineCharacters > 0 ? budget.maxDeadlineCharacters : Int.max
        let maxActions = budget.maxActionsPerTopic > 0 ? budget.maxActionsPerTopic : Int.max

        let title: String
        if let repaired = TopicEvidenceGuard.repairedText(content.title, limit: maxTitle, sentences: sentences) {
            title = repaired
        } else {
            title = TopicEvidenceGuard.excerpt(from: sentences, limit: maxTitle)
            notes.append("第 \(ordinal) 个话题的标题未通过证据校验，已改为原话摘录")
        }
        let summary: String
        if let repaired = TopicEvidenceGuard.repairedText(content.summary, limit: maxSummary, sentences: sentences) {
            summary = repaired
        } else {
            summary = TopicEvidenceGuard.excerpt(from: sentences, limit: maxSummary)
            notes.append("第 \(ordinal) 个话题的摘要未通过证据校验，已改为原话摘录")
        }

        var kept: [TopicActionDraft] = []
        var droppedActions = 0
        var droppedDeadlines = 0
        var droppedDueToCap = 0
        for action in content.actions {
            var text = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { droppedActions += 1; continue }
            if text.count > maxAction {
                if let repaired = TopicEvidenceGuard.repairedText(text, limit: maxAction, sentences: sentences) {
                    text = repaired
                } else {
                    droppedActions += 1
                    continue
                }
            }
            var deadline = action.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = deadline, value.isEmpty { deadline = nil }
            if let value = deadline, value.count > maxDeadline {
                deadline = nil
                droppedDeadlines += 1
            }
            let evidenceSet = Set(action.evidenceSentenceIDs)
            let evidence = sentences.filter { evidenceSet.contains($0.id) }
            guard !evidence.isEmpty else {
                droppedActions += 1
                continue
            }
            if let problem = TopicEvidenceGuard.actionEvidenceProblem(
                text: text, deadlineText: deadline, evidence: evidence
            ) {
                // 先尝试保住这条待办：去掉无原话依据的期限 → 或按原话分句修正正文
                var fixed = false
                if deadline != nil,
                   TopicEvidenceGuard.actionEvidenceProblem(text: text, deadlineText: nil, evidence: evidence) == nil {
                    deadline = nil
                    droppedDeadlines += 1
                    fixed = true
                }
                if !fixed,
                   let repaired = TopicEvidenceGuard.repairedText(text, limit: maxAction, sentences: evidence),
                   TopicEvidenceGuard.actionEvidenceProblem(text: repaired, deadlineText: deadline, evidence: evidence) == nil {
                    text = repaired
                    fixed = true
                }
                if !fixed {
                    droppedActions += 1
                    #if DEBUG
                    LinkLog.write("话题：第 \(ordinal) 个话题略去待办「\(text)」：\(problem)")
                    #endif
                    continue
                }
            }
            if kept.count >= maxActions {
                droppedDueToCap += 1
                continue
            }
            kept.append(TopicActionDraft(
                text: text,
                evidenceSentenceIDs: action.evidenceSentenceIDs,
                deadlineText: deadline
            ))
        }
        if droppedActions > 0 {
            notes.append("第 \(ordinal) 个话题有 \(droppedActions) 条待办未通过证据校验，已略去")
        }
        if droppedDueToCap > 0 {
            notes.append("第 \(ordinal) 个话题有 \(droppedDueToCap) 条待办超过单话题数量上限，已略去")
        }
        if droppedDeadlines > 0 {
            notes.append("第 \(ordinal) 个话题有 \(droppedDeadlines) 条待办的期限超长或无原话依据，已去掉期限表述")
        }
        return (MappedTopicContent(title: title, summary: summary, actions: kept), notes)
    }

    // MARK: - 公共辅助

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

    private static func shortID(for realID: String, in window: [TranscriptSentence]) -> String {
        if let index = window.firstIndex(where: { $0.id == realID }) {
            return TopicDigestPrompt.shortID(at: index)
        }
        return realID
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
