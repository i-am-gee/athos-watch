import AVFoundation
import Foundation
import WatchConnectivity

/// 手表侧的蓝牙通道。
///
/// 职责只有「把录好的段交给手机」和「把手机回的转写收进来」。
/// 判断谁答应了、答应到什么程度，不在这里——那是 `CommitmentLedger` 的事。
///
/// 为什么不做成「录一段发一段」：手表被系统挂起、蓝牙断开、手机没装 App，
/// 这些都太常见了。所以发送是**幂等补发**：每次调用都扫一遍 Segments 目录，
/// 把没发过的按时间正序补上。实时发送和开机补发共用同一条代码路径，
/// 不存在「只有在线时录的那些才传得过去」这种半残状态。
/// 最近一次落地回执的处理结果，只供界面表达「接收了什么、保留了原件、还是清理失败」。
/// 不参与任何传输或删除决策——删除授权仍然只在 `handle(_:)` 的回执核验分支里。
enum ReceiptOutcome: Equatable {
    case landed
    case keptLocal
    case mismatch
    case purgeFailed
}

struct ReceiptEvent: Equatable {
    let outcome: ReceiptOutcome
    let at: Date
    let segmentID: String?
}

@MainActor
final class WatchLink: NSObject, ObservableObject {

    static let shared = WatchLink()

    @Published private(set) var isActivated = false
    @Published private(set) var isReachable = false
    /// 还没送达手机的段数，底部那行小字用
    @Published private(set) var pendingCount = 0
    @Published private(set) var lastNote: String?
    /// 最近一次落地回执结果（只读展示，v2.4.0）。
    @Published private(set) var lastReceipt: ReceiptEvent?
    /// 每次因「手机已收下」而删除本地段，这个数就 +1。
    /// 录音列表用它触发重载——删除发生在后台回调里，视图不会自己知道。
    @Published private(set) var purgeRevision = 0
    /// 已搬到手机的段数，界面上用来回答「现在还留着几段」
    @Published private(set) var purgedCount = 0

    /// 手机确认收下后，是否删掉手表上的原件。
    ///
    /// 默认开：音频已经在手机里存了完整副本，手表留着只是白占空间——
    /// 一块 64GB 的表和一台 512GB 的手机，该把冷数据放哪边没有悬念。
    /// 留了一个关掉的开关，因为在排查「手机那边到底存下来了没有」时，
    /// 有人会想两边对照着听。
    var autoPurgeLanded: Bool {
        get {
            UserDefaults.standard.object(forKey: purgeKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: purgeKey)
            objectWillChange.send()
        }
    }

    private let purgeKey = "athos.link.purgeLanded"

    /// 手机回传一段转写。在 `didReceiveUserInfo` 里同步回调。
    /// 返回 false 表示这段转写没能可靠落盘（账本写失败/回滚），手机收到 ok:false 后改走排队通道重发。
    var onTranscript: ((TranscriptEnvelope) -> Bool)?

    /// 手机下发的动作（确认 / 放弃 / 完成）
    var onCommand: ((LinkCommand) -> Void)?

    private let sentKey = "athos.link.sentSegments"
    private var sent: Set<String> {
        didSet { UserDefaults.standard.set(Array(sent), forKey: sentKey) }
    }

    /// 交出去的时刻。只记「已发送」是不够的：`markSent` 在 `transferFile`
    /// 返回时就打勾，而文件真的落到手机磁盘上是后面的事，手机落了盘还要回执。
    /// 缺时间戳就无法判断「这个勾还新鲜吗」——实测正是 3 段音频因此永久卡死。
    private let sentAtKey = "athos.link.sentAt"
    private var sentAt: [String: Date] {
        didSet { UserDefaults.standard.set(sentAt.mapValues { $0.timeIntervalSince1970 }, forKey: sentAtKey) }
    }

    private override init() {
        sent = Set(UserDefaults.standard.stringArray(forKey: sentKey) ?? [])
        let stamps = UserDefaults.standard.dictionary(forKey: sentAtKey) as? [String: Double] ?? [:]
        sentAt = stamps.mapValues { Date(timeIntervalSince1970: $0) }
        super.init()
    }

    // MARK: 生命周期

    func activate() {
        guard WCSession.isSupported() else {
            lastNote = "这台设备不支持蓝牙直连"
            LinkLog.write("手表：WCSession 不支持")
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        LinkLog.write("手表：activate() 已调用，state=\(session.activationState.rawValue)")
    }

    // MARK: 发送

    /// 扫一遍目录，把没发过的段按时间正序补发给手机。
    /// 返回本次排进队列的段数。
    @discardableResult
    func syncPending() -> Int {
        let session = WCSession.default
        guard session.activationState == .activated else {
            LinkLog.write("同步：session 未激活（state=\(session.activationState.rawValue)），本次跳过")
            recount()
            return 0
        }

        // 先把「交出去很久却没回执」的段撤回，再列目录——
        // 顺序反了的话，这一轮就会把它们当成已发送直接跳过。
        // 180 秒：正常回执几秒内就到，超过这个时长还没有回执基本可判定没送到。
        // 不能设太长——上一版 600 秒，真机上「发出去没回执」的段要干等 10 分钟。
        reviveStaleSends(olderThan: 180)

        let files = ((try? FileManager.default.contentsOfDirectory(
            at: SegmentInfo.directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var queued = 0
        LinkLog.write("同步：目录 \(SegmentInfo.directory.lastPathComponent) 共 \(files.count) 个 m4a，已记录 \(sent.count) 个")
        for url in files {
            let name = url.lastPathComponent
            guard !sent.contains(name) else { continue }
            let eligible = SegmentSendPolicy.isEligible(
                isWriting: SegmentFilePolicy.isActivelyWriting(url),
                isRecovery: SegmentFilePolicy.isRecoverable(url)
            )
            guard eligible else {
                LinkLog.write("同步：跳过受保护文件 \(name)")
                continue
            }
            // 手机端要按这个 id 建 utterance，两边对不上就永远合并不了
            guard let info = readInfo(url) else {
                LinkLog.write("同步：跳过读不出元数据的段 \(name)")
                continue
            }
            guard let envelope = LinkPayload.envelope(info) else {
                LinkLog.write("同步：\(name) 编码失败")
                continue
            }
            var metadata = envelope
            metadata[LinkKey.kind] = LinkKey.segmentKind

            // 小段直接塞进消息体，大段才走文件通道。
            // 详见 `LinkKey.smallPayloadLimit`：一句话的音频只有十几 KB，
            // 排队通道反而更绕，即时通道一次就能送到。
            let bytes = (try? Data(contentsOf: url))?.count ?? 0
            if bytes <= LinkKey.smallPayloadLimit, let audio = try? Data(contentsOf: url) {
                var dict = metadata
                dict[LinkKey.audio] = audio
                deliver(dict, name: name, size: bytes, via: session)
            } else {
                // transferFile 返回的句柄带 `progress`——这是整个链路里唯一能知道
                // 「正在传多少、传了几成」的地方。接收方没有对应 API，所以进度
                // 必须由手表这边推过去（见 `publishTransfer`）。
                let transfer = session.transferFile(url, metadata: metadata)
                activeTransfers[name] = transfer
                transferBytes[name] = bytes
                LinkLog.write("同步：文件通道 \(name)  \(bytes / 1024)KB")
                markSent(name)
                startProgressTicker()
            }

            queued += 1
            LinkLog.write(String(
                format: "同步：排队 %@  %.1fs %dKB",
                name, info.duration, info.bytes / 1024
            ))
        }

        if queued > 0 {
            lastNote = "已交给手机 \(queued) 段"
        }
        recount()
        // 不管有没有新排队：这一轮可能刚把上一段传完，需要把「还剩几段」
        // 或 idle 状态推给手机，否则手机上的进度会停在旧数字上。
        publishTransfer(force: false)
        return queued
    }

    // MARK: 传输进度

    /// 发送中的文件通道句柄（段 id → 句柄）。系统在后台替我们搬字节，
    /// 但只要 App 没被挂起，`progress` 就会跟着涨——本机录音时正好有后台会话。
    private var activeTransfers: [String: WCSessionFileTransfer] = [:]
    private var transferBytes: [String: Int] = [:]
    private var progressTimer: Timer?
    private var lastTransferPublishAt = Date.distantPast
    private var lastPublishedTransfer: TransferStatus?

    /// 和账本快照共用的 applicationContext（property list 字典）。
    /// 两个 key 必须一起写：只带进度会把账本冲掉，只带账本会把进度冲掉。
    private var context: [String: Any] = [:]

    private func pushContext() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        do {
            try session.updateApplicationContext(context)
        } catch {
            LinkLog.write("推送上下文失败：\(DiagnosticLogParser.errorCode(error))")
        }
    }

    private func currentTransferStatus() -> TransferStatus {
        let active = activeTransfers.sorted { $0.key < $1.key }
        let queued = pendingCount + active.count
        // 有已经出字节的就报它；全都在等通道就报第一段（phase=queued）。
        guard let (name, transfer) = active.first(where: { $0.value.progress.fractionCompleted > 0 }) ?? active.first else {
            return TransferStatus(segmentID: nil, sentBytes: 0, totalBytes: 0, fraction: 0,
                                  queued: queued, phase: .idle, at: Date())
        }
        let total = transferBytes[name] ?? Int(transfer.progress.totalUnitCount)
        let fraction = max(0, min(1, transfer.progress.fractionCompleted))
        return TransferStatus(
            segmentID: name,
            sentBytes: Int(Double(max(total, 0)) * fraction),
            totalBytes: max(total, 0),
            fraction: fraction,
            queued: queued,
            phase: fraction > 0 ? .sending : .queued,
            at: Date()
        )
    }

    private func startProgressTicker() {
        guard progressTimer == nil else { return }
        // 0.5 秒看一次；真发出去受 `publishTransfer` 的节流限制（变化≥1% 或 3 秒心跳）。
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickProgress() }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func tickProgress() {
        guard !activeTransfers.isEmpty else {
            progressTimer?.invalidate()
            progressTimer = nil
            // 全部交付完：推一条 idle（带剩余排队数），手机进度条随之收起
            publishTransfer(force: true)
            return
        }
        publishTransfer(force: false)
    }

    private func publishTransfer(force: Bool) {
        let status = currentTransferStatus()
        let now = Date()
        if !force, let last = lastPublishedTransfer,
           last.phase == status.phase,
           last.segmentID == status.segmentID,
           last.queued == status.queued,
           abs(last.fraction - status.fraction) < 0.01,
           now.timeIntervalSince(lastTransferPublishAt) < 3 {
            return
        }
        lastPublishedTransfer = status
        lastTransferPublishAt = now
        guard let data = LinkPayload.pack(status) else { return }
        context[LinkKey.transfer] = data
        pushContext()
    }

    /// 送一条带音频的字典消息。
    ///
    /// 手机可达时用 `sendMessage` 并要求回执——只有收到回执才算送达。
    /// 这不是为了好看：`transferUserInfo` 在手表模拟器上会立刻回调
    /// 「传输完成」却根本不到手机（手机端日志里连 `handleIncomingUserInfo` 都没有），
    /// 如果拿它当送达依据，录音就会静默丢在「已发送」里再也不重试。
    private func deliver(_ dict: [String: Any], name: String, size: Int, via session: WCSession) {
        guard session.isReachable else {
            session.transferUserInfo(dict)
            LinkLog.write("同步：排队通道 \(name)  \(size / 1024)KB")
            markSent(name)
            return
        }
        session.sendMessage(dict, replyHandler: { reply in
            Task { @MainActor in
                // 回执内容必须看。手机写盘失败时会回 ok=false——以前这里用 `_` 忽略，
                // 一律当成功，于是那段音频被标成已发送、准备删除，两边都不留。
                if (reply["ok"] as? Bool) == true {
                    LinkLog.write("同步：即时通道送达 \(name)")
                    self.markSent(name)
                } else {
                    // 不标已发送，也不转排队通道：排队通道会立刻标记送达并掩盖失败。
                    // 留在这个集合外，下次 syncPending 会再试一次。
                    LinkLog.write("同步：即时通道被手机拒收 \(name) → 保留待重发")
                }
            }
        }, errorHandler: { error in
            Task { @MainActor in
                LinkLog.write("同步：即时通道失败 \(name) → \(DiagnosticLogParser.errorCode(error))，改排队")
                session.transferUserInfo(dict)
                self.markSent(name)
            }
        })
        LinkLog.write("同步：即时通道 \(name)  \(size / 1024)KB")
    }

    private func markSent(_ name: String) {
        guard !sent.contains(name) else { return }
        sent.insert(name)
        sentAt[name] = Date()
        recount()
    }

    /// 交出去超过 `seconds` 还没等到落地回执的，撤回「已发送」，下一轮重新发。
    ///
    /// 回执是唯一的送达证据：`transferFile` 只能证明手机收到了临时文件，
    /// 证明不了它写进了自己的目录。手机侧写盘失败时不会发回执，手表这边
    /// 如果不设超时，这段音频就永远停在「已发送」，既不重发也不删除。
    private func reviveStaleSends(olderThan seconds: TimeInterval) {
        let now = Date()
        var revived: [String] = []
        // 老版本留下的勾没有时间戳，无法证明新鲜度——一律撤回重发一次。
        // 这次卡死的三段时间就是这种「有勾无时间」的历史残留。
        for name in Array(sent) where sentAt[name] == nil {
            sent.remove(name)
            revived.append(name)
        }
        for (name, at) in sentAt where now.timeIntervalSince(at) > seconds {
            if sent.remove(name) != nil { revived.append(name) }
            sentAt.removeValue(forKey: name)
        }
        guard !revived.isEmpty else { return }
        LinkLog.write("同步：\(revived.count) 段超过 \(Int(seconds / 60)) 分钟无回执，撤回已发送 → \(revived.joined(separator: ","))")
        recount()
    }

    // MARK: 落地即删

    /// 手机已收下这一段，删掉手表上的原件。
    ///
    /// 只删音频和 sidecar，不动账本：账本里那条 utterance 早就把文本和
    /// 时间戳存下来了，回放靠 `segmentFile` 这个名字去手机端找文件。
    @discardableResult
    func purge(_ identifier: String) -> Bool {
        let audio = SegmentInfo.directory.appendingPathComponent(identifier)

        // 最终删除入口：经 `SegmentAutoPurge` 再核对写入/恢复保护（P0-01 / P0-R3-01），
        // 音频删除成功后清理 sidecar 与 `.recovery` 标记。
        switch SegmentAutoPurge.purge(audioURL: audio) {
        case .blocked:
            LinkLog.write("删除跳过 \(identifier)：文件仍在写入或待恢复")
            return false
        case .failed:
            LinkLog.write("删除失败 \(identifier)")
            return false
        case .missing:
            // 已经删过了。回执重复到达很常见——`sendMessage` 成功之后，
            // 兜底的 `transferUserInfo` 可能还是送到了。不当成错误处理，
            // 只把 sent 里的残渣清掉，免得 pending 计数永远减不下去。
            if sent.remove(identifier) != nil {
                sentAt.removeValue(forKey: identifier)
                recount()
            }
            return false
        case .purged:
            break
        }

        sent.remove(identifier)
        sentAt.removeValue(forKey: identifier)
        purgedCount += 1
        purgeRevision += 1
        lastNote = "已搬到手机，本地删除"
        LinkLog.write("删除：\(identifier) 已由手机落盘确认")
        recount()
        // 落盘回执会消掉本地原件：排队的段数少了一段，顺手同步给手机
        publishTransfer(force: false)
        return true
    }

    /// 把一个段推给手机。`transferFile` 不要求对端在线，
    /// 手机会在可达时收到——这正是我们要的语义，所以这里不判断 reachable。
    private func readInfo(_ url: URL) -> SegmentDescriptor? {
        // 保护优先级最高，先于任何时间启发式：正在写的 `.writing` 与待恢复的
        // `.recovery` 都不进入自动发送、手动批量同步（P0-01 / P0-R3-01）。
        //
        // 切片按 10 分钟收尾后，同一片会长时间开着而不被修改（会议里大段静默时
        // 根本不写盘）。下面那条「mtime 闲置 5 分钟以上就当残留补发」会因此误判：
        // 把没有 moov 的活文件发出去，手机打开失败，收到落地回执后手表还会删原件。
        let eligible = SegmentSendPolicy.isEligible(
            isWriting: SegmentFilePolicy.isActivelyWriting(url),
            isRecovery: SegmentFilePolicy.isRecoverable(url)
        )
        guard eligible else {
            return nil
        }

        let sidecar = url.deletingPathExtension().appendingPathExtension("json")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        if let data = try? Data(contentsOf: sidecar),
           let info = try? LinkPayload.decoder.decode(SegmentInfo.self, from: data) {
            return SegmentDescriptor(
                id: url.lastPathComponent,
                startedAt: info.startedAt,
                duration: info.duration,
                // sidecar 的字节数可能是 0（收尾时取属性失败），发出去会让手机校验失败：
                // 退回到此刻文件的实际大小（R05）。
                bytes: info.bytes > 0 ? info.bytes : size,
                digest: TranscriptFingerprint.file(at: url),
                sessionID: info.sessionID,
                sequence: info.sequence,
                wallEndedAt: info.wallEndedAt,
                schemaVersion: info.schemaVersion
            )
        }

        // 到这儿说明 sidecar 不存在。`SegmentWriter.close()` 的顺序是先 compact
        // 再写 sidecar，所以「没有 sidecar」= 这一段还没收尾，很可能正在写入。
        // 正在写的 m4a 没有 moov，发出去就是一段打不开的残 file——而手机只要
        // 写盘成功就会回落地回执，手表收到回执立刻删原件，音频就这么没了。
        // 实测 23:19 那段 336KB 正是如此：手机报「识别失败：Cannot Open」。
        // 因此只有「很久没被改过」的才当作强杀残留补发。
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        let idleSeconds = modified.map { Date().timeIntervalSince($0) }
        // 只有真正无保护标记的历史强杀残留（无 JSON、无 `.writing`、无 `.recovery`）
        // 才继续按原有 300 秒策略补发（P0-R3-01）。
        guard SegmentSendPolicy.shouldOfferLegacyResidue(idleSeconds: idleSeconds) else { return nil }

        // sidecar 没写出来（上一次被强杀）也不能把这段永远留在手表里：
        // 从文件名和文件本身恢复出可用的元数据，照发。
        guard let started = SegmentInfo.date(fromFileName: url.lastPathComponent) else { return nil }
        guard let file = try? AVAudioFile(forReading: url) else {
            // 连时长都读不出来，说明这段本身就是坏的（moov 没落盘）。
            // 仍然发出去：手机端可以从文件头解，解不出也会记一条失败日志，
            // 总比在手表里悄悄占着空间好。
            return SegmentDescriptor(
                id: url.lastPathComponent,
                startedAt: started,
                duration: 0,
                bytes: size,
                digest: TranscriptFingerprint.file(at: url)
            )
        }
        let rate = file.processingFormat.sampleRate
        return SegmentDescriptor(
            id: url.lastPathComponent,
            startedAt: started,
            duration: rate > 0 ? Double(file.length) / rate : 0,
            bytes: size,
            digest: TranscriptFingerprint.file(at: url)
        )
    }

    private func recount() {
        // 正在写入（`.writing`）与待恢复（`.recovery`）的切片都还不能发送，
        // 不计入「待发送」——与 syncPending() 的发送口径一致（P1-05 / P0-R3-01）。
        let all = ((try? FileManager.default.contentsOfDirectory(
            at: SegmentInfo.directory, includingPropertiesForKeys: nil
        )) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .filter {
                SegmentSendPolicy.isEligible(
                    isWriting: SegmentFilePolicy.isActivelyWriting($0),
                    isRecovery: SegmentFilePolicy.isRecoverable($0)
                )
            }
            .map(\.lastPathComponent)
        pendingCount = all.filter { !sent.contains($0) }.count
    }

    // MARK: 推送结论

    /// 把账本快照推给手机。
    ///
    /// 用 `updateApplicationContext` 而不是 `sendMessage`：它只保留最新一份，
    /// 手机在后台、没解锁、没戴表都无所谓——下次激活时拿到的一定是当前状态。
    /// `sendMessage` 在对端不可达时直接失败，账本这种「只要最新」的数据没必要受那个限制。
    /// `sequence` 是手表账本提交序号：成功落盘一次 +1，手机端据此忽略重复/乱序快照。
    func push(
        _ ledger: CommitmentLedger,
        sequence: Int = 0,
        ledgerID: UUID? = nil,
        acknowledgedCommandID: UUID? = nil,
        acknowledgedCommandIDs: [UUID] = [],
        commandReceipts: [CommandReceipt] = []
    ) {
        push(ledger, sequence: sequence, ledgerID: ledgerID,
             acknowledgedCommandID: acknowledgedCommandID,
             acknowledgedCommandIDs: acknowledgedCommandIDs,
             commandReceipts: commandReceipts,
             supportedActions: LinkCapability.watchSupportedActions,
             protocolVersion: LinkCapability.currentProtocolVersion,
             writable: true)
    }

    func push(
        _ ledger: CommitmentLedger,
        sequence: Int = 0,
        ledgerID: UUID? = nil,
        acknowledgedCommandID: UUID? = nil,
        acknowledgedCommandIDs: [UUID] = [],
        commandReceipts: [CommandReceipt] = [],
        supportedActions: [String] = LinkCapability.watchSupportedActions,
        protocolVersion: Int = LinkCapability.currentProtocolVersion,
        writable: Bool = true
    ) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            LinkLog.write("推送：session 未激活，快照留在本地")
            return
        }
        var snapshot = ledger.snapshot
        // 顺手告诉手机「这边还压着几段」。手机界面上那句
        // 「手表上还有 3 段在排队」就是从这里来的。
        snapshot.pendingSegments = pendingCount
        snapshot.extractionPolicyVersion = 1
        snapshot.ledgerSequence = sequence
        snapshot.ledgerID = ledgerID
        snapshot.acknowledgedCommandID = acknowledgedCommandID
        snapshot.acknowledgedCommandIDs = acknowledgedCommandIDs
        snapshot.commandReceipts = commandReceipts
        snapshot.supportedCommandActions = supportedActions
        snapshot.commandProtocolVersion = protocolVersion
        snapshot.ledgerWritable = writable
        guard let data = LinkPayload.pack(snapshot) else { return }
        // 不直接写 [payload: data]：那样会把同一上下文里的传输进度冲掉
        context[LinkKey.payload] = data
        pushContext()
        LinkLog.write("推送：\(ledger.commitments.count) 条承诺 → 手机")
    }

    // MARK: 接收

    /// 返回是否处理成功。即时通道的 reply 用它当 ok：账本落盘失败时不能回 ok:true，
    /// 否则手机把一次并未保存的修订当成已确认（N08）。
    @discardableResult
    fileprivate func handle(_ userInfo: [String: Any]) -> Bool {
        guard let data = userInfo[LinkKey.payload] as? Data else {
            LinkLog.write("收到一条消息，但没有 payload")
            return false
        }
        // 同一条字典通道里跑两种消息：先试转写，再试指令。
        // 分成两条 key 也行，但那样一改协议就要动两端的 key 表，反而更容易错。
        if let transcript = LinkPayload.unpack(data, as: TranscriptEnvelope.self) {
            LinkLog.write("收到转写 \(transcript.segmentID)  \(transcript.chunks.count) 段  engine=\(transcript.engine)")
            let ok = onTranscript?(transcript) ?? false
            lastNote = ok ? "手机回了 \(transcript.chunks.count) 段" : "转写未保存成功，等待手机重发"
            return ok
        }
        if let receipt = LinkPayload.unpack(data, as: LandedReceipt.self) {
            LinkLog.write("收到落地回执 \(receipt.segmentID)  \(receipt.bytes / 1024)KB")
            // 回执是删除原件的唯一授权：核验逻辑统一在 `ReceiptPolicy`（纯逻辑，可测）——
            // 正字节数、本地字节数一致、内容指纹一致（无指纹/不符一律保留，N07/F03/G02）；
            // 字节与指纹都匹配但原件仍在写入或待恢复时也保留（P0-R3-01）。
            let audio = SegmentInfo.directory.appendingPathComponent(receipt.segmentID)
            let verdict = ReceiptPolicy.verdict(
                audioURL: audio,
                receiptBytes: receipt.bytes,
                receiptDigest: receipt.digest,
                autoPurge: autoPurgeLanded
            )
            switch verdict {
            case .invalidBytes:
                LinkLog.write("回执字节数无效 \(receipt.segmentID)，保留原件")
                lastNote = "回执字节数无效，保留本地原件"
                lastReceipt = ReceiptEvent(outcome: .mismatch, at: Date(), segmentID: receipt.segmentID)
                return false
            case .sizeMismatch:
                LinkLog.write("回执字节数与本地不符 \(receipt.segmentID)，保留原件")
                lastNote = "回执不符，保留本地原件"
                lastReceipt = ReceiptEvent(outcome: .mismatch, at: Date(), segmentID: receipt.segmentID)
                return false
            case .digestMissingOrMismatch:
                LinkLog.write("回执内容指纹缺失或不符 \(receipt.segmentID)，保留本地原件")
                lastNote = "回执内容不符，保留本地原件"
                lastReceipt = ReceiptEvent(outcome: .mismatch, at: Date(), segmentID: receipt.segmentID)
                return false
            case .protectedLocal:
                LinkLog.write("回执已核验 \(receipt.segmentID)，但本地原件受保护（写入中或待恢复），保留原件")
                lastNote = "回执已核验，原件受保护，保留本地"
                lastReceipt = ReceiptEvent(outcome: .keptLocal, at: Date(), segmentID: receipt.segmentID)
                return true
            case .keptByPreference:
                lastNote = "已到手机，本地保留"
                lastReceipt = ReceiptEvent(outcome: .keptLocal, at: Date(), segmentID: receipt.segmentID)
                LinkLog.write("落地回执收到，但自动清理已关闭")
                return true
            case .purgeAllowed:
                guard purge(receipt.segmentID) else {
                    lastNote = "清理失败，保留本地原件"
                    lastReceipt = ReceiptEvent(outcome: .purgeFailed, at: Date(), segmentID: receipt.segmentID)
                    return false
                }
                lastReceipt = ReceiptEvent(outcome: .landed, at: Date(), segmentID: receipt.segmentID)
                return true
            }
        }
        if let command = LinkPayload.unpack(data, as: LinkCommand.self) {
            LinkLog.write("收到指令 \(command.action.rawValue)")
            onCommand?(command)
            return true
        }
        LinkLog.write("收到 \(data.count) 字节，既不是转写也不是指令")
        return false
    }
}

// MARK: - WCSessionDelegate

extension WatchLink: WCSessionDelegate {

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.isActivated = activationState == .activated
            self.isReachable = session.isReachable
            if let error {
                LinkLog.write("激活失败：\(DiagnosticLogParser.errorCode(error))")
            } else {
                LinkLog.write("激活完成 state=\(activationState.rawValue) reachable=\(session.isReachable)")
            }
            // 激活完成时 reachable 往往还是 false，要一秒左右才变 true。
            // 这一刻就发会走排队通道——而排队通道在手表模拟器上不会真的投递，
            // 段会进黑洞并且被标记成「已发送」。等两秒，绝大多数情况都能走即时通道。
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self.syncPending()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.isReachable = session.isReachable
            LinkLog.write("可达性变化 reachable=\(session.isReachable)")
            if session.isReachable { self.syncPending() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let copied = userInfo
        Task { @MainActor in _ = self.handle(copied) }
    }

    /// 即时通道。手机回传转写时走这条，必须回执——
    /// 手机靠回执判断「手表到底收下了没有」，没收下就改走排队通道。
    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let copied = message
        Task { @MainActor in
            let ok = self.handle(copied)
            replyHandler(["ok": ok])
        }
    }

    /// 文件通道的发送结果。
    ///
    /// 这里原来完全没有实现——只处理了字典通道的 `didFinish userInfoTransfer`。
    /// 于是走 `transferFile` 的段一旦失败，`sent` 里的勾没人撤，音频就再也不重发。
    /// 实测三段时间就是这么卡住的：手机侧报「文件不存在」，手表侧显示「已记录 3 个」。
    nonisolated func session(
        _ session: WCSession,
        didFinish fileTransfer: WCSessionFileTransfer,
        error: Error?
    ) {
        let raw = fileTransfer.file.metadata?[LinkKey.payload] as? Data
        let descriptor = raw.flatMap { LinkPayload.unpack($0, as: SegmentDescriptor.self) }
        let identifier = descriptor?.id ?? fileTransfer.file.fileURL.lastPathComponent
        Task { @MainActor in
            // 句柄用完就从字典里摘掉：进度条要切到下一段，或者推 idle
            self.activeTransfers.removeValue(forKey: identifier)
            self.transferBytes.removeValue(forKey: identifier)
            if let error {
                self.sent.remove(identifier)
                self.sentAt.removeValue(forKey: identifier)
                LinkLog.write("同步：文件通道失败 \(identifier) → \(DiagnosticLogParser.errorCode(error))，已撤回标记")
                self.recount()
            } else {
                // 只代表手机收到了临时文件，不代表它落了盘——落盘与否等回执。
                LinkLog.write("同步：文件通道交付 \(identifier)，等落地回执")
                self.recount()
            }
            self.publishTransfer(force: true)
        }
    }

    /// 发送结果。失败必须从「已发送」里摘掉，否则这段录音会被永久跳过——
    /// 排队时打勾、失败时不撤销，是这类同步最常见的一处静默丢数据。
    nonisolated func session(
        _ session: WCSession,
        didFinish userInfoTransfer: WCSessionUserInfoTransfer,
        error: Error?
    ) {
        let raw = userInfoTransfer.userInfo[LinkKey.payload] as? Data
        let descriptor = raw.flatMap { LinkPayload.unpack($0, as: SegmentDescriptor.self) }
        let identifier = descriptor?.id
        Task { @MainActor in
            if let error {
                if let identifier {
                    self.sent.remove(identifier)
                    self.sentAt.removeValue(forKey: identifier)
                }
                LinkLog.write("发送失败 \(identifier ?? "?")：\(DiagnosticLogParser.errorCode(error))")
                self.recount()
            } else {
                LinkLog.write("发送确认 \(identifier ?? "?")")
            }
        }
    }
}

extension WatchLink: WatchLinkTransport {}
