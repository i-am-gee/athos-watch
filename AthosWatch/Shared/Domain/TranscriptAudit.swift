import Foundation

/// 转写完整性：把「识别出了文字」和「整段音频都识别过了」分开。
///
/// 之前的链路里，只要引擎返回了非空结果就算转写成功——10 分钟录音只出 1 句
/// 也会被标记为 `.transcribed`，手机与手表都不会再补。这里定义纯逻辑：
///   1. `TranscriptSpan` / `TranscriptSpans`：时间区间集合运算；
///   2. `SpeechActivity`：从归一化前的 PCM 估计疑似有人说话的区间；
///   3. `TranscriptAuditor`：拿「疑似语音区间」减去「实际识别出文字的区间」，
///      得到可疑缺口与完整度状态（尾部静默不算缺口）；
///   4. `TranscriptMerge`：合并多引擎/补转结果，按时间+文本去重，不丢旧稿。
///
/// 全部只依赖 Foundation，放在 Shared 里才能被 macOS 上的 `make promises` 断言覆盖。
public struct TranscriptSpan: Codable, Hashable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var duration: Double { max(0, end - start) }

    /// 过滤 NaN / 无穷 / 非正时长。
    public var isValid: Bool {
        start.isFinite && end.isFinite && end > start
    }
}

public enum TranscriptSpans {

    /// 排序、合并重叠或相邻（间隔 ≤ gap）的区间。
    public static func merged(_ spans: [TranscriptSpan], joiningGap gap: Double = 0) -> [TranscriptSpan] {
        let tolerance = max(0, gap)
        let valid = spans.filter(\.isValid).sorted {
            $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start
        }
        var result: [TranscriptSpan] = []
        for span in valid {
            if let last = result.last, span.start - last.end <= tolerance {
                result[result.count - 1] = TranscriptSpan(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// 裁剪到 [0, duration]：避免引擎返回越界时间戳把覆盖率算大。
    public static func clamped(_ spans: [TranscriptSpan], within duration: Double) -> [TranscriptSpan] {
        guard duration.isFinite, duration > 0 else { return [] }
        return merged(spans.compactMap { span in
            guard span.isValid else { return nil }
            let start = max(0, min(span.start, duration))
            let end = max(0, min(span.end, duration))
            return end > start ? TranscriptSpan(start: start, end: end) : nil
        })
    }

    public static func expanded(_ spans: [TranscriptSpan], by seconds: Double, within duration: Double) -> [TranscriptSpan] {
        let pad = max(0, seconds)
        return clamped(spans.map { TranscriptSpan(start: $0.start - pad, end: $0.end + pad) }, within: duration)
    }

    /// base - minus。两端都会先归一化，结果按时间升序且不相交。
    public static func subtract(_ base: [TranscriptSpan], minus: [TranscriptSpan]) -> [TranscriptSpan] {
        let cuts = merged(minus)
        var result: [TranscriptSpan] = []
        for span in merged(base) {
            var cursor = span.start
            for cut in cuts where cut.end > cursor && cut.start < span.end {
                if cut.start > cursor {
                    result.append(TranscriptSpan(start: cursor, end: min(cut.start, span.end)))
                }
                cursor = max(cursor, cut.end)
                if cursor >= span.end { break }
            }
            if cursor < span.end {
                result.append(TranscriptSpan(start: cursor, end: span.end))
            }
        }
        return result
    }

    public static func intersectionDuration(_ a: [TranscriptSpan], _ b: [TranscriptSpan]) -> Double {
        let left = merged(a)
        let right = merged(b)
        var i = 0
        var j = 0
        var total = 0.0
        while i < left.count, j < right.count {
            let start = max(left[i].start, right[j].start)
            let end = min(left[i].end, right[j].end)
            if end > start { total += end - start }
            if left[i].end < right[j].end { i += 1 } else { j += 1 }
        }
        return total
    }

    public static func totalDuration(_ spans: [TranscriptSpan]) -> Double {
        merged(spans).reduce(0) { $0 + $1.duration }
    }

    /// 单条识别结果的时间跨度超过上限时，只保留首尾各一半（中间无法证明被细粒度识别覆盖）。
    /// 只用于「一个 result 的区间靠字数比例分摊」这类粗粒度来源；逐词时间戳不需要它。
    public static func cappedEdges(_ spans: [TranscriptSpan], maxDuration: Double) -> [TranscriptSpan] {
        guard maxDuration.isFinite, maxDuration > 0 else { return spans }
        var output: [TranscriptSpan] = []
        for span in spans where span.isValid {
            if span.duration <= maxDuration {
                output.append(span)
            } else {
                let edge = maxDuration / 2
                output.append(TranscriptSpan(start: span.start, end: span.start + edge))
                output.append(TranscriptSpan(start: span.end - edge, end: span.end))
            }
        }
        return output
    }
}

/// 从 PCM 估计「疑似有人声」的区间。
///
/// 只用来回答「这里到底有没有漏转」，不参与承诺判断。判据是 20 ms 块 RMS：
/// 噪声底取 P10，门限 = max(-62 dBFS, 噪声底 + 8 dB)；再加一道「不能高于 P95-6dB」
/// 的封顶，避免整段连续讲话时 P10 被抬高到把所有块都判成静默。
public enum SpeechActivity {

    public struct Config {
        public var blockSeconds: Double = 0.02
        public var thresholdDB: Double = 8
        public var absoluteGateDB: Double = -62
        /// 最短活动段 0.30s（原 0.10s）：0.1s 级能量抖动在真机噪声里被算成独立语音段，
        /// 600s 录音被切成 82~171 段（平均 2.5~4.3s），审计缺口/补转窗与后续断句随之碎片化。
        public var minSpeechSeconds: Double = 0.30
        /// 活动段合并间隔 0.70s（原 0.30s）：自然换气/音节间停顿不应拆段；同一句内的短降噪不断开。
        public var mergeGapSeconds: Double = 0.70
        public var paddingSeconds: Double = 0.20

        public init() {}
    }

    public static func spans(samples: [Float], sampleRate: Double, config: Config = Config()) -> [TranscriptSpan] {
        guard sampleRate.isFinite, sampleRate > 0, samples.count >= 2 else { return [] }
        let totalSeconds = Double(samples.count) / sampleRate
        let block = max(1, Int(sampleRate * config.blockSeconds))
        let count = samples.count / block
        guard count > 0 else { return [] }

        var levels = [Double](repeating: -160, count: count)
        samples.withUnsafeBufferPointer { pointer in
            for index in 0..<count {
                let base = index * block
                var sum = 0.0
                for offset in 0..<block {
                    let value = Double(pointer[base + offset])
                    sum += value * value
                }
                let rms = (sum / Double(block)).squareRoot()
                levels[index] = 20 * log10(max(rms, 1e-7))
            }
        }

        let sorted = levels.sorted()
        func percentile(_ p: Double) -> Double {
            let position = Int((Double(sorted.count - 1) * p).rounded())
            return sorted[min(sorted.count - 1, max(0, position))]
        }
        let floorDB = percentile(0.10)
        let peakDB = percentile(0.95)
        let gate = max(config.absoluteGateDB, min(floorDB + config.thresholdDB, peakDB - 6))

        var raw: [TranscriptSpan] = []
        var runStart: Int?
        for index in 0..<count {
            let active = levels[index] > gate
            if active, runStart == nil { runStart = index }
            if !active, let start = runStart {
                raw.append(TranscriptSpan(
                    start: Double(start * block) / sampleRate,
                    end: Double(index * block) / sampleRate
                ))
                runStart = nil
            }
        }
        if let start = runStart {
            raw.append(TranscriptSpan(
                start: Double(start * block) / sampleRate,
                end: Double(count * block) / sampleRate
            ))
        }

        let merged = TranscriptSpans
            .merged(raw, joiningGap: config.mergeGapSeconds)
            .filter { $0.duration >= config.minSpeechSeconds }
        let padded = merged.map {
            TranscriptSpan(
                start: max(0, $0.start - config.paddingSeconds),
                end: min(totalSeconds, $0.end + config.paddingSeconds)
            )
        }
        return TranscriptSpans.merged(padded, joiningGap: 0.05)
    }
}

public struct TranscriptGap: Codable, Hashable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public var duration: Double { max(0, end - start) }
}

public enum TranscriptCompleteness: String, Codable {
    case complete
    case partial
    case silent
    case unverified
}

public struct TranscriptAudit: Equatable {
    public let completeness: TranscriptCompleteness
    /// 疑似有人声、但附近没有任何识别文字的区间（已合并、过滤掉很短的气口）。
    public let gaps: [TranscriptGap]
    public let speechSeconds: Double
    public let recognizedSpeechSeconds: Double

    public var isComplete: Bool { completeness == .complete || completeness == .silent }
    public var gapSeconds: Double { gaps.reduce(0) { $0 + $1.duration } }

    public var speechCoverage: Double {
        // 没有可核对的语音活动时，覆盖率是「未知」而不是 100%
        guard speechSeconds > 0 else { return 0 }
        return min(1, max(0, recognizedSpeechSeconds / speechSeconds))
    }

    public init(
        completeness: TranscriptCompleteness,
        gaps: [TranscriptGap],
        speechSeconds: Double,
        recognizedSpeechSeconds: Double
    ) {
        self.completeness = completeness
        self.gaps = gaps
        self.speechSeconds = speechSeconds
        self.recognizedSpeechSeconds = recognizedSpeechSeconds
    }
}

public enum TranscriptAuditor {

    public struct Config {
        /// 识别区间前后各放宽多少秒（识别结果的句首句尾通常比真实发声短一点）。
        public var toleranceSeconds: Double = 0.35
        /// 短于此的缺口不当成缺失（换气、咳嗽不会被判成漏转）。
        public var minGapSeconds: Double = 0.60
        /// 相邻缺口间隔小于此值时合并成一段，补转时一次覆盖。
        public var mergeGapSeconds: Double = 0.50

        public init() {}
    }

    /// `hasRecognizedText`: 转写是否真的产出了非空文字。nil 时按 `recognized` 非空推断。
    /// 有文字但没有任何有效时间区间时不能判「静默」（R06）；反过来空文字即使带着
    /// 时间区间也不能当作已识别覆盖。
    public static func audit(
        audioDuration: Double,
        activity: [TranscriptSpan],
        recognized: [TranscriptSpan],
        failedRanges: [TranscriptSpan] = [],
        hasRecognizedText: Bool? = nil,
        config: Config = Config()
    ) -> TranscriptAudit {
        guard audioDuration.isFinite, audioDuration > 0 else {
            return TranscriptAudit(completeness: .unverified, gaps: [], speechSeconds: 0, recognizedSpeechSeconds: 0)
        }
        let active = TranscriptSpans.clamped(activity, within: audioDuration)
        let recognizedRaw = TranscriptSpans.clamped(recognized, within: audioDuration)
        let hasText = hasRecognizedText ?? !recognizedRaw.isEmpty
        // 只有带有效文字的识别区间才能证明覆盖；空文字的时间区间不算数（R06）。
        let usableRecognized = hasText ? recognizedRaw : []
        let recognizedExpanded = TranscriptSpans.expanded(usableRecognized, by: config.toleranceSeconds, within: audioDuration)

        // 识别失败的窗口：即使 RMS 没检出活动，也不能当成「确定静默」。
        // 已经识别出文字的区间抵消掉；剩下的算强制缺口。
        let failed = TranscriptSpans.clamped(failedRanges, within: audioDuration)
        let forcedOpen = TranscriptSpans.subtract(failed, minus: recognizedExpanded)
        let forcedMerged = TranscriptSpans.merged(forcedOpen, joiningGap: config.mergeGapSeconds)
            .filter { $0.duration >= config.minGapSeconds }
            .map { TranscriptGap(start: $0.start, end: $0.end) }

        if active.isEmpty {
            if !hasText {
                if !forcedMerged.isEmpty {
                    return TranscriptAudit(
                        completeness: .partial,
                        gaps: forcedMerged,
                        speechSeconds: 0,
                        recognizedSpeechSeconds: 0
                    )
                }
                return TranscriptAudit(completeness: .silent, gaps: [], speechSeconds: 0, recognizedSpeechSeconds: 0)
            }
            // 活动检测没找到任何人声，识别器却出了文字：无法用活动区间核对完整度。
            // 有文字但没有有效时间区间时同样不能判静默（R06）：走这条「未核对」。
            // 若有明确的失败窗口（强制缺口），那部分内容确定可疑 → 直接判部分并带上缺口；
            // 否则判「未核对」，不能宣称完整（也不能说 100% 覆盖）。
            return TranscriptAudit(
                completeness: forcedMerged.isEmpty ? .unverified : .partial,
                gaps: forcedMerged,
                speechSeconds: 0,
                recognizedSpeechSeconds: 0
            )
        }

        let speechSeconds = TranscriptSpans.totalDuration(active)
        let recognizedSpeechSeconds = min(
            speechSeconds,
            TranscriptSpans.intersectionDuration(active, recognizedExpanded)
        )
        // 有文字却没有任何有效识别区间：不能因为活动时长小于 minGapSeconds 就把
        // 整段判完整（F04）。覆盖率证据为零时直接判部分，并把活动区间作为缺口。
        if hasText, usableRecognized.isEmpty {
            let gapSources = active + forcedMerged.map { TranscriptSpan(start: $0.start, end: $0.end) }
            let gaps = TranscriptSpans.merged(gapSources, joiningGap: config.mergeGapSeconds)
                .map { TranscriptGap(start: $0.start, end: $0.end) }
            return TranscriptAudit(
                completeness: .partial,
                gaps: gaps,
                speechSeconds: speechSeconds,
                recognizedSpeechSeconds: 0
            )
        }
        let rawGaps = TranscriptSpans.subtract(active, minus: recognizedExpanded)
        let mergedGaps = TranscriptSpans.merged(rawGaps, joiningGap: config.mergeGapSeconds)
        let gapSpans = mergedGaps + TranscriptSpans.merged(forcedMerged.map { TranscriptSpan(start: $0.start, end: $0.end) })
        let notable = TranscriptSpans.merged(gapSpans, joiningGap: config.mergeGapSeconds)
            .filter { $0.duration >= config.minGapSeconds }
            .map { TranscriptGap(start: $0.start, end: $0.end) }

        return TranscriptAudit(
            completeness: notable.isEmpty ? .complete : .partial,
            gaps: notable,
            speechSeconds: speechSeconds,
            recognizedSpeechSeconds: recognizedSpeechSeconds
        )
    }
}

/// 识别结果质量（R09）：完整覆盖与文字可靠性分开判断。
/// 时间不可靠、低置信度、乱序/越界词都会强制进入候选比较或 Apple 补核。
public struct RecognitionQuality: Codable, Equatable {
    /// 词级时间可用于覆盖证明（非空且无无效/乱序词）
    public let hasReliableWordTiming: Bool
    public let invalidWordCount: Int
    public let outOfOrderWordCount: Int
    public let lowConfidenceRatio: Double
    /// 不能直接当作最终可靠结果：需要保留候选并比较/尝试二次识别
    public let requiresSecondaryRecognition: Bool

    public init(
        hasReliableWordTiming: Bool,
        invalidWordCount: Int,
        outOfOrderWordCount: Int,
        lowConfidenceRatio: Double,
        requiresSecondaryRecognition: Bool
    ) {
        self.hasReliableWordTiming = hasReliableWordTiming
        self.invalidWordCount = invalidWordCount
        self.outOfOrderWordCount = outOfOrderWordCount
        self.lowConfidenceRatio = lowConfidenceRatio
        self.requiresSecondaryRecognition = requiresSecondaryRecognition
    }
}

/// WhisperKit 词级时间过滤（R09 口径细化）：按出现顺序校验并累积审计区间。
///
/// 三类异常的处理：
/// - **无效词**（非有限、起点为负、`end < start`、超出音频上界）：剔除，不计覆盖，计入 invalid；
/// - **零时长词**（`end == start`）：WhisperKit 在 `updateSegmentsWithWordTimings` 里按 0.01 秒
///   四舍五入，极短单字/标点的对齐峰值会得到 start == end（真机 10 分钟会议 13/2068 个）。
///   这类词剔除、不证明覆盖，但单独计数：占非空词 ≤ `maxZeroDurationRatio`（5%）时视为偶发
///   对齐取整噪声，不判整体时间损坏（否则 1 个零时长字就会让整个长录音回退 Apple）；
///   超过阈值说明词时间大面积退化，全部计入 invalid；
/// - **乱序词**（`start < 上一有效词 end - 0.001`）：若只是与前词重叠 ≤ `maxBoundaryOverlapTrim`
///   （0.2 秒）且结束晚于前词（WhisperKit segment 边界时间戳取整造成的首词轻微回叠，真机见
///   0.02s / 0.08s），裁掉重叠开头 `start = 上一有效词 end` 后计入覆盖——裁出的区间仍是原词
///   区间的子集，不扩大覆盖；重叠超过 0.2s 或整词落在前词之内才按乱序剔除（不计覆盖，也不作为
///   后续顺序基准，计入 outOfOrder）。
///
/// 低置信度（probability < 0.35）按进入覆盖的有效词统计（含边界裁剪词）；
/// `invalid` 在 `summary()` 中汇总阈值判定后的结果。
public struct WordTimingFilter {

    public static let maxZeroDurationRatio = 0.05
    public static let maxBoundaryOverlapTrim = 0.2
    public static let orderTolerance = 0.001

    public enum Rejection: Equatable {
        case invalid(String)
        case zeroDuration
        case outOfOrder
        /// 与前词重叠 ≤ 0.2s 的段边界首词：已裁掉重叠开头并计入覆盖，关联值为裁掉的秒数
        case boundaryOverlapTrimmed(Double)
    }

    public struct Summary: Equatable {
        public let spans: [TranscriptSpan]
        public let invalid: Int
        public let outOfOrder: Int
        public let zeroDuration: Int
        public let trimmedOverlaps: Int
        public let lowConfidence: Int
        public let consideredWords: Int
        /// 零时长词占比是否在容忍阈值内（无零时长词时为 true）
        public let zeroDurationTolerated: Bool
    }

    public private(set) var spans: [TranscriptSpan] = []
    public private(set) var structuralInvalid = 0
    public private(set) var outOfOrder = 0
    public private(set) var zeroDuration = 0
    public private(set) var trimmedOverlaps = 0
    public private(set) var lowConfidence = 0
    public private(set) var consideredWords = 0

    public init() {}

    /// 按出现顺序喂入一个词的时间；返回 `nil` 表示有效并已进入 `spans`。
    public mutating func append(
        token rawToken: String,
        start: Double,
        end: Double,
        probability: Double,
        upperBound: Double
    ) -> Rejection? {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        consideredWords += 1
        guard start.isFinite, end.isFinite, probability.isFinite else {
            structuralInvalid += 1
            return .invalid("非有限")
        }
        guard start >= 0 else {
            structuralInvalid += 1
            return .invalid("start<0")
        }
        guard end >= start else {
            structuralInvalid += 1
            return .invalid("end<start")
        }
        guard end <= upperBound else {
            structuralInvalid += 1
            return .invalid(String(format: "end>%.2f", upperBound))
        }
        if end == start {
            zeroDuration += 1
            return .zeroDuration
        }
        let lastEnd = spans.last?.end ?? -Double.infinity
        if start < lastEnd - Self.orderTolerance {
            let overlap = lastEnd - start
            if overlap <= Self.maxBoundaryOverlapTrim, end > lastEnd {
                trimmedOverlaps += 1
                if probability < 0.35 { lowConfidence += 1 }
                spans.append(TranscriptSpan(start: lastEnd, end: end))
                return .boundaryOverlapTrimmed(overlap)
            }
            outOfOrder += 1
            return .outOfOrder
        }
        if probability < 0.35 { lowConfidence += 1 }
        spans.append(TranscriptSpan(start: start, end: end))
        return nil
    }

    public func summary() -> Summary {
        let tolerated: Bool
        if zeroDuration == 0 {
            tolerated = true
        } else {
            tolerated = Double(zeroDuration) <= Double(consideredWords) * Self.maxZeroDurationRatio
        }
        let effectiveInvalid = structuralInvalid + (tolerated ? 0 : zeroDuration)
        return Summary(
            spans: spans,
            invalid: effectiveInvalid,
            outOfOrder: outOfOrder,
            zeroDuration: zeroDuration,
            trimmedOverlaps: trimmedOverlaps,
            lowConfidence: lowConfidence,
            consideredWords: consideredWords,
            zeroDurationTolerated: tolerated
        )
    }
}

/// 文件内容指纹（FNV-1a 64 位）。用于同名/同大小的文件替换判定与删除回执核对（R11/F03）。
public enum TranscriptFingerprint {
    public static func data(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    public static func file(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return self.data(data)
    }
}

/// 合并主识别与补转结果。
///
/// 规则刻意保守：只在「时间明显重叠 + 文本相同或互相包含」时去重；
/// 不同时间说同一句（真实重复）必须保留。宁可留一条待核对，也不悄悄删内容。
public enum TranscriptMerge {

    /// 去空白与无语义标点，但保留会改变语义的 `.-+%`：`1.5万` 与 `15万`、
    /// `-5度` 与 `5度`、`10%` 与 `10` 不能得到同一个规范化结果（F06）。
    public static func normalized(_ text: String) -> String {
        let meaningful = CharacterSet(charactersIn: ".-+%")
        let dropped = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
            .subtracting(meaningful)
        return String(text.unicodeScalars.filter { !dropped.contains($0) }).lowercased()
    }

    public static func merge(
        primary: [ParagraphGrouper.Sentence],
        supplement: [ParagraphGrouper.Sentence],
        overlapRatio: Double = 0.5
    ) -> [ParagraphGrouper.Sentence] {
        let ordered = (primary + supplement).enumerated().compactMap { index, sentence -> (Int, ParagraphGrouper.Sentence)? in
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let start = sentence.start.isFinite ? max(0, sentence.start) : 0
            // 合法时长保持原值（最短 0.05s 由审计统一处理）；不把 0.05s 合法句抬到 0.2s
            let duration = sentence.duration.isFinite && sentence.duration > 0
                ? sentence.duration : 0.05
            return (index, ParagraphGrouper.Sentence(text: text, start: start, duration: duration))
        }
        .sorted { $0.1.start == $1.1.start ? $0.0 < $1.0 : $0.1.start < $1.1.start }
        .map(\.1)

        var kept: [ParagraphGrouper.Sentence] = []
        for sentence in ordered {
            if let index = kept.firstIndex(where: { existing in
                let overlap = max(0, min(existing.end, sentence.end) - max(existing.start, sentence.start))
                let shorter = min(existing.duration, sentence.duration)
                guard shorter > 0, overlap / shorter >= overlapRatio else { return false }
                let a = normalized(existing.text)
                let b = normalized(sentence.text)
                guard !a.isEmpty, !b.isEmpty else { return false }
                // 只有时间明显重叠且规范化文本完全相同的句子才去重。文本不同
                // （哪怕互相包含、长度接近）一律两条都保留：无法证明哪一句更完整，
                // 「暂时不参加会议」→「不参加会议」也可能反而是更新、更准确的修订（R03）。
                return a == b
            }) {
                // 相同文本重叠：保留区间并集与较长原样文本即可。
                let existing = kept[index]
                let chosen = sentence.text.count > existing.text.count ? sentence.text : existing.text
                let start = min(existing.start, sentence.start)
                let end = max(existing.end, sentence.end)
                kept[index] = ParagraphGrouper.Sentence(
                    text: chosen,
                    start: start,
                    duration: max(0.05, end - start)
                )
            } else {
                kept.append(sentence)
            }
        }
        return kept.sorted { $0.start < $1.start }
    }
}
