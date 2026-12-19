import Foundation

/// 按话题/句子导出语音的纯规划层：只做媒体区间校验、排序与合并，不依赖 AVFoundation/SwiftUI。
///
/// 关键约束：句子在音频里的位置只能用 `audioOffset`（媒体时间），
/// **禁止用 `wallTime - startedAt` 反推**——SonicGate 压缩静默后现实时间跨度与媒体时间并不相等。

/// 导出时用来核对来源的音频描述（由手机端 `AudioLibrary.Item` 构造）。
public struct AudioClipSource: Equatable {
    public let segmentID: String
    /// 音频文件的媒体总时长（秒）
    public let mediaDuration: Double
    /// 当前转写版本
    public let revision: Int
    public let sourceDigest: String?
    /// 文件是否可用（存在且可读）
    public let isAvailable: Bool
    /// 是否已被同 ID 新内容替换/正在删除
    public let isReplaced: Bool
    /// 转写记录是否带有来源摘要且与当前文件摘要一致（review R3-06）。
    /// 历史无摘要转写为 false：可阅读，但不得按旧转写区间裁剪。
    public let isTranscriptVerified: Bool

    public init(
        segmentID: String,
        mediaDuration: Double,
        revision: Int,
        sourceDigest: String? = nil,
        isAvailable: Bool = true,
        isReplaced: Bool = false,
        isTranscriptVerified: Bool = true
    ) {
        self.segmentID = segmentID
        self.mediaDuration = mediaDuration
        self.revision = revision
        self.sourceDigest = sourceDigest
        self.isAvailable = isAvailable
        self.isReplaced = isReplaced
        self.isTranscriptVerified = isTranscriptVerified
    }
}

public enum AudioClipIssue: Equatable {
    case missingSource(sentenceID: String, segmentID: String)
    case replacedSource(sentenceID: String, segmentID: String)
    case unverifiedTranscript(sentenceID: String, segmentID: String)
    case revisionMismatch(sentenceID: String, segmentID: String)
    case invalidRange(sentenceID: String)
    case outOfBounds(sentenceID: String, segmentID: String)

    public var sentenceID: String {
        switch self {
        case .missingSource(let id, _), .replacedSource(let id, _),
             .unverifiedTranscript(let id, _), .revisionMismatch(let id, _),
             .invalidRange(let id), .outOfBounds(let id, _):
            return id
        }
    }

    public var message: String {
        switch self {
        case .missingSource(_, let segmentID):
            return "「\(segmentID)」对应的录音不在手机上（已删除或尚未落地）"
        case .replacedSource(_, let segmentID):
            return "「\(segmentID)」的原件已被替换，不能按旧转写区间裁剪"
        case .unverifiedTranscript(_, let segmentID):
            return "「\(segmentID)」的历史转写缺少来源校验，不能按句子裁剪；请重新转写这段录音"
        case .revisionMismatch(_, let segmentID):
            return "「\(segmentID)」的转写版本已更新，请重新选择"
        case .invalidRange:
            return "这句原话缺少有效的媒体时间，不能裁剪"
        case .outOfBounds(_, let segmentID):
            return "「\(segmentID)」的裁剪区间超出了音频实际长度"
        }
    }
}

/// 一段连续媒体区间（半开区间 `[startSeconds, endSeconds)`），来自同一文件。
public struct AudioClipRange: Equatable, Hashable {
    public let segmentID: String
    public let startSeconds: Double
    public let endSeconds: Double
    /// 合并进这段区间的句子（保持原顺序）
    public let sentenceIDs: [String]
    public let revision: Int

    public var duration: Double { max(0, endSeconds - startSeconds) }

    public init(segmentID: String, startSeconds: Double, endSeconds: Double,
                sentenceIDs: [String], revision: Int) {
        self.segmentID = segmentID
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.sentenceIDs = sentenceIDs
        self.revision = revision
    }
}

public struct AudioClipPlan: Equatable {
    /// 按话题句子顺序排列的裁剪区间（相邻且同文件的已合并）
    public let ranges: [AudioClipRange]
    /// 校验发现的问题（严格模式下非空即不可导出）
    public let issues: [AudioClipIssue]
    /// 选中句子数
    public let requestedCount: Int
    /// 实际纳入导出的句子数
    public let includedCount: Int
    /// 是否以「仅导出可用片段」模式生成
    public let includesPartial: Bool

    public var estimatedDuration: Double {
        ranges.reduce(0) { $0 + $1.duration }
    }

    /// 严格模式：有任何问题就不可导出；部分模式：只要还有可用区间就能导出。
    public var isExportable: Bool {
        guard !ranges.isEmpty else { return false }
        return issues.isEmpty || includesPartial
    }

    public var missingSentenceIDs: [String] {
        issues.map(\.sentenceID)
    }
}

public enum AudioClipPlanner {

    /// 句子 ID 里的转写版本（`段ID#r<revision>#句序号`）；不符合格式时返回 nil。
    public static func revision(inSentenceID id: String) -> Int? {
        guard let range = id.range(of: "#r") else { return nil }
        let rest = id[range.upperBound...]
        guard let end = rest.firstIndex(of: "#") else { return nil }
        return Int(rest[..<end])
    }

    /// 生成裁剪计划。
    /// - Parameters:
    ///   - sentences: 话题句子（已按展示顺序）
    ///   - selectedSentenceIDs: 选中的句子 ID；nil 表示全选
    ///   - sources: 按 segmentID 索引的可用音频描述
    ///   - allowPartial: 用户明确选择「仅导出可用片段」时为 true
    public static func makePlan(
        sentences: [TranscriptSentence],
        selectedSentenceIDs: Set<String>? = nil,
        sources: [String: AudioClipSource],
        allowPartial: Bool = false
    ) -> AudioClipPlan {
        let ordered = selectedSentenceIDs == nil
            ? sentences
            : sentences.filter { selectedSentenceIDs?.contains($0.id) == true }
        guard !ordered.isEmpty else {
            return AudioClipPlan(ranges: [], issues: [], requestedCount: 0,
                                 includedCount: 0, includesPartial: allowPartial)
        }

        struct Candidate {
            let order: Int
            let sentenceID: String
            let segmentID: String
            let start: Double
            let end: Double
            let revision: Int
        }
        var valid: [Candidate] = []
        var issues: [AudioClipIssue] = []
        for (order, sentence) in ordered.enumerated() {
            let start = sentence.audioOffset
            let duration = sentence.audioDuration
            guard start.isFinite, duration.isFinite, duration > 0.01, start >= -0.001 else {
                issues.append(.invalidRange(sentenceID: sentence.id))
                continue
            }
            guard let source = sources[sentence.audioSegmentID] else {
                issues.append(.missingSource(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            guard source.isAvailable else {
                issues.append(.missingSource(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            guard !source.isReplaced else {
                issues.append(.replacedSource(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            // 历史无来源摘要的转写无法证明与当前音频同源，禁止按其区间裁剪（review R3-06）
            guard source.isTranscriptVerified else {
                issues.append(.unverifiedTranscript(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            if let expected = revision(inSentenceID: sentence.id), expected != source.revision {
                issues.append(.revisionMismatch(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            let end = start + duration
            guard source.mediaDuration.isFinite, source.mediaDuration > 0,
                  end <= source.mediaDuration + 0.05 else {
                issues.append(.outOfBounds(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            let clampedStart = max(0, start)
            let clampedEnd = min(end, source.mediaDuration)
            // 越界容差夹取后仍必须留下有效长度（review P1-08）
            guard clampedEnd - clampedStart > 0.01 else {
                issues.append(.outOfBounds(sentenceID: sentence.id, segmentID: sentence.audioSegmentID))
                continue
            }
            valid.append(Candidate(order: order, sentenceID: sentence.id,
                                   segmentID: sentence.audioSegmentID,
                                   start: clampedStart, end: clampedEnd,
                                   revision: source.revision))
        }

        if !issues.isEmpty && !allowPartial {
            return AudioClipPlan(ranges: [], issues: issues, requestedCount: ordered.count,
                                 includedCount: 0, includesPartial: false)
        }

        // 合并规则（review P1-08）：按文件分组，只合并真正重叠或相接（≤0.5ms 舍入）的区间；
        // 交错 / 乱序输入下的同一文件重叠区间不会重复导出，正间隙不会带入未选内容。
        // 跨文件顺序按每组最早出现的句子顺序排列。
        let overlapTolerance = 0.0005
        var grouped: [String: [Candidate]] = [:]
        for candidate in valid {
            grouped[candidate.segmentID, default: []].append(candidate)
        }
        var orderedRanges: [(range: AudioClipRange, firstOrder: Int)] = []
        for (segmentID, list) in grouped {
            let sorted = list.sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return lhs.order < rhs.order
            }
            var groupStart = sorted[0].start
            var groupEnd = sorted[0].end
            var group = [sorted[0]]
            func flush() {
                let sentenceIDs = group.sorted { $0.order < $1.order }.map(\.sentenceID)
                let first = group.map(\.order).min() ?? 0
                orderedRanges.append((
                    AudioClipRange(segmentID: segmentID, startSeconds: groupStart,
                                   endSeconds: groupEnd, sentenceIDs: sentenceIDs,
                                   revision: group[0].revision),
                    first
                ))
            }
            for candidate in sorted.dropFirst() {
                if candidate.start <= groupEnd + overlapTolerance {
                    groupEnd = max(groupEnd, candidate.end)
                    group.append(candidate)
                } else {
                    flush()
                    groupStart = candidate.start
                    groupEnd = candidate.end
                    group = [candidate]
                }
            }
            flush()
        }
        orderedRanges.sort { lhs, rhs in
            if lhs.firstOrder != rhs.firstOrder { return lhs.firstOrder < rhs.firstOrder }
            return lhs.range.startSeconds < rhs.range.startSeconds
        }
        let ranges = orderedRanges.map(\.range)

        return AudioClipPlan(
            ranges: ranges,
            issues: issues,
            requestedCount: ordered.count,
            includedCount: valid.count,
            includesPartial: allowPartial && !issues.isEmpty
        )
    }

    /// 默认文件名：`Athos_20261218_0932_片段.m4a`（不把话题标题等敏感内容写进文件名）。
    public static func defaultFileName(startedAt: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd_HHmm"
        return "Athos_\(formatter.string(from: startedAt))_片段.m4a"
    }
}

/// 分享面板日期范围（review F12）：按最终选中句子的最早开始与最晚结束时间计算，
/// 使用句尾现实时间（`endWallTime`，缺省退回句首+媒体时长），跨午夜单句也能识别。
public enum AudioClipDateRange {

    public static func bounds(_ sentences: [TranscriptSentence]) -> (start: Date, end: Date)? {
        guard !sentences.isEmpty else { return nil }
        let start = sentences.map(\.wallTime).min() ?? sentences[0].wallTime
        let end = sentences.map { max($0.endWallTime, $0.wallTime) }.max() ?? start
        return (start, max(start, end))
    }

    public static func crossesMidnight(_ sentences: [TranscriptSentence], calendar: Calendar) -> Bool {
        guard let bounds = bounds(sentences) else { return false }
        return !calendar.isDate(bounds.start, inSameDayAs: bounds.end)
    }
}
