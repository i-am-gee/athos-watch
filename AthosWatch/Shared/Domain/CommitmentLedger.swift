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

    private(set) var commitments: [Commitment] = []
    private(set) var utterances: [Utterance] = []
    private(set) var decisions: [Decision] = []

    private var merger = CommitmentMerger()

    init(merger: CommitmentMerger = CommitmentMerger()) {
        self.merger = merger
    }

    // MARK: 写入

    /// 喂一句原话，返回这次判定的结果。所有后续状态都由这个结果推导。
    @discardableResult
    mutating func ingest(_ utterance: Utterance) -> MergeOutcome {
        utterances.append(utterance)
        // 一句里可能有两件事：逐子句判定，各自建各自的条目。
        // 仍然只把原句记一条 utterance，子句共享同一段音频与同一个时间点。
        let pieces = CommitmentMerger.clauses(of: utterance.text)
        if pieces.count > 1 {
            var last: MergeOutcome = .ignored(reason: "子句都没有产生条目")
            for piece in pieces {
                let one = Utterance(
                    segmentFile: utterance.segmentFile,
                    offsetInSegment: utterance.offsetInSegment,
                    duration: utterance.duration,
                    recordedAt: utterance.recordedAt,
                    speaker: utterance.speaker,
                    text: piece
                )
                utterances.append(one)
                let outcome = merger.merge(one, existing: commitments)
                apply(outcome, to: one)
                decisions.append(Decision(utterance: one, outcome: outcome, at: one.recordedAt))
                last = outcome
            }
            return last
        }

        let outcome = merger.merge(utterance, existing: commitments)
        apply(outcome, to: utterance)
        decisions.append(Decision(utterance: utterance, outcome: outcome, at: utterance.recordedAt))
        return outcome
    }

    /// 把一个判定结果落到账本上。抽出来是因为一句多任务的路径也要用它。
    private mutating func apply(_ outcome: MergeOutcome, to utterance: Utterance) {
        switch outcome {
        case .created(let commitment):
            commitments.append(commitment)

        case .dueUpdated(let id, let from, let to):
            if let index = commitments.firstIndex(where: { $0.id == id }) {
                commitments[index].apply(
                    .dueChanged(from: from, to: to),
                    at: utterance.recordedAt,
                    utteranceID: utterance.id
                )
            }

        case .confirmed(let id):
            if let index = commitments.firstIndex(where: { $0.id == id }) {
                commitments[index].apply(
                    .confirmed(by: .restated),
                    at: utterance.recordedAt,
                    utteranceID: utterance.id
                )
            }

        case .ignored:
            break
        }
    }

    /// 用户手点「确认」。这一步之后才允许写入提醒事项。
    mutating func confirm(_ id: UUID, at time: Date = Date()) {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return }
        commitments[index].apply(.confirmed(by: .user), at: time, utteranceID: nil)
    }

    mutating func setStatus(_ id: UUID, to status: CommitmentStatus, at time: Date = Date()) {
        guard let index = commitments.firstIndex(where: { $0.id == id }) else { return }
        let from = commitments[index].status
        guard from != status else { return }
        commitments[index].apply(.statusChanged(from: from, to: status), at: time, utteranceID: nil)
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
        commitment.revisions
            .sorted { $0.at < $1.at }
            .compactMap { revision in revision.utteranceID.flatMap(utterance(id:)) }
    }

    /// 「我答应了什么」的默认视图：我的、还活着的
    var myOpen: [Commitment] {
        commitments
            .filter(\.isOpenMine)
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    /// 对方提的、我还没回应
    var awaitingMyReply: [Commitment] {
        commitments.filter { !$0.promisor.isMe && $0.status == .needsConfirmation }
    }

    /// 我含糊说过的，等我点头
    var needsConfirmation: [Commitment] {
        commitments
            .filter(\.awaitingMyConfirmation)
            .sorted { $0.createdAt > $1.createdAt }
    }

    var completed: [Commitment] {
        commitments.filter { $0.status == .done }
    }
}

// MARK: - 跨端快照

extension CommitmentLedger {

    /// 手表算完，手机照着画。带上 utterances 是因为首页点开一条承诺要能回听原话——
    /// 只传结论的话，手机上那些播放键会全部变成空的。
    var snapshot: LedgerSnapshot {
        LedgerSnapshot(commitments: commitments, utterances: utterances, generatedAt: Date())
    }

    init(snapshot: LedgerSnapshot) {
        self.init()
        self.commitments = snapshot.commitments
        self.utterances = snapshot.utterances
    }

    /// 已处理过的转写。手机重复回传同一段时用来挡掉，
    /// 否则每重连一次，「我答应了什么」就会多出一条一模一样的承诺。
    func hasProcessed(segmentID: String) -> Bool {
        utterances.contains { $0.segmentFile == segmentID }
    }
}
