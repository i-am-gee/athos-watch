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

extension TopicDigestError {
    /// 日志安全错误分类：只输出枚举分类名，绝不包含正文、原话或模型输出片段（review R04）。
    public var logCode: String {
        switch self {
        case .emptyTopics: return "emptyTopics"
        case .emptySentenceIDs: return "emptySentenceIDs"
        case .emptyTitle: return "emptyTitle"
        case .emptySummary: return "emptySummary"
        case .unknownSentence: return "unknownSentence"
        case .duplicateSentence: return "duplicateSentence"
        case .unknownIgnoredSentence: return "unknownIgnoredSentence"
        case .uncoveredSentences: return "uncoveredSentences"
        case .nonContiguousTopic: return "nonContiguousTopic"
        case .actionWithoutEvidence: return "actionWithoutEvidence"
        case .actionUnknownEvidence: return "actionUnknownEvidence"
        case .actionEvidenceOutsideTopic: return "actionEvidenceOutsideTopic"
        case .actionEmptyText: return "actionEmptyText"
        case .actionUnsupportedEvidence: return "actionUnsupportedEvidence"
        case .summaryUnsupportedToken: return "summaryUnsupportedToken"
        case .outputBudgetExceeded: return "outputBudgetExceeded"
        }
    }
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

    /// 寒暄/语气词短语表：一个去掉标点空白后的短句若能被这些短语完整拼出，才算「纯寒暄」。
    private static let fillerPhrases: Set<String> = [
        "嗯", "恩", "啊", "哦", "噢", "喔", "呃", "唉", "呀", "哈", "呵", "嘿", "喂", "诶", "欸",
        "哼", "唔", "呐", "哟", "哎", "嗷", "咦", "对", "好", "行", "是", "吧", "呢", "了", "啦", "嘛", "吗", "的",
        "好的", "好吧", "好嘞", "好呀", "行吧", "可以", "没有", "没事", "谢谢", "稍等", "等一下", "我看看",
        "然后呢", "是吧", "对吧", "对啊", "对呀", "是的", "知道", "知道了", "明白", "明白了", "收到", "了解",
        "没问题", "不客气", "没关系", "再见", "拜拜", "辛苦", "辛苦了", "这样", "这样子", "原来", "原来如此", "没事的"
    ]

    /// 模型把一句标成「忽略」时的确定性兜底：只有去掉标点空白后能完全由寒暄短语拼出的短句才真的忽略；
    /// 带数字/字母、含实词或拿不准的句子一律保留。避免语音转写里不完整但有内容的句子被当噪声丢掉，
    /// 也保证「一场会议」的话题原话覆盖整场对话（v4 语义完整性）。
    public static func isIgnorableFiller(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var compact = String.UnicodeScalarView()
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if CharacterSet.punctuationCharacters.contains(scalar) { continue }
            if CharacterSet.symbols.contains(scalar) { continue }
            if CharacterSet.decimalDigits.contains(scalar) { return false }
            if scalar.value < 128, CharacterSet.letters.contains(scalar) { return false }
            compact.append(scalar)
        }
        let chars = Array(String(compact))
        guard !chars.isEmpty else { return true }
        let maxPhrase = 4
        var reachable = Array(repeating: false, count: chars.count + 1)
        reachable[0] = true
        for start in 0..<chars.count where reachable[start] {
            for length in 1...maxPhrase where start + length <= chars.count {
                if fillerPhrases.contains(String(chars[start..<(start + length)])) {
                    reachable[start + length] = true
                }
            }
        }
        return reachable[chars.count]
    }

    /// 提取需要原话支撑的数字与时间表达。
    public static func semanticTokens(in text: String) -> [String] {
        let patterns = [
            "\\d+(?:\\.\\d+)?",
            // 「下个月」不能写成 `下个月?`：否则「下个礼拜三」会被拆出「下个」token，
            // 而归一化后的原话是「下周三」，会误判摘要时间无依据。
            "(?:下周|上周|本周|这周|下个月|这个月|上个月|上月|这月|月底|月初|年底|去年|今年|明年)",
            "(?:下|上|本|这)?个?(?:周|礼拜)[一二三四五六日天]",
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

    /// 日期说法归一化：礼拜五 / 星期五 → 周五、「周天」→「周日」、
    /// 「下个礼拜三 / 下个周三」→「下周三」（原话里的「下个」不被当成不同周次，
    /// 真机原话「下个礼拜三」与模型摘要「下周三」必须视为同一时间）。
    static func normalizedDateWords(_ text: String) -> String {
        text.replacingOccurrences(of: "礼拜", with: "周")
            .replacingOccurrences(of: "星期", with: "周")
            .replacingOccurrences(of: "个周", with: "周")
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
    /// v4：话题改为「同一场连续对话 = 1 个话题」——阶段一只判断保留/忽略，话题边界按静默间隔确定性切分；
    ///     长话题按段提炼后用汇总阶段合成总标题/总摘要，避免一场会议被拆碎、摘要只覆盖碎片。
    /// v5：汇总必须覆盖全部事项（逐项分号列出），跟进清单一项一条、按原话顺序列全；
    ///     「下个礼拜三」与「下周三」视为同一时间说法（修复真机待办因期限归一化差异被整体略去）。
    /// v6（2026-12-21）：分窗/分段预算改为按阶段真实开销计算、压缩系统指令、无纯寒暄候选窗口跳过模型；
    /// 窗口划分与 v5 不同，版本号必须递增以让旧检查点/旧摘要失效重算。
    public static let currentAlgorithmVersion = 6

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

    /// 分段内容缓存键：只由这一段自身的输入与生成配置决定，与整日输入指纹无关。
    /// 当日新增/重转原话使整日断点失效时，未受影响分段仍可按此键直接复用，不必重新调用模型。
    public static func makeChunkCacheKey(
        sentences: [TranscriptSentence],
        index: Int,
        segmented: Bool,
        algorithmVersion: Int,
        modelID: String,
        extraInstructions: String?,
        notes: [String]
    ) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }
        feed(make(sentences))
        feed("|v\(algorithmVersion)|")
        feed(modelID)
        // 段序号 + 是否分段整理（分段段带【分段整理】说明，短话题单段不带）：不含总段数，
        // 这样长话题后面追加新段时，前面各段仍能命中缓存。
        feed("|\(index)|\(segmented ? "M" : "S")|")
        feed(extraInstructions ?? "-")
        feed("|")
        for note in notes.sorted() {
            feed(note)
            feed("\u{1e}")
        }
        return String(format: "%016llx", hash)
    }

    /// 话题内容缓存键：由各段缓存键（顺序敏感）与汇总批大小决定；
    /// 全部段与汇总配置都没变时，整个话题结果（含分层汇总）可直接复用，不再调用模型。
    public static func makeTopicCacheKey(chunkKeys: [String], overviewBatchSize: Int) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        func feed(_ string: String) {
            for byte in string.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
        }
        for key in chunkKeys {
            feed(key)
            feed("|")
        }
        feed("b\(overviewBatchSize)")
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
    /// 同一场连续对话的最大静默间隔（秒）：相邻保留原话的间隔不超过该值就归入同一个话题；
    /// 超过才切成另一个话题。默认 15 分钟（900s）：一场会议里换议题、换说话人、短暂停顿都不拆，
    /// 上下午分开的录音/长时间休息才拆成不同话题。
    public var maxConversationGapSeconds: TimeInterval
    /// 长话题内容阶段单段最多句子数（与分段窗口句数上限分开：测试会调小分段窗但仍希望短话题一次生成）
    public var maxSentencesPerContentChunk: Int
    /// 汇总阶段单次最多吃几段标题/摘要（超过就分批汇总再合并，避免长话题把所有段一次塞给小模型）
    public var maxOverviewBatchSize: Int

    public init(
        // 真机实测：窗口/话题原话提示到 6000 字级时 KV cache 显著增长（peak > 3GB）被系统 signal 9 回收；
        // 3200 时每窗约 10 句、提示 ~1500 字、peak ≈ 2.8–3.0GB，可在手机上稳定完成。
        // 2026-12-21：内容指令已压缩到千字内、输出/反馈预留改为真实所需，4000 预算下完整提示仍约原来的
        // 3200 字规模（只把原先被固定开销吃掉的容量还给原话行），单次请求峰值内存不升反降。
        maxWindowCharacters: Int = 4000,
        maxSentencesPerWindow: Int = 40,
        overlapSentences: Int = 2,
        maxAttempts: Int = 3,
        maxTitleCharacters: Int = 24,
        maxSummaryCharacters: Int = 280,
        maxActionCharacters: Int = 60,
        maxDeadlineCharacters: Int = 24,
        // 一场连续对话（v4）整体算 1 个话题，可能是一整天或一整场会议；6 条上限会把后半程的
        // 明确跟进事项整批截掉（真机 12-17 实测被截 13 条），放宽到 15 条。
        maxActionsPerTopic: Int = 15,
        maxTopicsPerWindow: Int = 12,
        maxConsolidationCharacters: Int = 3600,
        // 2026-12-21：700/300 把内容阶段的原话预算压到 ~500 字（每段 4~5 句），一天 170 句要 30+ 次调用。
        // 实际输出由 schema 与各上限约束（标题 24 + 摘要 280 + 待办 15×60），预留 360/180 足够覆盖
        // 一次生成/一次重试的提示开销；窗口上限仍由 maxWindowCharacters 严格限制。
        reservedOutputCharacters: Int = 360,
        reservedFeedbackCharacters: Int = 180,
        maxConversationGapSeconds: TimeInterval = 900,
        maxSentencesPerContentChunk: Int = 40,
        maxOverviewBatchSize: Int = 8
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
        self.maxConversationGapSeconds = maxConversationGapSeconds
        self.maxSentencesPerContentChunk = maxSentencesPerContentChunk
        self.maxOverviewBatchSize = maxOverviewBatchSize
    }
}

/// 发送给语义模型的提示词（纯逻辑可测试）。
/// 输出契约：严格 JSON `TopicDigestDraft`，句子只能用本次输入里从 `[S1]` 开始的短编号。
public enum TopicDigestPrompt {

    public static let systemInstructions = """
    你是 Athos 的对话整理助手。用户会给你一场聊天（或一天内的录音）按时间顺序排列的原话，每句有唯一编号，从 [S1] 开始连续编号；每次输入都会重新从 S1 编号。
    请把原话按**真实讨论的事情（话题）**分组，并完成：
    1. 给每个话题生成简洁、具体的标题（不超过 20 个汉字，说明讨论了什么，不要「关于某事的讨论」「工作相关」这类空泛标题）。
    2. 写 2–4 句汇总（不超过 280 个汉字），按顺序覆盖原话涉及的每件事（多个事项用分号分开），直接陈述事项，不写「未知说话人提到」等转述前缀；只包含原话能支持的事实；原话里没有的数字、日期、人名不能编造；区分已确定和未确定的事。
    3. 把寒暄、语气词、与任何事项无关的句子放进 ignoredSentenceIDs。
    4. 为原话里**明确需要跟进的事项**生成 actionItems（一项一条，不要把多件事合并成一条，按原话顺序列全）；每条必须有非空的 evidenceSentenceIDs 且只能引用同一话题里的句子编号；没有跟进事项的话题不要返回 actionItems 字段或返回空数组。原话是否定、未确定、疑问或已完成的事，不能当成跟进事项；待办正文不超过 40 个汉字。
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

    /// 阶段一（逐句标注）单次请求的固定开销：只带分段系统指令 + 固定长度标签 JSON（`{"labels":["K",…]}`，
    /// 每句约 5 字）+ 一次重试反馈预留 + 完整性提示；窗口长度预算按「完整请求」扣掉它（N05）。
    /// 2026-12-21：原实现把阶段二 1544 字的内容指令和 1000 字输出预留也算进来，3200 预算只剩
    /// ~650 字原话 ≈ 4 句/窗，叠加 2 句重叠后每窗净推进 2 句，172 句要 ~86 次模型调用（约 13 分钟）
    /// 才能完成 K/I 标注；现在按阶段真实开销计算，且无纯寒暄候选的窗口直接跳过模型调用。
    public static func requestOverheadCharacters(
        notes: [String],
        budget: TopicDigestBudget = TopicDigestBudget()
    ) -> Int {
        let notesChars = notes.reduce(0) { $0 + $1.count + 3 }
        let labelReserve = 24 + max(1, budget.maxSentencesPerWindow) * 5
        return segmentationSystemInstructions.count
            + labelReserve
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

    // MARK: - 两阶段整理提示词（v4）

    /// 用户提示词中的阶段标记：便于测试/假模型与日志区分「逐句保留/忽略」「单话题内容」与「长话题汇总」。
    public static let segmentationMarker = "【任务：逐句标注保留或忽略】"
    public static let contentMarker = "【任务：为这个话题生成标题、摘要与待办】"
    public static let synthesisMarker = "【任务：汇总整个话题的标题与摘要】"

    /// 阶段一系统指令：每句只判断保留（K）还是忽略纯寒暄（I）。
    /// v4：话题边界不再由模型逐句切分——同一场连续对话整体算 1 个话题，边界由系统按静默间隔确定性切分。
    public static let segmentationSystemInstructions = """
    你是 Athos 的对话整理助手。用户给出按时间顺序排列的原话，每句有唯一编号 [S1]、[S2]…（每次从 S1 重新编号）。请判断每句是「有内容的对话」还是「可忽略的纯寒暄」，按顺序每句恰好一个标签：
    - "K"：保留。谈事情、说明情况、提问、给信息、确认、承诺、安排、反对、补充，或同一场对话里不能省略的内容。
    - "I"：忽略。仅纯语气词、附和、笑声、寒暄应答、与任何事项无关的短闲话（如「嗯」「啊」「好的」「对」「哈哈哈」「稍等」）。
    拿不准、句子含任何信息、或语音转写可能有错字/不完整时，一律标 "K"；只有确定是纯寒暄才标 "I"。标签数必须等于句子数，不遗漏、不重复、不调换顺序。只输出符合 JSON Schema 的 JSON，不要解释或 Markdown。
    """

    /// 阶段二系统指令：为话题（或话题的一段）生成标题、汇总与跟进清单。
    /// 真机实测 4B 模型容易只概括最后一句、把多项跟进合并成一条或漏掉：
    /// 这里显式要求汇总逐项覆盖全部原话/事项，跟进事项一项一条、按原话顺序列全。
    public static let contentSystemInstructions = """
    你是 Athos 的对话整理助手。用户给出一个话题的连续原话（话题较长时只给出其中一段），每句有编号 [S1]、[S2]…（每次从 S1 重新编号）。请生成标题、摘要与需要跟进的明确清单：
    1. title：不超过 20 个汉字，具体概括整段主题，不要只取其中一句或原话碎片，不要「关于某事的讨论」类空泛标题。
    2. summary：2–4 句、不超过 280 个汉字，按原话顺序覆盖本段每个事项（多项用分号「；」分开），直接陈述结论、安排、决定与未定事项，不写「某人说」等转述前缀。只写原话支持的事实，不新增或推算数字、日期、数量、人名；只写原话说出的时间（如「明天下午三点」「下周三」），必须保留周次，不能简写成「周三」，不能把「下周三」简写成「周三」；原话「下个礼拜三」写成「下周三」。
    3. 原话来自语音转写，可按上下文把同音错字改成常用词使句子通顺，但不得改变事实、数字、日期、人名、数量，也不得添加原话没有的内容。
    4. actionItems：提取所有明确需要跟进的事项（本人/团队答应、约定、安排、计划要做，以及明确要参加、准备、收集、提交、确认、讨论、拜访、联系的事），一项一条、按原话顺序列全，不合并；text 不超过 40 个汉字，主体是本人/团队用「我」/「我们」，保留时间数量写法与周次；evidenceSentenceIDs 必须非空，只能引用本段确实支持该事项的编号；deadlineText 照抄原话说出的期限（保留「下/上/本/这」），没说就不写，不推断日期。纯提问、否定、撤回、取消、未确定、已完成的不算；对方的话只有明确答应或安排才列，并写清由谁做。没有就输出空数组 []。后文修改、撤回、取消或改期的，以后面的话为准。
    5. 若给出【分段整理】，这只是整个话题按时间分成的一段：只提炼本段的标题、摘要与跟进事项，之后会与其他段合并；摘要仍要覆盖本段全部事项。
    6. 【补充要求】仅用于理解上下文（如跨天承接、修改、撤回），不要为其提待办，也不要把其中未在本段出现的内容写进摘要。
    7. 只输出符合 JSON Schema 的 JSON，不要解释或 Markdown。
    """

    /// 阶段二（长话题汇总）系统指令：把各段标题/摘要综合成整个话题的总标题与总汇总。
    public static let synthesisSystemInstructions = """
    你是 Athos 的对话整理助手。同一个话题因为原话较长被按时间顺序分成若干段，用户会给出各段的标题与摘要（[P1]、[P2]…）。请综合全部段落，为整个话题写一个总标题与总汇总：
    1. title：简洁、具体的标题（不超过 20 个汉字），概括整个话题的核心主题或目的（可能包含多个相关问题或安排），不要只写其中某一段，不要写「未知说话人提到N」这类无信息标题。
    2. summary（总汇总）：2–4 句、不超过 280 个汉字，综合所有段落的摘要，按时间顺序覆盖各段谈到的每个主要事项（多个事项用分号「；」逐项分开写清），直接陈述事项、不写说话人前缀或转述口气；不要只写第一段或前几段；各段说法冲突时以后面段为准。
    3. 只使用各段标题与摘要里已有的信息，不得新增任何数字、日期、数量、人名、地点或结论；明显的语音转写同音错字可以按上下文写成正确的常用词，但不得改变事实与数量。
    4. 只输出符合 JSON Schema 的 JSON：{"title":"...","summary":"..."}，不要解释或 Markdown。
    """

    /// 阶段二汇总输出 Schema。
    public static let synthesisJSONSchema = """
    {
      "type": "object",
      "properties": {
        "title": {"type": "string"},
        "summary": {"type": "string"}
      },
      "required": ["title", "summary"]
    }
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

    /// 阶段一 JSON Schema：固定长度的标签数组，元素只能是 K（保留）/ I（纯寒暄忽略）。
    public static func segmentationJSONSchema(count: Int) -> String {
        let n = max(0, count)
        return """
        {
          "type": "object",
          "properties": {
            "labels": {
              "type": "array",
              "items": {"type": "string", "enum": ["K", "I"]},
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
        // 阶段一只判断保留/忽略，不需要墙上时间戳：去掉每行 19 字日期后同一窗口能多容纳约 15% 原话。
        sections.append(
            "\(segmentationMarker)\n共 \(sentences.count) 句，请按顺序给出恰好 \(sentences.count) 个标签（\"K\" 保留有内容的对话 / \"I\" 忽略纯寒暄或语气词）：\n"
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

    /// 阶段二用户提示：只给本话题的原话（短编号从 S1 重新开始）。
    public static func contentUserPrompt(
        sentences: [TranscriptSentence],
        calendar: Calendar = .current,
        completenessNotes: [String] = [],
        feedback: String? = nil,
        extraInstructions: String? = nil,
        chunkInstruction: String? = nil
    ) -> String {
        var sections: [String] = []
        // 内容阶段只给说话人与原话正文，不给每行的日期时间戳：
        // 否则小模型会把提示行开头的时间当成「期限」抄进 deadlineText（原话里并不存在）。
        sections.append(
            "\(contentMarker)\n共 \(sentences.count) 句原话：\n"
                + numberedLines(for: sentences, calendar: calendar, includeTimestamp: false)
        )
        if let chunkInstruction, !chunkInstruction.isEmpty {
            sections.append(chunkInstruction)
        }
        sections.append(contentsOf: commonSections(
            sentences: sentences,
            extraInstructions: extraInstructions,
            completenessNotes: completenessNotes,
            feedback: feedback
        ))
        return sections.joined(separator: "\n\n")
    }

    /// 阶段二汇总用户提示：只给各段的标题与摘要（不含原话），短输出便于 4B 模型稳定生成。
    public static func synthesisUserPrompt(chunkDrafts: [TopicDraft]) -> String {
        let lines = chunkDrafts.enumerated().map { index, draft in
            "[P\(index + 1)] 标题：\(draft.title.trimmingCharacters(in: .whitespacesAndNewlines))\n摘要：\(draft.summary.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return "\(synthesisMarker)\n共 \(chunkDrafts.count) 段：\n" + lines.joined(separator: "\n")
    }

    /// 内容阶段单行原话的近似字符数（不含时间戳）。
    public static func contentLineCharacterCount(for sentence: TranscriptSentence) -> Int {
        let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = sentence.speaker.displayName
        // [S123] 说话人：正文
        return 8 + speaker.count + 1 + text.count + 1
    }

    /// 阶段二汇总输出（标题 + 摘要）。
    public struct TopicOverviewDraft: Codable, Equatable {
        public var title: String
        public var summary: String
        public init(title: String, summary: String) {
            self.title = title
            self.summary = summary
        }
    }

    /// 解析阶段二汇总输出（严格 JSON 对象，复用顶层对象提取：允许字符串里出现花括号）。
    public static func parseOverview(from raw: String) throws -> TopicOverviewDraft {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = text
        if body.hasPrefix("```") {
            if let firstNewline = body.firstIndex(of: "\n") {
                body = String(body[body.index(after: firstNewline)...])
            }
            if let fence = body.range(of: "```", options: .backwards) {
                body = String(body[..<fence.lowerBound])
            }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let object = try extractFirstObject(from: body)
        do {
            return try JSONDecoder().decode(TopicOverviewDraft.self, from: Data(object.utf8))
        } catch {
            throw TopicDigestParseError.invalidJSON("汇总结果缺少 title/summary 或字段类型不符")
        }
    }

    private struct SegmentationDraft: Codable {
        var labels: [String]
    }

    /// 解析逐句标签并做确定性校验：数量必须与句子数一致，取值 K（保留）或 I（忽略），归一化大写；
    /// 旧标签 N 按保留处理（兼容旧断点/旧假模型，但新 schema 不再输出 N）。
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
        let labels = decoded.labels.map { raw -> String in
            let label = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return label == "N" ? "K" : label
        }
        guard labels.count == expectedCount else {
            throw TopicDigestParseError.invalidJSON(
                "labels 数量 \(labels.count) 与句子数 \(expectedCount) 不一致"
            )
        }
        for label in labels where !["K", "I"].contains(label) {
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

    /// 日志安全分类名（不包含模型输出片段，review R04）。
    public var logCode: String {
        switch self {
        case .invalidUTF8: return "invalidUTF8"
        case .invalidJSON: return "invalidJSON"
        }
    }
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

    /// 整理断点/内容缓存：本机模型整理一天可能数分钟，期间 App 被挂起/回收时从已完成的部分继续，
    /// 不把整天的分段与内容生成重做一遍。运行断点按「日期 + 输入指纹 + 算法版本 + 模型」采用；
    /// 内容缓存中的条目带独立内容键（`key`），整日输入新增/重转原话时未受影响的段与话题仍可复用。
    public struct OrganizeCheckpoint: Codable, Equatable {
        public struct Topic: Codable, Equatable {
            public var sentenceIDs: [String]
            public var draft: TopicDraft
            public var notes: [String]
            /// 话题内容键：由本话题各段内容键与汇总批大小决定；与整日输入指纹无关。
            /// 旧断点文件没有该字段（nil），仍按句子 id 兼容续跑。
            public var key: String?

            public init(sentenceIDs: [String], draft: TopicDraft, notes: [String], key: String? = nil) {
                self.sentenceIDs = sentenceIDs
                self.draft = draft
                self.notes = notes
                self.key = key
            }
        }

        /// 长话题分段提炼的中间结果（一段一份；都完成后才汇总成最终话题）。
        public struct Chunk: Codable, Equatable {
            public var sentenceIDs: [String]
            public var draft: TopicDraft
            public var notes: [String]
            /// 分段内容键：本段原话 + 段序号/总段数 + 算法版本 + 模型 + 补充要求 + 完整性提示。
            public var key: String?

            public init(sentenceIDs: [String], draft: TopicDraft, notes: [String], key: String? = nil) {
                self.sentenceIDs = sentenceIDs
                self.draft = draft
                self.notes = notes
                self.key = key
            }
        }

        /// 已完成的窗口标签结果（窗口顺序：每窗是「保留句数组」的数组，至多一组）
        public var partitions: [[[String]]]
        /// 已完成的话题内容（按归并后的分组 `sentenceIDs` 对应）
        public var topics: [Topic]
        /// 已完成的长话题分段内容（按段 `sentenceIDs` 对应）
        public var chunks: [Chunk]

        public init(partitions: [[[String]]] = [], topics: [Topic] = [], chunks: [Chunk] = []) {
            self.partitions = partitions
            self.topics = topics
            self.chunks = chunks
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
        cachedChunks: [OrganizeCheckpoint.Chunk] = [],
        cachedTopics: [OrganizeCheckpoint.Topic] = [],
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

        // 阶段一（v4）：逐窗逐句只判断「保留（K）/纯寒暄忽略（I）」，只为控制单次输入规模而分窗。
        // 话题边界不在阶段一决定：稍后按「同一场连续对话 = 1 个话题」确定性切分（见 topicBlocks）。
        // 断点：只采用与当前窗口 id 集合一致、不重不漏的已完成结果；任一段不合法就丢弃它及其后的断点。
        var saved = OrganizeCheckpoint()
        // 内容缓存（跨输入复用）：按内容键匹配，不依赖整日输入指纹；运行断点里的同键条目优先。
        var resumedChunks: [OrganizeCheckpoint.Chunk] = cachedChunks
        var resumedTopics: [OrganizeCheckpoint.Topic] = cachedTopics
        var legacyTopicsResumable = false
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
            if saved.partitions.count == attempted && attempted > 0 {
                legacyTopicsResumable = true
                // 同一次运行的断点：按「日期 + 输入指纹」继续，已完成话题直接沿用
                saved.topics = checkpoint.topics
            }
            // 长话题分段续跑：仅当所有窗口标签都有效时沿用同一运行的断点分段；
            // 缓存里的分段（带 key）始终参与后续按键匹配。
            if attempted == windows.count && saved.partitions.count == attempted && attempted > 0 {
                saved.chunks = checkpoint.chunks
            }
            resumedChunks.append(contentsOf: checkpoint.chunks)
            resumedTopics.append(contentsOf: checkpoint.topics)
        }
        let resumedPartitionCount = saved.partitions.count
        progress?("正在识别原话：共 \(windows.count) 段窗口")
        var skippedWindows = 0
        for (index, window) in windows.enumerated() {
            if index < resumedPartitionCount { continue }
            progress?("正在识别原话（\(index + 1)/\(windows.count)）")
            // 等价捷径：窗口里没有任何「纯寒暄候选」时，无论模型标 K 还是 I，
            // 确定性兜底（I 且非纯寒暄仍保留）都会留下全部句子 → 结果必为整窗保留，
            // 不需要花 8~12 秒调一次模型。只有含纯寒暄候选的窗口才真正询问模型。
            let hasFillerCandidate = window.contains { TopicEvidenceGuard.isIgnorableFiller($0.text) }
            let groups: [[String]]
            if hasFillerCandidate {
                groups = try await segmentWindow(
                    window,
                    allNotes: notes,
                    model: model,
                    calendar: calendar,
                    budget: budget,
                    extraInstructions: extraInstructions
                )
            } else {
                groups = [window.map(\.id)]
                skippedWindows += 1
            }
            saved.partitions.append(groups)
            onCheckpoint?(saved)
        }
        if skippedWindows > 0 {
            LinkLog.write("话题：原话标记跳过 \(skippedWindows)/\(windows.count) 窗（无纯寒暄候选，全部保留）")
        }
        let partitions = saved.partitions

        // 确定性归并：同一场连续对话（相邻保留句的静默间隔不超过预算阈值）整体算 1 个话题；
        // 超过阈值（默认 15 分钟）才算另一场对话/另一个话题。一场会议谈多个问题也只产生 1 个话题。
        progress?("正在按时段归并话题")
        let blocks = topicBlocks(
            sentences: sentences,
            partitions: partitions,
            maxGapSeconds: budget.maxConversationGapSeconds
        )
        let groups = blocks.groups
        let ignored = blocks.ignored

        // 阶段二：每个话题独立整理。长话题先按输入预算分段提炼，再汇总总标题/总摘要；
        // 逐段、逐话题独立校验与降级，个别问题不拖垮整天。
        var reviewNotes: [String] = []
        var topicDrafts: [TopicDraft] = []
        let total = groups.count
        for (index, ids) in groups.enumerated() {
            let group = orderedSentences(ids, in: sentences)
            let plan = makeChunkPlan(
                group: group,
                allNotes: notes,
                budget: budget,
                extraInstructions: extraInstructions,
                algorithmVersion: algorithmVersion,
                modelID: model.modelID
            )
            let topicKey = TopicDigestFingerprint.makeTopicCacheKey(
                chunkKeys: plan.map(\.key),
                overviewBatchSize: budget.maxOverviewBatchSize
            )
            // 内容缓存复用：整话题所有段与汇总配置都没变（按内容键判断），直接沿用结果。
            // 旧断点条目没有 key，只在同一次运行的断点续跑里按句子 id 兼容。
            let matched = resumedTopics.last(where: { $0.key == topicKey })
                ?? (legacyTopicsResumable ? resumedTopics.last(where: { $0.key == nil && $0.sentenceIDs == ids }) : nil)
            if let done = matched {
                #if DEBUG
                LinkLog.write("话题：第 \(index + 1) 个话题命中内容缓存，跳过生成")
                #endif
                reviewNotes.append(contentsOf: done.notes)
                topicDrafts.append(done.draft)
                continue
            }
            progress?("正在整理话题（\(index + 1)/\(total)）")
            let (draft, topicNotes, singleChunk) = try await makeTopicContent(
                plan: plan,
                ordinal: index + 1,
                allNotes: notes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions,
                resumedChunks: resumedChunks,
                onChunk: { chunk in
                    saved.chunks.append(chunk)
                    onCheckpoint?(saved)
                },
                progress: progress,
                progressPrefix: "正在整理话题（\(index + 1)/\(total)）"
            )
            reviewNotes.append(contentsOf: topicNotes)
            topicDrafts.append(draft)
            // 短话题（单段）的内容缓存随话题一起落断点，不额外多发一次断点回调
            if let singleChunk { saved.chunks.append(singleChunk) }
            saved.topics.append(OrganizeCheckpoint.Topic(sentenceIDs: ids, draft: draft, notes: topicNotes, key: topicKey))
            onCheckpoint?(saved)
        }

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

    // MARK: - 阶段一：逐句保留/忽略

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
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回原话标签")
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
                var kept: [String] = []
                for (index, label) in labels.enumerated() {
                    switch label {
                    case "K":
                        kept.append(window[index].id)
                    case "I":
                        // 确定性兜底：模型标 I 但句子含实词/数字/转写内容（非纯寒暄）时仍保留，
                        // 不把语音转写里不完整但有内容的句子当噪声丢掉（v4 语义完整）。
                        if !TopicEvidenceGuard.isIgnorableFiller(window[index].text) {
                            kept.append(window[index].id)
                        }
                    default:
                        throw TopicDigestParseError.invalidJSON("出现未知标签 \(label)")
                    }
                }
                #if DEBUG
                LinkLog.write("话题：原话标记完成 \(window.count) 句 → 保留 \(kept.count) 句（忽略 \(window.count - kept.count) 句，第 \(attempt) 次通过）")
                #endif
                return kept.isEmpty ? [] : [kept]
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                feedback = "上一次的标签不符合要求：请为这 \(window.count) 句按顺序各给一个标签（\"K\" 保留 / \"I\" 忽略），标签数量必须等于句子数"
                #if DEBUG
                LinkLog.write("话题：原话标记输出不符（\(raw.count) 字，分类 \(error.logCode)）")
                #endif
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                feedback = describe(error, shortID: { shortID(for: $0, in: window) })
            }
            if attempt == maxAttempts { throw lastError }
        }
        throw lastError
    }

    /// 把各窗口的「保留句」并集按时间顺序切成话题（v4 核心）：
    /// - 同一场连续对话 = 1 个话题：相邻保留句（前一句句尾到后一句句首）的静默间隔不超过
    ///   `maxGapSeconds` 就归入同一个话题，不管中间换了多少议题、多少说话人、被模型标了多少 N；
    /// - 超过 `maxGapSeconds`（默认 15 分钟）才开启下一个话题（另一场会议/另一段独立对话）；
    /// - 每个保留句恰好进入一个话题；未保留句进入 ignored，不打断话题。
    static func topicBlocks(
        sentences: [TranscriptSentence],
        partitions: [[[String]]],
        maxGapSeconds: TimeInterval
    ) -> (groups: [[String]], ignored: [String]) {
        let kept = Set(partitions.flatMap { $0.flatMap { $0 } })
        var groups: [[String]] = []
        var ignored: [String] = []
        var current: [String] = []
        var lastEnd: Date?
        for sentence in sentences {
            guard kept.contains(sentence.id) else {
                ignored.append(sentence.id)
                continue
            }
            if let lastEnd, sentence.wallTime.timeIntervalSince(lastEnd) > maxGapSeconds {
                if !current.isEmpty {
                    groups.append(current)
                    current = []
                }
            }
            current.append(sentence.id)
            lastEnd = sentence.endWallTime
        }
        if !current.isEmpty { groups.append(current) }
        return (groups, ignored)
    }

    // MARK: - 阶段二：单话题内容

    static func orderedSentences(_ ids: [String], in sentences: [TranscriptSentence]) -> [TranscriptSentence] {
        let set = Set(ids)
        return sentences.filter { set.contains($0.id) }
    }

    /// 把长话题的原话按「完整请求字符预算」切成不重叠的若干段（内容阶段每段单独提炼）。
    /// 与原话行不同，内容提示不带时间戳，按 `contentLineCharacterCount` 计；每段至少一句。
    static func contentChunks(
        sentences: [TranscriptSentence],
        notes: [String] = [],
        budget: TopicDigestBudget = TopicDigestBudget()
    ) -> [[TranscriptSentence]] {
        guard !sentences.isEmpty else { return [] }
        let notesChars = notes.reduce(0) { $0 + $1.count + 3 }
        let overhead = TopicDigestPrompt.contentSystemInstructions.count
            + max(0, budget.reservedOutputCharacters)
            + max(0, budget.reservedFeedbackCharacters)
            + notesChars + 160
        let maxLineChars = max(1, budget.maxWindowCharacters - overhead)
        let maxCount = max(1, budget.maxSentencesPerContentChunk)
        var chunks: [[TranscriptSentence]] = []
        var start = 0
        while start < sentences.count {
            var end = start
            var chars = 0
            while end < sentences.count {
                let line = TopicDigestPrompt.contentLineCharacterCount(for: sentences[end])
                let wouldBe = end == start ? line : chars + line
                if end > start && (wouldBe > maxLineChars || end - start >= maxCount) {
                    break
                }
                chars = wouldBe
                end += 1
            }
            chunks.append(Array(sentences[start..<end]))
            start = end
        }
        return chunks
    }

    /// 一段内容的生成计划：本段原话 + 序号/总段数 + 内容缓存键。
    private struct ChunkPlan {
        let sentences: [TranscriptSentence]
        let index: Int
        let total: Int
        let key: String
    }

    /// 计算话题的分段与每段缓存键；分段规则与 `contentChunks` 完全一致。
    private static func makeChunkPlan(
        group: [TranscriptSentence],
        allNotes: [String],
        budget: TopicDigestBudget,
        extraInstructions: String?,
        algorithmVersion: Int,
        modelID: String
    ) -> [ChunkPlan] {
        let chunks = contentChunks(sentences: group, notes: allNotes, budget: budget)
        let total = chunks.count
        return chunks.enumerated().map { index, chunk in
            let key = TopicDigestFingerprint.makeChunkCacheKey(
                sentences: chunk,
                index: index + 1,
                segmented: total > 1,
                algorithmVersion: algorithmVersion,
                modelID: modelID,
                extraInstructions: extraInstructions,
                notes: allNotes
            )
            return ChunkPlan(sentences: chunk, index: index + 1, total: total, key: key)
        }
    }

    /// 按键匹配已生成的分段：优先内容键；没有键的旧断点只在同一运行续跑场景下按句子 id 兼容。
    private static func cachedChunk(
        matching plan: ChunkPlan,
        in resumed: [OrganizeCheckpoint.Chunk]
    ) -> OrganizeCheckpoint.Chunk? {
        if let exact = resumed.last(where: { $0.key == plan.key }) { return exact }
        let ids = plan.sentences.map(\.id)
        return resumed.last(where: { $0.key == nil && $0.sentenceIDs == ids })
    }

    /// 阶段二入口：短话题一次生成；长话题先分段提炼（每段独立校验、可断点/缓存续跑），
    /// 再汇总总标题/总摘要并合并待办。长话题按「整场对话 = 1 个话题」合并后可能上百句，
    /// 绝不能整段塞给 4B 模型（提示过长会被系统回收），所以按输入预算分段。
    /// 返回值第三项：短话题新生成时附带其内容缓存条目（由调用方随话题一起落断点），长话题/命中缓存时为 nil。
    private static func makeTopicContent(
        plan: [ChunkPlan],
        ordinal: Int,
        allNotes: [String],
        model: TopicLanguageModel,
        algorithmVersion: Int,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extraInstructions: String?,
        resumedChunks: [OrganizeCheckpoint.Chunk],
        onChunk: (OrganizeCheckpoint.Chunk) -> Void,
        progress: ProgressHandler?,
        progressPrefix: String
    ) async throws -> (TopicDraft, [String], OrganizeCheckpoint.Chunk?) {
        let total = plan.count
        let group = plan.flatMap(\.sentences)
        guard total > 1 else {
            let item = plan[0]
            if let cached = cachedChunk(matching: item, in: resumedChunks) {
                return (cached.draft, cached.notes, nil)
            }
            let (draft, notes) = try await makeTopic(
                item.sentences,
                ordinal: ordinal,
                allNotes: allNotes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions
            )
            let chunk = OrganizeCheckpoint.Chunk(
                sentenceIDs: item.sentences.map(\.id),
                draft: draft,
                notes: notes,
                key: item.key
            )
            return (draft, notes, chunk)
        }
        var parts: [(chunk: [TranscriptSentence], draft: TopicDraft, notes: [String])] = []
        var reusedChunks = 0
        for item in plan {
            let ids = item.sentences.map(\.id)
            if let cached = cachedChunk(matching: item, in: resumedChunks) {
                reusedChunks += 1
                parts.append((item.sentences, cached.draft, cached.notes))
                continue
            }
            progress?("\(progressPrefix) · 第 \(item.index)/\(total) 段")
            let subject = "第 \(ordinal) 个话题第 \(item.index) 段"
            let (draft, notes) = try await makeTopic(
                item.sentences,
                ordinal: ordinal,
                allNotes: allNotes,
                model: model,
                algorithmVersion: algorithmVersion,
                calendar: calendar,
                budget: budget,
                extraInstructions: extraInstructions,
                chunkOrdinal: item.index,
                salvageSubject: subject
            )
            onChunk(OrganizeCheckpoint.Chunk(
                sentenceIDs: ids,
                draft: draft,
                notes: notes,
                key: item.key
            ))
            parts.append((item.sentences, draft, notes))
        }
        #if DEBUG
        if reusedChunks > 0 {
            LinkLog.write("话题：第 \(ordinal) 个话题复用缓存分段 \(reusedChunks)/\(total) 段，仅生成其余分段并重新汇总")
        }
        #endif
        var notes: [String] = []
        for part in parts {
            for note in part.notes where !notes.contains(note) { notes.append(note) }
        }
        // 待办：按时间顺序合并各段，去重。每段在生成时已按 maxActionsPerTopic 限过条数；
        // 长话题（整天会议 = 1 个话题）合并后按段数累加上限，避免几十段的有效待办被截到只剩 6 条。
        let cap: Int
        if budget.maxActionsPerTopic > 0 {
            cap = budget.maxActionsPerTopic * max(1, parts.count)
        } else {
            cap = Int.max
        }
        var actions: [TopicActionDraft] = []
        var droppedByCap = 0
        for part in parts {
            for action in part.draft.actionItems ?? [] {
                let duplicate = actions.contains {
                    $0.text == action.text
                        && $0.evidenceSentenceIDs == action.evidenceSentenceIDs
                        && $0.deadlineText == action.deadlineText
                }
                if duplicate { continue }
                if actions.count >= cap {
                    droppedByCap += 1
                    continue
                }
                actions.append(action)
            }
        }
        if droppedByCap > 0 {
            notes.append("第 \(ordinal) 个话题有 \(droppedByCap) 条待办超过单话题数量上限，已略去")
        }
        progress?("\(progressPrefix) · 汇总总标题与摘要")
        let (overview, overviewNotes) = try await synthesizeHierarchically(
            parts: parts.map { (draft: $0.draft, sentences: $0.chunk) },
            ordinal: ordinal,
            model: model,
            calendar: calendar,
            budget: budget
        )
        for note in overviewNotes where !notes.contains(note) { notes.append(note) }
        let draft = TopicDraft(
            title: overview.title,
            summary: overview.summary,
            sentenceIDs: group.map(\.id),
            actionItems: actions.isEmpty ? nil : actions
        )
        // 各段与总览都已校验；这里再按整话题原话做一次最终校验（防止跨段组合出意外问题），
        // 真不过就走统一降级修复，绝不让整天失败。
        do {
            _ = try validateSingle(draft, sentences: group, algorithmVersion: algorithmVersion, modelID: model.modelID)
            return (draft, notes, nil)
        } catch let error as TopicDigestError {
            #if DEBUG
            LinkLog.write("话题：第 \(ordinal) 个话题汇总后校验未通过：\(describe(error, shortID: { shortID(for: $0, in: group) }))")
            #endif
            let salvaged = salvageContent(
                MappedTopicContent(title: overview.title, summary: overview.summary, actions: actions),
                sentences: group,
                ordinal: ordinal,
                budget: budget
            )
            for note in salvaged.notes where !notes.contains(note) { notes.append(note) }
            return (makeTopicDraft(salvaged.content, sentences: group), notes, nil)
        }
    }

    /// 单话题（或长话题的一段）内容生成：解析→校验→最多重试一次→失败降级。
    private static func makeTopic(
        _ group: [TranscriptSentence],
        ordinal: Int,
        allNotes: [String],
        model: TopicLanguageModel,
        algorithmVersion: Int,
        calendar: Calendar,
        budget: TopicDigestBudget,
        extraInstructions: String?,
        chunkOrdinal: Int? = nil,
        salvageSubject: String? = nil
    ) async throws -> (TopicDraft, [String]) {
        let maxAttempts = max(1, budget.maxAttempts)
        var feedback: String?
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回话题内容")
        var lastMapped: MappedTopicContent?
        let subject = salvageSubject ?? "第 \(ordinal) 个话题"
        // 不写总段数：长话题后续追加新段时，已生成段的提示逐字不变，缓存键才能稳定命中。
        let chunkInstruction: String? = chunkOrdinal.map { index in
            "【分段整理】这是整个话题按时间顺序分出的第 \(index) 段：只提炼本段的标题（12 字内）、要点摘要（120 字内，覆盖本段主要事项）与待办，之后会与其他段合并成总标题与总摘要。"
        }

        for attempt in 1...maxAttempts {
            let user = TopicDigestPrompt.contentUserPrompt(
                sentences: group,
                calendar: calendar,
                completenessNotes: allNotes,
                feedback: feedback,
                extraInstructions: extraInstructions,
                chunkInstruction: chunkInstruction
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
                    LinkLog.write("话题：\(subject)第 \(attempt) 次生成通过校验")
                }
                #endif
                return (draft, [])
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                feedback = "输出不是符合要求的 JSON：请只输出包含 title、summary、actionItems 的 JSON 对象"
                #if DEBUG
                LinkLog.write("话题：\(subject)内容无法解析（\(raw.count) 字，分类 \(error.logCode)）")
                #endif
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                let message = describe(error, shortID: { shortID(for: $0, in: group) })
                feedback = message
                #if DEBUG
                LinkLog.write("话题：\(subject)内容未通过校验（\(raw.count) 字，分类 \(error.logCode)）")
                #endif
                // 待办证据不成立（原话存在但不支持这条待办）由降级路径确定性修复或略去，
                // 整段重试几乎不会改出合格待办，只会再空耗一次 25–30 秒的模型调用；
                // 其他校验问题（格式、摘要编造、标题超长等）仍保留一次重试机会。
                if case .actionUnsupportedEvidence = error { break }
                // 校验类问题最多重试一次（第 2 次仍不过就进入降级修复），不再用 3 次整段重试空耗时间
                if attempt >= min(2, maxAttempts) {
                    break
                }
            }
            if attempt == maxAttempts { break }
        }

        // 解析成功但多次校验仍不过：保留能通过证据校验的部分，其余降级为原话摘录，不让整天卡在失败
        if let mapped = lastMapped {
            let salvaged = salvageContent(mapped, sentences: group, ordinal: ordinal, budget: budget, subject: subject)
            let draft = makeTopicDraft(salvaged.content, sentences: group)
            #if DEBUG
            LinkLog.write("话题：\(subject)降级完成：\(salvaged.notes.joined(separator: "；"))")
            #endif
            return (draft, salvaged.notes)
        }
        throw lastError
    }

    /// 分层汇总：每次最多让模型看 `maxOverviewBatchSize` 段标题/摘要，超过就分批汇总、
    /// 再把批次结果作为上一层输入继续汇总，直到只剩 1 个总标题/总摘要。
    /// 这样长话题（几十段）的汇总请求仍然很短，不会因提示过长被端侧内存限制回收；
    /// 每层都按该批对应的原话做证据校验，跨层不会凭空多出数字/时间。
    private static func synthesizeHierarchically(
        parts: [(draft: TopicDraft, sentences: [TranscriptSentence])],
        ordinal: Int,
        model: TopicLanguageModel,
        calendar: Calendar,
        budget: TopicDigestBudget
    ) async throws -> (TopicDigestPrompt.TopicOverviewDraft, [String]) {
        struct Node {
            var draft: TopicDigestPrompt.TopicOverviewDraft
            var sentences: [TranscriptSentence]
        }
        var level: [Node] = parts.map {
            Node(
                draft: TopicDigestPrompt.TopicOverviewDraft(title: $0.draft.title, summary: $0.draft.summary),
                sentences: $0.sentences
            )
        }
        guard !level.isEmpty else {
            return (TopicDigestPrompt.TopicOverviewDraft(title: "对话", summary: "无内容"), [])
        }
        let batchSize = max(1, budget.maxOverviewBatchSize)
        var notes: [String] = []
        while level.count > 1 {
            var next: [Node] = []
            var start = 0
            while start < level.count {
                let end = min(start + batchSize, level.count)
                let batch = Array(level[start..<end])
                if batch.count == 1 {
                    next.append(batch[0])
                } else {
                    let inputs = batch.map { node in
                        TopicDraft(
                            title: node.draft.title,
                            summary: node.draft.summary,
                            sentenceIDs: node.sentences.map(\.id)
                        )
                    }
                    let combinedSentences = batch.flatMap(\.sentences)
                    let (overview, batchNotes) = try await synthesizeOverview(
                        chunkDrafts: inputs,
                        group: combinedSentences,
                        ordinal: ordinal,
                        model: model,
                        calendar: calendar,
                        budget: budget
                    )
                    for note in batchNotes where !notes.contains(note) { notes.append(note) }
                    next.append(Node(draft: overview, sentences: combinedSentences))
                }
                start = end
            }
            level = next
        }
        return (level[0].draft, notes)
    }

    /// 长话题汇总：把各段标题/摘要综合成整个话题的总标题/总摘要并校验；
    /// 解析或校验失败按反馈重试，仍不过则确定性降级（各段摘要合并 → 原话摘录）。
    private static func synthesizeOverview(
        chunkDrafts: [TopicDraft],
        group: [TranscriptSentence],
        ordinal: Int,
        model: TopicLanguageModel,
        calendar: Calendar,
        budget: TopicDigestBudget
    ) async throws -> (TopicDigestPrompt.TopicOverviewDraft, [String]) {
        let maxAttempts = max(1, budget.maxAttempts)
        let baseUser = TopicDigestPrompt.synthesisUserPrompt(chunkDrafts: chunkDrafts)
        let maxTitle = budget.maxTitleCharacters > 0 ? budget.maxTitleCharacters : Int.max
        let maxSummary = budget.maxSummaryCharacters > 0 ? budget.maxSummaryCharacters : Int.max
        var feedback: String?
        var lastParsed: TopicDigestPrompt.TopicOverviewDraft?
        var lastError: TopicDigestServiceError = .generationFailed("模型没有返回汇总标题与摘要")

        for attempt in 1...maxAttempts {
            let user: String
            if let feedback, !feedback.isEmpty {
                user = baseUser + "\n\n【上次输出问题】\(feedback)\n请修正后只输出符合 JSON Schema 的 JSON。"
            } else {
                user = baseUser
            }
            let raw: String
            do {
                raw = try await model.complete(
                    system: TopicDigestPrompt.synthesisSystemInstructions,
                    user: user,
                    jsonSchema: TopicDigestPrompt.synthesisJSONSchema
                )
            } catch {
                lastError = .generationFailed(error.localizedDescription)
                feedback = "上一次生成失败，请按格式输出包含 title、summary 的 JSON"
                if attempt == maxAttempts {
                    if lastParsed == nil { throw lastError }
                    break
                }
                continue
            }
            do {
                let parsed = try TopicDigestPrompt.parseOverview(from: raw)
                let trimmed = TopicDigestPrompt.TopicOverviewDraft(
                    title: parsed.title.trimmingCharacters(in: .whitespacesAndNewlines),
                    summary: parsed.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                lastParsed = trimmed
                try validateOverview(trimmed, sentences: group, ordinal: ordinal, budget: budget)
                return (trimmed, [])
            } catch let error as TopicDigestParseError {
                lastError = .parsing(error)
                feedback = "输出不是符合要求的 JSON：请只输出包含 title、summary 的 JSON 对象"
                #if DEBUG
                LinkLog.write("话题：第 \(ordinal) 个话题汇总无法解析（\(raw.count) 字，分类 \(error.logCode)）")
                #endif
            } catch let error as TopicDigestError {
                lastError = .validation(error)
                feedback = describe(error)
                #if DEBUG
                LinkLog.write("话题：第 \(ordinal) 个话题汇总未通过校验（分类 \(error.logCode)）")
                #endif
                if attempt >= min(2, maxAttempts) { break }
            }
            if attempt == maxAttempts { break }
        }

        // 降级：已解析过就先按分句修复；修不出再用各段标题/摘要确定性合并，最后回退原话摘录。
        var notes: [String] = []
        let title: String
        if let parsed = lastParsed,
           let repaired = TopicEvidenceGuard.repairedText(parsed.title, limit: maxTitle, sentences: group) {
            title = repaired
        } else {
            title = fallbackChunkTitle(from: chunkDrafts, sentences: group, limit: maxTitle)
            notes.append("第 \(ordinal) 个话题的总标题未通过校验，已改用各段标题或原话摘录")
        }
        let summary: String
        if let parsed = lastParsed,
           let repaired = TopicEvidenceGuard.repairedText(parsed.summary, limit: maxSummary, sentences: group) {
            summary = repaired
            notes.append("第 \(ordinal) 个话题的总摘要未通过校验，已去掉无原话依据的内容")
        } else if let merged = combineChunkSummaries(chunkDrafts, sentences: group, limit: maxSummary) {
            summary = merged
            notes.append("第 \(ordinal) 个话题的总摘要未通过校验，已改为各段摘要合并")
        } else {
            summary = TopicEvidenceGuard.excerpt(from: group, limit: maxSummary)
            notes.append("第 \(ordinal) 个话题的总摘要未通过校验，已改为原话摘录")
        }
        return (TopicDigestPrompt.TopicOverviewDraft(title: title, summary: summary), notes)
    }

    private static func validateOverview(
        _ overview: TopicDigestPrompt.TopicOverviewDraft,
        sentences: [TranscriptSentence],
        ordinal: Int,
        budget: TopicDigestBudget
    ) throws {
        let title = overview.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = overview.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw TopicDigestError.emptyTitle(topicIndex: ordinal - 1) }
        guard !summary.isEmpty else { throw TopicDigestError.emptySummary(topicIndex: ordinal - 1) }
        if budget.maxTitleCharacters > 0, title.count > budget.maxTitleCharacters {
            throw TopicDigestError.outputBudgetExceeded("汇总标题超过 \(budget.maxTitleCharacters) 字，请精简表述")
        }
        if budget.maxSummaryCharacters > 0, summary.count > budget.maxSummaryCharacters {
            throw TopicDigestError.outputBudgetExceeded("汇总摘要超过 \(budget.maxSummaryCharacters) 字，请精简表述")
        }
        if let token = TopicEvidenceGuard.unsupportedSummaryToken(title: title, summary: summary, sentences: sentences) {
            throw TopicDigestError.summaryUnsupportedToken(topicIndex: ordinal - 1, token: token)
        }
    }

    private static func fallbackChunkTitle(
        from drafts: [TopicDraft],
        sentences: [TranscriptSentence],
        limit: Int
    ) -> String {
        for draft in drafts {
            if let repaired = TopicEvidenceGuard.repairedText(draft.title, limit: limit, sentences: sentences) {
                return repaired
            }
        }
        return TopicEvidenceGuard.excerpt(from: sentences, limit: limit)
    }

    private static func combineChunkSummaries(
        _ drafts: [TopicDraft],
        sentences: [TranscriptSentence],
        limit: Int
    ) -> String? {
        let effective = max(1, limit)
        var joined = ""
        for draft in drafts {
            let part = draft.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            guard TopicEvidenceGuard.unsupportedSummaryToken(title: "", summary: part, sentences: sentences) == nil else { continue }
            let separator = joined.isEmpty ? "" : (joined.last.map { "。！？!?；;，,.".contains($0) } == true ? "" : "；")
            let candidate = joined + separator + part
            if candidate.count <= effective {
                joined = candidate
            } else {
                break
            }
        }
        return joined.isEmpty ? nil : joined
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
        budget: TopicDigestBudget,
        subject: String? = nil
    ) -> (content: MappedTopicContent, notes: [String]) {
        let label = subject ?? "第 \(ordinal) 个话题"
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
            notes.append("\(label)的标题未通过证据校验，已改为原话摘录")
        }
        let summary: String
        if let repaired = TopicEvidenceGuard.repairedText(content.summary, limit: maxSummary, sentences: sentences) {
            summary = repaired
        } else {
            summary = TopicEvidenceGuard.excerpt(from: sentences, limit: maxSummary)
            notes.append("\(label)的摘要未通过证据校验，已改为原话摘录")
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
            if TopicEvidenceGuard.actionEvidenceProblem(
                text: text, deadlineText: deadline, evidence: evidence
            ) != nil {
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
                    LinkLog.write("话题：\(label)略去 1 条待办（证据校验未通过）")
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
            notes.append("\(label)有 \(droppedActions) 条待办未通过证据校验，已略去")
        }
        if droppedDueToCap > 0 {
            notes.append("\(label)有 \(droppedDueToCap) 条待办超过单话题数量上限，已略去")
        }
        if droppedDeadlines > 0 {
            notes.append("\(label)有 \(droppedDeadlines) 条待办的期限超长或无原话依据，已去掉期限表述")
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
