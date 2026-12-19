import Combine
import Foundation

/// 账本与手机之间最小的链路接口：手表端由 `WatchLink` 实现，回归测试注入替身。
@MainActor
protocol WatchLinkTransport: AnyObject {
    var onTranscript: ((TranscriptEnvelope) -> Bool)? { get set }
    var onCommand: ((LinkCommand) -> Void)? { get set }
    func push(
        _ ledger: CommitmentLedger,
        sequence: Int,
        ledgerID: UUID?,
        acknowledgedCommandID: UUID?,
        acknowledgedCommandIDs: [UUID],
        commandReceipts: [CommandReceipt]
    )

    /// 带能力协商字段的推送（快照里声明支持的命令与账本可写状态）。
    func push(
        _ ledger: CommitmentLedger,
        sequence: Int,
        ledgerID: UUID?,
        acknowledgedCommandID: UUID?,
        acknowledgedCommandIDs: [UUID],
        commandReceipts: [CommandReceipt],
        supportedActions: [String],
        protocolVersion: Int,
        writable: Bool
    )
}

extension WatchLinkTransport {
    /// 旧替身/旧实现默认忽略能力字段，保持既有回归可用。
    func push(
        _ ledger: CommitmentLedger,
        sequence: Int,
        ledgerID: UUID?,
        acknowledgedCommandID: UUID?,
        acknowledgedCommandIDs: [UUID],
        commandReceipts: [CommandReceipt],
        supportedActions: [String],
        protocolVersion: Int,
        writable: Bool
    ) {
        push(ledger, sequence: sequence, ledgerID: ledgerID,
             acknowledgedCommandID: acknowledgedCommandID,
             acknowledgedCommandIDs: acknowledgedCommandIDs,
             commandReceipts: commandReceipts)
    }
}

/// 手表端的承诺账本。
///
/// 这是整套产品的判断中枢：手机只把「这段录音说了什么字」送回来，
/// 「谁答应了、答应到什么程度、后来有没有变」全部在手表上算完，
/// 手机拿到的是结论快照。
///
/// 为什么判断放在手表而不是手机：
///   1. 判断用的是 `Shared/Domain` 里那套纯规则，两端都有，放哪都能跑；
///   2. 但原话和录音只在手表上——判断离数据近，就不需要为了「改期能不能对上」
///      把整份历史倒来倒去；
///   3. 手机不在身边时（跑步、开会没带手机），手表仍然能立刻算出「我刚答应了什么」。
/// 最近一次成功落账的转写事件（只存在于内存，供界面表达「已收到部分/完整转写」）。
/// 重启后退回保守说明，不持久化、不写入账本协议。
struct TranscriptUIEvent: Equatable {
    let segmentID: String
    let revision: Int?
    let complete: Bool?
    let receivedAt: Date
}

@MainActor
final class WatchLedger: ObservableObject {

    static let shared = WatchLedger()

    @Published private(set) var ledger = CommitmentLedger()
    @Published private(set) var lastNote: String?
    @Published private(set) var lastIngestAt: Date?
    /// 最近一次被折叠/跳过/回滚的修订不得出现在这里（只在真正落盘后写入）。
    @Published private(set) var lastTranscriptAccepted: TranscriptUIEvent?
    /// 最近一次转写落账失败的时刻（失败后界面提示「转写暂未保存，等待手机重发」）。
    @Published private(set) var lastTranscriptFailureAt: Date?

    private let storeURL: URL
    /// 每段录音已经应用到账本的转写版本。旧稿被整片跳过的根因就在这里：
    /// 只要 `hasProcessed(segmentID)` 为真，之后所有补转完成的新稿都进不来。
    private let revisionsURL: URL
    private let link: any WatchLinkTransport
    /// 账本实例标识：重装/换表后 UUID 空间不再相同，手机端据此重建提醒基线。
    private(set) var ledgerInstanceID = UUID()
    /// 最近处理的手机指令标识：随下一次快照回执，手机据此结束「正在同步」。
    private var lastHandledCommandID: UUID?
    /// 最近处理的指令集合与明确结果：并发多条指令时手机逐条结束，不被单字段覆盖（P1-07/P2-04）。
    private var recentCommandIDs: [UUID] = []
    private var recentCommandReceipts: [CommandReceipt] = []
    private static let receiptLimit = 12

    /// 手动创建来源的持久索引：即使回执窗口滚动、重启或延迟重放，同一待办也不会重复创建承诺。
    private struct ManualSourceRecord: Codable, Equatable {
        let sourceActionID: UUID
        let commitmentID: UUID
        let commandID: UUID
        let fingerprint: String
        let createdAt: Date
    }
    private var manualSources: [ManualSourceRecord] = []

    private var appliedRevisions: [String: Int] = [:]
    /// 已成功处理过的录音段（含完整静默空稿——它没有原话，但版本幂等仍要保住）。
    private var processedSegments: Set<String> = []
    /// 本地来源索引（修订对账 + 用户纠正保护），不进入快照。
    private var extractionIndex: [ExtractionRecord] = []
    /// 成功落盘的提交序号，随快照下发给手机用于忽略乱序快照。
    private(set) var ledgerSequence: Int = 0
    /// `ledger.json` 是否真的从磁盘解出来了。没解出来时不能拿 `transcriptRevisions.json`
    /// 来拒收修订——否则账本丢了、版本号还在，修订会被永久跳过。
    private var ledgerLoaded = false
    /// 账本文件读不出且备份也失败、或旧版本文件隔离失败时为 false：
    /// 任何写入都必须拒绝，原文件原样保留（不能拿空账本/新数据覆盖历史）。
    private var ledgerWritable = true

    init(directory: URL? = nil, link: (any WatchLinkTransport)? = nil) {
        let base = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.storeURL = base.appendingPathComponent("ledger.json")
        self.revisionsURL = base.appendingPathComponent("transcriptRevisions.json")
        #if canImport(WatchConnectivity)
        self.link = link ?? WatchLink.shared
        #else
        guard let link else { fatalError("WatchLedger 在此平台必须注入链路替身") }
        self.link = link
        #endif
        load()
        // 手机回的每一段转写都走这里。回调在 MainActor 上同步触发，
        // 所以界面上的「我刚才答应了什么」不需要等下一帧。
        // 返回 false 表示这次修订没能可靠落盘，手机收到后应改走排队通道重发。
        self.link.onTranscript = { [weak self] transcript in
            self?.ingest(transcript) ?? false
        }
        self.link.onCommand = { [weak self] command in
            self?.apply(command)
        }
    }

    private struct NewClause {
        let key: String
        let raw: String
        let parsed: ParsedPromise
        let start: Double
        let end: Double
    }

    // MARK: 读取

    /// 只读保护状态（源自现有 `ledgerWritable`，不改变持久化语义）。
    var isReadOnly: Bool { !ledgerWritable }

    /// 账本里全部承诺（含已完成 / 已移除 / 旧待确认归档），供本周复盘按共享口径统计。
    var allCommitments: [Commitment] { ledger.commitments }

    /// 是否收到过任何原话（用于空态区分「还没收到转写」与「收到但没发现承诺」）。
    var hasAnyUtterance: Bool { !ledger.utterances.isEmpty }

    /// 本人已完成的历史条目（空态「暂时没有待办」只据此判断，P2-01）。
    var hasMyDoneHistory: Bool {
        ledger.commitments.contains { $0.promisor.isMe && $0.status == .done }
    }

    /// 本人明确答应、正在进行中的承诺。
    var mine: [Commitment] { ledger.myOpen }

    func commitment(id: UUID) -> Commitment? {
        ledger.commitments.first { $0.id == id }
    }

    func title(for commitment: Commitment) -> String {
        if commitment.action.count >= 4 { return commitment.action }
        if let first = ledger.utterances(for: commitment).first { return first.text }
        return commitment.action
    }

    /// 承诺详情里「当时说的是」的原话文本，按时间正序。
    func utteranceTexts(for commitment: Commitment) -> [String] {
        ledger.utterances(for: commitment).map(\.text)
    }

    // MARK: 处理转写

    /// 一段转写进来，逐句判成承诺。返回这次内容是否已可靠保存（给手机的回执用）。
    ///
    /// 版本规则（v2.3.0）：
    ///   - 同一版本或更旧版本重复到达：丢弃（幂等，不重复建承诺）；
    ///   - 更高版本（补转/重转后的修订）：按句比对，只把账本里还没有的句子
    ///     新建成原话并参与判断；旧稿已有的原话与承诺 UUID 都保留；
    ///     若完整新稿推翻旧句语义，仅撤销由该句自动产生且无其他支持的结论；
    ///   - 旧版手机不带 revision 的消息按 legacy 处理：不占用第 1 版，账本已有该段则跳过。
    @discardableResult
    func ingest(_ transcript: TranscriptEnvelope) -> Bool {
        let id = transcript.segmentID
        let incoming = transcript.revision
        let recorded = appliedRevisions[id] ?? 0
        let processed = ledger.hasProcessed(segmentID: id) || processedSegments.contains(id)
        let decision = TranscriptRevisionGate.decide(incoming: incoming, recorded: recorded, processed: processed)
        switch decision {
        case .skipSameOrOlder:
            LinkLog.write("账本：\(id) rev\(incoming ?? 0) ≤ 已应用 rev\(recorded)，跳过")
            return true
        case .skipLegacyProcessed:
            LinkLog.write("账本：\(id) 旧协议已处理过，跳过")
            return true
        case .skipStaleLegacy:
            LinkLog.write("账本：\(id) 已应用 rev\(recorded)，忽略更旧的旧协议消息")
            return true
        case .applyNew, .applyRevision:
            break
        }
        // 旧协议（无版本号）视为 legacy：不写进 appliedRevisions，不占用第 1 版。
        let revision = incoming ?? 0
        let isRevision = decision == .applyRevision

        // 直接保存提交前的值副本：快照不含 decisions，回滚会丢运行时判定历史（R12）。
        let before = ledger
        let beforeRevisions = appliedRevisions
        let beforeProcessed = processedSegments
        let beforeIndex = extractionIndex
        let beforeSequence = ledgerSequence
        var created = 0
        var updated = 0
        var ignored = 0
        var added = 0
        var skipped = 0
        var reconciled = 0

        if !isRevision {
            for chunk in transcript.chunks {
                let text = chunk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }

                // 时间用「段起点 + 段内偏移」，不是转写回来的时刻。
                // 改期判断靠的就是这个顺序：先说周五、十分钟后改周一，
                // 如果两句都盖成同一个时间戳，谁先谁后就丢了。
                let utterance = Utterance(
                    segmentFile: id,
                    offsetInSegment: chunk.start,
                    duration: chunk.duration,
                    recordedAt: transcript.startedAt.addingTimeInterval(chunk.start),
                    speaker: .me,
                    text: text
                )
                let result = ledger.ingestDetailed(utterance)
                created += result.createdCount
                updated += result.updatedCount
                ignored += result.ignoredCount
                appendExtractionRecords(from: result, segmentID: id, revision: revision,
                                        fallbackText: text)
            }
        } else {
            // 修订稿：新旧两侧都按「句」拆开、按字数分摊时间后再比对。
            // 旧稿是 chunk 级整段，直接拿整段时间去比会把长旧段里不同时间的重复短句吞掉
            // （N06）；同一段里已经拆分出来的旧句子（带独立时间）也同样适用。
            struct Seen {
                let raw: String
                let text: String
                let start: Double
                let end: Double
                let utteranceID: UUID?
            }
            var existing: [Seen] = ledger.utterances
                .filter { $0.segmentFile == id }
                .flatMap { utterance -> [Seen] in
                    let start = utterance.offsetInSegment.isFinite ? max(0, utterance.offsetInSegment) : 0
                    let duration = utterance.duration.isFinite && utterance.duration > 0 ? utterance.duration : 0.2
                    return Self.sentenceUnits(text: utterance.text, start: start, duration: duration).map { unit in
                        Seen(raw: unit.raw, text: unit.normalized, start: unit.start, end: unit.end,
                             utteranceID: utterance.id)
                    }
                }
            // 新稿按「句 + 子句」展开，既用于新增判定，也用于修订对账。
            // 整句被作用域排除（转述/假设/征询）的子句不进入对账证据（P1-03）。
            let clauseParser = PromiseParser()
            var newClauses: [NewClause] = []
            for chunk in transcript.chunks {
                let chunkStart = chunk.start.isFinite ? max(0, chunk.start) : 0
                let chunkDuration = chunk.duration.isFinite && chunk.duration > 0 ? chunk.duration : 0.2
                let groups = CommitmentMerger.sentenceClauseGroups(of: chunk.text)
                let placements = CommitmentLedger.clausePlacements(in: chunk.text, offset: chunkStart, duration: chunkDuration)
                for placement in placements {
                    let parent = groups.first { $0.clauses.contains(placement.text) }?.sentence
                    var parsed = clauseParser.parse(placement.text,
                                                    reference: transcript.startedAt.addingTimeInterval(placement.offset))
                    // 作用域排除的子句保留在证据里（用于识别问句/征询替换），但不算“仍然存在”或独立支持。
                    if let parent, let reason = PromiseParser.scopeExclusion(for: parent),
                       parsed.intent == .commitment || parsed.intent == .selfReminder {
                        parsed.exclusionReason = reason
                        parsed.intent = .unknown
                    }
                    newClauses.append(NewClause(
                        key: ExtractionRecord.semanticKey(for: placement.text),
                        raw: placement.text,
                        parsed: parsed,
                        start: placement.offset,
                        end: placement.offset + placement.duration
                    ))
                }
                for piece in Self.sentenceUnits(text: chunk.text, start: chunkStart, duration: chunkDuration) {
                    guard !piece.normalized.isEmpty else { continue }
                    let key = piece.normalized
                    let pieceDuration = max(0.05, piece.end - piece.start)
                    let parsedPiece = clauseParser.parse(piece.raw,
                                                         reference: transcript.startedAt.addingTimeInterval(piece.start))
                    // 用户已亲手完成/移除的同一来源：只抑制同一动作，不吞掉同段新出现的独立事项（P1-04）。
                    if suppressesResolvedPiece(parsed: parsedPiece, start: piece.start, end: piece.end,
                                               segmentID: id, revision: revision) {
                        let utterance = Utterance(
                            segmentFile: id,
                            offsetInSegment: piece.start,
                            duration: pieceDuration,
                            recordedAt: transcript.startedAt.addingTimeInterval(piece.start),
                            speaker: .me,
                            text: piece.raw
                        )
                        ledger.appendIgnoredUtterance(utterance)
                        extractionIndex.append(ExtractionRecord(
                            segmentID: id,
                            revision: revision,
                            utteranceID: utterance.id,
                            start: piece.start,
                            end: piece.end,
                            semanticKey: key,
                            commitmentID: nil,
                            decision: .ignored,
                            userOverridden: false,
                            reconciledRevision: nil
                        ))
                        existing.append(Seen(raw: piece.raw, text: key, start: piece.start, end: piece.end,
                                         utteranceID: utterance.id))
                        skipped += 1
                        continue
                    }
                    let duplicates = existing.filter { seen in
                        let overlap = max(0, min(seen.end, piece.end) - max(seen.start, piece.start))
                        let shorter = min(seen.end - seen.start, piece.end - piece.start)
                        guard shorter > 0, overlap / shorter >= 0.5 else { return false }
                        // 只对语义键（保留问号）完全相同的句子去重；否定/疑问不同不吞（P1-03）。
                        return seen.text == key
                    }
                    // 历史原话去重只在旧证据仍有效时跳过；已撤销的 A 段再次陈述时允许重新建立支持（FIX23）。
                    let hasOpenEvidence = duplicates.contains { seen in
                        guard let uid = seen.utteranceID else { return false }
                        return extractionIndex.contains { record in
                            record.utteranceID == uid
                                && record.segmentID == id
                                && record.revision < revision
                                && record.reconciledRevision == nil
                                && !record.userOverridden
                                && [.created, .supported, .rescheduled, .corrected].contains(record.decision)
                        }
                    }
                    if hasOpenEvidence {
                        skipped += 1
                        continue
                    }
                    let utterance = Utterance(
                        segmentFile: id,
                        offsetInSegment: piece.start,
                        duration: pieceDuration,
                        recordedAt: transcript.startedAt.addingTimeInterval(piece.start),
                        speaker: .me,
                        text: piece.raw
                    )
                    added += 1
                    existing.append(Seen(raw: piece.raw, text: key, start: piece.start, end: piece.end,
                                         utteranceID: utterance.id))
                    let result = ledger.ingestDetailed(utterance)
                    created += result.createdCount
                    updated += result.updatedCount
                    ignored += result.ignoredCount
                    appendExtractionRecords(from: result, segmentID: id, revision: revision,
                                            fallbackText: piece.raw)
                }
            }
            let hasContent = transcript.chunks.contains {
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            if let incoming, incoming > 0 {
                reconciled = reconcileRevision(
                    segmentID: id,
                    incoming: incoming,
                    newClauses: newClauses,
                    complete: transcript.complete,
                    gaps: transcript.gaps,
                    hasContent: hasContent,
                    chunks: transcript.chunks,
                    startedAt: transcript.startedAt
                )
            }
        }

        // 账本、版本号、来源索引与提交序号在同一次原子写盘里提交（R01）。
        if let incoming {
            appliedRevisions[id] = incoming
        }
        processedSegments.insert(id)
        ledgerSequence += 1
        guard persist() else {
            ledger = before
            appliedRevisions = beforeRevisions
            processedSegments = beforeProcessed
            extractionIndex = beforeIndex
            ledgerSequence = beforeSequence
            lastNote = "本次修订未保存"
            lastTranscriptFailureAt = Date()
            LinkLog.write("账本：\(id) rev\(revision) 写入失败，已回滚且不推送快照")
            return false
        }
        lastIngestAt = Date()
        lastTranscriptAccepted = TranscriptUIEvent(
            segmentID: id,
            revision: incoming,
            complete: transcript.complete,
            receivedAt: Date()
        )
        let summary = isRevision
            ? "修订 rev\(revision) · 补入 \(added) 句 · 跳过 \(skipped) 句 · 新 \(created) 条 · 更新 \(updated) 条 · 取代 \(reconciled) 条"
            : "新 \(created) · 改 \(updated) · 略 \(ignored)"
        lastNote = isRevision ? "修订 rev\(revision) +\(added) 句" : "新 \(created) · 改 \(updated) · 略 \(ignored)"
        LinkLog.write("账本：\(id) → \(summary)")
        push()
        return true
    }

    /// 把一次 ingest 的全部子句写入本地来源索引。
    private func appendExtractionRecords(
        from result: CommitmentLedger.IngestResult,
        segmentID: String,
        revision: Int,
        fallbackText: String
    ) {
        for record in result.records {
            let text = ledger.utterance(id: record.utteranceID)?.text ?? fallbackText
            let settlement: (UUID?, ExtractionRecord.Decision)
            switch record.outcome {
            case .created(let commitment):
                settlement = (commitment.id, .created)
            case .dueUpdated(let commitmentID, _, _):
                settlement = (commitmentID, .rescheduled)
            case .supported(let commitmentID):
                settlement = (commitmentID, .supported)
            case .confirmed(let commitmentID):
                settlement = (commitmentID, .rescheduled)
            case .ignored:
                settlement = (nil, .ignored)
            }
            extractionIndex.append(ExtractionRecord(
                segmentID: segmentID,
                revision: revision,
                utteranceID: record.utteranceID,
                start: record.start,
                end: record.end,
                semanticKey: ExtractionRecord.semanticKey(for: text),
                commitmentID: settlement.0,
                decision: settlement.1,
                userOverridden: false,
                reconciledRevision: nil
            ))
        }
    }

    /// 修订稿中被用户已处理过的来源：同段、时间重叠则不再重新生成承诺（P1-04）。
    private func suppressesResolvedPiece(
        parsed: ParsedPromise,
        start: Double,
        end: Double,
        segmentID: String,
        revision: Int
    ) -> Bool {
        guard parsed.exclusionReason == nil,
              parsed.intent == .commitment || parsed.intent == .selfReminder else { return false }
        let incomingAction = CommitmentMerger().normalizedAction(parsed.action)
        guard !incomingAction.isEmpty else { return false }
        return extractionIndex.contains { record in
            guard record.segmentID == segmentID,
                  record.userOverridden,
                  record.revision < revision,
                  let id = record.commitmentID,
                  let commitment = ledger.commitment(id: id) else { return false }
            let oldAction = CommitmentMerger().normalizedAction(commitment.action)
            guard CommitmentMerger().isSameAction(oldAction, incomingAction) else { return false }
            let overlap = max(0, min(record.end, end) - max(record.start, start))
            let shorter = min(max(0.05, record.end - record.start), max(0.05, end - start))
            return shorter > 0 && overlap / shorter >= 0.5
        }
    }

    /// 新稿是否可靠覆盖了旧原话的时间范围（P0-01）。
    private func covers(_ record: ExtractionRecord, chunks: [TranscriptChunk]) -> Bool {
        let recordStart = record.start
        let recordEnd = max(record.start + 0.05, record.end)
        var intervals: [(Double, Double)] = []
        for chunk in chunks {
            guard !chunk.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let start = chunk.start.isFinite ? max(0, chunk.start) : 0
            let duration = chunk.duration.isFinite && chunk.duration > 0 ? chunk.duration : 0.05
            let end = start + duration
            let lower = max(recordStart, start)
            let upper = min(recordEnd, end)
            if upper > lower { intervals.append((lower, upper)) }
        }
        guard !intervals.isEmpty else { return false }
        intervals.sort { $0.0 < $1.0 }
        var total = 0.0
        var currentStart = intervals[0].0
        var currentEnd = intervals[0].1
        for interval in intervals.dropFirst() {
            if interval.0 <= currentEnd {
                currentEnd = max(currentEnd, interval.1)
            } else {
                total += currentEnd - currentStart
                currentStart = interval.0
                currentEnd = interval.1
            }
        }
        total += currentEnd - currentStart
        return total / max(0.05, recordEnd - recordStart) >= 0.5
    }

    /// 更完整的新修订稿到达后，对照来源索引处理被推翻/被纠正的旧自动结论。
    ///
    /// 优先级（P0-R01 / P0-R02 / P1-05）：
    ///   1. 完整稿且无缺口才参与对账；时间覆盖只是候选条件，不代表语义被推翻；
    ///   2. 独立支持证据（其他录音段的同一原话）先于纠正/恢复/撤销；
    ///   3. 同一动作的日期纠正保留原 UUID，连续纠正仍复用同一 UUID；
    ///   4. 只有语义上明确替换/否定/疑问，或完整稿是旧稿的删减子集，才撤销原承诺；
    ///   5. 无关文字、拆合句、局部空白一律保留原账。
    private func reconcileRevision(
        segmentID: String,
        incoming: Int,
        newClauses: [NewClause],
        complete: Bool?,
        gaps: [TranscriptGap]?,
        hasContent: Bool,
        chunks: [TranscriptChunk],
        startedAt: Date
    ) -> Int {
        guard complete == true, (gaps ?? []).isEmpty, hasContent else { return 0 }
        let merger = CommitmentMerger()
        let evidenceDecisions: [ExtractionRecord.Decision] = [.created, .supported, .rescheduled, .corrected]
        var reconciled = 0

        func overlapRatio(_ record: ExtractionRecord, _ clause: NewClause) -> Double {
            let overlap = max(0, min(record.end, clause.end) - max(record.start, clause.start))
            let shorter = min(max(0.05, record.end - record.start), max(0.05, clause.end - clause.start))
            return shorter > 0 ? overlap / shorter : 0
        }

        func overlapRatio(_ aStart: Double, _ aEnd: Double, _ bStart: Double, _ bEnd: Double) -> Double {
            let overlap = max(0, min(aEnd, bEnd) - max(aStart, bStart))
            let shorter = min(max(0.05, aEnd - aStart), max(0.05, bEnd - bStart))
            return shorter > 0 ? overlap / shorter : 0
        }

        func clauseStillPresent(_ record: ExtractionRecord) -> Bool {
            newClauses.contains { clause in
                guard clause.parsed.exclusionReason == nil,
                      !clause.parsed.isQuestion,
                      !clause.key.contains("？") else { return false }
                return record.matches(textKey: clause.key, start: clause.start, end: clause.end)
            }
        }

        // 独立支持：其他有效证据说的是同一句原话（A/B 两段各自独立说出同一承诺）。
        func independentSupport(excluding index: Int, record: ExtractionRecord, commitmentID: UUID) -> Bool {
            extractionIndex.indices.contains { otherIndex in
                guard otherIndex != index else { return false }
                let other = extractionIndex[otherIndex]
                guard other.commitmentID == commitmentID,
                      evidenceDecisions.contains(other.decision),
                      !other.userOverridden,
                      other.reconciledRevision == nil,
                      other.revision < incoming else { return false }
                let sameStatement = ExtractionRecord.textSimilarity(other.semanticKey, record.semanticKey) >= 0.8
                guard sameStatement else { return false }
                if other.segmentID != segmentID { return true }
                return newClauses.contains { clause in
                    guard clause.parsed.exclusionReason == nil, !clause.parsed.isQuestion else { return false }
                    return other.matches(textKey: clause.key, start: clause.start, end: clause.end)
                }
            }
        }

        // 完整稿是旧稿的删减子集：新稿每个子句都能在旧来源里找到（R-A12），
        // 否则视为无法可靠对应的新内容，保留原账（P0-R01）。
        func isSubsetOfOld() -> Bool {
            guard !newClauses.isEmpty else { return false }
            return newClauses.allSatisfy { clause in
                extractionIndex.contains { old in
                    old.segmentID == segmentID
                        && old.revision < incoming
                        && evidenceDecisions.contains(old.decision)
                        && old.matches(textKey: clause.key, start: clause.start, end: clause.end)
                }
            }
        }

        // 是否有可靠证据表明旧结论被替换：同一动作的改写/否定/疑问，或删减式子集。
        func reliableReplacement(for record: ExtractionRecord, commitment: Commitment) -> Bool {
            let oldAction = merger.normalizedAction(commitment.action)
            for clause in newClauses where overlapRatio(record, clause) >= 0.5 {
                let parsed = clause.parsed
                let newAction = merger.normalizedAction(parsed.action)
                let sameAction = !oldAction.isEmpty && !newAction.isEmpty
                    && (oldAction == newAction || merger.similarity(oldAction, newAction) >= 0.5)
                switch parsed.intent {
                case .negated, .question, .reported, .completedStatement:
                    if sameAction
                        || ExtractionRecord.textSimilarity(record.semanticKey, clause.key) >= 0.5 {
                        return true
                    }
                case .commitment, .selfReminder:
                    if parsed.exclusionReason == nil, sameAction { return true }
                default:
                    break
                }
            }
            return isSubsetOfOld()
        }

        // 1. 改回明确承诺：此前因修订被取代的本人承诺恢复同一 UUID；
        //    本次修订新建的重复条目被移除，并把新来源索引指回原 UUID（FIX24）。
        let restoreIndices = extractionIndex.indices.filter { index in
            let record = extractionIndex[index]
            guard record.segmentID == segmentID, record.revision < incoming,
                  record.decision == .created,
                  let id = record.commitmentID, !record.userOverridden,
                  let commitment = ledger.commitment(id: id),
                  commitment.promisor.isMe, commitment.status == .superseded else { return false }
            return newClauses.contains { clause in
                !clause.parsed.isQuestion && !clause.key.contains("？")
                    && record.matches(textKey: clause.key, start: clause.start, end: clause.end)
            }
        }
        for index in restoreIndices {
            guard let id = extractionIndex[index].commitmentID,
                  let commitment = ledger.commitment(id: id), commitment.status == .superseded else { continue }
            let record = extractionIndex[index]
            let targetAction = merger.normalizedAction(commitment.action)
            let duplicateIndex = extractionIndex.indices.last { candidateIndex in
                let candidate = extractionIndex[candidateIndex]
                guard candidate.segmentID == segmentID, candidate.revision == incoming,
                      candidate.decision == .created, let newID = candidate.commitmentID, newID != id,
                      let created = ledger.commitment(id: newID), created.promisor.isMe,
                      created.status == .active else { return false }
                let sameAction = merger.normalizedAction(created.action) == targetAction
                return sameAction && overlapRatio(record.start, record.end, candidate.start, candidate.end) >= 0.5
            }
            let duplicateID = duplicateIndex.flatMap { extractionIndex[$0].commitmentID }
            let restoreTime = startedAt.addingTimeInterval(record.start)
            if ledger.restoreSuperseded(of: id, at: restoreTime, utteranceID: record.utteranceID,
                                        replacing: duplicateID) {
                reconciled += 1
                for otherIndex in extractionIndex.indices
                where extractionIndex[otherIndex].commitmentID == id
                    && extractionIndex[otherIndex].revision < incoming
                    && extractionIndex[otherIndex].decision == .created {
                    extractionIndex[otherIndex].reconciledRevision = incoming
                }
                extractionIndex[index].reconciledRevision = incoming
                if let duplicateIndex {
                    // 新稿支持恢复后的同一条承诺，保持为有效的开放证据链。
                    extractionIndex[duplicateIndex].commitmentID = id
                    extractionIndex[duplicateIndex].reconciledRevision = nil
                }
            }
        }

        // 2. 其余候选逐条对账。
        let candidates = extractionIndex.indices.filter { index in
            let record = extractionIndex[index]
            return record.segmentID == segmentID
                && record.revision < incoming
                && evidenceDecisions.contains(record.decision)
                && record.commitmentID != nil
                && !record.userOverridden
                && record.reconciledRevision == nil
        }
        for index in candidates {
            guard extractionIndex[index].reconciledRevision == nil else { continue }
            let record = extractionIndex[index]
            guard let commitmentID = record.commitmentID,
                  let commitment = ledger.commitment(id: commitmentID),
                  commitment.promisor.isMe, commitment.status == .active else {
                extractionIndex[index].reconciledRevision = incoming
                continue
            }
            // 独立支持先于纠正/恢复/撤销：B 仍说周五时，不能只因 A 改成周六就改写原承诺。
            if independentSupport(excluding: index, record: record, commitmentID: commitmentID) {
                extractionIndex[index].reconciledRevision = incoming
                continue
            }
            if clauseStillPresent(record) { continue }
            guard covers(record, chunks: chunks) else { continue }
            let recordEnd = startedAt.addingTimeInterval(record.end)
            // 该承诺此后还有别的原话修订（独立改期/后来补充），不自动推翻。
            let hasLaterRevision = commitment.revisions.contains {
                $0.at > recordEnd.addingTimeInterval(0.5) && $0.utteranceID != record.utteranceID
            }
            guard !hasLaterRevision else { continue }

            // 真实改期证据被修订推翻：恢复上一个日期，并把该次改期标记失效（不计改期次数与复盘）。
            if record.decision == .rescheduled {
                if let revision = commitment.revisions.last(where: { $0.utteranceID == record.utteranceID }),
                   case .dueChanged(let from, _) = revision.change {
                    let later = commitment.revisions.contains { $0.at > recordEnd.addingTimeInterval(0.5) }
                    let restoreTime = ledger.utterance(id: record.utteranceID)?.recordedAt
                        ?? startedAt.addingTimeInterval(record.start)
                    if !later,
                       ledger.restoreDue(of: commitmentID, to: from, at: restoreTime,
                                         utteranceID: record.utteranceID) {
                        reconciled += 1
                    }
                }
                extractionIndex[index].reconciledRevision = incoming
                continue
            }

            // 同一动作、日期被识别纠正：保留原 UUID 更新到期时间；连续纠正继续沿用原 UUID。
            if record.decision == .created || record.decision == .corrected,
               let corrected = correctedDueMatch(for: record, commitment: commitment, segmentID: segmentID,
                                                 incoming: incoming) {
                let newRecord = extractionIndex[corrected.recordIndex]
                let correctionTime = ledger.utterance(id: newRecord.utteranceID)?.recordedAt
                    ?? startedAt.addingTimeInterval(newRecord.start)
                if ledger.correctDue(of: commitmentID, to: corrected.due, at: correctionTime,
                                     utteranceID: newRecord.utteranceID,
                                     replacing: corrected.newCommitmentID) {
                    extractionIndex[index].reconciledRevision = incoming
                    extractionIndex[corrected.recordIndex] = ExtractionRecord(
                        id: newRecord.id,
                        segmentID: newRecord.segmentID,
                        revision: newRecord.revision,
                        utteranceID: newRecord.utteranceID,
                        start: newRecord.start,
                        end: newRecord.end,
                        semanticKey: newRecord.semanticKey,
                        commitmentID: commitmentID,
                        decision: .corrected,
                        userOverridden: false,
                        reconciledRevision: nil
                    )
                    reconciled += 1
                    continue
                }
            }

            // 只有可靠替换才撤销；无关文字/局部空白保留原账。
            guard reliableReplacement(for: record, commitment: commitment) else { continue }
            let changeTime = startedAt.addingTimeInterval(record.start)
            if ledger.setStatus(commitmentID, to: .superseded, at: changeTime) {
                reconciled += 1
                extractionIndex[index].reconciledRevision = incoming
            }
        }
        return reconciled
    }

    /// 在本次修订新产生的记录里找「同一动作、新日期」的条目，用于保留原 UUID 的日期纠正。
    private func correctedDueMatch(
        for record: ExtractionRecord,
        commitment: Commitment,
        segmentID: String,
        incoming: Int
    ) -> (recordIndex: Int, newCommitmentID: UUID, due: Date?)? {
        let merger = CommitmentMerger()
        let oldAction = merger.normalizedAction(commitment.action)
        for index in extractionIndex.indices {
            let candidate = extractionIndex[index]
            guard candidate.segmentID == segmentID,
                  candidate.revision == incoming,
                  candidate.decision == .created,
                  candidate.reconciledRevision == nil,
                  let newID = candidate.commitmentID,
                  newID != commitment.id,
                  let created = ledger.commitment(id: newID),
                  created.status == .active,
                  created.due != commitment.due else { continue }
            let overlap = max(0, min(record.end, candidate.end) - max(record.start, candidate.start))
            let shorter = min(max(0.05, record.end - record.start), max(0.05, candidate.end - candidate.start))
            guard shorter > 0, overlap / shorter >= 0.5 else { continue }
            let newAction = merger.normalizedAction(created.action)
            let sameAction = oldAction == newAction || merger.similarity(oldAction, newAction) >= 0.75
            // 新句文本必须与旧句不同（确实是改口/纠正），且对象不相冲突、没有否定
            let partyConflict = commitment.promisee != nil && created.promisee != nil
                && commitment.promisee != created.promisee
            guard sameAction, !partyConflict,
                  candidate.semanticKey != record.semanticKey,
                  !candidate.semanticKey.contains("不"), !candidate.semanticKey.contains("没"),
                  !candidate.semanticKey.contains("？") else { continue }
            return (index, newID, created.due)
        }
        return nil
    }

    private struct SentenceUnit {
        let raw: String
        /// 保留疑问性质的语义键（与 ExtractionRecord 同源）
        let normalized: String
        let start: Double
        let end: Double
    }

    /// 把一段原话按句拆开、按字数比例分摊它在整片里的时间。
    /// 旧稿（chunk 级整段）与修订稿（拆句）都过这一层，保证去重的时间粒度一致。
    private static func sentenceUnits(text: String, start: Double, duration: Double) -> [SentenceUnit] {
        let pieces = ParagraphGrouper.splitSentences(text)
        let totalChars = max(1, text.count)
        let safeDuration = duration.isFinite && duration > 0 ? duration : 0.2
        var consumed = 0
        var output: [SentenceUnit] = []
        for piece in pieces {
            let raw = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = ExtractionRecord.semanticKey(for: raw)
            let chars = piece.count
            let lower = start + safeDuration * Double(consumed) / Double(totalChars)
            let length = max(0.05, safeDuration * Double(chars) / Double(totalChars))
            consumed += chars
            guard !normalized.isEmpty else { continue }
            output.append(SentenceUnit(raw: raw, normalized: normalized, start: lower, end: lower + length))
        }
        return output
    }

    // MARK: 动作

    /// 把一次账本改动 + 落盘 + 推送当成一个提交：落盘失败就回滚内存且不推送。
    @discardableResult
    private func commit(_ change: (inout CommitmentLedger) -> Void) -> Bool {
        let before = ledger
        let beforeIndex = extractionIndex
        let beforeSequence = ledgerSequence
        change(&ledger)
        ledgerSequence += 1
        guard persist() else {
            ledger = before
            extractionIndex = beforeIndex
            ledgerSequence = beforeSequence
            LinkLog.write("账本：写入失败，已回滚本次改动且不推送快照")
            return false
        }
        push()
        return true
    }

    /// 手机下发的动作。手表说了算，所以这里改完立刻回推一份新快照，
    /// 手机上的界面就是「点了之后确实变了」而不是「等下再说」。
    /// 每条指令都写入明确的 `CommandReceipt`（成功/过期/已处理/只读/不存在/保存失败），
    /// 同一批次多条指令各自对应自己的回执（P1-07 / P2-04）。
    func apply(_ command: LinkCommand) {
        lastHandledCommandID = command.commandID
        guard ledgerWritable else {
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .readOnly)
            }
            push()
            return
        }
        switch command.action {
        case .confirm:
            // 旧版本审批命令：解码兼容，但绝不激活历史待确认条目。
            LinkLog.write("账本：拒绝旧版确认指令，不激活历史待确认条目")
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected)
            }
            push()
        case .complete:
            applyExternal(command, action: .complete)
        case .drop:
            applyExternal(command, action: .dismiss)
        case .create:
            applyCreate(command)
        }
    }

    /// 手机从话题待办手动加入承诺：校验目标账本、载荷与来源去重后原子落账。
    private func applyCreate(_ command: LinkCommand) {
        guard let cmdID = command.commandID, let payload = command.createPayload else {
            LinkLog.write("账本：创建命令缺少命令标识或载荷，忽略并回推快照")
            push()
            return
        }
        // 新版 create 命令必须携带协议版本与目标账本实例（review P1-02）。
        guard command.protocolVersion == LinkCapability.currentProtocolVersion else {
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected,
                          reasonCode: "protocolUnsupported")
            push()
            return
        }
        guard let target = command.targetLedgerID else {
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected,
                          reasonCode: "missingTargetLedger")
            push()
            return
        }
        guard target == ledgerInstanceID else {
            LinkLog.write("账本：创建命令目标账本已失效，拒绝并回执")
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .expired, reasonCode: "ledgerChanged")
            push()
            return
        }
        let actionText = payload.action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !actionText.isEmpty, actionText.count <= 200 else {
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected, reasonCode: "invalidPayload")
            push()
            return
        }
        let fingerprint = Self.createRequestFingerprint(payload, actionText: actionText)

        // 1. 持久来源去重：同一来源或同一命令只创建一次。
        if let existing = manualSources.first(where: {
            $0.sourceActionID == payload.sourceActionID || $0.commandID == cmdID
        }) {
            if existing.fingerprint == fingerprint {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .success,
                              resolvedCommitmentID: existing.commitmentID)
            } else {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected,
                              resolvedCommitmentID: existing.commitmentID, reasonCode: "sourceConflict")
            }
            push()
            return
        }

        // 2. 账本里已经有同一承诺 ID。
        if let existing = ledger.commitment(id: command.commitmentID) {
            guard existing.isManual,
                  CommitmentLedger.normalizedManualAction(existing.action)
                    == CommitmentLedger.normalizedManualAction(actionText) else {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected,
                              resolvedCommitmentID: existing.id, reasonCode: "identityConflict")
                push()
                return
            }
            let beforeSources = manualSources
            manualSources.append(ManualSourceRecord(
                sourceActionID: payload.sourceActionID, commitmentID: existing.id,
                commandID: cmdID, fingerprint: fingerprint, createdAt: command.at
            ))
            if !persist() {
                manualSources = beforeSources
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .saveFailed)
                push()
                return
            }
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .success,
                          resolvedCommitmentID: existing.id)
            push()
            return
        }

        // 3. 已有相同动作且相同截止时间的进行中承诺：不重复创建，让手机关联到已有承诺。
        // 关联结果同样要持久化来源映射：否则该承诺完成/移除后重放同一命令会新建（review P1-04）。
        if let similar = ledger.matchingOpenMine(action: actionText, due: payload.due) {
            let beforeSources = manualSources
            manualSources.append(ManualSourceRecord(
                sourceActionID: payload.sourceActionID, commitmentID: similar.id,
                commandID: cmdID, fingerprint: fingerprint, createdAt: command.at
            ))
            if !persist() {
                manualSources = beforeSources
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .saveFailed)
                push()
                return
            }
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .alreadyHandled,
                          resolvedCommitmentID: similar.id, reasonCode: "similarExisting")
            push()
            return
        }

        // 4. 原子的账本 + 来源索引 + 提交序号落盘。
        let beforeLedger = ledger
        let beforeSequence = ledgerSequence
        let beforeSources = manualSources
        guard let created = ledger.createManual(
            id: command.commitmentID,
            action: actionText,
            due: payload.due,
            at: command.at
        ) else {
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .rejected,
                          reasonCode: "createFailed")
            push()
            return
        }
        manualSources.append(ManualSourceRecord(
            sourceActionID: payload.sourceActionID, commitmentID: created.id,
            commandID: cmdID, fingerprint: fingerprint, createdAt: command.at
        ))
        ledgerSequence += 1
        guard persist() else {
            ledger = beforeLedger
            ledgerSequence = beforeSequence
            manualSources = beforeSources
            LinkLog.write("账本：手动加入承诺写入失败，已回滚且不推送快照")
            recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .saveFailed)
            push()
            return
        }
        recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .success,
                      resolvedCommitmentID: created.id)
        lastNote = "已加入：\(title(for: created))"
        push()
    }

    /// 同一创建请求的规范化指纹：来源、正文、截止日（毫秒）、来源日与编辑版本。
    private static func createRequestFingerprint(
        _ payload: CreateCommitmentPayload,
        actionText: String
    ) -> String {
        let due = payload.due.map { String(millisecondStamp($0)) } ?? "-"
        let day = String(millisecondStamp(payload.sourceDay))
        return "\(payload.sourceActionID.uuidString)|\(CommitmentLedger.normalizedManualAction(actionText))|\(due)|\(day)|\(payload.sourceEditVersion)"
    }

    /// 与 `LinkPayload` 的毫秒时间戳编码对齐，避免跨端浮点舍入导致同一时刻被当作过期。
    private static func millisecondStamp(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func applyExternal(_ command: LinkCommand, action: PromiseAction) {
        lastHandledCommandID = command.commandID
        guard let latest = ledger.commitment(id: command.commitmentID) else {
            LinkLog.write("账本：指令目标不存在，忽略并回推快照")
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .notFound)
            }
            push()
            return
        }
        if let expectedVersion = command.expectedBusinessVersion,
           expectedVersion != latest.mutationVersion {
            LinkLog.write("账本：指令业务版本已过期，忽略并回推权威快照")
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .expired)
            }
            push()
            return
        }
        // 跨端传输按毫秒时间戳编码 Date，直接比 Double 会因除以 1000 的舍入误判过期。
        if let expected = command.expectedUpdatedAt {
            if Self.millisecondStamp(expected) != Self.millisecondStamp(latest.updatedAt) {
                LinkLog.write("账本：指令已过期（承诺在手机操作后已更新），忽略并回推权威快照")
                if let cmdID = command.commandID {
                    recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .expired)
                }
                push()
                return
            }
        } else if command.at.addingTimeInterval(0.5) < latest.updatedAt {
            // 旧版手机不带 expectedUpdatedAt：保守拒绝早于承诺最近更新的延迟指令。
            LinkLog.write("账本：旧版指令早于承诺最近更新，忽略并回推权威快照")
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .expired)
            }
            push()
            return
        }
        guard latest.promisor.isMe, latest.status == .active else {
            LinkLog.write("账本：指令 \(command.action.rawValue) 对当前状态 \(latest.status.rawValue) 不合法，忽略并回推快照")
            if let cmdID = command.commandID {
                recordReceipt(cmdID, commitmentID: command.commitmentID, outcome: .alreadyHandled)
            }
            push()
            return
        }
        let context = PromiseActionContext(id: latest.id, action: action, anchor: PromiseAnchor(latest))
        _ = perform(context, commandID: command.commandID)
    }

    /// 手表界面发起的承诺操作（完成 / 不是我答应的）。
    ///
    /// 操作上下文携带用户发起时看到的状态与主体；提交前既按**最新账本**校验
    /// 许可条件，也校验目标仍与用户确认时一致：过期详情页或已打开的确认框
    /// 不能用旧操作覆盖手机已经处理或刚完成的事项。无状态变化时不落盘、不推送、不报成功。
    @discardableResult
    func perform(_ context: PromiseActionContext) -> PromiseActionResult {
        perform(context, commandID: nil)
    }

    @discardableResult
    private func perform(_ context: PromiseActionContext, commandID: UUID?) -> PromiseActionResult {
        func finishReceipt(_ outcome: CommandReceipt.Outcome) {
            guard let commandID else { return }
            recordReceipt(commandID, commitmentID: context.id, outcome: outcome)
            push()
        }
        guard ledgerWritable else {
            finishReceipt(.readOnly)
            return .readOnly
        }
        guard let latest = ledger.commitment(id: context.id) else {
            finishReceipt(.notFound)
            return .alreadyHandled
        }
        guard context.anchor.matches(latest), PromiseActionPolicy.allows(context.action, on: latest) else {
            finishReceipt(.alreadyHandled)
            return .alreadyHandled
        }

        let before = ledger
        let beforeIndex = extractionIndex
        let beforeSequence = ledgerSequence
        guard let next = PromiseActionEngine.apply(context, to: before) else {
            finishReceipt(.alreadyHandled)
            return .alreadyHandled
        }
        guard let updated = next.commitment(id: context.id) else {
            finishReceipt(.alreadyHandled)
            return .alreadyHandled
        }

        ledger = next
        // 用户亲手处理过的来源，后续修订不得重新生成（R-A08）。
        for index in extractionIndex.indices where extractionIndex[index].commitmentID == context.id {
            extractionIndex[index].userOverridden = true
        }
        ledgerSequence += 1
        guard persist() else {
            ledger = before
            extractionIndex = beforeIndex
            ledgerSequence = beforeSequence
            LinkLog.write("账本：写入失败，已回滚本次改动且不推送快照")
            if commandID != nil {
                finishReceipt(.saveFailed)
            }
            return .saveFailed
        }
        if let commandID {
            recordReceipt(commandID, commitmentID: context.id, outcome: .success)
        }
        push()
        switch context.action {
        case .complete:
            lastNote = "已完成：\(title(for: updated))"
        case .dismiss:
            lastNote = "已移除：\(title(for: updated))"
        }
        return .performed
    }

    // MARK: 同步与持久化

    /// 把手表算出来的结论推给手机。手机端首页就是这份快照的镜像。
    func push() {
        link.push(ledger, sequence: ledgerSequence, ledgerID: ledgerInstanceID,
                  acknowledgedCommandID: lastHandledCommandID,
                  acknowledgedCommandIDs: recentCommandIDs,
                  commandReceipts: recentCommandReceipts,
                  supportedActions: LinkCapability.watchSupportedActions,
                  protocolVersion: LinkCapability.currentProtocolVersion,
                  writable: !isReadOnly)
    }

    private func recordReceipt(
        _ commandID: UUID,
        commitmentID: UUID,
        outcome: CommandReceipt.Outcome,
        resolvedCommitmentID: UUID? = nil,
        reasonCode: String? = nil
    ) {
        let receipt = CommandReceipt(
            commandID: commandID, commitmentID: commitmentID, outcome: outcome,
            resolvedCommitmentID: resolvedCommitmentID, reasonCode: reasonCode
        )
        recentCommandReceipts.removeAll { $0.commandID == commandID }
        recentCommandReceipts.append(receipt)
        if recentCommandReceipts.count > Self.receiptLimit {
            recentCommandReceipts.removeFirst(recentCommandReceipts.count - Self.receiptLimit)
        }
        recentCommandIDs.removeAll { $0 == commandID }
        recentCommandIDs.append(commandID)
        if recentCommandIDs.count > Self.receiptLimit {
            recentCommandIDs.removeFirst(recentCommandIDs.count - Self.receiptLimit)
        }
    }

    /// 返回是否真的写进了 `ledger.json`。调用方靠它决定能不能推进版本号/推送快照。
    @discardableResult
    private func persist() -> Bool {
        guard ledgerWritable else {
            LinkLog.write("账本：ledger.json 处于保护状态（读取/备份失败），拒绝覆盖")
            return false
        }
        // 账本内容、版本号、来源索引与提交序号写进同一个文件、同一次原子替换（R01）。
        let stored = StoredLedger(
            snapshot: ledger.snapshot,
            appliedRevisions: appliedRevisions,
            formatVersion: 2,
            extractionIndex: extractionIndex,
            ledgerSequence: ledgerSequence,
            processedSegments: Array(processedSegments).sorted(),
            ledgerID: ledgerInstanceID,
            manualSources: manualSources
        )
        guard let data = LinkPayload.pack(stored) else {
            LinkLog.write("账本：ledger.json 序列化失败")
            return false
        }
        do {
            try data.write(to: storeURL, options: .atomic)
            return true
        } catch {
            LinkLog.write("账本：ledger.json 写入失败 → \(DiagnosticLogParser.errorCode(error))")
            return false
        }
    }

    /// 当前磁盘格式（v2.5.0 起）：账本、已应用版本号、来源索引与提交序号在同一个 JSON 文件里，
    /// 一次原子写盘一起生效或一起不生效（R01）。旧格式（纯 LedgerSnapshot）与
    /// v2.3.0/v2.4.0 的 formatVersion 2 文件（无新字段）仍能解码。
    private struct StoredLedger: Codable {
        let snapshot: LedgerSnapshot
        var appliedRevisions: [String: Int]?
        var formatVersion: Int?
        var extractionIndex: [ExtractionRecord]?
        var ledgerSequence: Int?
        var processedSegments: [String]?
        var ledgerID: UUID?
        var manualSources: [ManualSourceRecord]?
    }

    /// 校验版本号只保留账本里确实有对应原话或处理记录的段。
    private func validRevisions(_ map: [String: Int]) -> [String: Int] {
        let valid = map.filter { ledger.hasProcessed(segmentID: $0.key) || processedSegments.contains($0.key) }
        if valid.count != map.count {
            LinkLog.write("账本：丢弃 \(map.count - valid.count) 条账本中已不存在的版本记录")
        }
        return valid
    }

    /// 把旧版本文件改名隔离（同目录 rename）。文件本来不存在算成功。
    private func quarantineRevisions(reason: String) -> Bool {
        guard FileManager.default.fileExists(atPath: revisionsURL.path) else { return true }
        let stamp = Int(Date().timeIntervalSince1970)
        let suffix = UUID().uuidString.prefix(8)
        let stale = revisionsURL.deletingLastPathComponent()
            .appendingPathComponent("transcriptRevisions.\(reason)-\(stamp)-\(suffix).json")
        do {
            try FileManager.default.moveItem(at: revisionsURL, to: stale)
            LinkLog.write("账本：旧版本文件已隔离为 \(stale.lastPathComponent)")
            return true
        } catch {
            LinkLog.write("账本：隔离 transcriptRevisions.json 失败 → \(DiagnosticLogParser.errorCode(error))")
            return false
        }
    }

    /// 保留一份带时间戳和随机后缀的账本备份（不删除之前的备份，也不同秒重名）。
    private func backupLedger(_ raw: Data) -> String? {
        let name = "ledger.recovery-backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
        let backup = storeURL.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try raw.write(to: backup, options: .withoutOverwriting)
            return name
        } catch {
            LinkLog.write("账本：ledger.json 备份失败 → \(DiagnosticLogParser.errorCode(error))")
            return nil
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            // 全新安装没有账本：这是正常状态，不是恢复失败。
            ledgerLoaded = true
            ledgerWritable = true
            return
        }
        if let data = try? Data(contentsOf: storeURL) {
            if let stored = LinkPayload.unpack(data, as: StoredLedger.self) {
                ledger = CommitmentLedger(snapshot: stored.snapshot)
                ledgerLoaded = true
                ledgerWritable = true
                processedSegments = Set(stored.processedSegments ?? [])
                extractionIndex = stored.extractionIndex ?? []
                ledgerSequence = stored.ledgerSequence ?? 0
                manualSources = stored.manualSources ?? []
                let upgradedID = stored.ledgerID == nil
                ledgerInstanceID = stored.ledgerID ?? UUID()
                appliedRevisions = validRevisions(stored.appliedRevisions ?? [:])
                if upgradedID {
                    // 旧包装账本缺少实例 ID：立即落盘，避免首次业务提交前反复重启产生不同实例（P0-R03）。
                    _ = persist()
                }
                // 新格式已成为唯一权威来源，旧版本文件不再需要；隔离防止混淆。
                _ = quarantineRevisions(reason: "stale")
                LinkLog.write("账本：从磁盘恢复 \(stored.snapshot.commitments.count) 条承诺，已应用版本 \(appliedRevisions.count) 条，来源记录 \(extractionIndex.count) 条")
                return
            }
            if let snapshot = LinkPayload.unpack(data, as: LedgerSnapshot.self) {
                // 旧格式账本：先读旧版本文件并按账本过滤，再迁移成新格式一次写入。
                ledger = CommitmentLedger(snapshot: snapshot)
                ledgerLoaded = true
                ledgerWritable = true
                processedSegments = Set(snapshot.utterances.map(\.segmentFile))
                extractionIndex = []
                ledgerSequence = 0
                if FileManager.default.fileExists(atPath: revisionsURL.path) {
                    // 区分「不存在」与「存在但读不出/解不开」：后者不能当空版本表迁移，
                    // 否则版本历史丢失且旧文件会被隔离（F05）。本次进入只读保护等待恢复。
                    guard let revisionData = try? Data(contentsOf: revisionsURL),
                          let map = LinkPayload.unpack(revisionData, as: [String: Int].self) else {
                        ledgerLoaded = true
                        ledgerWritable = false
                        LinkLog.write("账本：旧版本文件存在但无法读取，保留旧格式与版本文件，禁止写入")
                        return
                    }
                    appliedRevisions = map.filter { ledger.hasProcessed(segmentID: $0.key) || processedSegments.contains($0.key) }
                }
                if persist() {
                    _ = quarantineRevisions(reason: "migrated")
                    LinkLog.write("账本：旧格式已迁移（\(snapshot.commitments.count) 条承诺 / \(appliedRevisions.count) 条版本）")
                } else {
                    // 迁移写失败：旧账本与旧版本文件保持原样，下次启动重试；
                    // 本次仍按已过滤的版本运行，并禁止推进任何未保存的版本。
                    LinkLog.write("账本：旧格式迁移写入失败，保留旧文件，下次启动重试")
                }
                return
            }
        }
        // 账本存在但读不出/解不开：先备份原文件。备份成功才有资格用空账本继续；
        // 备份失败（或连读都读不到）就进入保护状态，绝不覆盖原账本（N01）。
        if let raw = try? Data(contentsOf: storeURL), let name = backupLedger(raw) {
            ledgerLoaded = false
            ledgerWritable = true
            appliedRevisions = [:]
            processedSegments = []
            extractionIndex = []
            ledgerSequence = 0
            // 旧版本文件一律隔离：恢复后的账本是空的，残留版本号若被读到会挡住修订（R01）。
            if !quarantineRevisions(reason: "stale") {
                ledgerWritable = false
                LinkLog.write("账本：ledger.json 已备份为 \(name)，但旧版本文件无法隔离，禁止覆盖原账本")
                return
            }
            LinkLog.write("账本：ledger.json 无法解码，已备份为 \(name)，本次从空账本开始")
        } else {
            ledgerLoaded = false
            ledgerWritable = false
            appliedRevisions = [:]
            processedSegments = []
            extractionIndex = []
            ledgerSequence = 0
            LinkLog.write("账本：ledger.json 无法读取且备份失败，禁止写入原账本")
        }
    }
}
