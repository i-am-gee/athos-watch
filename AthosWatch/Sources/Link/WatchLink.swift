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
@MainActor
final class WatchLink: NSObject, ObservableObject {

    static let shared = WatchLink()

    @Published private(set) var isActivated = false
    @Published private(set) var isReachable = false
    /// 还没送达手机的段数，底部那行小字用
    @Published private(set) var pendingCount = 0
    @Published private(set) var lastNote: String?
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
    var onTranscript: ((TranscriptEnvelope) -> Void)?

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
                session.transferFile(url, metadata: metadata)
                LinkLog.write("同步：文件通道 \(name)  \(bytes / 1024)KB")
                markSent(name)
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
        return queued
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
                LinkLog.write("同步：即时通道失败 \(name) → \(error.localizedDescription)，改排队")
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
        let sidecar = audio.deletingPathExtension().appendingPathExtension("json")

        guard FileManager.default.fileExists(atPath: audio.path) else {
            // 已经删过了。回执重复到达很常见——`sendMessage` 成功之后，
            // 兜底的 `transferUserInfo` 可能还是送到了。不当成错误处理，
            // 只把 sent 里的残渣清掉，免得 pending 计数永远减不下去。
            if sent.remove(identifier) != nil {
                sentAt.removeValue(forKey: identifier)
                recount()
            }
            return false
        }

        do {
            try FileManager.default.removeItem(at: audio)
        } catch {
            LinkLog.write("删除失败 \(identifier)：\(error.localizedDescription)")
            return false
        }
        try? FileManager.default.removeItem(at: sidecar)

        sent.remove(identifier)
        sentAt.removeValue(forKey: identifier)
        purgedCount += 1
        purgeRevision += 1
        lastNote = "已搬到手机，本地删除"
        LinkLog.write("删除：\(identifier) 已由手机落盘确认")
        recount()
        return true
    }

    /// 把一个段推给手机。`transferFile` 不要求对端在线，
    /// 手机会在可达时收到——这正是我们要的语义，所以这里不判断 reachable。
    private func readInfo(_ url: URL) -> SegmentDescriptor? {
        // 「正在写」占位优先级最高，先于任何时间启发式。
        //
        // 切片按 10 分钟收尾后，同一片会长时间开着而不被修改（会议里大段静默时
        // 根本不写盘）。下面那条「mtime 闲置 5 分钟以上就当残留补发」会因此误判：
        // 把没有 moov 的活文件发出去，手机打开失败，收到落地回执后手表还会删原件。
        guard !FileManager.default.fileExists(atPath: url.appendingPathExtension("writing").path) else {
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
                bytes: info.bytes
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
        let idleSeconds = modified.map { Date().timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        guard idleSeconds > 300 else { return nil }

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
                bytes: size
            )
        }
        let rate = file.processingFormat.sampleRate
        return SegmentDescriptor(
            id: url.lastPathComponent,
            startedAt: started,
            duration: rate > 0 ? Double(file.length) / rate : 0,
            bytes: size
        )
    }

    private func recount() {
        let all = ((try? FileManager.default.contentsOfDirectory(
            at: SegmentInfo.directory, includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension == "m4a" }.map(\.lastPathComponent)
        pendingCount = all.filter { !sent.contains($0) }.count
    }

    // MARK: 推送结论

    /// 把账本快照推给手机。
    ///
    /// 用 `updateApplicationContext` 而不是 `sendMessage`：它只保留最新一份，
    /// 手机在后台、没解锁、没戴表都无所谓——下次激活时拿到的一定是当前状态。
    /// `sendMessage` 在对端不可达时直接失败，账本这种「只要最新」的数据没必要受那个限制。
    func push(_ ledger: CommitmentLedger) {
        let session = WCSession.default
        guard session.activationState == .activated else {
            LinkLog.write("推送：session 未激活，快照留在本地")
            return
        }
        var snapshot = ledger.snapshot
        // 顺手告诉手机「这边还压着几段」。手机界面上那句
        // 「手表上还有 3 段在排队」就是从这里来的。
        snapshot.pendingSegments = pendingCount
        guard let data = LinkPayload.pack(snapshot) else { return }
        do {
            try session.updateApplicationContext([LinkKey.payload: data])
            LinkLog.write("推送：\(ledger.commitments.count) 条承诺 → 手机")
        } catch {
            LinkLog.write("推送失败：\(error.localizedDescription)")
        }
    }

    // MARK: 接收

    fileprivate func handle(_ userInfo: [String: Any]) {
        guard let data = userInfo[LinkKey.payload] as? Data else {
            LinkLog.write("收到一条消息，但没有 payload")
            return
        }
        // 同一条字典通道里跑两种消息：先试转写，再试指令。
        // 分成两条 key 也行，但那样一改协议就要动两端的 key 表，反而更容易错。
        if let transcript = LinkPayload.unpack(data, as: TranscriptEnvelope.self) {
            LinkLog.write("收到转写 \(transcript.segmentID)  \(transcript.chunks.count) 段  engine=\(transcript.engine)")
            lastNote = "手机回了 \(transcript.chunks.count) 段"
            onTranscript?(transcript)
            return
        }
        if let receipt = LinkPayload.unpack(data, as: LandedReceipt.self) {
            LinkLog.write("收到落地回执 \(receipt.segmentID)  \(receipt.bytes / 1024)KB")
            if autoPurgeLanded {
                purge(receipt.segmentID)
            } else {
                lastNote = "已到手机，本地保留"
                LinkLog.write("落地回执收到，但自动清理已关闭")
            }
            return
        }
        if let command = LinkPayload.unpack(data, as: LinkCommand.self) {
            LinkLog.write("收到指令 \(command.action.rawValue)")
            onCommand?(command)
            return
        }
        LinkLog.write("收到 \(data.count) 字节，既不是转写也不是指令")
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
                LinkLog.write("激活失败：\(error.localizedDescription)")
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
        Task { @MainActor in self.handle(copied) }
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
            self.handle(copied)
            replyHandler(["ok": true])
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
            if let error {
                self.sent.remove(identifier)
                self.sentAt.removeValue(forKey: identifier)
                LinkLog.write("同步：文件通道失败 \(identifier) → \(error.localizedDescription)，已撤回标记")
                self.recount()
            } else {
                // 只代表手机收到了临时文件，不代表它落了盘——落盘与否等回执。
                LinkLog.write("同步：文件通道交付 \(identifier)，等落地回执")
            }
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
                LinkLog.write("发送失败 \(identifier ?? "?")：\(error.localizedDescription)")
                self.recount()
            } else {
                LinkLog.write("发送确认 \(identifier ?? "?")")
            }
        }
    }
}
