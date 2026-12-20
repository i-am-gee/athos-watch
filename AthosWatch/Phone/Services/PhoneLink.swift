import AVFoundation
import Darwin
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
    /// 最近一次 sidecar 元数据保存失败原因（R01-C：写盘失败要可见，不能静默继续回执）
    @Published private(set) var lastSidecarError: String?

    /// 合并并保存 sidecar；返回是否成功。失败时记录原因，调用方不应发送落地回执（手表保留原文件）。 
    private func persistSidecar(_ descriptor: SegmentDescriptor, at url: URL) -> Bool {
        let merged = AudioLibrary.mergeSidecar(
            existing: AudioLibrary.readSidecar(for: url),
            incoming: descriptor
        )
        if let error = AudioLibrary.writeSidecar(merged, for: url) {
            lastSidecarError = error
            LinkLog.write("手机：\(descriptor.id) 元数据保存失败：\(error)，暂不发落地回执")
            appendLog("元数据保存失败：\(error)")
            return false
        }
        lastSidecarError = nil
        return true
    }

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
    /// 每段当前「有效的排队/转写任务」：令牌 + 收下时的文件身份。
    /// 删除或同 ID 新文件重投会作废旧任务：旧任务醒来后令牌对不上，不会写回；
    /// 新文件有自己的令牌与身份，不会被旧任务或旧状态挡住（R04）。
    private struct ActiveTask {
        let token: UUID
        let identity: AudioIdentity?
        var task: Task<Void, Never>?
    }
    private var activeTasks: [String: ActiveTask] = [:]
    /// 注入模式是否已触发过，防止每收到一段就重放一遍
    private var injected = false

    /// 音频被删除时调用：作废该段正在排队/转写的任务，清掉在途状态。
    /// 之后同 ID 重投会当作全新的段接收、刷新列表并重新转写（R04）。
    func didDeleteAudio(_ identifier: String) {
        // 取消正在排队/执行的转写任务，随后清掉状态；旧任务的迟到回调会因令牌失效被忽略。
        activeTasks[identifier]?.task?.cancel()
        activeTasks.removeValue(forKey: identifier)
        TranscriptionMonitor.shared.clear(identifier)
    }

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

        // 上次转写因 App 被杀/切后台中断时，待转写项不会自己恢复：
        // 开启「自动转写新录音」的前提下，启动后自动补转，避免录音整天停在待转写。
        if AppSettings.shared.autoTranscribe {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard AppSettings.shared.autoTranscribe else { return }
                self?.transcribePending()
            }
        }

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

    /// 同目录原子换名用的互斥锁：字典通道（MainActor）与文件通道（nonisolated 回调）
    /// 可能同时装同一个目标文件，校验 + 替换必须串行。
    private static let installLock = NSLock()

    // MARK: 收文件 → 转写 → 回传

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
        // 重复投递：本地已有完整可读原文件就原样保留，绝不先删旧文件再覆盖——
        // 覆盖失败时旧录音会一起没掉。只有本地缺失/损坏时才装新文件。
        let localDigest = TranscriptFingerprint.file(at: destination)
        let sameContent = descriptor.digest == nil ? true : (localDigest != nil && localDigest == descriptor.digest)
        if Self.isUsableAudio(destination, expectedBytes: descriptor.bytes, expectedDuration: descriptor.duration), sameContent {
            LinkLog.write("手机：字典通道收到 \(descriptor.id)（本地已有同一份音频，保留原件）")
            return accept(descriptor: descriptor, at: destination)
        }
        let temp = inbox.appendingPathComponent(descriptor.id + ".part-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try audio.write(to: temp, options: .atomic)
        } catch {
            diagnose("写入失败", descriptor.id, error, source: nil, destination: destination)
            return false
        }
        guard Self.isUsableAudio(temp, expectedBytes: descriptor.bytes, expectedDuration: descriptor.duration) else {
            LinkLog.write("手机：字典通道收到 \(descriptor.id) 但写入后无法解码或长度不符，拒收回执")
            return false
        }
        guard let failure = Self.installAtomically(temp: temp, to: destination) else {
            LinkLog.write("手机：字典通道收到 \(descriptor.id)  \(audio.count / 1024)KB")
            // 即时通道的 ok 必须如实反映元数据是否保存成功（X03）
            return accept(descriptor: descriptor, at: destination)
        }
        LinkLog.write("手机：字典通道安装 \(descriptor.id) 失败 → \(failure)")
        return false
    }

    /// 文件存在、非空、可建立 `AVAudioFile` 且至少有一帧；给了期望值还要求
    /// 字节数与时长对得上（防止「能打开但内容不全」的文件挡掉完整重发）。
    nonisolated static func isUsableAudio(
        _ url: URL,
        expectedBytes: Int? = nil,
        expectedDuration: Double? = nil
    ) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize, size > 0 else { return false }
        if let expectedBytes, expectedBytes > 0, size != expectedBytes { return false }
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        let rate = file.processingFormat.sampleRate
        guard file.length > 0, rate > 0 else { return false }
        if let expectedDuration, expectedDuration > 0.5 {
            let duration = Double(file.length) / rate
            // 允许少量封装差异；差得太多说明文件不完整或不是同一段
            let tolerance = max(1.5, expectedDuration * 0.1)
            if abs(duration - expectedDuration) > tolerance { return false }
        }
        return true
    }

    /// 把已经校验过的临时文件原子换到目标位置（同目录 `rename(2)`）：
    /// 目标要么是旧的完整文件、要么是新的完整文件，不存在「已删除还没移入」的窗口。
    /// 返回 nil 表示成功，否则是失败原因。
    nonisolated static func installAtomically(temp: URL, to target: URL) -> String? {
        installLock.lock()
        defer { installLock.unlock() }
        if rename(temp.path, target.path) == 0 { return nil }
        return String(cString: strerror(errno))
    }

    /// 文件通道：先把系统临时文件复制到同目录 `.part-*`、校验通过再原子换名。
    /// 返回 nil 表示成功。
    nonisolated static func installCopy(
        from source: URL,
        to target: URL,
        descriptor: SegmentDescriptor
    ) -> String? {
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(target.lastPathComponent + ".part-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try FileManager.default.copyItem(at: source, to: temp)
        } catch {
            return error.localizedDescription
        }
        guard isUsableAudio(temp, expectedBytes: descriptor.bytes, expectedDuration: descriptor.duration) else {
            return "音频文件无法解码或长度不符"
        }
        return installAtomically(temp: temp, to: target)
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

    /// 文件已经在 Inbox 里了，接下来是排进转写队列。
    /// - `force`: 用户手动重转，允许越过「已转写过」。
    /// - `sendReceipt`: 是否告诉手表「可以删原件」。手动重转/调试重放传 false——
    ///   不要因为重转一段手机上的旧文件又给手表发一次删除授权。
    /// 目标音频文件此刻是否仍是可用的那一个。accept 的每个分支与发删除授权之前
    /// 都必须重新确认，避免「确认完、等 MainActor 调度期间用户把录音删了」仍给手表发删除授权（N07）。
    private func targetStillUsable(_ descriptor: SegmentDescriptor, at destination: URL) -> Bool {
        Self.isUsableAudio(destination, expectedBytes: descriptor.bytes, expectedDuration: descriptor.duration)
    }

    @discardableResult
    private func accept(
        descriptor: SegmentDescriptor,
        at destination: URL,
        force: Bool = false,
        sendReceipt: Bool = true
    ) -> Bool {
        // 文件回调在非隔离上下文装好文件后，要等 MainActor 调度才进到这里；
        // 这期间用户可能已删除该录音。进任何分支（包括提前返回）前先重新校验目标。
        guard targetStillUsable(descriptor, at: destination) else {
            LinkLog.write("手机：\(descriptor.id) 要收下时音频已不可用，不收下也不发删除回执")
            return false
        }
        // 同 ID 的文件还在排队/转写：先按「文件身份」判断来的到底是不是同一份。
        //   - 同一个文件：重复投递 → 补发回执，不排第二遍；
        //   - 不同文件（删除后同 ID 重投 / 被替换）：旧任务立即作废，新文件照常接收转写（R04）。
        let incomingIdentity = AudioIdentity(url: destination)
        var supersedesOldTask = false
        if let active = activeTasks[descriptor.id] {
            if let incomingIdentity, active.identity == incomingIdentity {
                LinkLog.write("手机：\(descriptor.id) 同一文件仍在转写队列中，跳过重复排队")
                // R01-A：重复投递可能补齐 V2 元数据；确认同一音频内容身份后仍先更新 sidecar 再返回
                if !persistSidecar(descriptor, at: destination) { return false }
                AudioLibrary.shared.reload()
                if sendReceipt { sendLanded(descriptor) }
                return true
            }
            supersedesOldTask = true
            // 立即作废旧令牌，不等它自己结束：哪怕本次因为自动转写关闭直接返回，
            // 旧任务也不会再写回或占着在途状态（R04）。
            active.task?.cancel()
            activeTasks.removeValue(forKey: descriptor.id)
            TranscriptionMonitor.shared.clear(descriptor.id)
            LinkLog.write("手机：\(descriptor.id) 同 ID 新文件到达，作废旧任务并重新排队")
        }
        // 已转写只看「落盘记录是否还在」且记录的源文件摘要与这次收到的一致：
        // 删除录音会删记录；同 ID 但内容不同的新文件不能被旧记录跳过（R04/F03）。
        let existingRecord = AudioLibrary.shared.record(for: descriptor.id)
        let already: Bool
        if let existingRecord, !supersedesOldTask {
            if let storedDigest = existingRecord.sourceDigest, let incomingIdentity {
                already = storedDigest == incomingIdentity.digest
            } else {
                // 旧记录没有源文件摘要：不能一律当作已处理，交给本次重转核验（G03）。
                already = false
            }
        } else {
            already = false
        }
        if !force, already {
            LinkLog.write("手机：\(descriptor.id) 已转写过，补发落地回执")
            // R01-A/X03：重复投递补齐元数据在提前返回之前处理；保存后必须刷新录音库，
            // 否则磁盘 sidecar 已变而内存条目/话题摘要仍是旧值；失败不发回执并返回未接受。
            if !persistSidecar(descriptor, at: destination) { return false }
            AudioLibrary.shared.reload()
            if sendReceipt { sendLanded(descriptor) }
            return true
        }
        receivedCount += 1
        LinkLog.write(String(
            format: "手机：收下 %@  %.1fs  %dKB",
            descriptor.id, descriptor.duration, descriptor.bytes / 1024
        ))
        appendLog("收到 \(descriptor.id)")

        // 元数据落到 sidecar。不写的话，下次冷启动只能靠文件名猜时间与时长，
        // 而「按日期看录音」这个功能完全依赖 startedAt 准确。
        // 合并已有 sidecar：同 ID 重复投递/重转时新消息可能缺少 V2 字段，不能抹掉旧映射（R01）。
        let sidecarSaved = persistSidecar(descriptor, at: destination)
        AudioLibrary.shared.reload()
        guard sidecarSaved else {
            // 音频已保留；元数据未保存成功时先用当前消息内字段继续（若开启自动转写），
            // 但不回执、也不在即时通道报告已接受，让手表保留原件，之后重投可补齐元数据。
            appendLog("收到 \(descriptor.id)（元数据保存失败）")
            return false
        }

        // 立刻回执。此刻音频已经完整躺在 Inbox 里，手表那份可以删了——
        // 不等转写，是因为转写失败率比传输失败率高得多，等它会把
        // 识别不出的段永久卡在手表上。
        if sendReceipt { sendLanded(descriptor) }

        // 注入模式：等整批音频到齐再一次放出去，而不是启动后定时器空转等。
        // 触发点放在「段落地之后」，就不会出现「定时器跑完了文件还没来」。
        #if DEBUG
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
        #endif

        // 设置里关掉「自动转写新录音」后，新到的段只落盘、不留进转写队列；
        // 手动「重新转写」（force = true）与之后重新打开开关时的补转都不受这条限制。
        guard AppSettings.shared.autoTranscribe || force else {
            LinkLog.write("手机：自动转写已关闭，\(descriptor.id) 留作待转写")
            appendLog("收到 \(descriptor.id)（待转写）")
            return true
        }

        // 串行排队：SFSpeechRecognizer 并发跑多段会互相抢资源，
        // 而且顺序错了还会让「先答应后改期」的判断颠倒。
        // 令牌绑定这一次接收；文件身份在收下时定好，排队期间发生替换也能识别（R04）。
        let token = UUID()
        let identity = incomingIdentity
        activeTasks[descriptor.id] = ActiveTask(token: token, identity: identity, task: nil)
        TranscriptionMonitor.shared.begin(descriptor.id, token: token)
        TranscriptionMonitor.shared.report(
            TranscriptionProgress(stage: .queued, note: "排队等待转写"),
            for: descriptor.id,
            token: token
        )
        let previous = pipeline
        pipeline = Task { [weak self] in
            await previous.value
            guard let self else { return }
            guard self.activeTasks[descriptor.id]?.token == token else { return }
            await self.transcribeAndReply(
                descriptor: descriptor,
                at: destination,
                identity: identity,
                token: token
            )
        }
        if activeTasks[descriptor.id]?.token == token {
            activeTasks[descriptor.id]?.task = pipeline
        }
        return true
    }

    /// 文件身份（大小 + 修改时间 + 内容摘要）。删除后又同 ID 重投的新文件身份不同，
    /// 旧任务醒来时不能把结果写到新文件对应的条目上（R11：同大小同修改时间也能区分）。
    private struct AudioIdentity: Equatable {
        let size: Int
        let modified: Date?
        let digest: String

        init?(url: URL) {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize,
                  let digest = TranscriptFingerprint.file(at: url) else { return nil }
            self.size = size
            self.modified = values.contentModificationDate
            self.digest = digest
        }
    }

    /// 这次任务是否仍然有效：令牌未被替换、文件身份未变（删除/替换都会让它失效）。
    private func taskIsCurrent(
        descriptor: SegmentDescriptor,
        at url: URL,
        identity: AudioIdentity?,
        token: UUID
    ) -> Bool {
        guard activeTasks[descriptor.id]?.token == token, let identity else { return false }
        return AudioIdentity(url: url) == identity
    }

    private func transcribeAndReply(
        descriptor: SegmentDescriptor,
        at url: URL,
        identity: AudioIdentity?,
        token: UUID
    ) async {
        defer {
            // 只清理属于自己的令牌：已被新任务替换时不能把新任务的登记删掉。
            if activeTasks[descriptor.id]?.token == token {
                activeTasks.removeValue(forKey: descriptor.id)
            }
        }
        do {
            TranscriptionMonitor.shared.report(
                TranscriptionProgress(stage: .normalizing, note: "开始处理这段录音"),
                for: descriptor.id,
                token: token
            )
            let outcome = try await LocalTranscriber.transcribe(url: url) { update in
                Task { @MainActor in
                    TranscriptionMonitor.shared.report(update, for: descriptor.id, token: token)
                }
            }
            // 转写跨多个 await（归一化、长音频分析）。期间用户可能已经在列表里删除了这段
            // 录音（甚至又收到同 ID 的新文件）：令牌、文件身份或条目对不上就丢弃结果。
            guard taskIsCurrent(descriptor: descriptor, at: url, identity: identity, token: token),
                  AudioLibrary.shared.items.contains(where: { $0.id == descriptor.id }) else {
                LinkLog.write("手机：\(descriptor.id) 转写完成前已被删除/替换，丢弃本次结果")
                appendLog("转写完成前录音已删除，结果已丢弃")
                TranscriptionMonitor.shared.clear(descriptor.id, token: token)
                return
            }
            let chunks = outcome.sentences.map {
                TranscriptChunk(start: $0.start, duration: $0.duration, text: $0.text)
            }
            let audit = outcome.audit
            LinkLog.write(String(
                format: "手机：转写完成 %@ → %d 段 [%@] 片长 %.1fs 完整度=%@ 覆盖 %.1f%% 缺口 %d 处",
                descriptor.id, chunks.count, outcome.engine, descriptor.duration,
                audit.completeness.rawValue, audit.speechCoverage * 100, audit.gaps.count
            ))
            // 完整度三态：true 完整 / false 有缺口 / nil 无法核对（活动检测与识别结果矛盾）。
            // R09：低置信度/无效词时间/乱序词导致「需二次补核」但补核不可用时，不宣称完整（记 nil）。
            let complete: Bool?
            if outcome.requiresSecondaryRecognition {
                complete = nil
                LinkLog.write("手机：\(descriptor.id) 结果仍需二次补核（Apple 端侧不可用），不标记为完整")
            } else {
                switch audit.completeness {
                case .complete, .silent: complete = true
                case .partial: complete = false
                case .unverified: complete = nil
                }
            }

            // 先落盘，再回传手表：写盘失败时不能告诉手表「这版可以用了」。
            TranscriptionMonitor.shared.report(
                TranscriptionProgress(stage: .saving, engine: outcome.engine, note: "正在保存转写结果"),
                for: descriptor.id,
                token: token
            )
            let saved = AudioLibrary.shared.markTranscribed(
                descriptor.id,
                chunks: chunks,
                engine: outcome.engine,
                gaps: audit.gaps,
                complete: complete,
                sourceDigest: identity?.digest,
                pipelineVersion: LocalTranscriber.pipelineVersion
            )
            let record: AudioLibrary.TranscriptRecord
            switch saved {
            case .saved(let value):
                record = value
                // 转写有更新：刷新话题页句子；模型可用时自动重新整理这一天的话题。
                TopicStore.shared.transcriptionDidChange(for: descriptor.startedAt)
                // 同一场会话内检测语义换题：前一话题封口后自动生成对应分析。
                SessionTopicCoordinator.shared.transcriptDidUpdate(segmentID: descriptor.id)
            case .kept(let old):
                LinkLog.write("手机：\(descriptor.id) 保留旧稿 rev\(old.revision ?? 0)，不回传本次较差结果")
                appendLog("保留旧稿（新转写更差）")
                TranscriptionMonitor.shared.report(
                    TranscriptionProgress(stage: .finished, engine: outcome.engine, note: "新结果不如旧稿，保留上次结果"),
                    for: descriptor.id,
                    token: token
                )
                return
            case .failed(let reason):
                LinkLog.write("手机：\(descriptor.id) 转写保存失败 → \(reason)，不向手表回传")
                appendLog("转写保存失败：\(reason)")
                TranscriptionMonitor.shared.report(
                    TranscriptionProgress(stage: .failed, engine: outcome.engine, note: "保存失败：\(reason)"),
                    for: descriptor.id,
                    token: token
                )
                return
            }

            TranscriptionMonitor.shared.report(
                TranscriptionProgress(stage: .finished, engine: outcome.engine, note: "已保存 \(chunks.count) 段"),
                for: descriptor.id,
                token: token
            )

            let envelope = TranscriptEnvelope(
                segmentID: descriptor.id,
                startedAt: descriptor.startedAt,
                chunks: record.chunks,
                engine: record.engine,
                finishedAt: Date(),
                revision: record.revision ?? 1,
                complete: record.complete,
                gaps: record.gaps ?? audit.gaps
            )
            if let payload = LinkPayload.envelope(envelope) {
                send(payload, for: descriptor.id)
            } else {
                LinkLog.write("手机：转写结果编码失败")
            }

            // 落盘/回传/日志共用同一个最终完整度（R09：需二次补核但不可用时不宣称完整）
            switch complete {
            case .some(true):
                appendLog("转写完整 \(chunks.count) 段 · \(outcome.engine)")
            case .some(false):
                appendLog("部分转写 \(chunks.count) 段 · 缺口 \(audit.gaps.count) 处")
            case .none:
                appendLog("已转写 \(chunks.count) 段（完整度未核对）· \(outcome.engine)")
            }
        } catch is CancellationError {
            // 删除/替换时任务被取消：不写失败记录；若仍是当前任务则发布取消终态。
            TranscriptionMonitor.shared.report(
                TranscriptionProgress(stage: .cancelled, note: "已取消转写"),
                for: descriptor.id,
                token: token
            )
        } catch {
            // 删除/替换后迟到的异常同样不能写成失败记录（否则会留下幽灵失败条目）
            guard taskIsCurrent(descriptor: descriptor, at: url, identity: identity, token: token),
                  AudioLibrary.shared.items.contains(where: { $0.id == descriptor.id }) else {
                LinkLog.write("手机：\(descriptor.id) 转写异常前录音已被删除/替换，忽略本次失败")
                TranscriptionMonitor.shared.clear(descriptor.id, token: token)
                return
            }
            LinkLog.write("手机：转写失败 \(descriptor.id) → \(DiagnosticLogParser.errorCode(error))")
            appendLog("转写失败：\(error.localizedDescription)")
            TranscriptionMonitor.shared.report(
                TranscriptionProgress(stage: .failed, note: error.localizedDescription),
                for: descriptor.id,
                token: token
            )
            AudioLibrary.shared.markFailed(descriptor.id, reason: error.localizedDescription)
        }
    }

    /// 告诉手表「这段我收下了，你那边可以删」。
    ///
    /// 必须真的送到：它触发的是一次不可逆的删除，所以宁可走排队通道多等一会儿，
    /// 也不能用一条可能立刻丢掉的即时消息打发过去。
    /// 发删除授权前最后确认一次：目标文件此刻必须仍是可用的那一个。
    private func sendLanded(_ descriptor: SegmentDescriptor) {
        let target = inbox.appendingPathComponent(descriptor.id)
        guard targetStillUsable(descriptor, at: target) else {
            LinkLog.write("手机：\(descriptor.id) 发删除授权前发现音频已不可用，不发表地回执")
            return
        }
        // 回执里的字节数必须是实际核验过的正数：0 字节的回执不能成为删除授权（R05）。
        let verifiedBytes = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard verifiedBytes > 0, verifiedBytes == descriptor.bytes,
              let verifiedIdentity = AudioIdentity(url: target) else {
            LinkLog.write("手机：\(descriptor.id) 核验到的字节数/内容不对，不发表地回执")
            return
        }
        // 回执带内容摘要：手表会拿它和本地原件比对，同 ID/同大小但内容不同时
        // 绝不授权删除（F03）。
        let receipt = LandedReceipt(
            segmentID: descriptor.id,
            at: Date(),
            bytes: verifiedBytes,
            digest: verifiedIdentity.digest
        )
        guard let payload = LinkPayload.envelope(receipt) else { return }

        // 任何一条重新提交删除授权的路径（含即时失败后的排队兜底）都必须再确认一次
        // 文件仍在且仍是那一份，不能把已经删除/替换的文件授权删掉（R05）。
        let sendFallback: () -> Void = { [weak self] in
            guard let self,
                  self.targetStillUsable(descriptor, at: target),
                  AudioIdentity(url: target)?.digest == verifiedIdentity.digest else {
                LinkLog.write("手机：\(descriptor.id) 排队重发前音频已不可用或内容已变，不再发删除授权")
                return
            }
            WCSession.default.transferUserInfo(payload)
            LinkLog.write("手机：落地回执排队 \(descriptor.id)")
        }

        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { reply in
                if let ok = reply["ok"] as? Bool, ok == false {
                    LinkLog.write("手机：落地回执被手表拒绝 \(descriptor.id)（回执与本地原件不符），保留原件")
                } else {
                    LinkLog.write("手机：落地回执已确认 \(descriptor.id)")
                }
            }, errorHandler: { error in
                LinkLog.write("手机：落地回执未确认 → \(DiagnosticLogParser.errorCode(error))，改排队")
                Task { @MainActor in sendFallback() }
            })
        } else {
            sendFallback()
        }
    }

    /// 回传一段转写。
    ///
    /// 即时通道并要求回执：手表就在旁边，这样「刚说完抬腕就能看到」。
    /// 没回执（手表在后台被挂起、隔着距离）就退回排队通道——
    /// 那条通道保证送达，只是要等手表下次活跃。
    private func send(_ payload: [String: Any], for identifier: String) {
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { reply in
                // 手表回 ok:false 表示这次修订没能可靠落盘（例如账本写入失败已回滚）：
                // 不能当已确认，改走排队通道让它下次激活时重收（N08）。
                if let ok = reply["ok"] as? Bool, ok == false {
                    LinkLog.write("手机：回传未被手表保存 \(identifier)，改走排队通道")
                    WCSession.default.transferUserInfo(payload)
                } else {
                    LinkLog.write("手机：回传已确认 \(identifier)")
                }
            }, errorHandler: { error in
                LinkLog.write("手机：回传未确认 → \(DiagnosticLogParser.errorCode(error))，改排队")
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
        guard PhoneLink.isUsableAudio(url) else {
            LinkLog.write("手机：重转失败，\(identifier) 不是可解码的音频（不收下也不发生删除授权）")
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
        LinkLog.write("手机：重转 \(identifier)")
        // 重转必须沿用 sidecar 里的会话归属与时间映射：本地重建的 descriptor 只有基础字段，
        // 直接写回会把精确时间映射抹成 nil（R01）。
        let incoming = SegmentDescriptor(
            id: identifier,
            startedAt: started,
            duration: duration,
            bytes: size
        )
        let preserved = AudioLibrary.mergeSidecar(
            existing: AudioLibrary.readSidecar(for: url),
            incoming: incoming
        )
        accept(
            descriptor: preserved,
            at: url,
            force: true,
            sendReceipt: false
        )
    }

    /// 「自动转写新录音」重新打开后，把之前留在「待转写」的段补转一遍。
    func transcribePending() {
        let pending = AudioLibrary.shared.items.filter { $0.status == .pending }
        guard !pending.isEmpty else { return }
        LinkLog.write("手机：补转待转写 \(pending.count) 段")
        appendLog("补转待转写 \(pending.count) 段")
        // 补转常常一次 6~7 段（每段 10 分钟）。本机 Whisper 与端侧语义模型必须互斥使用内存，
        // 整批期间先占住互斥：话题整理排到整批转完之后，而不是每转完一段就加载 2.2GB
        // 语义模型、转下一段再把它请出去，来回抖动还被系统内存终止打断。
        let store = LocalTopicModelStore.shared
        store.holdForTranscription()
        for item in pending {
            retranscribe(item.id)
        }
        let tail = pipeline
        Task { @MainActor in
            await tail.value
            store.endTranscriptionExclusive()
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
                force: true,
                sendReceipt: false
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
        #if DEBUG
        // review R02：隔离演示绝不向真实手表下发任何命令。
        if ProcessInfo.processInfo.arguments.contains("-isolatedDemo") {
            LinkLog.write("手机：隔离演示已拦截下发 \(command.action.rawValue)")
            return
        }
        #endif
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
                LinkLog.write("手机：激活失败 \(DiagnosticLogParser.errorCode(error))")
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
        var needInstall = true
        if let descriptor {
            let usable = PhoneLink.isUsableAudio(target, expectedBytes: descriptor.bytes, expectedDuration: descriptor.duration)
            // 已有可用且「内容摘要一致」才跳过安装；同 ID/同大小但内容不同必须装入新文件（G02）。
            if usable, descriptor.digest == nil {
                needInstall = false
            } else if usable, let expected = descriptor.digest,
                      let actual = TranscriptFingerprint.file(at: target), actual == expected {
                needInstall = false
            }
        }
        if let descriptor, needInstall {
            // 先复制到同目录临时文件、校验字节/时长/可解码，再原子换名——
            // 不再「先删旧文件再复制」，也不在失败时丢掉已有可读文件。
            if let failure = PhoneLink.installCopy(from: source, to: target, descriptor: descriptor) {
                copyError = NSError(domain: "Athos.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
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
