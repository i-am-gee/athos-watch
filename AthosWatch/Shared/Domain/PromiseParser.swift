import Foundation

/// 一条语音在「答应」语义里的归属。判定顺序与真实口语一致：
/// 先排除转述、假设、已完成事实、否定、疑问、请求、提议和保留语气，
/// 剩下的才可能是本人明确答应、自我提醒或改期。
enum PromiseIntent: String, Equatable {
    /// 明确本人承担
    case commitment
    /// 明确自我提醒（「提醒我…」「记得…」「别忘了…」）
    case selfReminder
    /// 明确改期
    case reschedule
    /// 纯确认词（「好」「收到」）——不独立成事，也不激活任何历史条目
    case acknowledgement
    case question
    case proposal
    case tentative
    case request
    case negated
    case reported
    case conditional
    case completedStatement
    case unknown
}

/// 主语证据：仅用于判定，不写入协议。
enum SubjectEvidence: String, Equatable {
    case explicitMe
    case inheritedMe
    case selfReminder
    case other
    case unknown
}

/// 从一句话里读出的东西。注意这里没有任何「AI」——全是可复现的规则。
///
/// 为什么先写规则而不是直接接大模型：承诺判定错了会静默污染整条账本，
/// 而规则出错是能一条条指出来、加用例修掉的。
struct ParsedPromise: Equatable {
    /// 去掉时间、语气词后的动作核心
    var action: String
    var counterparty: String?
    var due: Date?
    var dueText: String?
    var strength: CommitmentStrength
    var isReschedule: Bool
    var isQuestion: Bool
    var isConfirmation: Bool
    /// 对方在请求我（兼容旧字段；新判定看 `intent == .request`）
    var isRequestToMe: Bool
    /// 语义分类（新判定主入口）
    var intent: PromiseIntent = .unknown
    /// 动作是否完整到可以独立成一条承诺（「我明天」「提醒我一下要」不算）
    var hasExecutableAction: Bool = false
    /// 被排除的原因；`commitment / selfReminder / reschedule` 时为 nil
    var exclusionReason: String? = nil
    var subjectEvidence: SubjectEvidence = .unknown
    /// 本句是否有显式「我」主语（一句话多事时供后续子句继承）
    var hasExplicitMeSubject: Bool = false
}

struct PromiseParser {

    var dueParser: ChineseDueParser

    init(dueParser: ChineseDueParser = ChineseDueParser()) {
        self.dueParser = dueParser
    }

    private static let confirmWords = ["好", "好的", "好的吧", "好嘞", "好滴", "好呀", "行", "行吧", "行啊",
                                       "可以", "可以啊", "没问题", "就这么定", "就这么说定", "收到", "ok",
                                       "嗯", "嗯嗯", "对", "对的", "是的", "没错", "okay", "好"]
    private static let hedgeWords = ["应该", "尽量", "争取", "看情况", "大概", "可能", "也许", "差不多",
                                     "看能不能", "试试看", "有机会", "到时候再说", "估计", "或许", "没准",
                                     "再说吧", "不一定"]
    private static let offerWords = ["要不", "要不要", "不如", "需要我", "我可以", "行吗", "好吗", "可以吗",
                                     "怎么样", "方便吗", "可不可以"]
    private static let rescheduleWords = ["改到", "改成", "改期", "推到", "推后", "挪到", "延后",
                                          "延期", "换到", "调整到", "顺延"]
    private static let requestWords = ["帮我", "帮我看", "麻烦你", "请你", "你能不能", "你可以", "你方便",
                                       "有空"]
    private static let reportedSubjects = ["他", "她", "他们", "她们", "老板", "领导", "经理", "主管",
                                           "同事", "客户", "朋友", "老师", "妈妈", "爸爸", "媳妇", "老婆",
                                           "老公", "对象", "小李", "小王", "小张", "小刘", "小陈", "老王",
                                           "老李", "老张", "老刘", "大家", "别人", "对方", "有人"]
    private static let conditionalWords = ["如果", "假如", "假设", "要是", "万一", "倘若", "若是", "如若",
                                           "一旦", "若非"]
    private static let pastWords = ["已经", "早已", "刚才", "刚刚", "昨天", "前天", "上周", "上个月", "去年",
                                    "之前就", "早就", "刚发", "刚交", "刚做", "刚写", "刚给", "刚整理"]
    private static let completedWords = ["发过了", "交过了", "做过了", "写过了", "处理过了", "说过了",
                                         "搞定了", "完成了", "做完了", "发完了", "交完了", "写完了",
                                         "整理完了", "弄完了", "做好了", "安排好了", "处理好了", "发好了",
                                         "交好了", "写好了", "看过", "听过", "吃过", "见过", "试过",
                                         "用过", "去过", "发了", "交了", "做了", "写了", "给了",
                                         "买了", "去了", "说了", "打了", "开了", "拿了", "送了", "回了"]
    /// 表达感受/看法/状态的普通陈述，不是对未来的明确承担。
    /// 单字（累/困/饿）会误伤「处理困难问题」等有效行动，只用 ≥2 字的状态短语。
    private static let stateMarkers = ["喜欢", "想你", "爱你", "觉得", "认为", "知道", "讨厌",
                                       "害怕", "希望", "羡慕", "累了", "好累", "很累", "太累",
                                       "困了", "好困", "很困", "太困", "饿了", "好饿", "很饿",
                                       "开心", "难过"]
    private static let wishMarkers = ["想看电影", "想休息", "想睡觉", "想吃", "想喝", "想出去玩",
                                      "想买", "想要", "想去", "想学", "想看"]
    private static let ongoingMarkers = ["正在", "正忙着", "忙着", "刚开始", "已经在"]
    private static let dutyMarkers = ["我的工作是", "我的职责是", "我负责的是", "我平时负责", "我是做"]
    private static let completedPrefixes = ["发完", "交完", "做完", "写完", "搞定", "完成", "处理完",
                                            "整理完", "弄完", "做好", "发好", "交好"]
    private static let negationExceptions = ["没问题", "不错", "没错", "没关系", "不要紧", "不会忘记",
                                             "不会忘掉", "不会忘", "不要忘了", "别忘了", "别忘记", "别忘掉",
                                             "不得不", "不能不", "不会不", "不是不", "不用客气", "不客气",
                                             "不如", "要不", "要不要", "差不多", "未来", "别人"]
    private static let selfReminderPrefixes = ["提醒我一下", "提醒我一次", "提醒我", "提醒", "记得", "别忘了",
                                               "别忘记", "别忘"]
    private static let leadingAcknowledgements = ["好的，", "好的,", "好嘞，", "好滴，", "好呀，", "好，", "好,",
                                                  "行吧，", "行啊，", "行，", "可以啊，", "可以，", "没问题，",
                                                  "收到，", "嗯嗯，", "嗯，", "哦，", "对，", "是的，"]
    private static let leadingFillers = ["对了，", "那个，", "其实，", "放心，", "这样，", "然后，", "另外，",
                                         "还有，", "那，", "那么，", "所以，", "但是，", "不过，"]
    private static let questionFragments = ["要不要", "是不是", "能不能", "可不可以", "会不会", "行不行",
                                            "好不好", "有没有", "方不方便", "方便吗", "可以吗", "行吗", "好吗",
                                            "对吗", "怎么样", "怎么", "如何", "什么时候", "什么时间", "哪天",
                                            "是否", "多少", "为什么", "谁", "哪"]
    private static let actionVerbs = ["发", "交", "给", "做", "回", "确认", "准备", "安排", "整理", "写",
                                      "改", "搞定", "处理", "对接", "推进", "买", "订", "约", "打", "问",
                                      "看", "帮", "带", "拿", "送", "寄", "付", "签", "参加", "见", "聊",
                                      "谈", "联系", "跟", "完成", "提交", "汇报", "回复", "通知", "提醒",
                                      "预约", "取", "还", "借", "修", "测", "测试", "发布", "上线", "核对",
                                      "检查", "填", "报", "翻译", "学", "读", "背", "练", "洗", "收", "想",
                                      "讨论", "商量", "协调", "开", "去", "来", "接", "搬", "定", "煮",
                                      "擦", "扫", "陪", "照顾", "统计", "汇总", "导出", "上传", "下载",
                                      "打印", "安装", "调试", "审核", "评审", "跟进", "落实", "负责"]
    private static let genericActions: Set<String> = ["答应", "答应你", "保证", "保证你", "承诺", "说话算数",
                                                      "就这么定", "没问题", "行", "可以", "好", "我来", "来做",
                                                      "来负责", "交给我", "这件事", "这个"]

    func parse(_ text: String, reference: Date, inheritsMeSubject: Bool = false) -> ParsedPromise {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let dueParser = self.dueParser
        let baseDue = dueParser.parse(trimmed, reference: reference)
        // 改期必须「改期词 + 其后紧跟的日期」：「把合同改成电子版」不是改期（P1-06）。
        let reschedule = Self.rescheduleMatch(in: trimmed, parser: dueParser, reference: reference)
        let due = reschedule.due ?? baseDue
        let ack = isStandaloneConfirmation(trimmed)

        // 原始兼容字段
        let isQuestionLegacy = trimmed.contains("？") || trimmed.hasSuffix("?")
            || Self.offerWords.contains { trimmed.contains($0) }
        let isRescheduleLegacy = reschedule.due != nil
        let isRequestLegacy = Self.requestWords.contains { trimmed.contains($0) } && isQuestionLegacy

        // 1. 去语气前缀后的文本（用于主语、动作和意图）
        let cleaned = stripLeadingDiscourse(trimmed)
        let body = cleaned.isEmpty ? trimmed : cleaned

        var intent: PromiseIntent = .unknown
        var exclusion: String? = nil
        var subject: SubjectEvidence = .unknown

        if trimmed.isEmpty {
            exclusion = "空句"
        } else if ack {
            intent = .acknowledgement
            exclusion = "纯确认词不含具体行动"
        } else if Self.isReported(trimmed) {
            intent = .reported
            exclusion = "转述或他人安排，不是我答应的"
        } else if Self.conditionalWords.contains(where: { trimmed.contains($0) }) {
            intent = .conditional
            exclusion = "假设句不是已经答应"
        } else if Self.isCompleted(trimmed) {
            intent = .completedStatement
            exclusion = "已经做完的事不是新的答应"
        } else if Self.isNegated(trimmed) {
            intent = .negated
            exclusion = "否定句不是答应"
        } else if Self.isStateOrFeeling(trimmed) {
            intent = .unknown
            exclusion = "表达感受或看法，不是明确答应"
        } else if Self.isWishOrOngoingOrDuty(trimmed) {
            intent = .unknown
            exclusion = "愿望、正在发生或职责陈述，不是明确答应"
        } else if Self.isQuestion(trimmed) {
            intent = .question
            exclusion = "问句 / 征询不是答应"
        } else if Self.isRequestToOther(body) {
            intent = .request
            exclusion = "请求或吩咐别人，不是我答应的"
        } else if Self.isOtherAddressingMe(body) {
            intent = .reported
            exclusion = "别人提醒或吩咐我，不是我答应的"
        } else if Self.offerWords.contains(where: { trimmed.contains($0) }) {
            intent = .proposal
            exclusion = "提议 / 征询不是明确答应"
        } else if Self.hedgeWords.contains(where: { trimmed.contains($0) }) {
            intent = .tentative
            exclusion = "有保留的说法不是明确答应"
        } else if isRescheduleLegacy, due != nil {
            // 有改期词但没有新日期（「我明天改一下合同」）按普通承诺/动作处理。
            intent = .reschedule
        } else if Self.matchesSelfReminder(body) {
            intent = .selfReminder
            subject = .selfReminder
        } else {
            // 主语证据
            if let hit = Self.subjectEvidence(of: body) {
                subject = hit.evidence
            } else if inheritsMeSubject {
                subject = .inheritedMe
            } else {
                subject = .unknown
            }
            if subject == .explicitMe || subject == .inheritedMe {
                intent = .commitment
            } else {
                intent = .unknown
                exclusion = "没有明确的本人承担语义"
            }
        }

        let action = cleanAction(extractAction(trimmed, dueText: due?.matchedText,
                                               rescheduleWord: reschedule.word))
        // 改期句只要求识别出新的日期；「改到下周一吧」本身不需要重复事项名。
        let executable: Bool
        if intent == .reschedule {
            executable = due != nil
        } else if intent == .commitment || intent == .selfReminder {
            executable = Self.isExecutableAction(action)
        } else {
            executable = false
        }

        if !executable, intent == .commitment || intent == .selfReminder {
            exclusion = action.isEmpty ? "没听出具体答应的事" : "动作不完整，等更完整的转写"
        } else if intent == .reschedule, due == nil {
            exclusion = "改期句没有识别出新的日期"
        }

        let strength: CommitmentStrength
        switch intent {
        case .commitment, .selfReminder, .reschedule, .acknowledgement:
            strength = .firm
        case .tentative:
            strength = .tentative
        default:
            strength = .offer
        }

        return ParsedPromise(
            action: action,
            counterparty: extractCounterparty(trimmed),
            due: due?.date,
            dueText: due?.matchedText,
            strength: strength,
            isReschedule: isRescheduleLegacy,
            isQuestion: isQuestionLegacy || intent == .question,
            isConfirmation: ack,
            isRequestToMe: isRequestLegacy || intent == .request,
            intent: intent,
            hasExecutableAction: executable,
            exclusionReason: exclusion,
            subjectEvidence: subject,
            hasExplicitMeSubject: (subject == .explicitMe)
        )
    }

    // MARK: 排除规则

    /// 改期必须在改期词之后另有日期；句首日期 + 「改成电子版」按普通承诺处理（P1-06）。
    private static func rescheduleMatch(
        in text: String,
        parser: ChineseDueParser,
        reference: Date
    ) -> (word: String?, due: ChineseDueParser.Result?) {
        var earliest: (range: Range<String.Index>, word: String)?
        for word in rescheduleWords {
            guard let range = text.range(of: word) else { continue }
            if earliest == nil || range.lowerBound < earliest!.range.lowerBound {
                earliest = (range, word)
            }
        }
        guard let hit = earliest else { return (nil, nil) }
        let tail = String(text[hit.range.upperBound...])
        guard let parsed = parser.parse(tail, reference: reference) else {
            return (nil, nil)
        }
        return (hit.word, parsed)
    }

    private static func isReported(_ text: String) -> Bool {
        if text.contains("让我") || text.contains("叫我") || text.contains("说我") || text.contains("听说")
            || text.contains("据说") || text.contains("转告") || text.contains("转述") {
            return true
        }
        // 「我们公司说：我明天发报价」——冒号前是转述来源（哪怕来源里含「我」，如「我们公司」）。
        if let colon = text.firstIndex(where: { $0 == "：" || $0 == ":" }) {
            let before = String(text[..<colon])
            if ["说", "讲", "表示", "通知", "要求", "称", "回复", "强调"].contains(where: { before.contains($0) }) {
                return true
            }
        }
        // 「X说…」「X讲…」：X 必须是明确第三人称/他人称呼，不能是「我」
        for marker in ["说", "讲"] {
            guard let range = text.range(of: marker) else { continue }
            let prefix = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if reportedSubjects.contains(prefix) { return true }
            // 更泛化的称呼（王总说：、张经理讲…）：短前缀且不含第一/第二人称。
            if (1...4).contains(prefix.count),
               !prefix.contains("我"), !prefix.contains("咱"),
               !prefix.contains("你"), !prefix.contains("您"), !prefix.contains("听") {
                return true
            }
        }
        return false
    }

    private static func isStateOrFeeling(_ text: String) -> Bool {
        stateMarkers.contains { text.contains($0) }
    }

    /// 愿望、正在发生的状态、身份职责都不是对未来的明确承担（P1-01）。
    private static func isWishOrOngoingOrDuty(_ text: String) -> Bool {
        if dutyMarkers.contains(where: { text.contains($0) }) { return true }
        if ongoingMarkers.contains(where: { text.contains($0) }) { return true }
        if wishMarkers.contains(where: { text.contains($0) }) { return true }
        // 「我想…」但没有明确承担词：普通愿望。
        if text.contains("想"), !text.contains("不想"),
           !["我会", "我一定", "我答应", "我保证", "我承诺", "我必须", "我得", "说好", "说定"].contains(where: { text.contains($0) }) {
            return true
        }
        return false
    }

    /// 整句作用域：假设、转述、征询或疑问覆盖同一句里的所有子句（P1-02）。
    static func scopeExclusion(for sentence: String) -> String? {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if isReported(trimmed) { return "转述或他人安排，不是我答应的" }
        if conditionalWords.contains(where: { trimmed.contains($0) }) { return "假设句不是已经答应" }
        if offerWords.contains(where: { trimmed.contains($0) }) { return "征询 / 提议不是明确答应" }
        if isQuestion(trimmed) { return "问句 / 征询不是答应" }
        return nil
    }

    private static func isCompleted(_ text: String) -> Bool {
        if pastWords.contains(where: { text.contains($0) }) { return true }
        if completedWords.contains(where: { text.contains($0) }) { return true }
        let trimmedPunct = text.trimmingCharacters(in: CharacterSet(charactersIn: "，。！!、~？? "))
        if trimmedPunct.hasSuffix("了"), completedPrefixes.contains(where: { trimmedPunct.contains($0) }) {
            return true
        }
        return false
    }

    private static func isNegated(_ text: String) -> Bool {
        var scan = text
        for phrase in negationExceptions {
            scan = scan.replacingOccurrences(of: phrase, with: "")
        }
        if scan.contains("不") || scan.contains("没") || scan.contains("未") || scan.contains("勿") {
            return true
        }
        // 「别」只在其后紧跟动作时算否定，避免「别人 / 特别 / 区别」误伤
        let chars = Array(scan)
        let negativeFollowers: Set<Character> = ["发", "交", "给", "做", "写", "改", "去", "来", "看", "说",
                                                 "买", "拿", "动", "碰", "再", "忙", "急", "担", "客"]
        for index in chars.indices where chars[index] == "别" {
            if index + 1 < chars.count, negativeFollowers.contains(chars[index + 1]) { return true }
        }
        return false
    }

    private static func isQuestion(_ text: String) -> Bool {
        if text.contains("？") || text.contains("?") { return true }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "。！!，,、~ "))
        if trimmed.hasSuffix("吗") || trimmed.hasSuffix("么") || trimmed.hasSuffix("呢") { return true }
        if questionFragments.contains(where: { text.contains($0) }) { return true }
        return false
    }

    /// 别人对我说话（「老板提醒我…」「他让我…」）：句中没有本人主动承担的主语。
    private static func isOtherAddressingMe(_ body: String) -> Bool {
        if selfReminderPrefixes.contains(where: { body.hasPrefix($0) }) { return false }
        if body.hasPrefix("记得") || body.hasPrefix("别忘了") || body.hasPrefix("别忘记") { return false }
        if body.hasPrefix("我") || body.hasPrefix("咱") { return false }
        let patterns = ["提醒我", "告诉我", "让我", "叫我", "通知我", "问我", "找我", "给我",
                        "帮我", "替我", "请我", "陪我", "跟我说", "跟我", "对我"]
        return patterns.contains { body.contains($0) }
    }

    private static func isRequestToOther(_ body: String) -> Bool {
        if body.hasPrefix("你") || body.hasPrefix("您") { return true }
        if body.hasPrefix("麻烦") || body.hasPrefix("请") || body.hasPrefix("帮我") { return true }
        if body.contains("麻烦你") || body.contains("请你") || body.contains("你帮我") || body.contains("您帮我") {
            return true
        }
        if body.contains("让你") || body.contains("叫你") || body.contains("让他") || body.contains("叫她")
            || body.contains("让他们") || body.contains("让你们") {
            return true
        }
        return false
    }

    private static func matchesSelfReminder(_ body: String) -> Bool {
        if Self.selfReminderPrefixes.contains(where: { body.hasPrefix($0) }) { return true }
        // 「提醒我…」必须由本人发起：句首或「记得提醒我」；「老板提醒我」是别人的话。
        if let range = body.range(of: "提醒我") {
            let prefix = String(body[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.isEmpty || prefix == "记得" { return true }
        }
        return false
    }

    /// 明确的其他主体前缀：「小李」「王总」「张经理」等。
    private static func explicitOtherSubjectPrefix(of body: String) -> String? {
        if let subject = reportedSubjects.first(where: { body.hasPrefix($0) }) {
            return subject
        }
        let pattern = #"^[\u4e00-\u9fa5](?:总|经理|主管|老师|主任|姐|哥|女士|先生|同学|医生|师傅)"#
        guard let range = body.range(of: pattern, options: .regularExpression) else { return nil }
        return String(body[range])
    }

    /// 连接词切分时判断两侧是否像独立子句（有新主语或动作），避免把口语短语硬拆（P1-02）。
    static func looksLikeIndependentClause(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        if ["我", "你", "您", "他", "她", "咱", "大家", "别人"].contains(where: { trimmed.hasPrefix($0) }) {
            return true
        }
        if explicitOtherSubjectPrefix(of: trimmed) != nil { return true }
        if ["提醒我", "记得", "别忘了", "改到", "改成", "推到", "挪到", "延后", "延期", "顺延"].contains(where: { trimmed.contains($0) }) {
            return true
        }
        return actionVerbs.contains { trimmed.contains($0) }
    }

    // MARK: 主语与动作

    private static func subjectEvidence(of body: String) -> (evidence: SubjectEvidence, explicitMe: Bool)? {
        if body.hasPrefix("你") || body.hasPrefix("您") || body.hasPrefix("他") || body.hasPrefix("她")
            || body.hasPrefix("大家") || body.hasPrefix("别人") || body.hasPrefix("对方") || body.hasPrefix("人家") {
            return (.other, false)
        }
        // 明确的其他主语（「小李发报价」「王总交报告」）：不能被前一句的「我」继承（P1-02）。
        if explicitOtherSubjectPrefix(of: body) != nil {
            return (.other, false)
        }
        // 「我」作为主语或动作发出者；排除「给我发」这类把「我」当宾语的祈使句
        let chars = Array(body)
        var found = false
        for (index, char) in chars.enumerated() where char == "我" || char == "咱" {
            if index == 0 {
                found = true
                break
            }
            let previous = chars[index - 1]
            if !"给帮替为让跟问说请叫把向对找".contains(previous) {
                found = true
                break
            }
            // 「交给我，我明天…」后面的「我」仍会被后面的循环发现
        }
        if body.hasPrefix("咱") { found = true }
        return found ? (.explicitMe, true) : nil
    }

    static func isExecutableAction(_ action: String) -> Bool {
        let cleaned = action.trimmingCharacters(in: CharacterSet(charactersIn: "，。！!、~？? ：:"))
        guard cleaned.count >= 2 else { return false }
        if genericActions.contains(cleaned) { return false }
        if actionVerbs.contains(where: { cleaned.contains($0) }) { return true }
        return false
    }

    private func extractAction(_ text: String, dueText: String?, rescheduleWord: String?) -> String {
        var result = text
        // 时间片段连着它的截止尾巴一起删：「周五前」要整段去掉，只删「周五」会剩一个「前」
        if let dueText {
            for suffix in ["之前", "以前", "前", ""] {
                let token = dueText + suffix
                if result.contains(token) {
                    result = result.replacingOccurrences(of: token, with: "")
                    break
                }
            }
        }
        // 只有真正识别为改期的句子才去掉改期词；「改成电子版」里的「改成」是动作内容。
        if let rescheduleWord {
            result = result.replacingOccurrences(of: rescheduleWord, with: "")
        }

        var strippedPrefix = true
        while strippedPrefix {
            strippedPrefix = false
            // 口语连接词、确认词和语气词都要剥：「对了，记得把报价单发给老王」的动作是
            // 「把报价单发给老王」，留着「对了，」任务名就成了半句话。
            for prefix in ["提醒我一下", "提醒我一次", "提醒一下", "提醒我", "提醒",
                           "记得", "别忘了", "别忘记", "别忘",
                           "好的，", "好的,", "好嘞，", "好滴，", "好呀，", "好，", "好,",
                           "行吧，", "行啊，", "行，", "可以啊，", "可以，", "没问题，", "收到，",
                           "嗯嗯，", "嗯，", "哦，", "对，", "是的，", "放心，", "其实，", "那，", "那么，",
                           "然后，", "另外，", "还有，", "接着，", "同时，", "所以，", "但是，", "不过，",
                           "对了，", "对了", "哦，", "哦", "嗯，", "嗯", "那个，", "那个", "要"] {
                if result.hasPrefix(prefix) {
                    result.removeFirst(prefix.count)
                    strippedPrefix = true
                    break
                }
            }
        }

        // 主语不进动作
        var removedSubject = false
        for subject in ["我们", "我们", "咱", "我", "你", "他", "她"] {
            if result.hasPrefix(subject) {
                result.removeFirst(subject.count)
                removedSubject = true
                break
            }
        }
        if removedSubject, result.hasPrefix("来"), result.count > 1 {
            // 「我来处理」→「处理」；「来」是承担语气，不是动作本身
            result.removeFirst()
        }

        for filler in ["吧", "啊", "呢", "哈", "嘛", "的话", "一下"] {
            result = result.replacingOccurrences(of: filler, with: "")
        }
        if result.hasSuffix("前") { result.removeLast() }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "，。！!、~？? ").union(.whitespaces))
    }

    private func cleanAction(_ raw: String) -> String {
        var result = raw
        for filler in ["吧", "啊", "呢", "哈", "嘛", "的话", "一下"] {
            result = result.replacingOccurrences(of: filler, with: "")
        }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: "，。！!、~？? ：:").union(.whitespaces))
    }

    /// 去掉句首确认词、语气词和连接词，得到真正的「要判断的那一句」。
    private func stripLeadingDiscourse(_ text: String) -> String {
        var current = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for prefix in Self.leadingAcknowledgements + Self.leadingFillers {
                if current.hasPrefix(prefix) {
                    current.removeFirst(prefix.count)
                    current = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                    break
                }
            }
        }
        return current
    }

    // MARK: 判定细节

    /// 「好」「行」「就这么定」——整句只表达确认，没有新内容
    private func isStandaloneConfirmation(_ text: String) -> Bool {
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "，。！!、~ ？?"))
            .lowercased()
        guard stripped.count <= 6 else { return false }
        return Self.confirmWords.contains(stripped)
    }

    /// 从「给/跟/和/向/对 X」里取 X。中文没有词边界，只能用动词表当右边界：
    /// 「给王总回个电话」要的是「王总」，不是「王总回」。
    private func extractCounterparty(_ text: String) -> String? {
        guard let match = text.firstMatch(#"(?:给|跟|和|向|对)\s*([\u4e00-\u9fa5]{2,4})"#),
              let raw = match.group(1) else { return nil }

        // 动词要尽量全：漏一个就会把动词的尾字吃进人名。
        let verbBoundary: Set<Character> = ["发", "打", "说", "看", "回", "交", "送", "确", "准",
                                            "同", "处", "搞", "做", "写", "整", "安", "推", "联", "帮",
                                            "见", "聊", "谈", "问", "提", "寄", "付", "签", "汇", "通",
                                            "过", "参", "加", "出", "开", "到", "来", "去", "会", "吃",
                                            "喝", "买", "卖", "借", "还", "接", "约", "请", "找", "等",
                                            "陪", "商", "定", "核", "复", "转", "带", "拿"]
        var name = ""
        for character in raw {
            if verbBoundary.contains(character) { break }
            name.append(character)
            if name.count == 3 { break }
        }

        let stopList: Set<String> = ["你", "我", "他", "她", "它", "大家", "他们", "你们", "我们", "这个", "那个"]
        guard name.count >= 2, !stopList.contains(name) else { return nil }
        return name
    }
}
