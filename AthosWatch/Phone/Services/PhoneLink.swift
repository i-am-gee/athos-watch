import AVFoundation
import Foundation
import WatchConnectivity

/// 手机侧的蓝牙通道。
///
/// 它只做两件事，且刻意不做第三件事：
///   1. 收下手表发来的音频段，落到 `Documents/Inbox/`；
///   2. 调系统语音识别转成文字，按句回传手表。
///
/// **不做的**：判断谁答应了什么。那一步在手表上算——
/// 手机只是个「识字的人」，读完把字念回给手表，结论由手表下。
@MainActor
final class PhoneLink: NSObject, ObservableObject {

    static let shared = PhoneLink()

    @Published private(set) var isActivated = false
    @Published private(set) var receivedCount = 0
    @Published private(set) var lastNote: String?
    @Published private(set) var log: [String] = []

    // MARK: 链路状态
    //
    // 三个量必须分开存，不能合成一个「已连接」：
    //   isPaired / isWatchAppInstalled  是静态事实，配一次管很久；
    //   isReachable 是此刻能不能即时送达，只在手表 App 前台时为真。
    // 合成一个布尔的话，「手表 App 在后台」会被显示成「没连上」，
    // 用户就会去重配对——把一个正常工作的情况当成故障处理。
    @Published private(set) var isReachable = false
    @Published private(set) var isPaired = false
    @Published private(set) var isWatchAppInstalled = false

    /// 最后一次从手表收到任何数据的时间（落盘，重启后仍有效）。
    /// 可达性回答「现在能不能发」，这个回答「它最近还活着吗」——两者不能互替：
    /// 手表在后台不可达，但十分钟前刚传过音频，说明链路是好的。
    @Published private(set) var lastContactAt: Date?

    /// 手表推来的最新传输进度。`transferUpdatedAt` 是手机收到它的本地时刻——
    /// 手表那边的 `at` 可能因为两台设备时钟有偏差而不能直接和手机时间比较。
    @Published private(set) var transfer: TransferStatus?
    @Published private(set) var transferUpdatedAt: Date?

    private static let lastContactKey = "athos.link.lastContactAt"

    /// 链路健康度。外显一句话，内部必须能分辨状态——因为每种状态要用户做的事不一样。
    enum LinkHealth {
        case unsupported
        case activating
        case notPaired
        case watchAppMissing
        case ready
        case away
    }

    var health: LinkHealth {
        guard WCSession.isSupported() else { return .unsupported }
        guard isActivated else { return .activating }
        guard isPaired else { return .notPaired }
        if isReachable { return .ready }
        // 只有「从没收到过手表任何东西，并且系统也说没装」才说没装。
        //
        // `isWatchAppInstalled` 在真机上并不可靠：通过 Xcode / devicectl 直接装进
        // 手表的 App 正在后台传音频时，它仍然可以报 false。2026-12-15 的真机日志：
        // 05:06 激活时报 paired=true watchApp=false，而同一会话从 05:10 起连续
        // 收下了 5 段 600 秒的音频。若以它为准，界面就会在音频正传进来的时候
        // 告诉用户「手表上还没装 Athos」。
        if isWatchAppInstalled || hasWatchEvidence { return .away }
        return .watchAppMissing
    }

    /// 界面上的「手表 App」勾：系统说装了，或它确实发来过数据，都算在。
    var watchAppPresent: Bool { isWatchAppInstalled || hasWatchEvidence }

    /// 有没有收到过手表发来的东西。落盘的 `lastContactAt` 在 App 重启后仍能作证；
    /// 手机里已经躺着音频也是铁证（那些文件只可能从手表来）。
    private var hasWatchEvidence: Bool {
        if lastContactAt != nil { return true }
        let files = (try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        return files.contains { $0.pathExtension == "m4a" }
    }

    /// 正在进行的传输；手表超过 15 秒没再报进度就当成已失效（不会卡在 63%）。
    func activeTransfer(at now: Date = Date()) -> TransferStatus? {
        guard let transfer, transfer.isActive, let at = transferUpdatedAt,
              now.timeIntervalSince(at) < 15 else { return nil }
        return transfer
    }

    /// 手表最近报的排队段数；比账本快照里的 `pendingSegments` 新，优先用它。
    func liveQueued(at now: Date = Date()) -> Int? {
        guard let transfer, let at = transferUpdatedAt,
              now.timeIntervalSince(at) < 60 else { return nil }
        return transfer.queued
    }

    /// 手表推来的账本快照。手机首页就是它的镜像。
    var onSnapshot: ((LedgerSnapshot) -> Void)?

    private var pipeline: Task<Void, Never> = Task {}
    /// 已经转写过的段。重复收到同一段（重连时很常见）不必再识别一遍——
    /// 一次识别要几秒 CPU，而且结果和上次一模一样。
    private var transcribed: Set<String> = []
    /// 注入模式是否已触发过，防止每收到一段就重放一遍
    private var injected = false

    /// 是否用已知台词代替识别。
    ///
    /// 三个来源都认：启动参数、环境变量、UserDefaults。
    /// 不是洁癖——`simctl launch` 的启动参数在 App 被反复启停时经常传不进去
    /// （实测同一个命令十次里成两三次），`SIMCTL_CHILD_` 前缀的环境变量也不稳。
    /// `defaults write` 是唯一每次都生效的开关，调链路时用它。
    private var wantsInjection: Bool {
        ProcessInfo.processInfo.arguments.contains("-fakeTranscript")
            || ProcessInfo.processInfo.environment["ATHOS_FAKE_TRANSCRIPT"] == "1"
            || UserDefaults.standard.bool(forKey: "athos.fakeTranscript")
    }

    private override init() {
        super.init()
        let stamp = UserDefaults.standard.double(forKey: Self.lastContactKey)
        if stamp > 0 { lastContactAt = Date(timeIntervalSince1970: stamp) }
    }

    /// 唯一真源在 `PhoneStorage`：`AudioLibrary` 读列表用的也是它。
    var inbox: URL { PhoneStorage.received }

    func activate() {
        guard WCSession.isSupported() else {
            LinkLog.write("手机：WCSession 不支持")
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        LinkLog.write("手机：activate() 已调用，state=\(session.activationState.rawValue)")

        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        LinkLog.write("手机：启动参数「\(args.dropFirst().joined(separator: " "))」注入=\(wantsInjection)")
        if args.contains("-retranscribe") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.replayInbox()
            }
        }
        // `-retranscribeOne <文件名>`：只重转一段，真机验证识别质量时用
        // （replayInbox 会把 Inbox 全部 20 段排一遍，等完要很久）。
        if let index = args.firstIndex(of: "-retranscribeOne"), index + 1 < args.count {
            let identifier = args[index + 1]
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.retranscribe(identifier)
            }
        }
        // `-fakeTransfer`：没有手表时验证「正在接收」卡片的样子。
        // 数据是手写的，不是真实进度——只进界面截图，不进任何断言。
        if args.contains("-fakeTransfer") {
            transfer = TransferStatus(
                segmentID: "seg-20261215-112812-586.m4a",
                sentBytes: 1_150_000,
                totalBytes: 1_855_355,
                fraction: 0.62,
                queued: 3,
                phase: .sending,
                at: Date()
            )
            transferUpdatedAt = Date()
        }
        if args.contains("-fakeQueued") {
            transfer = TransferStatus(
                segmentID: nil, sentBytes: 0, totalBytes: 0, fraction: 0,
                queued: 2, phase: .idle, at: Date()
            )
            transferUpdatedAt = Date()
        }
        #endif
    }

    // MARK: 收文件 → 转写 → 回传

    private func handle(file: WCSessionFile) {
        touch()
        let metadata = file.metadata ?? [:]
        guard let raw = metadata[LinkKey.payload] as? Data,
              let descriptor = LinkPayload.unpack(raw, as: SegmentDescriptor.self) else {
            LinkLog.write("手机：收到文件但解不出段信息 \(file.fileURL.lastPathComponent)")
            return
        }

        // WCSession 传过来的文件放在临时目录，系统随时会清。
        // 先原样搬进自己的 Inbox，再在 Inbox 上转写——转写失败也能重来。
        let destination = inbox.appendingPathComponent(descriptor.id)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.copyItem(at: file.fileURL, to: destination)
        } catch {
            diagnose("拷贝失败", descriptor.id, error, source: file.fileURL, destination: destination)
            return
        }
        accept(descriptor: descriptor, at: destination)
    }

    /// 小段走的是字典通道，音频是 Data 而不是文件 URL。
    /// 落盘之后再走同一条处理路径——两条通道不应该有第二套逻辑。
    @discardableResult
    private func handleIncoming(_ userInfo: [String: Any]) -> Bool {
        touch()
        guard let audio = userInfo[LinkKey.audio] as? Data,
              let raw = userInfo[LinkKey.payload] as? Data,
              let descriptor = LinkPayload.unpack(raw, as: SegmentDescriptor.self) else {
            LinkLog.write("手机：收到字典消息，但里面没有音频")
            return false
        }
        let destination = inbox.appendingPathComponent(descriptor.id)
        try? FileManager.default.removeItem(at: destination)
        do {
            try audio.write(to: destination, options: .atomic)
        } catch {
            diagnose("写入失败", descriptor.id, error, source: nil, destination: destination)
            return false
        }
        LinkLog.write("手机：字典通道收到 \(descriptor.id)  \(audio.count / 1024)KB")
        accept(descriptor: descriptor, at: destination)
        return true
    }

    /// 落盘失败的现场取证。
    ///
    /// 只写 `localizedDescription` 是不够的——「The file doesn't exist」和
    /// 「You don't have permission」两句都可能指向**目标**目录而不是源文件，
    /// 真机上就靠这行把「源没了 / 目录建不起来 / 数据保护锁着」三种情况分开。
    private func diagnose(_ stage: String, _ identifier: String, _ error: Error,
                          source: URL?, destination: URL) {
        let ns = error as NSError
        let fm = FileManager.default
        let sourceExists = source.map { fm.fileExists(atPath: $0.path) } ?? false
        let sourceSize = (try? fm.attributesOfItem(atPath: source?.path ?? "")[.size] as? Int) ?? nil
        let inboxExists = fm.fileExists(atPath: inbox.path)
        let destinationParentExists = fm.fileExists(atPath: destination.deletingLastPathComponent().path)
        LinkLog.write("""
        手机：\(stage) \(identifier) → \(ns.domain)#\(ns.code) \(ns.localizedDescription)
        手机：现场 source=\(sourceExists) size=\(sourceSize ?? -1) inbox=\(inboxExists) \
        dstParent=\(destinationParentExists) srcPath=\(source?.path ?? "-") dstPath=\(destination.path)
        """)
    }

    /// 文件已经在 Inbox 里了，接下来是排进转写队列
    private func accept(descriptor: SegmentDescriptor, at destination: URL, force: Bool = false) {
        guard force || !transcribed.contains(descriptor.id) else {
            // 这段早转写过了，说明它又被重发了一次——多半是上次的落地回执
            // 没到手表，那边就一直不敢删。补发一次回执，别再转一遍。
            LinkLog.write("手机：\(descriptor.id) 已转写过，补发落地回执")
            sendLanded(descriptor)
            return
        }
        receivedCount += 1
        LinkLog.write(String(
            format: "手机：收下 %@  %.1fs  %dKB",
            descriptor.id, descriptor.duration, descriptor.bytes / 1024
        ))
        appendLog("收到 \(descriptor.id)")

        // 元数据落到 sidecar。不写的话，下次冷启动只能靠文件名猜时间与时长，
        // 而「按日期看录音」这个功能完全依赖 startedAt 准确。
        AudioLibrary.writeSidecar(descriptor, for: destination)
        AudioLibrary.shared.reload()

        // 立刻回执。此刻音频已经完整躺在 Inbox 里，手表那份可以删了——
        // 不等转写，是因为转写失败率比传输失败率高得多，等它会把
        // 识别不出的段永久卡在手表上。
        sendLanded(descriptor)

        // 注入模式：等整批音频到齐再一次放出去，而不是启动后定时器空转等。
        // 触发点放在「段落地之后」，就不会出现「定时器跑完了文件还没来」。
        if wantsInjection, !injected {
            let ready = ((try? FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: nil
            )) ?? []).filter { $0.pathExtension == "m4a" }.count
            if ready >= 6 {
                injected = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    self.injectKnownLines()
                }
            }
        }

        // 设置里关掉「自动转写新录音」后，新到的段只落盘、不留进转写队列；
        // 手动「重新转写」（force = true）与之后重新打开开关时的补转都不受这条限制。
        guard AppSettings.shared.autoTranscribe || force else {
            LinkLog.write("手机：自动转写已关闭，\(descriptor.id) 留作待转写")
            appendLog("收到 \(descriptor.id)（待转写）")
            return
        }

        // 串行排队：SFSpeechRecognizer 并发跑多段会互相抢资源，
        // 而且顺序错了还会让「先答应后改期」的判断颠倒。
        let previous = pipeline
        pipeline = Task { [weak self] in
            await previous.value
            guard let self else { return }
            await self.transcribeAndReply(descriptor: descriptor, at: destination)
        }
    }

    private func transcribeAndReply(descriptor: SegmentDescriptor, at url: URL) async {
        do {
            let outcome = try await LocalTranscriber.transcribe(url: url)
            let chunks = outcome.sentences.map {
                TranscriptChunk(start: $0.start, duration: $0.duration, text: $0.text)
            }
            let envelope = TranscriptEnvelope(
                segmentID: descriptor.id,
                startedAt: descriptor.startedAt,
                chunks: chunks,
                engine: outcome.engine,
                finishedAt: Date()
            )
            guard let payload = LinkPayload.envelope(envelope) else {
                LinkLog.write("手机：转写结果编码失败")
                return
            }
            send(payload, for: descriptor.id)

            transcribed.insert(descriptor.id)
            AudioLibrary.shared.markTranscribed(descriptor.id, chunks: chunks, engine: outcome.engine)
            LinkLog.write("手机：转写完成 \(descriptor.id) → \(chunks.count) 段 [\(outcome.engine)]  片长 \(String(format: "%.1f", descriptor.duration))s")
            // 长音频识别有被系统截断的风险：只识别了开头就返回「完成」。
            // 用「最后一句的结束时间 / 片长」当覆盖率，低于 0.8 就记一条，
            // 否则用户只会看到「前两分钟有任务、后面全没有」，查不出原因。
            if let lastEnd = chunks.map({ $0.start + $0.duration }).max(),
               descriptor.duration > 60,
               lastEnd < descriptor.duration * 0.8 {
                LinkLog.write("手机：注意 转写覆盖只到 \(String(format: "%.1f", lastEnd))s / \(String(format: "%.1f", descriptor.duration))s，可能被截断")
            }
            for chunk in chunks {
                LinkLog.write(String(format: "    %5.2fs  %@", chunk.start, chunk.text))
            }
            appendLog("转写 \(chunks.count) 段 · \(outcome.engine)")
        } catch {
            LinkLog.write("手机：转写失败 \(descriptor.id) → \(error.localizedDescription)")
            appendLog("转写失败：\(error.localizedDescription)")
            AudioLibrary.shared.markFailed(descriptor.id, reason: error.localizedDescription)
        }
    }

    /// 告诉手表「这段我收下了，你那边可以删」。
    ///
    /// 必须真的送到：它触发的是一次不可逆的删除，所以宁可走排队通道多等一会儿，
    /// 也不能用一条可能立刻丢掉的即时消息打发过去。
    private func sendLanded(_ descriptor: SegmentDescriptor) {
        let receipt = LandedReceipt(segmentID: descriptor.id, at: Date(), bytes: descriptor.bytes)
        guard let payload = LinkPayload.envelope(receipt) else { return }

        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { _ in
                LinkLog.write("手机：落地回执已确认 \(descriptor.id)")
            }, errorHandler: { error in
                LinkLog.write("手机：落地回执未确认 → \(error.localizedDescription)，改排队")
                WCSession.default.transferUserInfo(payload)
            })
        } else {
            WCSession.default.transferUserInfo(payload)
            LinkLog.write("手机：落地回执排队 \(descriptor.id)")
        }
    }

    /// 回传一段转写。
    ///
    /// 即时通道并要求回执：手表就在旁边，这样「刚说完抬腕就能看到」。
    /// 没回执（手表在后台被挂起、隔着距离）就退回排队通道——
    /// 那条通道保证送达，只是要等手表下次活跃。
    private func send(_ payload: [String: Any], for identifier: String) {
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { _ in
                LinkLog.write("手机：回传已确认 \(identifier)")
            }, errorHandler: { error in
                LinkLog.write("手机：回传未确认 → \(error.localizedDescription)，改排队")
                WCSession.default.transferUserInfo(payload)
            })
        } else {
            WCSession.default.transferUserInfo(payload)
            LinkLog.write("手机：回传排队 \(identifier)")
        }
    }

    // MARK: 重放

    /// 只重转一段。用户在录音详情里点了「重新转写」。
    ///
    /// 不必重走蓝牙——Inbox 里已经有一份完整副本，这也是当初落盘时
    /// 先拷贝再转写的原因：转换随时能重来，原件已经在手表上删了。
    func retranscribe(_ identifier: String) {
        let url = inbox.appendingPathComponent(identifier)
        guard FileManager.default.fileExists(atPath: url.path) else {
            LinkLog.write("手机：重转失败，Inbox 里没有 \(identifier)")
            return
        }
        guard let started = SegmentStamp.date(from: identifier) else {
            LinkLog.write("手机：重转失败，文件名解不出时间 \(identifier)")
            return
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var duration = 0.0
        if let file = try? AVAudioFile(forReading: url) {
            let rate = file.processingFormat.sampleRate
            duration = rate > 0 ? Double(file.length) / rate : 0
        }
        AudioLibrary.shared.clearFailure(identifier)
        transcribed.remove(identifier)
        LinkLog.write("手机：重转 \(identifier)")
        accept(
            descriptor: SegmentDescriptor(
                id: identifier,
                startedAt: started,
                duration: duration,
                bytes: size
            ),
            at: url,
            force: true
        )
    }

    /// 「自动转写新录音」重新打开后，把之前留在「待转写」的段补转一遍。
    func transcribePending() {
        let pending = AudioLibrary.shared.items.filter { $0.status == .pending }
        guard !pending.isEmpty else { return }
        LinkLog.write("手机：补转待转写 \(pending.count) 段")
        appendLog("补转待转写 \(pending.count) 段")
        for item in pending {
            retranscribe(item.id)
        }
    }

    /// 把 Inbox 里已经收下的段重新转写一遍。
    ///
    /// 两个用途：一是权限刚给上、上一次转写全失败（这在真机上很常见——
    /// 用户第一次点拒绝，后来又去设置里打开了）；二是调试链路时不想重新走一遍蓝牙。
    func replayInbox() {
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        LinkLog.write("手机：重放 Inbox \(files.count) 段")
        for url in files {
            guard let started = SegmentStamp.date(from: url.lastPathComponent) else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var duration = 0.0
            if let file = try? AVAudioFile(forReading: url) {
                let rate = file.processingFormat.sampleRate
                duration = rate > 0 ? Double(file.length) / rate : 0
            }
            accept(
                descriptor: SegmentDescriptor(
                    id: url.lastPathComponent,
                    startedAt: started,
                    duration: duration,
                    bytes: size
                ),
                at: url,
                force: true
            )
        }
    }

    #if DEBUG
    /// 没有可用语音识别服务时的降级验证（模拟器上很常见：系统识别服务
    /// 会在反复重启后进入一直报「Failed to initialize recognizer」的状态）。
    ///
    /// 它验证的是后半段：文本回传 → 手表判断 → 承诺快照 → 手机展示。
    /// 不产生任何识别结果，`engine` 标成 `injected`，日志和界面上一眼能看出
    /// 这不是真识别——绝不能把它当成「转写功能已验证」。
    func injectKnownLines() {
        let lines = [
            "我周五前把报价发给小李",
            "改到下周一吧",
            "要不周五发？",
            "你有空帮我看一下吗？",
            "我把合同整理一下",
            "合同整理改到周四吧",
        ]
        let files = ((try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        LinkLog.write("手机：注入 \(min(lines.count, files.count)) 段已知台词（engine=injected，非识别结果）")
        for (index, url) in files.enumerated() where index < lines.count {
            guard let started = SegmentStamp.date(from: url.lastPathComponent) else { continue }
            let envelope = TranscriptEnvelope(
                segmentID: url.lastPathComponent,
                startedAt: started,
                chunks: [TranscriptChunk(start: 0, duration: 2.0, text: lines[index])],
                engine: "injected",
                finishedAt: Date()
            )
            guard let payload = LinkPayload.envelope(envelope) else { continue }
            send(payload, for: url.lastPathComponent)
        }
    }
    #endif

    // MARK: 下发指令    /// 把「确认 / 放弃 / 完成」送给手表。
    /// 用 `transferUserInfo` 而不是 `sendMessage`：手表多半不在前台，
    /// `sendMessage` 在不可达时直接失败，这个动作却必须最终送达。
    func send(_ command: LinkCommand) {
        guard let payload = LinkPayload.envelope(command) else { return }
        WCSession.default.transferUserInfo(payload)
        LinkLog.write("手机：下发 \(command.action.rawValue)")
    }

    // MARK: 收快照

    private func handle(context: [String: Any]) {
        touch()
        // 同一个上下文里可能只有进度、只有快照，或两者都有——各读各的，
        // 不能因为缺了 payload 就整条丢掉（那样进度永远更新不上）。
        if let data = context[LinkKey.transfer] as? Data,
           let status = LinkPayload.unpack(data, as: TransferStatus.self) {
            transfer = status
            transferUpdatedAt = Date()
            if status.phase != .idle {
                LinkLog.write("手机：传输进度 \(status.segmentID ?? "-") \(Int((status.fraction * 100).rounded()))% \(status.sentBytes / 1024)/\(status.totalBytes / 1024)KB 排队 \(status.queued)")
            } else {
                LinkLog.write("手机：传输空闲 排队 \(status.queued)")
            }
        }
        guard let data = context[LinkKey.payload] as? Data,
              let snapshot = LinkPayload.unpack(data, as: LedgerSnapshot.self) else { return }
        LinkLog.write("手机：收到账本快照 \(snapshot.commitments.count) 条承诺")
        appendLog("账本 \(snapshot.commitments.count) 条")
        onSnapshot?(snapshot)
    }

    private func appendLog(_ line: String) {
        lastNote = line
        log.append(line)
        if log.count > 20 { log.removeFirst(log.count - 20) }
    }

    /// 每次收到手表的任何一帧都调一次。这是「它还在」的唯一证据来源。
    private func touch() {
        let now = Date()
        lastContactAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastContactKey)
    }

    /// 把 WCSession 的四个事实搬进可观察属性。
    /// 必须集中在一处读：分散读会漏掉 `sessionWatchStateDidChange`
    /// （用户在 Watch App 里装了/删了表 App 时只有这个回调）。
    private func refresh(from session: WCSession) {
        isActivated = session.activationState == .activated
        isReachable = session.isReachable
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
    }
}

// MARK: - WCSessionDelegate

extension PhoneLink: WCSessionDelegate {

    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        Task { @MainActor in
            self.refresh(from: session)
            if let error {
                LinkLog.write("手机：激活失败 \(error.localizedDescription)")
            } else {
                LinkLog.write("手机：激活完成 state=\(activationState.rawValue) reachable=\(session.isReachable) paired=\(session.isPaired) watchApp=\(session.isWatchAppInstalled)")
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // 必须在这个回调返回前把文件搬走。系统只保证临时文件在回调期间存在，
        // 一旦返回随时清理。原来写的是 `Task { @MainActor in handle(file:) }`，
        // 主线程一忙，任务真正跑起来时源文件已经没了——真机日志里的
        // `source=false` + `NSCocoaErrorDomain#4` 就是这么来的，而且时好时坏，
        // 因为这是一场竞态。
        let metadata = file.metadata ?? [:]
        let raw = metadata[LinkKey.payload] as? Data
        let descriptor = raw.flatMap { LinkPayload.unpack($0, as: SegmentDescriptor.self) }
        let source = file.fileURL
        let identifier = descriptor?.id ?? source.lastPathComponent

        var copyError: NSError?
        let target = PhoneStorage.received.appendingPathComponent(identifier)
        if descriptor != nil {
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.copyItem(at: source, to: target)
            } catch {
                copyError = error as NSError
            }
        }

        let error = copyError
        Task { @MainActor in
            guard let descriptor, error == nil else {
                let detail = error.map { "\($0.domain)#\($0.code) \($0.localizedDescription)" }
                    ?? "解不出段信息"
                let sourceExists = FileManager.default.fileExists(atPath: source.path)
                LinkLog.write("手机：拷贝失败 \(identifier) → \(detail)  source=\(sourceExists) srcPath=\(source.path)")
                return
            }
            self.accept(descriptor: descriptor, at: target)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let copied = userInfo
        Task { @MainActor in self.handleIncoming(copied) }
    }

    /// 即时通道。必须回执，手表靠它判断「这段到底送到了没有」。
    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let copied = message
        Task { @MainActor in
            // 回执必须如实反映「有没有落盘」。之前无条件回 ok:true，
            // 手表那边收到回执就标成已发送并准备删除——手机写盘失败时
            // 那段音频会既不在手表、也不在手机上，静默丢失。
            let accepted = self.handleIncoming(copied)
            replyHandler(["ok": accepted])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let copied = applicationContext
        Task { @MainActor in self.handle(context: copied) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refresh(from: session)
            LinkLog.write("手机：可达性变化 reachable=\(session.isReachable)")
        }
    }

    /// 用户在 Watch App 里装上或删掉表 App 时只有这个回调。
    /// 不实现它，「手表 App 未安装」会一直停在上次的样子。
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refresh(from: session)
            LinkLog.write("手机：手表状态变化 paired=\(session.isPaired) watchApp=\(session.isWatchAppInstalled)")
        }
    }

    // iOS 侧必须实现这两个，否则切到后台再回来会话就废了
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // 用户换了配对手表。重新激活，否则新表永远连不上。
        WCSession.default.activate()
    }
}
