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

    // MARK: - 原话条目（utterance）聚合参数（2026-12-20）
    //
    // 旧规则（mergeUnfinished + group）在真机上几乎不生效：7 段 600s 录音被切成 102 条
    // （中位 3.5s、60% <5s、仅 15% 有句末标点），下游 1 条 chunk 就是一条独立「原话」。
    // 原因：Whisper 会给短段补句号（mergeUnfinished 失效）；真实录音 92% 相邻段间隔 ≥2s
    // （中位 12s，多来自未识别的空洞而不是换气，group 的 2s 阈值把所有东西都切开了）。
    // `utterances(_:)` 用下面的参数重新定义「一条原话」= 一段可独立理解的连续话语。

    /// 相邻片段可合并的最大间隔（未识别空洞不算语意停顿）。
    public var joinGap: Double = 4.0
    /// 碎片吸收：过短/字少的片段距邻段不超过该值就并入，不单独成条。
    public var absorbGap: Double = 6.0
    /// 一条原话最长时长（秒）与最多字数、最多片段句数。
    public var maxUtteranceDuration: Double = 45.0
    public var maxUtteranceCharacters: Int = 140
    public var maxUtteranceSentences: Int = 6
    /// 视为碎片：短于该秒数或实字少于该数（会被吸收/丢弃，不单独成条）。
    public var fragmentDuration: Double = 1.5
    public var fragmentCharacters: Int = 5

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

    // MARK: - 原话条目（utterance）聚合

    /// 一次聚合的结果：除了成形的原话条目，还把「吸收了多少碎片 / 丢了几个孤立极短 / 拒识多少重复幻觉」
    /// 带回去——日志和评测要能看出聚段到底做了什么，而不是只剩结果数字。
    public struct UtteranceBuild: Equatable {
        public let utterances: [Sentence]
        public let absorbedFragments: Int
        public let droppedIsolatedFragments: Int
        public let rejectedHallucinations: Int
    }

    /// 把 ASR 片段整理成「一条原话」：
    ///   1. 去掉空文本与无实字片段，拒识重复幻觉（同一字连 ≥4 次或去重占比 ≤1/3）；
    ///   2. 碎片吸收：短于 1.5s 或实字 <5 的片段，6s 内能找到邻段就并入最近邻（前/后取更近者）；
    ///      找不到邻段的孤立碎片，只有 ≤2 个实字（「嗯」「哦」「二」「ah」）才丢弃，其余保留；
    ///   3. 合并成 utterance：间隔 ≤4s、总时长 ≤45s、字数 ≤140、片段数 ≤6 就接在同一条；
    ///      句末标点不再作为硬断点（ASR 的中文标点不可靠，短段常被补句号）。
    public func utterances(_ input: [Sentence]) -> UtteranceBuild {
        var rejected = 0
        var list: [Sentence] = []
        for sentence in Self.ordered(input) {
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, Self.lexicalCount(text) > 0 else { continue }
            if Self.isRepetitionHallucination(text) {
                rejected += 1
                continue
            }
            let start = sentence.start.isFinite ? max(0, sentence.start) : 0
            let duration = sentence.duration.isFinite && sentence.duration > 0 ? sentence.duration : 0.05
            list.append(Sentence(text: text, start: start, duration: duration))
        }

        var absorbed = 0
        var dropped = 0
        while true {
            var changed = false
            for index in list.indices {
                let current = list[index]
                guard isFragment(current) else { continue }
                let prevGap = index > 0 ? current.start - list[index - 1].end : .infinity
                let nextGap = index + 1 < list.count ? list[index + 1].start - current.end : .infinity
                let canPrev = prevGap <= absorbGap
                let canNext = nextGap <= absorbGap
                if canPrev || canNext {
                    if canPrev, !canNext || prevGap <= nextGap {
                        list[index - 1] = joined(list[index - 1], current)
                    } else {
                        list[index + 1] = joined(current, list[index + 1])
                    }
                    list.remove(at: index)
                    absorbed += 1
                    changed = true
                    break
                }
                if Self.lexicalCount(current.text) <= 2 {
                    list.remove(at: index)
                    dropped += 1
                    changed = true
                    break
                }
            }
            if !changed { break }
        }

        var result: [Sentence] = []
        var sentenceCounts: [Int] = []
        for sentence in list {
            if let last = result.last, let index = result.indices.last {
                let gap = sentence.start - last.end
                let span = max(last.end, sentence.end) - min(last.start, sentence.start)
                let characters = last.text.count + sentence.text.count
                if gap <= joinGap,
                   span <= maxUtteranceDuration,
                   characters <= maxUtteranceCharacters,
                   sentenceCounts[index] < maxUtteranceSentences {
                    result[index] = joined(last, sentence)
                    sentenceCounts[index] += 1
                    continue
                }
            }
            result.append(sentence)
            sentenceCounts.append(1)
        }
        // 拼接后复核重复幻觉：碎片各自看都正常（「哥哥」+「哥哥」+「嘿Siri」、
        // 「买买」+「买买那」+「课本的课都了」），接成一条原话后才出现 ≥4 连字，
        // 必须在成条后整条拒识，否则又会作为一条「原话」进入话题整理。
        let cleaned = result.filter { !Self.isRepetitionHallucination($0.text) }
        rejected += result.count - cleaned.count
        return UtteranceBuild(
            utterances: cleaned,
            absorbedFragments: absorbed,
            droppedIsolatedFragments: dropped,
            rejectedHallucinations: rejected
        )
    }

    /// 实字（字母/数字，含汉字）数量：标点、空格不计。
    public static func lexicalCount(_ text: String) -> Int {
        text.reduce(into: 0) { count, character in
            if character.isLetter || character.isNumber { count += 1 }
        }
    }

    /// 重复幻觉：同一字连续 ≥4 次，或去重后占比 ≤1/3（「好好好好好好」「哦哦哦哦」「谢谢谢谢」）。
    /// 真机噪声/音乐段里 Whisper 与 SpeechAnalyzer 都会输出这类重复串，它们不是有效原话。
    public static func isRepetitionHallucination(_ text: String) -> Bool {
        let compact = Array(text.filter { $0.isLetter || $0.isNumber })
        guard compact.count >= 4 else { return false }
        var maxRun = 1
        var run = 1
        for index in 1..<compact.count {
            if compact[index] == compact[index - 1] {
                run += 1
                if run > maxRun { maxRun = run }
            } else {
                run = 1
            }
        }
        if maxRun >= 4 { return true }
        // 去重占比只对汉字判断：英文只有 26 个字母，正常英文句子（50 字）的去重占比
        // 也常在 0.3 以下，按全字符算会把真英文整句误判成重复幻觉。
        let han = compact.filter { character in
            character.unicodeScalars.count == 1
                && (0x4E00...0x9FFF).contains(character.unicodeScalars.first!.value)
        }
        guard han.count >= 4 else { return false }
        return Double(Set(han).count) / Double(han.count) <= 0.34
    }

    private func isFragment(_ sentence: Sentence) -> Bool {
        sentence.duration < fragmentDuration || Self.lexicalCount(sentence.text) < fragmentCharacters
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
