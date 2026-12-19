import Foundation

/// 合并决策。每种结果都能在界面上讲清「为什么它被合并 / 为什么它被忽略」。
enum MergeOutcome: Equatable {
    case created(Commitment)
    /// 同一条承诺的日期被更新——这是「改到下周一吧」应有的结果
    case dueUpdated(commitmentID: UUID, from: Date?, to: Date)
    /// 又一次明确表达同一件事：不新建，但为已有承诺增加一条独立支持证据
    case supported(commitmentID: UUID)
    /// 兼容旧结果（v2.4.0 前的确认流程）；新语音管线不再产生
    case confirmed(commitmentID: UUID)
    case ignored(reason: String)

    var keepsHistory: Bool {
        if case .dueUpdated = self { return true }
        return false
    }
}

/// 判断「这句话是在新建一条、修改一条、还是根本不该记」。
///
/// 产品口径（「只记答应的事」）：
///   - 明确本人承担 / 明确自我提醒 → 自动新建 `active`
///   - 明确改期 → 只更新已存在的本人有效承诺
///   - 闲聊、提问、征询、含糊、否定、假设、转述、请求他人、纯确认词 → 静默忽略（原话仍保留）
///
/// 不再创建 `needsConfirmation` 候选项，也不再把「好」当成激活历史条目的密码。
struct CommitmentMerger {

    var parser: PromiseParser
    /// 改期动作匹配阈值（设计初值 0.60；待语料校准）。
    var rescheduleThreshold: Double = 0.60
    /// 改期匹配要求第一名与第二名的最小差距，避免在多个近似事项间猜测。
    var rescheduleMargin: Double = 0.15
    /// 没有事项名的改期，只在最近这段时间内唯一的本人有效承诺上生效。
    var recentRescheduleWindow: TimeInterval = 600

    init(parser: PromiseParser = PromiseParser()) {
        self.parser = parser
    }

    /// 把一句原话切成「一个承诺一个子句」。
    ///
    /// 口语里一句话常含两件事：「礼拜五提醒我一下要跟小张见面，然后下周二
    /// 提醒我一下要参加市政府的演讲。」真正换事的是连接词，所以切点取连接词；
    /// 没有逗号时也识别「然后 / 接着 / 另外 / 随后 / 并且」。
    static func clauses(of text: String) -> [String] {
        let groups = sentenceClauseGroups(of: text)
        let flattened = groups.flatMap(\.clauses)
        return flattened.isEmpty ? [text] : flattened
    }

    /// 按「独立句 → 句内连接词子句」分组。主语继承只能在同句内发生（P1-02）。
    static func sentenceClauseGroups(of text: String) -> [(sentence: String, clauses: [String])] {
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if "。！？!?".contains(character) {
                sentences.append(current)
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sentences.append(current)
        }
        if sentences.isEmpty { sentences = [text] }

        let connectors = ["，然后", "，另外", "，还有", "，接着", "，之后", "，再", "，同时", "；", ";",
                          "然后", "接着", "随后", "另外", "并且"]
        var output: [(sentence: String, clauses: [String])] = []
        for sentence in sentences {
            let trimmedSentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedSentence.isEmpty else { continue }
            var pieces = [sentence]
            for connector in connectors {
                pieces = pieces.flatMap { piece -> [String] in
                    let parts = piece.components(separatedBy: connector)
                    guard parts.count > 1 else { return [piece] }
                    let trimmed = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    // 只有两侧都像独立子句（自带主语或动作）才切开，否则保留整句交给语义判定（P1-02）。
                    if trimmed.allSatisfy({ PromiseParser.looksLikeIndependentClause($0) }) { return trimmed }
                    return [piece]
                }
            }
            let cleaned = pieces
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 }
            let final = cleaned.isEmpty ? [trimmedSentence] : cleaned
            output.append((trimmedSentence, final))
        }
        return output
    }

    func merge(
        _ utterance: Utterance,
        existing: [Commitment],
        inheritsMeSubject: Bool = false
    ) -> MergeOutcome {
        guard utterance.speaker.isMe else {
            return .ignored(reason: "已知说话人是他人，不记成我的承诺")
        }
        let parsed = parser.parse(utterance.text, reference: utterance.recordedAt,
                                  inheritsMeSubject: inheritsMeSubject)
        if let reason = parsed.exclusionReason {
            return .ignored(reason: reason)
        }

        let cutoff = utterance.recordedAt.addingTimeInterval(0.5)

        switch parsed.intent {
        case .reschedule:
            guard let newDue = parsed.due else {
                return .ignored(reason: "改期里没有识别出新的日期")
            }
            guard let target = rescheduleTarget(parsed: parsed, pool: existing,
                                                cutoff: cutoff, utterance: utterance) else {
                return .ignored(reason: parsed.action.isEmpty
                                ? "没有可对应的本人承诺，改期不新建"
                                : "没有唯一匹配的本人承诺，改期不生效")
            }
            // 目标在这句历史原话之后已经被改过（更新的原话 / 用户操作）：保守跳过，不回退。
            if target.updatedAt > cutoff {
                return .ignored(reason: "历史原话的改期早于这条承诺的最近更新，保留现状")
            }
            if target.due == newDue {
                return .ignored(reason: "改期后的日期与当前相同")
            }
            return .dueUpdated(commitmentID: target.id, from: target.due, to: newDue)

        case .commitment, .selfReminder:
            guard parsed.hasExecutableAction else {
                return .ignored(reason: parsed.exclusionReason ?? "没听出具体答应的事")
            }
            if let duplicate = activeDuplicate(for: parsed, utterance: utterance, existing: existing) {
                return .supported(commitmentID: duplicate.id)
            }
            return .created(makeCommitment(from: utterance, parsed: parsed, promisor: .me, status: .active))

        default:
            return .ignored(reason: parsed.exclusionReason ?? "这句话里没有明确答应的行动")
        }
    }

    // MARK: 改期匹配

    private func rescheduleTarget(
        parsed: ParsedPromise,
        pool allCommitments: [Commitment],
        cutoff: Date,
        utterance: Utterance
    ) -> Commitment? {
        // 手动加入的承诺受保护：自动转写里的改期语句不得改写它（review P1-06）。
        let pool = allCommitments.filter {
            $0.promisor.isMe && $0.status == .active && !$0.isManual
                && $0.createdAt <= cutoff && $0.updatedAt <= cutoff
        }
        guard !pool.isEmpty else { return nil }

        if !parsed.action.isEmpty {
            var scored: [(commitment: Commitment, score: Double)] = []
            for commitment in pool {
                // 双方都明确对象且不一致：不可能是同一件事
                if let newParty = parsed.counterparty, let oldParty = commitment.promisee,
                   newParty != oldParty { continue }
                let lhs = normalizedAction(parsed.action)
                let rhs = normalizedAction(commitment.action)
                let score = lhs == rhs ? 1.0 : similarity(lhs, rhs)
                scored.append((commitment, score))
            }
            scored.sort { $0.score > $1.score }
            guard let top = scored.first, top.score >= rescheduleThreshold else { return nil }
            if scored.count > 1, top.score - scored[1].score < rescheduleMargin { return nil }
            return top.commitment
        }

        // 「改到下周一吧」不重复事项名：只在最近窗口内唯一的有效承诺上生效。
        let windowStart = utterance.recordedAt.addingTimeInterval(-recentRescheduleWindow)
        let recent = pool.filter { $0.updatedAt <= cutoff && $0.updatedAt >= windowStart }
        guard recent.count == 1 else { return nil }
        return recent.first
    }

    // MARK: 重复判断

    private func activeDuplicate(
        for parsed: ParsedPromise,
        utterance: Utterance,
        existing: [Commitment]
    ) -> Commitment? {
        existing.first { commitment in
            guard commitment.promisor.isMe, commitment.status == .active else { return false }
            if let newParty = parsed.counterparty, let oldParty = commitment.promisee,
               newParty != oldParty { return false }
            let sameAction = normalizedAction(commitment.action) == normalizedAction(parsed.action)
                || similarity(commitment.action, parsed.action) >= 0.75
            guard sameAction else { return false }
            if let due = parsed.due {
                return commitment.due == due
            }
            guard commitment.due == nil else { return false }
            // 没有截止时间的重复只在较近时间内去重，避免几个月后再次提到同一动作被永久吞掉。
            return abs(commitment.createdAt.timeIntervalSince(utterance.recordedAt)) <= 24 * 3600
        }
    }

    /// 动作比对用的规范化：去标点空白、常见量词/口头语，统一「把」字句。
    func normalizedAction(_ action: String) -> String {
        var text = action.filter { !$0.isWhitespace && !"，。！!、~？?：:；;".contains($0) }
        for filler in ["一下", "一次", "一个", "个", "这份", "那份", "这件", "那件"] {
            text = text.replacingOccurrences(of: filler, with: "")
        }
        if text.hasPrefix("把") || text.hasPrefix("将") {
            text.removeFirst()
        }
        return text
    }

    // MARK: 构造

    private func makeCommitment(
        from utterance: Utterance,
        parsed: ParsedPromise,
        promisor: Speaker,
        status: CommitmentStatus
    ) -> Commitment {
        Commitment(
            action: parsed.action.isEmpty ? utterance.text : parsed.action,
            promisor: promisor,
            promisee: parsed.counterparty,
            due: parsed.due,
            strength: parsed.strength,
            status: status,
            revisions: [
                Revision(
                    at: utterance.recordedAt,
                    utteranceID: utterance.id,
                    change: .created(due: parsed.due, strength: parsed.strength)
                ),
            ],
            createdAt: utterance.recordedAt,
            updatedAt: utterance.recordedAt
        )
    }

    // MARK: 相似度

    /// 同一动作的宽松判定：规范化相同、bigram 相似或核心字重合足够高（容忍口语改写）。
    /// 用于「同一来源的保护」与「改期匹配」，避免「把报价发出去」与「发报价」被判成两件事。
    func isSameAction(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizedAction(lhs)
        let b = normalizedAction(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if similarity(a, b) >= 0.75 { return true }
        let ignored = Set("把将给了的得地一下次个在去来")
        let setA = Set(a.filter { !ignored.contains($0) })
        let setB = Set(b.filter { !ignored.contains($0) })
        guard !setA.isEmpty, !setB.isEmpty else { return false }
        return Double(setA.intersection(setB).count) / Double(min(setA.count, setB.count)) >= 0.6
    }

    /// 中文字符 bigram 的 Jaccard 系数。比编辑距离稳，也不怕语序变化。
    func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = bigrams(lhs)
        let b = bigrams(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let intersection = a.intersection(b).count
        let union = a.union(b).count
        return union == 0 ? 0 : Double(intersection) / Double(union)
    }

    private func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text.filter { !$0.isWhitespace && !" ，。！!、~？?".contains($0) })
        guard chars.count >= 2 else { return Set(chars.map(String.init)) }
        var result = Set<String>()
        for index in 0..<(chars.count - 1) {
            result.insert(String(chars[index...(index + 1)]))
        }
        return result
    }
}
