import Foundation

/// 把语音识别出来的句子聚成「段落」与「完整句」的纯逻辑。
///
/// 单独放到 Shared 里，唯一理由是**可测**：这段规则原本写在手机端的
/// `LocalTranscriber`（`import Speech`，iOS-only），在 macOS 上编不过，
/// 于是「一段到底切多长」这种决定产品质量的判断只能靠肉眼看录音。
/// 它决定的是「待办从多大一段话里抽」，属于语义单元，值得进 `make promises`。
public struct ParagraphGrouper {

    /// 一句话，时间戳来自 ASR 的分段，不是按字数估的——播放键要真的跳到正确位置。
    public struct Sentence: Equatable {
        public let text: String
        public let start: Double
        public let duration: Double

        public init(text: String, start: Double, duration: Double) {
            self.text = text
            self.start = start
            self.duration = duration
        }

        public var end: Double { start + duration }
    }

    /// 停顿 ≥ 该值算「换话题」。
    ///
    /// 1.5 秒太松：真机录音里连换气都算不上 1.5 秒，整场会聚成一大坨，等于没分段。
    /// 2.0 秒以上基本是人真的停下来了。
    public var pauseForNewTopic: Double = 2.0

    /// 一段最多几句。没有停顿的连续性发言也要切，否则一段能写到几百字，
    /// 待办抽取只能看到开头。
    public var maxSentences: Int = 3

    /// 一段最多几字（中文 140 字已是六七句）。按字符兜底，防止单句极长。
    public var maxCharacters: Int = 140

    /// 未说完的话最多等多久接下一句
    public var pauseForUnfinished: Double = 2.5

    public init() {}

    // MARK: - 两次合并

    /// 二次合并：上一句没有句末标点，说明话没说完，接上下一句。
    ///
    /// 逐句切分只能看到停顿与标点，但真实录音里「…提醒我一下要」和
    /// 「参加市政府的演讲。」之间有 1 秒多的呼吸停顿，属于同一句话。
    /// 判据不靠时间，靠文本：没有句末标点就不算说完。
    public func mergeUnfinished(_ sentences: [Sentence]) -> [Sentence] {
        var merged: [Sentence] = []
        for sentence in Self.ordered(sentences) {
            if let previous = merged.last,
               let lastChar = previous.text.last,
               !Self.sentenceEnders.contains(lastChar),
               sentence.start - previous.end < pauseForUnfinished {
                merged[merged.count - 1] = joined(previous, sentence)
            } else {
                merged.append(sentence)
            }
        }
        return merged
    }

    /// 把句子聚成段落。
    ///
    /// 逐句上送会让每句都成为一条独立的待办依据，上下文全丢：一句「参加市政府的」
    /// 离开「演讲」什么也不是。人换话题的标志是**长停顿**，不是句号——
    /// 所以按停顿聚段，段内所有句子作为整体交给待办抽取。
    ///
    /// 三个约束缺一不可：停顿到点换段、句数封顶、字数封顶。
    public func group(_ sentences: [Sentence]) -> [Sentence] {
        var paragraphs: [Sentence] = []
        for sentence in Self.ordered(sentences) {
            guard let previous = paragraphs.last else {
                paragraphs.append(sentence)
                continue
            }
            let gap = sentence.start - previous.end
            let sentencesSoFar = previous.text.reduce(into: 0) { count, char in
                if Self.sentenceEnders.contains(char) { count += 1 }
            }
            let tooLong = previous.text.count + sentence.text.count > maxCharacters
            if gap < pauseForNewTopic, sentencesSoFar < maxSentences, !tooLong {
                paragraphs[paragraphs.count - 1] = joined(previous, sentence)
            } else {
                paragraphs.append(sentence)
            }
        }
        return paragraphs
    }

    // MARK: - 文本拼接

    /// 把一段带标点的文本按句末标点切成句子（标点留在句尾）。
    ///
    /// 新版端侧识别（`SpeechTranscriber`）一个 result 可能是连续的好几句，
    /// 整块当成一个 Sentence 会让「聚段」的句数上限失效；按句切开再交给
    /// `group`，时间戳由调用方按字数比例分摊。
    public static func splitSentences(_ text: String) -> [String] {
        let characters = Array(text)
        var result: [String] = []
        var buffer = ""
        // 跟在句末标点后面的收尾引号/括号属于这一句
        let closers: Set<Character> = Set("”’」』）)】》")

        var index = 0
        while index < characters.count {
            let character = characters[index]
            buffer.append(character)
            if sentenceEnders.contains(character) {
                var lookahead = index + 1
                while lookahead < characters.count, closers.contains(characters[lookahead]) {
                    buffer.append(characters[lookahead])
                    lookahead += 1
                }
                let piece = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { result.append(piece) }
                buffer = ""
                index = lookahead
                continue
            }
            index += 1
        }
        let tail = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    /// 句末标点集合。用 `Set<Character>` 而不是 `CharacterSet`：后者只认 Unicode
    /// 标量，判断「这个字的最后一个字符是不是句号」时要来回转换，容易写成 bug。
    public static let sentenceEnders: Set<Character> = Set("。！？!?…；;")

    /// 稳定按开始时间排序。引擎偶尔乱序返回；不排序时 `joined` 的
    /// `second.end - first.start` 甚至可能是负数，合并后的区间就错了。
    public static func ordered(_ sentences: [Sentence]) -> [Sentence] {
        sentences.enumerated().sorted { left, right in
            let a = left.element.start.isFinite ? left.element.start : 0
            let b = right.element.start.isFinite ? right.element.start : 0
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }

    private func joined(_ first: Sentence, _ second: Sentence) -> Sentence {
        let separator = Self.needsSpace(first.text, second.text) ? " " : ""
        // 结束时间取两者较晚者：重叠/嵌套时间戳下，second.end 可能早于 first.end，
        // 原来用 second.end - first.start 会把段落区间缩短、丢掉尾句覆盖。
        let start = min(first.start, second.start)
        let end = max(first.start + first.duration, second.start + second.duration)
        return Sentence(
            text: first.text + separator + second.text,
            start: start,
            duration: max(0.05, end - start)
        )
    }

    /// 中文直接拼，英文和数字之间要留空格，否则「发给 Benson」会变成「发给Benson」。
    public static func needsSpace(_ previous: String, _ next: String) -> Bool {
        guard let left = previous.unicodeScalars.last,
              let right = next.unicodeScalars.first else { return false }
        return !isCJK(left) && !isCJK(right)
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0x4E00...0x9FFF, 0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}
