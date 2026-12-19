import Foundation

/// 承诺账本。纯值类型，不依赖 SwiftUI、不碰网络，可以在命令行里一句句喂进去验证。
///
/// 设计上刻意区分「原话」和「结论」两条流：原话只进不出，结论可以反复推翻。
/// 用户改一次判断不该丢掉任何一句录音。
struct CommitmentLedger {

    struct Decision: Identifiable {
        let id = UUID()
        let utterance: Utterance
        let outcome: MergeOutcome
        let at: Date
    }

    /// 一次 `ingest` 中每一条原话/子句的处理记录，供跨端统计与修订对账使用。
    struct IngestRecord: Equatable {
        let utteranceID: UUID
        let start: Double
        let end: Double
        let outcome: MergeOutcome
    }

    /// 一次 `ingest` 的完整结果。一句多事时不能只拿最后一个 outcome 当总数。
    struct IngestResult: Equatable {
        var outcomes: [MergeOutcome] = []
        var records: [IngestRecord] = []
        var createdIDs: [UUID] = []
        var updatedIDs: [UUID] = []
        var ignoredCount: Int = 0

        var lastOutcome: MergeOutcome? { outcomes.last }
        var createdCount: Int { createdIDs.count }
        var updatedCount: Int { updatedIDs.count }
    }

    private(set) var commitments: [Commitment] = []
    private(set) var utterances: [Utterance] = []
    private(set) var decisions: [Decision] = []

    private var merger = CommitmentMerger()

    init(merger: CommitmentMerger = CommitmentMerger()) {
        self.merger = merger
    }

    // MARK: 写入

    /// 喂一句原话，返回这次判定的最后一个结果（兼容入口）。
    @discardableResult
    mutating func ingest(_ utterance: Utterance) -> MergeOutcome {
        ingestDetailed(utterance).lastOutcome ?? .ignored(reason: "子句都没有产生条目")
    }

    /// 喂一句原话，返回全部子句的判定、新增与更新 ID 及原话时间区间。
    @discardableResult
    mutating func ingestDetailed(_ utterance: Utterance) -> IngestResult {
        var result = IngestResult()
        let groups = CommitmentMerger.sentenceClauseGroups(of: utterance.text)
        let pieces = groups.flatMap(\.clauses)
        let derived = Self.clausePlacements(in: utterance.text, offset: utterance.offsetInSegment,
                                            duration: utterance.duration)

        // 独立句之间不继承主语；假设/转述/疑问的作用域覆盖同一句里的全部子句（P1-02）。
        if pieces.count > 1, derived.count == pieces.count {
            var cursor = 0
            for group in groups {
                let scopeReason = PromiseParser.scopeExclusion(for: group.sentence)
                var canInheritSubject = false
                for _ in group.clauses {
                    let placement = derived[cursor]
                    cursor += 1
                    let one = Utterance(
                        segmentFile: utterance.segmentFile,
                        offsetInSegment: placement.offset,
                        duration: placement.duration,
                        recordedAt: utterance.recordedAt.addingTimeInterval(placement.offset - utterance.offsetInSegment),
                        speaker: utterance.speaker,
                        text: placement.text
                    )
                    utterances.append(one)
                    let parsed = merger.parser.parse(one.text, reference: one.recordedAt,
                                                     inheritsMeSubject: canInheritSubject)
                    let outcome: MergeOutcome
                    if let scopeReason {
                        outcome = .ignored(reason: scopeReason)
                    } else if Self.suppressesResolvedSource(parsed: parsed, utterance: one,
                                                            commitments: commitments, utterances: utterances) {
                        outcome = .ignored(reason: "用户已处理过的同一来源，不因重转恢复")
                    } else {
                        outcome = merger.merge(one, existing: commitments, inheritsMeSubject: canInheritSubject)
                    }
                    apply(outcome, to: one)
                    decisions.append(Decision(utterance: one, outcome: outcome, at: one.recordedAt))
                    Self.record(outcome, utterance: one, into: &result)
                    if scopeReason == nil {
                        canInheritSubject = Self.suppliesSubjectContext(parsed)
                    }
                }
            }
            return result
        }

        utterances.append(utterance)
        let parsed = merger.parser.parse(utterance.text, reference: utterance.recordedAt)
        let outcome: MergeOutcome
        if let scopeReason = PromiseParser.scopeExclusion(for: utterance.text) {
            outcome = .ignored(reason: scopeReason)
        } else if Self.suppressesResolvedSource(parsed: parsed, utterance: utterance,
                                                commitments: commitments, utterances: utterances) {
            outcome = .ignored(reason: "用户已处理过的同一来源，不因重转恢复")
        } else {
            outcome = merger.merge(utterance, existing: commitments, inheritsMeSubject: false)
        }
        apply(outcome, to: utterance)
        decisions.append(Decision(utterance: utterance, outcome: outcome, at: utterance.recordedAt))
        Self.record(outcome, utterance: utterance, into: &result)
        return result
    }

    /// 用户亲手处理（完成/移除）过的承诺，其同一来源再次转出同一动作时不恢复；
    /// 只限制同一录音段且时间区间重叠的同一原话，之后在其他录音重新明确答应仍可新建。
    private static func suppressesResolvedSource(
        parsed: ParsedPromise,
        utterance: Utterance,
        commitments: [Commitment],
        utterances: [Utterance]
    ) -> Bool {
        guard parsed.exclusionReason == nil else { return false }
        guard parsed.intent == .commitment || parsed.intent == .selfReminder else { return false }
        let resolved = commitments.filter {
            $0.promisor.isMe && ($0.status == .dropped || $0.status == .done)
        }
        guard !resolved.isEmpty else { return false }
        let merger = CommitmentMerger()
        let incoming = merger.normalizedAction(parsed.action)
        let incomingStart = utterance.offsetInSegment
        let incomingEnd = incomingStart + max(0.05, utterance.duration)
        return resolved.contains { commitment in
            let sameSource = commitment.revisions.contains { revision in
                guard let utteranceID = revision.utteranceID,
                      let source = utterances.first(where: { $0.id == utteranceID }),
                      source.segmentFile == utterance.segmentFile else { return false }
                let sourceStart = source.offsetInSegment
                let sourceEnd = sourceStart + max(0.05, source.duration)
                let overlap = max(0, min(sourceEnd, incomingEnd) - max(sourceStart, incomingStart))
                let shorter = min(sourceEnd - sourceStart, incomingEnd - incomingStart)
                return shorter > 0 && overlap / shorter >= 0.5
            }
            guard sameSource else { return false }
            let old = merger.normalizedAction(commitment.action)
            return old == incoming || merger.similarity(old, incoming) >= 0.75
        }
    }

    private static func suppliesSubjectContext(_ parsed: ParsedPromise) -> Bool {
        guard parsed.exclusionReason == nil else { return false }
        guard parsed.intent == .commitment || parsed.intent == .selfReminder else { return false }
        return parsed.hasExplicitMeSubject || parsed.subjectEvidence == .inheritedMe || parsed.subjectEvidence == .selfReminder
    }

    private static func record(_ outcome: MergeOutcome, utterance: Utterance, into result: inout IngestResult) {
        result.outcomes.append(outcome)
        let start = utterance.offsetInSegment.isFinite ? max(0, utterance.offsetInSegment) : 0
        let duration = utterance.duration.isFinite && utterance.duration > 0 ? utterance.duration : 0.05
        result.records.append(IngestRecord(utteranceID: utterance.id, start: start,
                                           end: start + duration, outcome: outcome))
        switch outcome {
        case .created(let commitment):
            result.createdIDs.append(commitment.id)
        case .dueUpdated(let id, _, _):
            result.updatedIDs.append(id)
        case .confirmed(let id):
            result.updatedIDs.append(id)
        case .supported:
            break
        case .ignored:
            result.ignoredCount += 1
        }
    }

    /// 把一个判定结果落到账本上。
    private mutating func apply(_ outcome: MergeOutcome, to utterance: Utterance) {
        switch outcome {
        case .created(let commitment):
            commitments.append(commitment)

        case .dueUpdated(let id, let from, let to):
            // 手动加入的承诺没有原话语义支撑：自动改期/修订绝不覆盖（review P1-06）。
            if let index = commitments.firstIndex(where: { $0.id == id && !$0.isManual }) {
                commitments[index].apply(
                    .dueChanged(from: from, to: to),
                    at: utterance.recordedAt,
                    utteranceID: utterance.id
                )
            }

        case .confirmed(let id):
            // 兼容读取旧行为；新规则不再产生该结果。
            if let index = commitments.firstIndex(where: { $0.id == id }) {
                commitments[index].apply(
                    .confirmed(by: .restated),
                    at: utterance.recordedAt,
                    utteranceID: utterance.id
                )
            }

        case .supported, .ignored:
            break
        }
    }

    /// 状态流转：只有本人有效的 `.active` 能被用户完成为 `.done`、移除为 `.dropped` 或被修订取代。
    /// 旧 `.needsConfirmation` 保持历史原状，不参与任何业务操作（不回退、不误激活）。
    @discardableResult
    mutating func setStatus(_ id: UUID, to status: CommitmentStatus, at time: Date = Date()) -> Bool {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return false }
        let current = commitments[index].status
        guard current != status else { return false }
        guard commitments[index].promisor.isMe else { return false }
        switch (current, status) {
        case (.active, .done), (.active, .dropped), (.active, .superseded):
            break
        default:
            return false
        }
        commitments[index].apply(.statusChanged(from: current, to: status), at: time, utteranceID: nil)
        return true
    }

    /// 修订对账专用：同一动作日期被转写纠正时，保留原承诺 UUID 更新到期时间，
    /// 并移除本次修订误新建的重复条目。只用于本人有效承诺。
    @discardableResult
    mutating func correctDue(
        of id: UUID,
        to newDue: Date?,
        at time: Date,
        utteranceID: UUID,
        replacing newID: UUID
    ) -> Bool {
        guard let index = commitments.firstIndex(where: { $0.id == id }),
              let newIndex = commitments.firstIndex(where: { $0.id == newID }) else { return false }
        guard commitments[index].promisor.isMe, commitments[index].status == .active else { return false }
        let from = commitments[index].due
        guard from != newDue else { return false }
        commitments[index].apply(.dueCorrected(from: from, to: newDue), at: time, utteranceID: utteranceID)
        commitments.remove(at: newIndex)
        return true
    }

    /// 修订稿又把原话改回明确承诺时，恢复此前被修订取代的本人承诺（保留原 UUID）。
    /// 本次修订可能先被合并器当成新承诺创建了重复条目，一并移除并把来源指回原 UUID（FIX24）。
    @discardableResult
    mutating func restoreSuperseded(
        of id: UUID,
        at time: Date,
        utteranceID: UUID?,
        replacing newID: UUID? = nil
    ) -> Bool {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return false }
        guard commitments[index].promisor.isMe, commitments[index].status == .superseded else { return false }
        commitments[index].apply(.statusChanged(from: .superseded, to: .active), at: time, utteranceID: utteranceID)
        if let newID, newID != id, let duplicate = commitments.firstIndex(where: { $0.id == newID }) {
            let created = commitments[duplicate]
            if created.promisor.isMe, created.status == .active,
               CommitmentMerger().normalizedAction(created.action) == CommitmentMerger().normalizedAction(commitments[index].action) {
                commitments.remove(at: duplicate)
            }
        }
        return true
    }

    /// 真实改期证据被完整修订推翻时，仅在仍为本人有效承诺时恢复上一个日期。
    /// 被推翻的 `.dueChanged` 标记失效，不再计入改期次数与复盘（P1-05）。
    @discardableResult
    mutating func restoreDue(
        of id: UUID,
        to oldDue: Date?,
        at time: Date,
        utteranceID: UUID
    ) -> Bool {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return false }
        guard commitments[index].promisor.isMe, commitments[index].status == .active else { return false }
        let current = commitments[index].due
        guard current != oldDue else { return false }
        commitments[index].apply(.dueCorrected(from: current, to: oldDue), at: time, utteranceID: utteranceID)
        let revisions = commitments[index].revisions
        if let revisionIndex = revisions.indices.last(where: { revisionBoxMatches(revisions[$0], utteranceID: utteranceID) }) {
            commitments[index].revisions[revisionIndex].isReversed = true
        }
        return true
    }

    private func revisionBoxMatches(_ revision: Revision, utteranceID: UUID) -> Bool {
        guard revision.utteranceID == utteranceID, revision.isReversed != true,
              case .dueChanged = revision.change else { return false }
        return true
    }

    /// 修订对账/来源保护判定为不恢复的原话：保留证据文本，但不产生新结论。
    mutating func appendIgnoredUtterance(_ utterance: Utterance) {
        utterances.append(utterance)
    }

    // MARK: 读取

    func commitment(id: UUID) -> Commitment? {
        commitments.first { $0.id == id }
    }

    func utterance(id: UUID) -> Utterance? {
        utterances.first { $0.id == id }
    }

    /// 某条承诺的所有原话，按时间正序。界面上的「两句原话都能回听」就是它。
    func utterances(for commitment: Commitment) -> [Utterance] {
        var seen = Set<UUID>()
        return commitment.revisions
            .sorted { $0.at < $1.at }
            .compactMap { revision -> Utterance? in
                guard let utteranceID = revision.utteranceID,
                      seen.insert(utteranceID).inserted else { return nil }
                return utterance(id: utteranceID)
            }
    }

    /// 「我答应了什么」的默认视图：我的、正在进行中的
    var myOpen: [Commitment] {
        commitments
            .filter(\.isOpenMine)
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    /// 旧版本里等待用户确认的条目。只用于历史回看/诊断，不进入业务列表，也不可被激活。
    var historicalPending: [Commitment] {
        commitments.filter { $0.status == .needsConfirmation }
    }

    var completed: [Commitment] {
        commitments.filter { $0.promisor.isMe && $0.status == .done }
    }
}

// MARK: - 跨端快照

extension CommitmentLedger {

    /// 手表算完，手机照着画。带上 utterances 是因为首页点开一条承诺要能回听原话——
    /// 只传结论的话，手机上那些播放键会全部变成空的。
    var snapshot: LedgerSnapshot {
        LedgerSnapshot(commitments: commitments, utterances: utterances, generatedAt: Date(),
                       pendingSegments: nil, extractionPolicyVersion: 1, ledgerSequence: nil)
    }

    init(snapshot: LedgerSnapshot) {
        self.init()
        self.commitments = snapshot.commitments
        self.utterances = Self.normalizedDerivedClauses(snapshot.utterances)
    }

    /// 用户主动把话题待办加入承诺：由手表账本正式落账的手动承诺。
    /// - 没有真实原话支撑，`Revision.utteranceID` 保持 nil（不伪造证据）；
    /// - `createdAt` 用用户认领时间（来源录音日期仅由手机端待办保留）；
    /// - 初始即为明确承诺、本人、进行中、业务版本 1。
    @discardableResult
    mutating func createManual(
        id: UUID,
        action: String,
        due: Date?,
        at time: Date
    ) -> Commitment? {
        let trimmed = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !commitments.contains(where: { $0.id == id }) else { return nil }
        let revision = Revision(at: time, utteranceID: nil, change: .created(due: due, strength: .firm))
        let commitment = Commitment(
            id: id,
            action: trimmed,
            promisor: .me,
            promisee: nil,
            due: due,
            strength: .firm,
            status: .active,
            revisions: [revision],
            createdAt: time,
            updatedAt: time,
            businessVersion: 1,
            origin: .manual
        )
        commitments.append(commitment)
        return commitment
    }

    /// 与已有承诺动作完全一致（规范化后）且截止时间一致的本人进行中条目；用于避免重复创建。
    /// 同名但不同截止时间是两件独立任务，不得合并（review P1-04）。
    func matchingOpenMine(action: String, due: Date? = nil) -> Commitment? {
        let target = Self.normalizedManualAction(action)
        guard !target.isEmpty else { return nil }
        let targetDue = due.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
        return commitments.first {
            $0.promisor.isMe && $0.status == .active
                && Self.normalizedManualAction($0.action) == target
                && $0.due.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } == targetDue
        }
    }

    static func normalizedManualAction(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
    }

    /// 旧版账本里，一句多任务拆出来的派生子句和整段原话共用同一段
    /// (segmentFile, offset, duration)。读盘时把这类子句按字数分摊回真实区间，
    /// 否则下一次修订去重仍会拿整段时长去比较（R02）。只修改能确认是
    /// 同一句切出来的子句；原话本身不动。
    private static func normalizedDerivedClauses(_ list: [Utterance]) -> [Utterance] {
        struct SpanKey: Hashable {
            let file: String
            let offset: Double
            let duration: Double
        }
        var output = list
        var groups: [SpanKey: [Int]] = [:]
        for (index, item) in output.enumerated() {
            groups[SpanKey(file: item.segmentFile, offset: item.offsetInSegment, duration: item.duration), default: []]
                .append(index)
        }
        for indices in groups.values where indices.count > 1 {
            guard let parentIndex = indices.max(by: { output[$0].text.count < output[$1].text.count }) else { continue }
            let parent = output[parentIndex]
            let pieces = CommitmentMerger.clauses(of: parent.text)
            guard pieces.count > 1 else { continue }
            let placements = Self.clausePlacements(in: parent.text, offset: parent.offsetInSegment, duration: parent.duration)
            var used: [String: Int] = [:]
            for index in indices where index != parentIndex {
                let child = output[index]
                // 相同文本的子句可能重复出现：按出现顺序逐个消费对应位置（R02）。
                let occurrence = used[child.text] ?? 0
                used[child.text] = occurrence + 1
                let matching = placements.filter { $0.text == child.text }
                guard occurrence < matching.count else { continue }
                let placement = matching[occurrence]
                output[index] = Utterance(
                    id: child.id,
                    segmentFile: child.segmentFile,
                    offsetInSegment: placement.offset,
                    duration: placement.duration,
                    recordedAt: parent.recordedAt.addingTimeInterval(placement.offset - parent.offsetInSegment),
                    speaker: child.speaker,
                    text: child.text
                )
            }
        }
        return output
    }

    /// 把一句多任务按子句在原文中的字符位置映射回时间区间。
    static func clausePlacements(
        in text: String,
        offset: Double,
        duration: Double
    ) -> [(text: String, offset: Double, duration: Double)] {
        let pieces = CommitmentMerger.clauses(of: text)
        let totalChars = max(1, text.count)
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0.2
        let safeOffset = offset.isFinite ? max(0, offset) : 0
        var output: [(text: String, offset: Double, duration: Double)] = []
        var searchStart = text.startIndex
        var fallbackCursor = 0
        for piece in pieces {
            let range = text.range(of: piece, range: searchStart..<text.endIndex)
            let lowerChars: Int
            let upperChars: Int
            if let range {
                lowerChars = text.distance(from: text.startIndex, to: range.lowerBound)
                upperChars = text.distance(from: text.startIndex, to: range.upperBound)
                searchStart = range.upperBound
            } else {
                lowerChars = fallbackCursor
                upperChars = min(totalChars, fallbackCursor + piece.count)
            }
            fallbackCursor = upperChars
            let start = safeOffset + safeDuration * Double(lowerChars) / Double(totalChars)
            let length = max(0.05, safeDuration * Double(max(0, upperChars - lowerChars)) / Double(totalChars))
            output.append((piece, start, length))
        }
        return output
    }

    /// 已处理过的转写。手机重复回传同一段时用来挡掉，
    /// 否则每重连一次，「我答应了什么」就会多出一条一模一样的承诺。
    func hasProcessed(segmentID: String) -> Bool {
        utterances.contains { $0.segmentFile == segmentID }
    }
}
