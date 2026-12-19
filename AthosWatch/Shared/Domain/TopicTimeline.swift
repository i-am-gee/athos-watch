import Foundation

/// 首页/话题页直接渲染的一条话题卡片数据。
public struct TopicDisplayItem: Equatable, Identifiable {
    public let id: String
    public let order: Int
    public let title: String
    public let summary: String
    public let startAt: Date
    public let endAt: Date
    public let sentences: [TranscriptSentence]
    public let actionItems: [TopicActionItem]
    public let speakers: [String]

    public init(
        id: String,
        order: Int,
        title: String,
        summary: String,
        startAt: Date,
        endAt: Date,
        sentences: [TranscriptSentence],
        actionItems: [TopicActionItem],
        speakers: [String]
    ) {
        self.id = id
        self.order = order
        self.title = title
        self.summary = summary
        self.startAt = startAt
        self.endAt = endAt
        self.sentences = sentences
        self.actionItems = actionItems
        self.speakers = speakers
    }

    public var duration: TimeInterval { max(0, endAt.timeIntervalSince(startAt)) }

    /// 有待办项才显示单独的待办区（用户要求：有待办项的才单独罗列出来）。
    public var showsActionSection: Bool { !actionItems.isEmpty }

    public func sentence(id: String) -> TranscriptSentence? {
        sentences.first { $0.id == id }
    }
}

/// 某一天的话题时间线快照。
public struct TopicDaySnapshot: Equatable {
    public let day: Date
    public let topics: [TopicDisplayItem]
    public let ignoredSentenceIDs: [String]
    public let isStale: Bool
    /// 会话缺片/重复片序/旧协议等完整性提示（R07），界面需要可见，不隐藏。
    public let completenessNotes: [String]
    /// 跨窗口语义核定留下的复核提示（R02/N02），界面需要可见。
    public let reviewNotes: [String]

    public init(
        day: Date,
        topics: [TopicDisplayItem],
        ignoredSentenceIDs: [String],
        isStale: Bool,
        completenessNotes: [String] = [],
        reviewNotes: [String] = []
    ) {
        self.day = day
        self.topics = topics
        self.ignoredSentenceIDs = ignoredSentenceIDs
        self.isStale = isStale
        self.completenessNotes = completenessNotes
        self.reviewNotes = reviewNotes
    }

    public var topicCount: Int { topics.count }

    /// 只统计非空待办项。
    public var actionCount: Int {
        topics.reduce(0) { $0 + $1.actionItems.count }
    }

    public var firstActionAt: Date? {
        topics.filter(\.showsActionSection).map(\.startAt).min()
    }

    /// 整天第一个话题开始到最后一个话题结束（只用于概览时间线，不合并话题区间）。
    public var timeRange: ClosedRange<Date>? {
        guard let start = topics.map({ $0.sentences.first?.wallTime ?? $0.startAt }).min(),
              let end = topics.map(\.endAt).max() else { return nil }
        return start...end
    }
}

/// 话题页展示顺序：按时间从最新到最早（展示层排序，不改快照内部的连续时间线）。
public enum TopicTimelineOrder {
    public static func newestFirst(_ topics: [TopicDisplayItem]) -> [TopicDisplayItem] {
        topics.sorted { lhs, rhs in
            if lhs.startAt != rhs.startAt { return lhs.startAt > rhs.startAt }
            if lhs.endAt != rhs.endAt { return lhs.endAt > rhs.endAt }
            return lhs.id > rhs.id
        }
    }
}

public enum TopicTimelineLayout {

    /// 把已校验的话题 digest 还原成可展示的时间线。
    /// - 话题按最早句子的时间排序；
    /// - 每个话题只包含自己的句子（保持原时间顺序）；
    /// - 缺失句子的损坏话题不硬拼，直接跳过（由调用方根据 `isStale` 提示重新整理）。
    public static func snapshot(
        for day: Date,
        sentences: [TranscriptSentence],
        digest: ConversationDigest,
        calendar: Calendar = .current,
        completenessNotes: [String] = [],
        sessionStatusFingerprint: String? = nil
    ) -> TopicDaySnapshot {
        let byID = Dictionary(sentences.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let dayStart = calendar.startOfDay(for: day)

        // 原话版本、算法版本或会话完整性变化（删除/重转/新增/缺片）：整个旧 digest 不再可信，
        // 不展示任何旧摘要或待办，交给界面提示重新整理（R02/R11）。
        if digest.isStale(for: sentences, sessionStatusFingerprint: sessionStatusFingerprint) {
            return TopicDaySnapshot(
                day: dayStart, topics: [], ignoredSentenceIDs: [], isStale: true,
                completenessNotes: completenessNotes,
                reviewNotes: digest.reviewNotes ?? []
            )
        }

        var items: [TopicDisplayItem] = []
        for topic in digest.topics {
            let resolved = topic.sentenceIDs.compactMap { byID[$0] }
            // 必须全部句子都在：少一句都不拼半截话题、不保留依赖缺失句的待办（R02）
            guard resolved.count == topic.sentenceIDs.count, !resolved.isEmpty else { continue }
            let ordered = resolved.sorted { lhs, rhs in
                if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
                if lhs.audioSegmentID != rhs.audioSegmentID { return lhs.audioSegmentID < rhs.audioSegmentID }
                return lhs.audioOffset < rhs.audioOffset
            }
            let start = ordered.first?.wallTime ?? dayStart
            let end = ordered.map(\.endWallTime).max() ?? start
            var speakers: [String] = []
            for sentence in ordered {
                let name = sentence.speaker.displayName
                if !speakers.contains(name) { speakers.append(name) }
            }
            items.append(TopicDisplayItem(
                id: topic.id,
                order: topic.order,
                title: topic.title,
                summary: topic.summary,
                startAt: start,
                endAt: end,
                sentences: ordered,
                actionItems: topic.actionItems,
                speakers: speakers
            ))
        }

        items.sort { lhs, rhs in
            if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
            return lhs.order < rhs.order
        }

        return TopicDaySnapshot(
            day: dayStart,
            topics: items,
            ignoredSentenceIDs: digest.ignoredSentenceIDs,
            isStale: digest.isStale(for: sentences, sessionStatusFingerprint: sessionStatusFingerprint),
            completenessNotes: completenessNotes,
            reviewNotes: digest.reviewNotes ?? []
        )
    }
}
