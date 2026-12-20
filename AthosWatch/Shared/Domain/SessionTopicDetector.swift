import Foundation

/// 一条带现实时间的话（用于会话内话题边界检测，纯值类型）。
public struct SessionTopicSentence: Equatable, Sendable {
    public let id: String
    public let text: String
    public let start: Date
    public let end: Date
    public let segmentID: String

    public init(id: String, text: String, start: Date, end: Date, segmentID: String) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
        self.segmentID = segmentID
    }
}

/// 检测到的话题边界：新话题从 `sentenceIndex` 开始。
public struct SessionTopicBoundary: Equatable, Sendable {
    public let sentenceIndex: Int
    public let reason: String

    public init(sentenceIndex: Int, reason: String) {
        self.sentenceIndex = sentenceIndex
        self.reason = reason
    }
}

/// 规则型会话话题边界检测（离线可用，不依赖模型）。
///
/// 目标不是替代 LLM 整理，而是在录音持续进行时判断「话题已经切换」，
/// 以便旧话题尽早封口并触发生成该话题对应的转写分析：
/// - 词面重合度骤降 + 够长的停顿；
/// - 明确的换题提示语（「接下来」「另外」「换个话题」等）且与上一段词面不重合；
/// - 连续多句都没有共享主题词（连续讲话也能检测到换题）。
/// 通过最短话题长度与确认句约束，避免一句寒暄就切出新话题。
public enum SessionTopicDetector {

    public static let minimumTopicSentences = 3
    public static let minimumTopicSeconds: TimeInterval = 8
    public static let boundaryPauseSeconds: TimeInterval = 8

    private static let cuePhrases = [
        "接下来", "下一步", "另外", "换个话题", "换一个话题", "再说说", "再说一下",
        "下一个", "下一件事", "第二件事", "第三件事", "还有一件事", "顺便说一下",
        "回到刚才", "回到之前", "最后再说", "另一个事情", "另一个事", "再聊一下",
        "然后我们", "然后呢", "对了", "关于另一个", "说回"
    ]

    private static let stopTokens: Set<String> = [
        "我们", "你们", "他们", "大家", "这个", "那个", "这些", "那些", "这样", "那样",
        "然后", "就是", "可以", "什么", "一下", "现在", "今天", "明天", "昨天", "但是",
        "因为", "所以", "如果", "还是", "已经", "没有", "一个", "的话", "这边", "那边",
        "其实", "可能", "应该", "知道", "觉得", "时候", "自己", "不是", "有点", "比较",
        "方面", "来说", "一下", "一些", "这种", "那样", "对吧", "是吧", "好的", "嗯嗯",
        "怎么样", "为什么", "是不是", "有没有", "是不是", "还有", "或者", "而且", "不过"
    ]

    /// 返回新话题起始句下标（升序），不含 0。
    ///
    /// 约束：切点之前的当前话题必须已满足最短句数（3 句）与最短时长（8 秒），
    /// 切点之后至少还要有 1–2 句确认；提示语只认切点那一句；
    /// 连续讲话分支用**切点之后的后续句**互相验证是否形成新话题，
    /// 不能拿候选首句自己和自己比较。
    public static func boundaries(in sentences: [SessionTopicSentence]) -> [SessionTopicBoundary] {
        guard sentences.count >= minimumTopicSentences * 2 else { return [] }
        var result: [SessionTopicBoundary] = []
        var topicStart = 0

        for index in minimumTopicSentences..<sentences.count {
            let currentLength = index - topicStart
            guard currentLength >= minimumTopicSentences else { continue }
            let currentDuration = sentences[index - 1].end.timeIntervalSince(sentences[topicStart].start)
            guard currentDuration >= minimumTopicSeconds else { continue }

            let nextCount = min(2, sentences.count - index)
            let previous = Array(sentences[max(topicStart, index - 4)..<index])
            let next = Array(sentences[index..<(index + nextCount)])

            let previousTokens = tokenSet(of: previous)
            let nextTokens = tokenSet(of: next)
            guard !previousTokens.isEmpty, !nextTokens.isEmpty else { continue }

            let overlap = jaccard(previousTokens, nextTokens)
            let gap = sentences[index].start.timeIntervalSince(sentences[index - 1].end)
            // 只认切点这一句里的提示语：下一句的「接下来」不能把切点提前一句
            let hasCue = cuePhrases.contains { sentences[index].text.contains($0) }

            var matchedReason: String?
            if gap >= boundaryPauseSeconds && overlap < 0.18 {
                matchedReason = "停顿后话题词面重合度低"
            } else if hasCue && overlap < 0.35 {
                matchedReason = "出现换题提示语"
            } else if overlap <= 0.06 && currentLength >= 4 && nextCount >= 2 {
                // 连续讲话没有停顿：候选首句与后续句都属新话题（彼此有重合），且与上一段无共同主题词
                let followers = Array(sentences[(index + 1)..<min(sentences.count, index + 3)])
                if !followers.isEmpty {
                    let leadTokens = tokenSet(of: [sentences[index]])
                    let followerTokens = tokenSet(of: followers)
                    if jaccard(leadTokens, followerTokens) > 0.02 {
                        matchedReason = "连续多句无共同主题词"
                    }
                }
            }

            if let matchedReason {
                result.append(SessionTopicBoundary(sentenceIndex: index, reason: matchedReason))
                topicStart = index
            }
        }
        return result
    }

    /// 依据边界把句子切成话题范围（升序）。
    public static func ranges(in sentences: [SessionTopicSentence]) -> [Range<Int>] {
        guard !sentences.isEmpty else { return [] }
        let bounds = boundaries(in: sentences).map(\.sentenceIndex)
        var starts = [0]
        starts.append(contentsOf: bounds)
        var result: [Range<Int>] = []
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1] : sentences.count
            if end > start { result.append(start..<end) }
        }
        return result
    }

    // MARK: - 词面特征

    static func tokenSet(of sentences: [SessionTopicSentence]) -> Set<String> {
        var set = Set<String>()
        for sentence in sentences {
            set.formUnion(tokens(in: sentence.text))
        }
        return set
    }

    /// 中文取连续二字组（去停用词），英文/数字取小写词（长度≥2）。
    public static func tokens(in text: String) -> Set<String> {
        var result = Set<String>()
        let normalized = text.lowercased()
        var cjkRun: [Character] = []
        var latinRun = ""

        func flushCJK() {
            defer { cjkRun = [] }
            guard cjkRun.count >= 2 else { return }
            for i in 0..<(cjkRun.count - 1) {
                let bigram = String([cjkRun[i], cjkRun[i + 1]])
                if !stopTokens.contains(bigram) { result.insert(bigram) }
            }
            // 单字也保留，帮助识别只有一个关键词的短句
            for ch in cjkRun {
                let single = String(ch)
                if !stopTokens.contains(single) { result.insert(single) }
            }
        }
        func flushLatin() {
            defer { latinRun = "" }
            if latinRun.count >= 2, !stopTokens.contains(latinRun) {
                result.insert(latinRun)
            }
        }

        for ch in normalized {
            if isCJK(ch) {
                flushLatin()
                cjkRun.append(ch)
            } else if ch.isLetter || ch.isNumber {
                flushCJK()
                latinRun.append(ch)
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()
        return result
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let intersection = a.intersection(b).count
        let union = a.union(b).count
        return union > 0 ? Double(intersection) / Double(union) : 0
    }
}
