import Foundation

/// 每日漫画：一天一张的「四格漫画日记」。
///
/// 首版不增加额外的模型推理：直接复用当天已整理的话题/摘要/待办与真实原话，
/// 通过确定性分镜规则排版；没有话题时退化为真实原话的简版漫画并标注「待整理」。
/// 漫画成图只是缓存产物（`Library/Caches/DailyComics/v1/`），可随时由输入重建。

public enum ComicScene: String, Codable, Equatable {
    case morning
    case daytime
    case evening
    case night
}

public enum ComicPanelKind: String, Codable, Equatable {
    /// 开场：今天聊起的第一个话题
    case opening
    /// 讨论：另一个话题或同一话题的摘要
    case discussion
    /// 真实原话（只能来自 `TranscriptSentence.text`）
    case quote
    /// 接下来：待办/用户记录
    case nextSteps
}

/// 漫画 2.0 的确定性视觉计划：让相邻分镜在姿态、景别与构图上产生变化。
public enum ComicPose: String, Codable, Equatable, CaseIterable {
    case leaning
    case presenting
    case thinking
    case takingNotes
    case striding
    case stretching
}

public enum ComicShot: String, Codable, Equatable, CaseIterable {
    case wide
    case medium
    case closeUp
    case detail
}

public enum ComicComposition: String, Codable, Equatable, CaseIterable {
    case leftFocus
    case rightFocus
    case diagonal
    case centered
}

public struct ComicVisualPlan: Codable, Equatable {
    public let pose: ComicPose
    public let shot: ComicShot
    public let composition: ComicComposition
    public let paletteID: Int
    public let propID: String

    public init(
        pose: ComicPose,
        shot: ComicShot,
        composition: ComicComposition,
        paletteID: Int,
        propID: String
    ) {
        self.pose = pose
        self.shot = shot
        self.composition = composition
        self.paletteID = paletteID
        self.propID = propID
    }
}

public enum ComicVisualPlanner {

    private static let poses: [ComicPose] = [.leaning, .presenting, .thinking, .takingNotes, .striding, .stretching]
    private static let shots: [ComicShot] = [.wide, .medium, .closeUp, .detail]
    private static let compositions: [ComicComposition] = [.leftFocus, .rightFocus, .diagonal, .centered]

    /// 纯函数：相同序号/分镜类型/总数得到相同视觉计划；相邻分镜不重复姿态、景别与构图。
    public static func plan(index: Int, kind: ComicPanelKind, count: Int) -> ComicVisualPlan {
        let safeIndex = max(0, index)
        let pose = poses[(safeIndex + poseOffset(for: kind)) % poses.count]
        let shot: ComicShot
        if count <= 1 {
            shot = kind == .nextSteps ? .medium : .wide
        } else {
            shot = shots[(safeIndex + (kind == .nextSteps ? 1 : 0)) % shots.count]
        }
        let composition: ComicComposition = count <= 1
            ? .centered
            : compositions[safeIndex % compositions.count]
        let propID: String
        switch kind {
        case .opening: propID = "coffee"
        case .discussion: propID = "whiteboard"
        case .quote: propID = "bubble"
        case .nextSteps: propID = "checklist"
        }
        return ComicVisualPlan(
            pose: pose,
            shot: shot,
            composition: composition,
            paletteID: safeIndex % 4,
            propID: propID
        )
    }

    /// 整页视觉规划（review R09）：在逐格计划基础上做确定性调整，保证
    /// - 相邻分镜的姿态、景别、构图各不相同；
    /// - 4 格及以上至少 3 种姿态与 3 种景别，3 格至少 2 种，2 格至少 2 种；
    /// 不依赖随机数，相同输入始终得到相同结果。
    public static func planPage(kinds: [ComicPanelKind]) -> [ComicVisualPlan] {
        let count = kinds.count
        guard count > 0 else { return [] }
        if count == 1 { return [plan(index: 0, kind: kinds[0], count: 1)] }
        let target = count >= 4 ? 3 : 2
        var result: [ComicVisualPlan] = []
        var usedPoses: [ComicPose] = []
        var usedShots: [ComicShot] = []
        var usedCompositions: [ComicComposition] = []
        for index in 0..<count {
            let base = plan(index: index, kind: kinds[index], count: count)
            let remainingAfter = count - index - 1
            let pose = choose(
                from: poses, preferred: base.pose, previous: result.last?.pose,
                used: usedPoses, target: target, remainingAfter: remainingAfter
            )
            let shot = choose(
                from: shots, preferred: base.shot, previous: result.last?.shot,
                used: usedShots, target: target, remainingAfter: remainingAfter
            )
            let composition = choose(
                from: compositions, preferred: base.composition, previous: result.last?.composition,
                used: usedCompositions, target: target, remainingAfter: remainingAfter
            )
            usedPoses.append(pose)
            usedShots.append(shot)
            usedCompositions.append(composition)
            result.append(ComicVisualPlan(
                pose: pose, shot: shot, composition: composition,
                paletteID: base.paletteID, propID: base.propID
            ))
        }
        return result
    }

    /// 确定性选择：优先使用基准值；在与上一格不同且整页尚未达到目标种类数时引入新值；
    /// 达到目标后优先选择与上一格不同的最接近基准值。
    private static func choose<T: Equatable>(
        from list: [T],
        preferred: T,
        previous: T?,
        used: [T],
        target: Int,
        remainingAfter: Int
    ) -> T {
        let ordered = [preferred] + list.filter { $0 != preferred }
        let distinctUsed = uniqueCount(used)
        let mustGrowNow = target - distinctUsed >= remainingAfter + 1
        if distinctUsed < target || mustGrowNow,
           let fresh = ordered.first(where: { !used.contains($0) && $0 != previous }) {
            return fresh
        }
        if let different = ordered.first(where: { $0 != previous }) {
            return different
        }
        return ordered[0]
    }

    private static func uniqueCount<T: Equatable>(_ values: [T]) -> Int {
        var unique: [T] = []
        for value in values where !unique.contains(value) { unique.append(value) }
        return unique.count
    }

    private static func poseOffset(for kind: ComicPanelKind) -> Int {
        switch kind {
        case .opening: return 0
        case .discussion: return 2
        case .quote: return 1
        case .nextSteps: return 3
        }
    }
}

public struct ComicPanel: Codable, Equatable, Identifiable {
    public let id: String
    public let kind: ComicPanelKind
    public let scene: ComicScene
    public let heading: String
    /// 摘要/标题类正文（不使用引号，不冒充原话）
    public let caption: String
    /// 真实原话（严格取自 `TranscriptSentence.text`）
    public let quote: String?
    /// 待办清单（来自待办/用户修改，最多 3 条）
    public let actions: [String]
    public let topicID: String?
    public let sentenceIDs: [String]
    /// 是否包含用户手动添加或修改的内容（标注「我的记录」）
    public let isUserNote: Bool
    /// 合并进当前分镜的全部来源话题（可追溯，不丢失合并关系）
    public let sourceTopicIDs: [String]
    public let sourceActionIDs: [String]
    /// 漫画 2.0 的确定性视觉计划；旧缓存解码为 nil，由缓存版本整体失效
    public let visualPlan: ComicVisualPlan?

    public init(
        id: String,
        kind: ComicPanelKind,
        scene: ComicScene,
        heading: String,
        caption: String = "",
        quote: String? = nil,
        actions: [String] = [],
        topicID: String? = nil,
        sentenceIDs: [String] = [],
        isUserNote: Bool = false,
        sourceTopicIDs: [String] = [],
        sourceActionIDs: [String] = [],
        visualPlan: ComicVisualPlan? = nil
    ) {
        self.id = id
        self.kind = kind
        self.scene = scene
        self.heading = heading
        self.caption = caption
        self.quote = quote
        self.actions = actions
        self.topicID = topicID
        self.sentenceIDs = sentenceIDs
        self.isUserNote = isUserNote
        self.sourceTopicIDs = sourceTopicIDs
        self.sourceActionIDs = sourceActionIDs
        self.visualPlan = visualPlan
    }
}

public struct DailyComic: Codable, Equatable, Identifiable {
    public var id: String { dayKey }
    public let dayKey: String
    public let day: Date
    public let title: String
    public let panels: [ComicPanel]
    public let templateVersion: Int
    public let inputFingerprint: String
    /// 当天还没有可用的已整理话题，仅由真实原话排出简版
    public let isPendingOrganization: Bool
    /// 当天存在部分转写/识别缺口
    public let isPartialContent: Bool
    public let notes: [String]

    public init(
        dayKey: String,
        day: Date,
        title: String,
        panels: [ComicPanel],
        templateVersion: Int,
        inputFingerprint: String,
        isPendingOrganization: Bool,
        isPartialContent: Bool,
        notes: [String]
    ) {
        self.dayKey = dayKey
        self.day = day
        self.title = title
        self.panels = panels
        self.templateVersion = templateVersion
        self.inputFingerprint = inputFingerprint
        self.isPendingOrganization = isPendingOrganization
        self.isPartialContent = isPartialContent
        self.notes = notes
    }
}

public struct DailyComicInput {
    public let day: Date
    public let dayKey: String
    public let calendar: Calendar
    /// 有效的话题列表；nil 表示没有可用 digest（未整理、过期或只有待转写录音）
    public let topics: [TopicDisplayItem]?
    /// 当天的真实原话（按时间排序前）
    public let sentences: [TranscriptSentence]
    /// 当天解析后的待办（已应用用户编辑层；含手动新增）
    public let actions: [ResolvedActionItem]
    /// 是否存在部分转写/识别缺口
    public let isPartialContent: Bool
    /// 会话完整性等提示
    public let completenessNotes: [String]
    /// 全部来源输入（所有原话与句子版本、话题摘要、待办编辑/关联、完整性提示）的稳定签名：
    /// 任一来源变化都使缓存失效，即使该变化没有进入选中的四格（review F16）。
    public let sourceSignature: String

    public init(
        day: Date,
        dayKey: String,
        calendar: Calendar,
        topics: [TopicDisplayItem]?,
        sentences: [TranscriptSentence],
        actions: [ResolvedActionItem],
        isPartialContent: Bool = false,
        completenessNotes: [String] = [],
        sourceSignature: String = ""
    ) {
        self.day = day
        self.dayKey = dayKey
        self.calendar = calendar
        self.topics = topics
        self.sentences = sentences
        self.actions = actions
        self.isPartialContent = isPartialContent
        self.completenessNotes = completenessNotes
        self.sourceSignature = sourceSignature
    }
}

public enum DailyComicPlanner {

    public static let templateVersion = 3
    static let maxPanels = 4

    // MARK: 分镜

    public static func plan(_ input: DailyComicInput) -> DailyComic? {
        let topics = (input.topics ?? []).filter { !$0.sentences.isEmpty }
        let sentences = input.sentences.sorted { lhs, rhs in
            if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
            if lhs.audioSegmentID != rhs.audioSegmentID { return lhs.audioSegmentID < rhs.audioSegmentID }
            return lhs.audioOffset < rhs.audioOffset
        }
        guard !topics.isEmpty || !sentences.isEmpty else { return nil }

        let actions = usableActions(input.actions)
        var panels: [ComicPanel] = []
        var title: String
        let pending: Bool

        if topics.isEmpty {
            // 没有可用 digest：只用真实原话排简版，不编造话题/待办
            pending = true
            title = "今天的原话"
            panels = quoteOnlyPanels(sentences: sentences, calendar: input.calendar)
            if panels.isEmpty { return nil }
        } else {
            pending = false
            title = clip(topics[0].title, 22)
            if topics.count == 1 {
                panels = singleTopicPanels(
                    topic: topics[0],
                    actions: actions,
                    sentences: sentences
                )
            } else {
                panels = multiTopicPanels(topics: topics, actions: actions)
            }
        }

        guard !panels.isEmpty else { return nil }

        var notes: [String] = []
        if pending { notes.append("待整理 · 先看今天的真实原话") }
        if input.isPartialContent { notes.append("基于部分转写内容") }
        for note in input.completenessNotes where !note.isEmpty && notes.count < 4 {
            notes.append(note)
        }

        let numbered = renumber(panels)
        let withVisuals = applyVisualPlans(numbered)
        let fingerprint = fingerprint(dayKey: input.dayKey, title: title, panels: withVisuals,
                                     pending: pending, partial: input.isPartialContent,
                                     template: templateVersion,
                                     sourceSignature: input.sourceSignature)
        return DailyComic(
            dayKey: input.dayKey,
            day: input.calendar.startOfDay(for: input.day),
            title: title,
            panels: withVisuals,
            templateVersion: templateVersion,
            inputFingerprint: fingerprint,
            isPendingOrganization: pending,
            isPartialContent: input.isPartialContent,
            notes: notes
        )
    }

    // MARK: 各类分镜规则

    private static func singleTopicPanels(
        topic: TopicDisplayItem,
        actions: [ResolvedActionItem],
        sentences: [TranscriptSentence]
    ) -> [ComicPanel] {
        var panels: [ComicPanel] = []
        let baseScene = scene(for: topic.startAt)
        let sourceSentences = topic.sentences.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let displayTitle = clip(topic.title, 26)

        panels.append(ComicPanel(
            id: "p0", kind: .opening, scene: baseScene, heading: heading(.opening),
            caption: displayTitle, quote: nil, actions: [],
            topicID: topic.id, sentenceIDs: topic.sentences.map(\.id), isUserNote: false,
            sourceTopicIDs: [topic.id]
        ))

        let summary = clip(topic.summary, 62)
        if !summary.isEmpty, normalize(summary) != normalize(displayTitle) {
            panels.append(ComicPanel(
                id: "p1", kind: .discussion, scene: baseScene, heading: heading(.discussion),
                caption: summary, quote: nil, actions: [], topicID: topic.id,
                sentenceIDs: [], isUserNote: false, sourceTopicIDs: [topic.id]
            ))
        }

        // 真实原话：优先信息量更高的完整短句；摘要缺失时用第二句补充画面，避免空格
        let ranked = sourceSentences.sorted { lhs, rhs in
            let lScore = sentenceScore(lhs)
            let rScore = sentenceScore(rhs)
            if lScore != rScore { return lScore > rScore }
            if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
            return lhs.id < rhs.id
        }
        var usedQuotes: [String] = []
        let quoteLimit = max(1, maxPanels - panels.count - (actions.isEmpty ? 0 : 1))
        for sentence in ranked {
            guard usedQuotes.count < quoteLimit, usedQuotes.count < 2 else { break }
            let text = clip(sentence.text, 58)
            guard !text.isEmpty, !usedQuotes.contains(text) else { continue }
            usedQuotes.append(text)
            panels.append(ComicPanel(
                id: "q\(panels.count)", kind: .quote,
                scene: scene(for: sentence.wallTime), heading: heading(.quote),
                caption: "", quote: text, actions: [], topicID: topic.id,
                sentenceIDs: [sentence.id], isUserNote: false, sourceTopicIDs: [topic.id]
            ))
            if panels.count >= maxPanels - (actions.isEmpty ? 0 : 1) { break }
        }

        if !actions.isEmpty {
            let selectedActions = Array(prioritizedActions(actions).prefix(3))
            let list = selectedActions.map { clip($0.text, 30) }
            let userNote = selectedActions.contains { $0.isManual || $0.isEdited }
            let evidence = selectedActions.flatMap(\.evidenceSentenceIDs)
            let actionIDs = selectedActions.map(\.id)
            let panel = ComicPanel(
                id: "a\(min(panels.count, maxPanels - 1))", kind: .nextSteps, scene: baseScene,
                heading: heading(.nextSteps), caption: actions.count > 3 ? "还有 \(actions.count - 3) 条" : "",
                quote: nil, actions: Array(list), topicID: topic.id,
                sentenceIDs: orderedUnique(evidence), isUserNote: userNote,
                sourceTopicIDs: [topic.id], sourceActionIDs: actionIDs
            )
            if panels.count >= maxPanels {
                if let last = panels.last, last.kind == .quote {
                    panels[panels.count - 1] = panel
                }
            } else {
                panels.append(panel)
            }
        }
        return Array(panels.prefix(maxPanels))
    }

    private static func multiTopicPanels(
        topics: [TopicDisplayItem],
        actions: [ResolvedActionItem]
    ) -> [ComicPanel] {
        guard !topics.isEmpty else { return [] }
        let usableTopics = topics.filter { !$0.sentences.isEmpty }
        guard !usableTopics.isEmpty else { return [] }

        var panels: [ComicPanel] = []
        var usedQuotes = Set<String>()
        if actions.isEmpty {
            let chosen = selectTopics(from: usableTopics, actions: [], limit: maxPanels)
                .sorted { narrativeBefore($0, $1) }
            for (offset, topic) in chosen.enumerated() {
                let kind: ComicPanelKind
                if offset == 0 {
                    kind = .opening
                } else if offset == chosen.count - 1 && chosen.count > 1 {
                    kind = .quote
                } else {
                    kind = .discussion
                }
                let quoteSentence = bestUnusedQuote(in: topic, excluding: usedQuotes)
                if let quoteSentence { usedQuotes.insert(quoteKey(quoteSentence)) }
                let quote = quoteSentence.map { clip($0.text, 54) }
                let quoteIDs = quoteSentence.map { [$0.id] } ?? []
                let panel = ComicPanel(
                    id: "p\(offset)", kind: kind, scene: scene(for: topic.startAt),
                    heading: heading(kind), caption: clip(topic.title, 24),
                    quote: quote, actions: [], topicID: topic.id,
                    sentenceIDs: kind == .quote ? quoteIDs : topic.sentences.map(\.id),
                    isUserNote: false, sourceTopicIDs: [topic.id]
                )
                panels.append(panel)
            }
            return Array(panels.prefix(maxPanels))
        }

        // 有待办：前面最多 3 格呈现最重要话题，最后一格整合行动清单与最重要来源话题。
        let regularLimit = max(1, maxPanels - 1)
        let ranked = selectTopics(from: usableTopics, actions: actions, limit: maxPanels)
        // 行动按重要度排序后再取前三条（用户手动/编辑、已关联、有原话证据、有期限优先）。
        let orderedActions = prioritizedActions(actions)
        let selectedActions = Array(orderedActions.prefix(3))
        // 行动格来源话题与最高优先级行动一致（review R10）。
        let actionTopic = orderedActions.compactMap { action -> TopicDisplayItem? in
            usableTopics.first { $0.id == action.topicID }
        }.first
            ?? bestActionTopic(in: usableTopics, actions: actions)
            ?? ranked.first ?? usableTopics[0]
        var regular = Array(ranked.prefix(regularLimit))
        if regular.count < regularLimit, let extra = usableTopics.first(where: { candidate in
            !regular.contains(where: { $0.id == candidate.id }) && candidate.id != actionTopic.id
        }) {
            regular.append(extra)
        }
        if !regular.contains(where: { $0.id == actionTopic.id }) {
            if regular.count >= regularLimit, !regular.isEmpty {
                regular[regular.count - 1] = actionTopic
            } else {
                regular.append(actionTopic)
            }
        }
        regular.sort { narrativeBefore($0, $1) }
        for (offset, topic) in regular.enumerated() {
            let kind: ComicPanelKind = offset == 0 ? .opening : .discussion
            let quoteSentence = bestUnusedQuote(in: topic, excluding: usedQuotes)
            if let quoteSentence { usedQuotes.insert(quoteKey(quoteSentence)) }
            panels.append(ComicPanel(
                id: "p\(offset)", kind: kind, scene: scene(for: topic.startAt),
                heading: heading(kind), caption: clip(topic.title, 24),
                quote: quoteSentence.map { clip($0.text, 54) },
                actions: [], topicID: topic.id,
                sentenceIDs: quoteSentence.map { [$0.id] } ?? topic.sentences.map(\.id),
                isUserNote: false, sourceTopicIDs: [topic.id]
            ))
        }

        let list = selectedActions.map { clip($0.text, 24) }
        let userNote = selectedActions.contains { $0.isManual || $0.isEdited }
        let evidence = selectedActions.flatMap(\.evidenceSentenceIDs)
        let actionIDs = selectedActions.map(\.id)
        let quoteSentence = bestUnusedQuote(in: actionTopic, excluding: usedQuotes)
        if let quoteSentence { usedQuotes.insert(quoteKey(quoteSentence)) }
        let actionTopicIDs = selectedActions.compactMap { action -> String? in
            usableTopics.contains(where: { $0.id == action.topicID }) ? action.topicID : nil
        }
        let nextPanel = ComicPanel(
            id: "a\(panels.count)", kind: .nextSteps, scene: scene(for: actionTopic.startAt),
            heading: heading(.nextSteps),
            caption: clip(actionTopic.title, 22),
            quote: quoteSentence.map { clip($0.text, 46) },
            actions: list, topicID: actionTopic.id,
            sentenceIDs: orderedUnique(evidence.isEmpty
                ? actionTopic.sentences.map(\.id)
                : evidence + (quoteSentence.map { [$0.id] } ?? [])),
            isUserNote: userNote,
            sourceTopicIDs: orderedUnique((regular.map(\.id)) + [actionTopic.id] + actionTopicIDs),
            sourceActionIDs: actionIDs
        )
        if panels.count >= maxPanels {
            panels[panels.count - 1] = nextPanel
        } else {
            panels.append(nextPanel)
        }
        return Array(panels.prefix(maxPanels))
    }

    // MARK: 重要内容评分与整合（漫画 2.0）

    private static func selectTopics(
        from topics: [TopicDisplayItem],
        actions: [ResolvedActionItem],
        limit: Int
    ) -> [TopicDisplayItem] {
        var remaining = topics
        var selected: [TopicDisplayItem] = []
        let timeSpan = max(1, (topics.map(\.startAt).max()?.timeIntervalSince1970 ?? 0)
            - (topics.map(\.startAt).min()?.timeIntervalSince1970 ?? 0))
        while selected.count < max(0, limit), !remaining.isEmpty {
            var bestIndex = 0
            var bestScore = Int.min
            for (index, topic) in remaining.enumerated() {
                var score = topicScore(topic, actions: actions)
                if !selected.isEmpty {
                    // 时间多样性：在同等重要度下保留首尾与中段分布，避免只取一头
                    let nearest = selected.map {
                        abs($0.startAt.timeIntervalSince1970 - topic.startAt.timeIntervalSince1970)
                    }.min() ?? 0
                    score += Int(((nearest / timeSpan) * 10).rounded())
                }
                if score > bestScore || (score == bestScore && narrativeBefore(topic, remaining[bestIndex])) {
                    bestScore = score
                    bestIndex = index
                }
            }
            selected.append(remaining.remove(at: bestIndex))
        }
        return selected
    }

    private static func topicScore(_ topic: TopicDisplayItem, actions: [ResolvedActionItem]) -> Int {
        let topicActions = actions.filter { $0.topicID == topic.id }
        var score = 0
        if topicActions.contains(where: { $0.isManual || $0.isEdited }) { score += 25 }
        if topicActions.contains(where: { $0.linkedCommitmentID != nil || $0.pendingCommandID != nil }) { score += 20 }
        if topicActions.contains(where: { !$0.evidenceSentenceIDs.isEmpty || ($0.deadlineText?.isEmpty == false) }) {
            score += 15
        }
        let decisionWords = ["决定", "结论", "安排", "确认", "计划", "需要", "下周", "明天", "截止", "之前"]
        let combined = topic.title + " " + topic.summary + " " +
            topic.sentences.map(\.text).joined(separator: " ")
        if decisionWords.contains(where: { combined.contains($0) }) { score += 15 }
        let length = topic.sentences.reduce(0) { $0 + $1.text.count }
        score += min(10, max(0, length / 12))
        if bestQuote(in: topic) != nil { score += 5 }
        if topic.sentences.count < 2 { score -= 10 }
        // 重复行动不会无限加分：只按该话题是否存在有效行动计一次
        return score
    }

    private static func bestActionTopic(
        in topics: [TopicDisplayItem],
        actions: [ResolvedActionItem]
    ) -> TopicDisplayItem? {
        guard !actions.isEmpty else { return nil }
        let actionTopicIDs = Set(actions.compactMap(\.topicID))
        let candidates = topics.filter { actionTopicIDs.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        return candidates.max { lhs, rhs in
            let l = topicScore(lhs, actions: actions)
            let r = topicScore(rhs, actions: actions)
            if l != r { return l < r }
            return narrativeBefore(rhs, lhs)
        }
    }

    private static func narrativeBefore(_ lhs: TopicDisplayItem, _ rhs: TopicDisplayItem) -> Bool {
        if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
        if lhs.order != rhs.order { return lhs.order < rhs.order }
        return lhs.id < rhs.id
    }

    private static func quoteKey(_ sentence: TranscriptSentence) -> String {
        normalize(clip(sentence.text, 58))
    }

    /// 全页已用原话去重后的最佳原话（review R10）：不同话题出现同一句话时只占一格。
    private static func bestUnusedQuote(in topic: TopicDisplayItem, excluding used: Set<String>) -> TranscriptSentence? {
        topic.sentences
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { lhs, rhs in
                let l = sentenceScore(lhs)
                let r = sentenceScore(rhs)
                if l != r { return l > r }
                if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
                return lhs.id < rhs.id
            }
            .first { !used.contains(quoteKey($0)) }
    }

    /// 行动重要度排序：用户手动/编辑 > 已关联或正在同步 > 有原话证据 > 有期限；越重要越靠前。
    private static func prioritizedActions(_ actions: [ResolvedActionItem]) -> [ResolvedActionItem] {
        actions.enumerated().sorted { lhs, rhs in
            let l = actionScore(lhs.element)
            let r = actionScore(rhs.element)
            if l != r { return l > r }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func actionScore(_ item: ResolvedActionItem) -> Int {
        var score = 0
        if item.isManual { score += 40 }
        if item.isEdited { score += 30 }
        if item.linkedCommitmentID != nil || item.pendingCommandID != nil { score += 25 }
        if !item.evidenceSentenceIDs.isEmpty { score += 15 }
        if let deadline = item.deadlineText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !deadline.isEmpty {
            score += 12
        }
        if item.needsRelink { score -= 10 }
        return score
    }

    private static func bestQuote(in topic: TopicDisplayItem) -> TranscriptSentence? {
        topic.sentences
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { lhs, rhs in
                let l = sentenceScore(lhs)
                let r = sentenceScore(rhs)
                if l != r { return l > r }
                if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
                return lhs.id < rhs.id
            }
            .first
    }

    private static func sentenceScore(_ sentence: TranscriptSentence) -> Int {
        let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let length = text.count
        guard length >= 4 else { return -20 }
        var score = 0
        if (8...44).contains(length) { score += 8 } else if length <= 58 { score += 3 } else { score -= 5 }
        let strong = ["明天", "下周", "需要", "确认", "决定", "安排", "截止", "之前", "记得", "答应", "一定", "不要", "不"]
        if strong.contains(where: { text.contains($0) }) { score += 9 }
        return score
    }

    private static func quoteOnlyPanels(sentences: [TranscriptSentence], calendar: Calendar) -> [ComicPanel] {
        let ranked = sentences
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { lhs, rhs in
                let l = sentenceScore(lhs)
                let r = sentenceScore(rhs)
                if l != r { return l > r }
                if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
                return lhs.id < rhs.id
            }
        let chosen = Array(ranked.prefix(maxPanels)).sorted { lhs, rhs in
            if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
            return lhs.id < rhs.id
        }
        var panels: [ComicPanel] = []
        var used = Set<String>()
        for sentence in chosen {
            let text = clip(sentence.text, 58)
            guard !text.isEmpty, used.insert(normalize(text)).inserted else { continue }
            panels.append(ComicPanel(
                id: "q\(panels.count)", kind: .quote,
                scene: scene(for: sentence.wallTime), heading: heading(.quote),
                caption: "", quote: text, actions: [], topicID: nil,
                sentenceIDs: [sentence.id], isUserNote: false
            ))
        }
        return panels
    }

    private static func usableActions(_ actions: [ResolvedActionItem]) -> [ResolvedActionItem] {
        var seen = Set<String>()
        var output: [ResolvedActionItem] = []
        for item in actions {
            let text = clip(item.text, 30)
            let key = normalize(text)
            guard !text.isEmpty, seen.insert(key).inserted else { continue }
            output.append(ResolvedActionItem(
                id: item.id, localID: item.localID, topicID: item.topicID, text: text,
                originalText: item.originalText, deadlineText: item.deadlineText,
                isEdited: item.isEdited, isManual: item.isManual,
                linkedCommitmentID: item.linkedCommitmentID,
                pendingCommandID: item.pendingCommandID,
                needsRelink: item.needsRelink,
                evidenceSentenceIDs: item.evidenceSentenceIDs,
                sourceActionID: item.sourceActionID
            ))
        }
        return output
    }

    /// 多话题时按时间均匀选取至多 4 个代表话题（含首尾）。
    static func spreadIndices(count: Int, limit: Int = maxPanels) -> [Int] {
        guard count > 0 else { return [] }
        guard count > limit else { return Array(0..<count) }
        var result: [Int] = []
        for step in 0..<limit {
            let position = Double(step) * Double(count - 1) / Double(limit - 1)
            let index = min(count - 1, max(0, Int(position.rounded())))
            if result.last != index { result.append(index) }
        }
        return result
    }

    private static func renumber(_ panels: [ComicPanel]) -> [ComicPanel] {
        panels.enumerated().map { index, panel in
            ComicPanel(
                id: "p\(index)", kind: panel.kind, scene: panel.scene,
                heading: heading(panel.kind), caption: panel.caption,
                quote: panel.quote, actions: panel.actions,
                topicID: panel.topicID, sentenceIDs: panel.sentenceIDs,
                isUserNote: panel.isUserNote,
                sourceTopicIDs: panel.sourceTopicIDs,
                sourceActionIDs: panel.sourceActionIDs,
                visualPlan: panel.visualPlan
            )
        }
    }

    private static func applyVisualPlans(_ panels: [ComicPanel]) -> [ComicPanel] {
        let plans = ComicVisualPlanner.planPage(kinds: panels.map(\.kind))
        return panels.enumerated().map { index, panel in
            ComicPanel(
                id: panel.id, kind: panel.kind, scene: panel.scene,
                heading: panel.heading, caption: panel.caption,
                quote: panel.quote, actions: panel.actions,
                topicID: panel.topicID, sentenceIDs: panel.sentenceIDs,
                isUserNote: panel.isUserNote,
                sourceTopicIDs: panel.sourceTopicIDs,
                sourceActionIDs: panel.sourceActionIDs,
                visualPlan: index < plans.count ? plans[index] : panel.visualPlan
            )
        }
    }

    public static func heading(_ kind: ComicPanelKind) -> String {
        switch kind {
        case .opening: return "聊起"
        case .discussion: return "聊到"
        case .quote: return "原话"
        case .nextSteps: return "接下来"
        }
    }

    /// 场景只表达时段（早/午/晚/夜），不暗示未证实的地点或人物。
    public static func scene(for date: Date, calendar: Calendar = .current) -> ComicScene {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<11: return .morning
        case 11..<17: return .daytime
        case 17..<22: return .evening
        default: return .night
        }
    }

    // MARK: 指纹

    public static func fingerprint(
        dayKey: String,
        title: String,
        panels: [ComicPanel],
        pending: Bool,
        partial: Bool,
        template: Int,
        sourceSignature: String = ""
    ) -> String {
        var parts: [String] = [dayKey, "t\(template)", pending ? "pending" : "organized",
                               partial ? "partial" : "solid", title, sourceSignature]
        for panel in panels {
            var fields = [
                panel.id, panel.kind.rawValue, panel.scene.rawValue, panel.heading,
                panel.caption, panel.quote ?? "", panel.actions.joined(separator: "␟"),
                panel.topicID ?? "", panel.sentenceIDs.joined(separator: ","),
                panel.isUserNote ? "user" : "auto",
                panel.sourceTopicIDs.joined(separator: ","),
                panel.sourceActionIDs.joined(separator: ",")
            ]
            if let visual = panel.visualPlan {
                fields.append([
                    visual.pose.rawValue, visual.shot.rawValue, visual.composition.rawValue,
                    String(visual.paletteID), visual.propID
                ].joined(separator: "␞"))
            }
            parts.append(fields.joined(separator: "␞"))
        }
        return fnv1a64(parts.joined(separator: "␝"))
    }

    /// FNV-1a 64 位十六进制摘要（确定性、跨进程稳定，只用于缓存失效判断）
    public static func fnv1a64(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    // MARK: 文本工具

    /// 稳定顺序去重（禁止 Set 随机顺序参与指纹/输出，review F15）
    static func orderedUnique<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        let end = collapsed.index(collapsed.startIndex, offsetBy: max(0, limit - 1))
        return String(collapsed[..<end]) + "…"
    }

    private static func normalize(_ text: String) -> String {
        ActionOverlay.normalize(text)
    }
}

// MARK: - 缓存预算策略（纯逻辑）

public struct ComicCacheEntry: Equatable {
    public let key: String
    public let bytes: Int
    public let modifiedAt: Date

    public init(key: String, bytes: Int, modifiedAt: Date) {
        self.key = key
        self.bytes = bytes
        self.modifiedAt = modifiedAt
    }
}

public enum ComicCachePolicy {
    /// 默认缓存预算：100 MB
    public static let defaultBudgetBytes = 100 * 1024 * 1024

    /// 超出预算时按最近最少使用淘汰（不淘汰当前保留集合）；返回应删除的 key（最旧的在前）。
    public static func evictions(
        entries: [ComicCacheEntry],
        budgetBytes: Int = defaultBudgetBytes,
        keeping: Set<String> = []
    ) -> [String] {
        let total = entries.reduce(0) { $0 + max(0, $1.bytes) }
        guard total > budgetBytes else { return [] }
        let candidates = entries
            .filter { !keeping.contains($0.key) }
            .sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
                return lhs.key < rhs.key
            }
        var remaining = total
        var removed: [String] = []
        for entry in candidates where remaining > budgetBytes {
            remaining -= max(0, entry.bytes)
            removed.append(entry.key)
        }
        return removed
    }
}

// MARK: - 来源签名（review F16）与跨日失效（review R2-06）

/// 每日漫画来源签名：纯逻辑，覆盖真实输入的全部来源字段，
/// 包括原话墙上时间/结束时间、发言人、时区、话题句子归属与顺序、待办覆盖关系与完整性提示。
/// 任一字段变化都会改变签名，从而改变 `DailyComicPlanner.fingerprint` 使旧漫画失效。
public enum DailyComicSourceSignature {

    public static func make(
        sentences: [TranscriptSentence],
        topics: [TopicDisplayItem]?,
        actions: [ResolvedActionItem],
        notes: [String],
        partial: Bool
    ) -> String {
        let field = "\u{241F}"
        let row = "\u{241D}"
        var parts: [String] = []
        for s in sentences {
            parts.append([
                "S", s.id, s.audioSegmentID,
                String(s.audioOffset), String(s.audioDuration),
                String(s.wallTime.timeIntervalSince1970),
                s.wallEndTime.map { String($0.timeIntervalSince1970) } ?? "",
                s.isEndTimeEstimated ? "endEst" : "endExact",
                s.isTimeEstimated ? "est" : "exact",
                speakerKey(s.speaker),
                s.timeZoneID ?? "",
                s.text
            ].joined(separator: field))
        }
        for t in topics ?? [] {
            parts.append([
                "T", t.id, String(t.order), t.title, t.summary,
                String(t.startAt.timeIntervalSince1970),
                String(t.endAt.timeIntervalSince1970),
                t.speakers.joined(separator: ","),
                t.sentences.map(\.id).joined(separator: ",")
            ].joined(separator: field))
            for a in t.actionItems {
                parts.append([
                    "A", a.id, a.text, a.deadlineText ?? "",
                    a.evidenceSentenceIDs.joined(separator: ",")
                ].joined(separator: field))
            }
        }
        for a in actions {
            parts.append([
                "R", a.id, a.topicID, a.text, a.originalText ?? "", a.deadlineText ?? "",
                a.isEdited ? "e" : "", a.isManual ? "m" : "", a.needsRelink ? "relink" : "",
                a.linkedCommitmentID?.uuidString ?? "",
                a.pendingCommandID?.uuidString ?? "",
                a.sourceActionID ?? "",
                a.evidenceSentenceIDs.joined(separator: ",")
            ].joined(separator: field))
        }
        for n in notes { parts.append("N:\(n)") }
        parts.append(partial ? "partial" : "solid")
        return DailyComicPlanner.fnv1a64(parts.joined(separator: row))
    }

    private static func speakerKey(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: return "me"
        case .other(let name): return "other:\(name ?? "")"
        case .unknown: return "unknown"
        }
    }
}

/// 删除/替换录音时应失效的漫画日期（跨午夜录音覆盖其涉及的全部日期，review R2-06）。
public enum DailyComicInvalidation {

    public static func days(
        startedAt: Date,
        wallEndedAt: Date?,
        duration: Double,
        calendar: Calendar
    ) -> [Date] {
        let start = calendar.startOfDay(for: startedAt)
        let endDate = max(startedAt, wallEndedAt ?? startedAt.addingTimeInterval(max(0, duration)))
        let end = calendar.startOfDay(for: endDate)
        var result: [Date] = []
        var cursor = start
        var count = 0
        while cursor <= end && count < 32 {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
            count += 1
        }
        return result
    }
}

/// 漫画请求合并与展示有效性规则（review R3-07）：
/// 只合并「同代数 + 同输入指纹 + 非强制重生成」的在途任务；
/// 输入/日期变化或强制重生成必须取代旧任务重新生成。
public enum ComicRequestPolicy {

    public static func shouldJoinInFlight(
        existingGeneration: Int,
        currentGeneration: Int,
        existingFingerprint: String?,
        desiredFingerprint: String?,
        forceRegenerate: Bool
    ) -> Bool {
        guard !forceRegenerate,
              existingGeneration == currentGeneration,
              let desiredFingerprint else { return false }
        return existingFingerprint == desiredFingerprint
    }

    /// 旧结果是否仍可作为当前日期的分享/保存对象：日期、输入指纹与成图文件都必须一致。
    public static func displayIsCurrent(
        resultDay: Date,
        resultFingerprint: String,
        imageExists: Bool,
        thumbnailExists: Bool,
        targetDay: Date,
        desiredFingerprint: String?,
        calendar: Calendar
    ) -> Bool {
        guard calendar.isDate(resultDay, inSameDayAs: targetDay),
              imageExists, thumbnailExists,
              let desiredFingerprint else { return false }
        return resultFingerprint == desiredFingerprint
    }
}
