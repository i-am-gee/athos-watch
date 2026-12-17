import Foundation

/// 录音文件内的「媒体时间 ↔ 现实时间」映射区间。
///
/// 手表在静默时**暂停写盘**，所以音频文件的媒体时间与墙上时间不是简单相加：
/// 10:02 静默到 10:07，10:08 说的话在音频里可能是第 3 分钟。写盘过程把每次
/// 实际采集区间记成一个 span，手机端用它在两个时间轴之间换算。
///
/// 旧录音没有 span 时由上层退回 `startedAt + offset`（明确是估算，不冒充精确）。
public struct MediaTimeSpan: Codable, Equatable, Hashable {
    /// 音频文件内的起点（秒）
    public let mediaStart: Double
    /// 音频文件内的终点（秒）
    public let mediaEnd: Double
    /// 该区间起点对应的现实时间
    public let wallStart: Date

    public init(mediaStart: Double, mediaEnd: Double, wallStart: Date) {
        self.mediaStart = mediaStart
        self.mediaEnd = mediaEnd
        self.wallStart = wallStart
    }

    public var duration: Double { max(0, mediaEnd - mediaStart) }

    public var wallEnd: Date { wallStart.addingTimeInterval(duration) }

    public var isValid: Bool {
        mediaStart.isFinite && mediaEnd.isFinite && mediaStart >= 0
            && mediaEnd > mediaStart && wallStart.timeIntervalSince1970.isFinite
    }
}

/// 一段录音的时间轴。span 覆盖实际写入的音频区间；跨度之外/之间的空白不伪造时间。
public struct ConversationTimeline: Codable, Equatable, Hashable {
    public let spans: [MediaTimeSpan]

    public init(spans: [MediaTimeSpan]) {
        let ordered = spans
            .filter(\.isValid)
            .sorted { $0.mediaStart < $1.mediaStart }
        // 重叠区间会让同一媒体时间对应两个现实时间，直接过滤掉与前一区间重叠的项；
        // 同时校验墙上时间单调性：后一段现实时间不能倒退到前一段结束之前（R06）。
        var accepted: [MediaTimeSpan] = []
        for span in ordered {
            if let last = accepted.last {
                if span.mediaStart < last.mediaEnd - 0.001 { continue }
                if span.wallStart < last.wallEnd.addingTimeInterval(-0.001) {
                    LinkLog.write("时间轴：丢弃墙上时间倒退的 span（媒体 \(span.mediaStart)–\(span.mediaEnd)）")
                    continue
                }
            }
            accepted.append(span)
        }
        self.spans = accepted
    }

    public var isEmpty: Bool { spans.isEmpty }

    /// 媒体时间 → 现实时间。落不到任何 span 时返回 nil（调用方决定是否用估算）。
    ///
    /// 边界规则（R06）：中间边界归属**后一个** span 的起点——静默恢复后的第一句话
    /// 起点恰好等于上一段的 mediaEnd 时，必须映射到恢复后的墙上时间，而不是上一段末尾。
    /// 不能使用 0.001 秒的宽容区把边界前的偏移误判到下一段（否则边界前 1ms 会跳到静默之后）。
    /// 整条时间轴的最后一个终点仍归属最后一段的 wallEnd。
    public func wallTime(forMediaOffset offset: Double) -> Date? {
        guard offset.isFinite else { return nil }
        let eps = 0.001
        for span in spans where offset >= span.mediaStart && offset < span.mediaEnd {
            return span.wallStart.addingTimeInterval(offset - span.mediaStart)
        }
        if let last = spans.last, abs(offset - last.mediaEnd) <= eps {
            return last.wallEnd
        }
        return nil
    }

    /// 句子**结尾**的独立映射（R06）：不能简单用句首 + 媒体时长，否则跨静默句尾误差可达数分钟。
    ///
    /// - 句尾恰在某个 span 终点（静默开始边界）→ 归该 span 的 wallEnd；
    /// - 句尾落在 span 内 → 按该 span 线性映射；
    /// - 句尾落在静默空洞 → 取它之前最后一个已结束 span 的 wallEnd（不跑进静默之后的未来）；
    /// - 找不到任何已结束区间返回 nil，由调用方退回估算并标记 `isEstimated`。
    public func wallEndTime(forMediaOffset start: Double, duration: Double) -> Date? {
        guard start.isFinite, duration.isFinite, duration >= 0 else { return nil }
        let end = start + duration
        guard end.isFinite else { return nil }
        let eps = 0.001
        // 句尾超出整条时间轴覆盖范围（超过最后一段终点且不贴近）：无法证明归属，交给调用方估算（R06 收尾）。
        if let last = spans.last, end > last.mediaEnd + eps { return nil }
        for span in spans where abs(end - span.mediaEnd) <= eps {
            return span.wallEnd
        }
        if let exact = wallTime(forMediaOffset: end) {
            return exact
        }
        // 仅当句尾确实落在两个已映射 span 之间的静默空洞里，才归属前一段终点；
        // 早于第一段起点或处于不完整映射范围一律返回 nil（估算）。
        guard let first = spans.first, end >= first.mediaStart,
              let previous = spans.last(where: { $0.mediaEnd <= end + eps }),
              let next = spans.first(where: { $0.mediaStart >= end - eps }),
              next.mediaStart >= previous.mediaEnd - eps,
              end <= next.mediaStart + eps else { return nil }
        return previous.wallEnd
    }

    /// 现实时间 → 媒体时间。用于按墙上时间回听。
    public func mediaOffset(forWallTime wall: Date) -> Double? {
        for span in spans {
            if wall >= span.wallStart.addingTimeInterval(-0.001),
               wall <= span.wallEnd.addingTimeInterval(0.001) {
                let clamped = min(max(wall, span.wallStart), span.wallEnd)
                return span.mediaStart + clamped.timeIntervalSince(span.wallStart)
            }
        }
        return nil
    }

    /// 当前时间轴是否覆盖整段媒体时长（没有未映射的空白）。
    public func covers(mediaDuration: Double) -> Bool {
        guard mediaDuration > 0 else { return spans.isEmpty }
        let epsilon = 0.05
        var cursor = 0.0
        for span in spans {
            if span.mediaStart > cursor + epsilon { return false }
            cursor = max(cursor, span.mediaEnd)
        }
        return cursor >= mediaDuration - epsilon
    }
}

/// 一次连续录音会话。手表每 600 秒墙上时间切一片，但同一会话的切片在手机端
/// 属于同一个 `sessionID`、按 `sequence` 排好序，用户看到的是一条完整时间线。
struct AssembledSession: Equatable {
    let key: String
    let sessionID: UUID?
    let segments: [SegmentDescriptor]

    init(key: String, sessionID: UUID?, segments: [SegmentDescriptor]) {
        self.key = key
        self.sessionID = sessionID
        self.segments = segments
    }

    var startedAt: Date? {
        segments.map(\.startedAt).min()
    }

    var endedAt: Date? {
        segments.map { descriptor -> Date in
            if let wallEndedAt = descriptor.wallEndedAt { return wallEndedAt }
            return (Self.resolvedTimeline(of: descriptor)?.spans.last?.wallEnd)
                ?? descriptor.startedAt.addingTimeInterval(max(0, descriptor.duration))
        }.max()
    }

    /// 该会话的总媒体时长（只算实际写入的音频）。
    var mediaDuration: Double {
        segments.reduce(0) { $0 + max(0, $1.duration) }
    }

    var isLegacy: Bool { sessionID == nil }

    static func resolvedTimeline(of descriptor: SegmentDescriptor) -> ConversationTimeline? {
        guard let spans = descriptor.timelineSpans, !spans.isEmpty else { return nil }
        let timeline = ConversationTimeline(spans: spans)
        return timeline.isEmpty ? nil : timeline
    }

    /// 某片某偏移对应的现实时间。精确 span 优先；缺失时退回 `startedAt + offset`
    /// 并只能用于展示（调用方的 `isEstimated` 区分）。
    static func wallTime(for descriptor: SegmentDescriptor, mediaOffset: Double) -> (date: Date, isEstimated: Bool) {
        if let exact = resolvedTimeline(of: descriptor)?.wallTime(forMediaOffset: mediaOffset) {
            return (exact, false)
        }
        return (descriptor.startedAt.addingTimeInterval(max(0, mediaOffset)), true)
    }

    /// 句子结尾映射（R06）：句首/句尾分别映射，返回独立 `endWallTime` 与是否估算。
    static func wallEndTime(
        for descriptor: SegmentDescriptor,
        mediaOffset: Double,
        duration: Double
    ) -> (date: Date, isEstimated: Bool) {
        if let exact = resolvedTimeline(of: descriptor)?.wallEndTime(forMediaOffset: mediaOffset, duration: duration) {
            return (exact, false)
        }
        let start = wallTime(for: descriptor, mediaOffset: mediaOffset).date
        return (start.addingTimeInterval(max(0, duration)), true)
    }

    /// 某个音频段内偏移的现实时间（找不到该片返回 nil）。
    func wallTime(segmentID: String, mediaOffset: Double) -> Date? {
        guard let descriptor = segments.first(where: { $0.id == segmentID }) else { return nil }
        return Self.wallTime(for: descriptor, mediaOffset: mediaOffset).date
    }

    func wallEndTime(segmentID: String, mediaOffset: Double, duration: Double) -> Date? {
        guard let descriptor = segments.first(where: { $0.id == segmentID }) else { return nil }
        return Self.wallEndTime(for: descriptor, mediaOffset: mediaOffset, duration: duration).date
    }
}

/// 会话片序完整性（R07）：缺片、重复、负序号、缺会话号里的片序、跨度过大/溢出都要报告，
/// 不能只检查最小到最大的空洞。
struct SessionIntegrity: Equatable {
    var missing: [Int] = []
    var duplicates: [Int] = []
    var hasInvalidOrder = false
    var isLegacy = false

    var hasIssue: Bool {
        isLegacy || hasInvalidOrder || !missing.isEmpty || !duplicates.isEmpty
    }

    var status: TopicSessionStatus {
        TopicSessionStatus(
            sessionID: isLegacy ? "legacy" : "session",
            missingSequences: missing,
            duplicateSequences: duplicates,
            hasInvalidSequence: hasInvalidOrder,
            isLegacy: isLegacy
        )
    }
}

/// 把散落的切片按会话拼回一条时间线。
///
/// - 新协议带 `sessionID + sequence`：同会话按片序排序，缺片保留占位（不强行合并语义）。
/// - 旧协议没有 `sessionID`：每片独立成会话（`legacy-<文件ID>`），不猜测是否同一场。
enum ConversationSessionAssembler {

    static func assemble(_ descriptors: [SegmentDescriptor]) -> [AssembledSession] {
        var groups: [String: [SegmentDescriptor]] = [:]
        var sessionIDs: [String: UUID] = [:]

        for descriptor in descriptors {
            if let sid = descriptor.sessionID {
                let key = "session-\(sid.uuidString.lowercased())"
                groups[key, default: []].append(descriptor)
                sessionIDs[key] = sid
            } else {
                let key = "legacy-\(descriptor.id)"
                groups[key, default: []].append(descriptor)
            }
        }

        return groups.map { key, list -> AssembledSession in
            let sorted = list.sorted { lhs, rhs in
                let ls = lhs.sequence ?? Int.max
                let rs = rhs.sequence ?? Int.max
                if ls != rs { return ls < rs }
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
                return lhs.id < rhs.id
            }
            return AssembledSession(key: key, sessionID: sessionIDs[key], segments: sorted)
        }
        .sorted { lhs, rhs in
            let ld = lhs.startedAt ?? .distantFuture
            let rd = rhs.startedAt ?? .distantFuture
            if ld != rd { return ld < rd }
            return lhs.key < rhs.key
        }
    }

    /// 会话片序完整性：缺片、重复、负序号、缺 sequence、跨度异常/溢出。
    /// 旧协议不参与判断，但会标记为 legacy（协议不保证能拼出同一场对话）。
    static func integrity(of session: AssembledSession) -> SessionIntegrity {
        guard session.sessionID != nil else {
            return SessionIntegrity(isLegacy: true)
        }
        var counts: [Int: Int] = [:]
        var invalid = false
        for segment in session.segments {
            guard let seq = segment.sequence else {
                invalid = true
                continue
            }
            if seq < 0 {
                invalid = true
                continue
            }
            counts[seq, default: 0] += 1
        }
        let duplicates = counts.filter { $0.value > 1 }.keys.sorted()
        let values = counts.keys.sorted()
        guard let first = values.first, let last = values.last else {
            return SessionIntegrity(duplicates: duplicates, hasInvalidOrder: invalid || !session.segments.isEmpty)
        }
        var missing: [Int] = []
        if first > 0 {
            if first > 10_000 {
                invalid = true
            } else {
                missing.append(contentsOf: 0..<first)
            }
        }
        let (span, overflow) = last.subtractingReportingOverflow(first)
        if overflow || span > 10_000 {
            invalid = true
        } else if span > 0 {
            let set = Set(values)
            for n in first...last where !set.contains(n) {
                missing.append(n)
            }
        }
        return SessionIntegrity(
            missing: missing.sorted(),
            duplicates: duplicates,
            hasInvalidOrder: invalid
        )
    }

    /// 会话内片序是否有可见空洞（如 0,1,3 → 缺 2；首片不是 0 也会列出缺失首片）。
    /// 旧协议不参与判断。
    static func missingSequences(in session: AssembledSession) -> [Int] {
        integrity(of: session).missing
    }
}

extension AssembledSession {
    /// 转换给话题整理/界面使用的会话完整性状态。
    func topicSessionStatus() -> TopicSessionStatus {
        let detail = ConversationSessionAssembler.integrity(of: self)
        return TopicSessionStatus(
            sessionID: sessionID?.uuidString.lowercased() ?? key,
            missingSequences: detail.missing,
            duplicateSequences: detail.duplicates,
            hasInvalidSequence: detail.hasInvalidOrder,
            isLegacy: detail.isLegacy
        )
    }
}
