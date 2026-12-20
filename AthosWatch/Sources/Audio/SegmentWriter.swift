import AVFoundation
import Foundation

/// `SegmentWriter.close()` 的完整结果，调用方据此决定登记、删除与提示。
/// （`SegmentSaveIssue` 定义在纯逻辑层 `WatchPolicy.swift`，供界面与测试共用。）
enum SegmentCloseOutcome {
    /// 完整保存：写好了 sidecar 并摘掉了 `.writing` 占位。
    case saved(SegmentInfo)
    /// 没有写入失败，但确实没有任何可用音频（没有开门 / 长度不足）。文件已清理。
    case empty
    /// 保存失败或部分保存，附具体问题；是否保留原件见 `issue.isPreserved`。
    case failed(SegmentSaveIssue)
}

/// 写入故障注入计划。默认 `.none`；仅测试与 DEBUG 启动参数使用。
struct SegmentWriterFault: Equatable {
    /// 模拟 `.writing` 占位创建失败（P0-01）。
    var failMarkerCreation = false
    /// 从第 N 次缓冲写入（1 起）开始注入写入失败；nil 表示不注入。
    /// `1` = 首次写入即失败；`3` = 前两次成功、之后失败（部分写入后失败）。
    var failFlushFromIndex: Int?
    /// 模拟读取文件大小属性失败。
    var failAttributeRead = false
    /// 模拟建立 `.recovery` 恢复保护标记失败（P0-R3-01）。
    var failRecoveryMarkerCreation = false
    /// 模拟 sidecar 元数据写入失败（P1-R3-02）。
    var failSidecarWrite = false
    /// 模拟 `.writing` 占位无法解除（P1-R3-02）。
    var failMarkerRemoval = false
    /// 模拟非零但封装损坏的音频（P1-R3-02）。
    var injectUnreadableAudio = false

    static let none = SegmentWriterFault()
}

/// 单段录音文件。使用 AAC 24 kbps 单声道，约 10.5 MB/小时。
/// 每段独立成文件，目的是让「崩溃 / 没电 / 被系统杀掉」最多只丢最后一段。
final class SegmentWriter {

    enum WriterError: LocalizedError, Equatable {
        case markerCreationFailed
        case bufferUnavailable

        var errorDescription: String? {
            switch self {
            case .markerCreationFailed: return "无法建立写入保护标记，已停止本次写入。"
            case .bufferUnavailable: return "无法分配录音缓冲区。"
            }
        }
    }

    let url: URL
    let startedAt: Date
    private var file: AVAudioFile?
    private var scratch: AVAudioPCMBuffer?
    /// 攒批时长。每 20ms 直接调一次 AVAudioFile.write 会让 AAC 每包都带固定开销，
    /// 实测码率被顶到 60–80 kbps（配置是 24 kbps），存储成本翻两三倍。
    private let flushSeconds: Double = 0.5
    /// 仅统计**成功写入编码器**的帧数（P0-R2-01）：失败缓冲不计入时长，
    /// 避免把没写进去的音频算进可恢复内容。
    private(set) var framesWritten: AVAudioFramePosition = 0
    private let sampleRate: Double
    /// 任一缓冲写入失败即为 true。
    private(set) var writeFailed = false
    private let fault: SegmentWriterFault
    private var flushCount = 0
    /// 同一场连续录音的会话标识与片序（写入 sidecar 并随描述符传给手机，
    /// 手机据此把多片按会话拼接与判定话题边界）。
    private let sessionID: UUID?
    private let sequence: Int?

    init(
        directory: URL,
        format: AVAudioFormat,
        fault: SegmentWriterFault = .none,
        sessionID: UUID? = nil,
        sequence: Int? = nil
    ) throws {
        self.sessionID = sessionID
        self.sequence = sequence
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let started = Date()
        let audioURL = directory.appendingPathComponent(
            Self.fileName(for: started, directory: directory)
        )
        let marker = audioURL.appendingPathExtension("writing")

        // 占位标记必须在音频文件对外可见**之前**建立并确认成功（P0-01）：
        // 反过来的话，切片在标记出现前就被列表/发送/清理看到；标记创建失败时
        // 后续所有依赖 `.writing` 的保护都会失效。
        let markerCreated = fault.failMarkerCreation
            ? false
            : FileManager.default.createFile(atPath: marker.path, contents: nil)
        guard markerCreated else {
            throw WriterError.markerCreationFailed
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: 24_000,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
        ]

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(
                forWriting: audioURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            try? FileManager.default.removeItem(at: marker)
            try? FileManager.default.removeItem(at: audioURL)
            throw error
        }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(format.sampleRate * flushSeconds)
        ) else {
            // watchOS 10 没有 AVAudioFile.close()：让局部 audioFile 离开作用域释放即可。
            _ = audioFile
            try? FileManager.default.removeItem(at: marker)
            try? FileManager.default.removeItem(at: audioURL)
            throw WriterError.bufferUnavailable
        }

        self.startedAt = started
        self.sampleRate = format.sampleRate
        self.url = audioURL
        self.file = audioFile
        self.scratch = buffer
        self.fault = fault
    }

    /// 写入占位文件。`close()` 删除它，`start()` 清扫上次被强杀的残留。
    var markerURL: URL { url.appendingPathExtension("writing") }

    /// 启动时处理上次留下的 `.writing` 占位（P0-01 / P0-R4-01）。
    ///
    /// 新进程里没有打开的 writer，但**不能无条件删掉所有 `.writing`**：
    /// 恢复标记建立失败而保守保留 `.writing` 的异常录音，会在下一次正常开始录音
    /// （同一进程内也会调用本函数）时被误清扫成「无标记历史残留」并重新获得补发资格。
    /// 规则：
    /// - 音频文件已不在：占位是孤立的，直接删除；
    /// - 音频旁已存在 `.json`：音频与元数据都完整，只是上次解除占位失败 → 摘占位即恢复可见；
    /// - 无 `.json`：无法区分「历史强杀残留」与「恢复标记建立失败的异常保留」→ 保守处理，
    ///   先尝试补建 `.recovery`（重试恢复保护），成功后才摘 `.writing`；补建失败则保留
    ///   `.writing` 继续保护。两种结果都不会进入自动发送/计数/自动清理。
    ///   真正没有任何保护标记的旧版残留仍按 300 秒策略补发（由 `WatchLink` 处理）。
    static func sweepStaleMarkers(in directory: URL) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".writing") {
            let writerMarker = directory.appendingPathComponent(name)
            let audioName = String(name.dropLast(".writing".count))
            let audioURL = directory.appendingPathComponent(audioName)
            guard fm.fileExists(atPath: audioURL.path) else {
                try? fm.removeItem(at: writerMarker)
                continue
            }
            let sidecar = audioURL.deletingPathExtension().appendingPathExtension("json")
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.removeItem(at: writerMarker)
                continue
            }
            let recovery = SegmentFilePolicy.recoveryMarkerURL(for: audioURL)
            let protected = fm.fileExists(atPath: recovery.path)
                || fm.createFile(atPath: recovery.path, contents: nil)
            if protected {
                try? fm.removeItem(at: writerMarker)
            }
        }
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        guard file != nil, let source = buffer.floatChannelData?[0] else { return }
        guard let scratch,
              let destination = scratch.floatChannelData?[0] else {
            failWrite()
            return
        }
        let capacity = Int(scratch.frameCapacity)
        let total = Int(buffer.frameLength)

        var offset = 0
        while offset < total {
            let used = Int(scratch.frameLength)
            let take = min(capacity - used, total - offset)
            guard take > 0 else { break }
            destination.advanced(by: used).update(from: source.advanced(by: offset), count: take)
            scratch.frameLength += AVAudioFrameCount(take)
            offset += take
            if Int(scratch.frameLength) >= capacity {
                flushScratch()
                if writeFailed { break }
            }
        }
    }

    /// 把攒够的 PCM 一次性交给编码器
    private func flushScratch() {
        guard !writeFailed, let file, let scratch, scratch.frameLength > 0 else { return }
        flushCount += 1
        let frames = AVAudioFramePosition(scratch.frameLength)

        if let failAt = fault.failFlushFromIndex, flushCount >= failAt {
            failWrite()
            scratch.frameLength = 0
            return
        }

        do {
            try file.write(from: scratch)
            framesWritten += frames
        } catch {
            // 写盘失败（磁盘满 / I/O 异常）：标记本轮失败并释放编码器（释放时会
            // 尽量封装已写入内容）。是否保留原件由 `close()` 按已成功写入量决定，
            // 不再无条件删除整个切片（P0-R2-01）。
            failWrite()
        }
        scratch.frameLength = 0
    }

    private func failWrite() {
        writeFailed = true
        self.file = nil
    }

    var duration: Double {
        sampleRate > 0 ? Double(framesWritten) / sampleRate : 0
    }

    /// 关闭文件并给出完整收尾结果。
    ///
    /// - 已经成功写入过内容：即使后续写入失败、收尾异常、可读性校验失败或
    ///   元数据写入失败，也**保留原件**并建立持久的 `.recovery` 恢复保护标记
    ///   （先建恢复标记再解除 `.writing`；恢复标记建不起来就保留 `.writing`），
    ///   不再进入自动发送、待发送计数与自动清理（P0-R2-01 / P0-R3-01）。
    /// - 首次写入即失败 / 从未写入：清理空残片与占位。
    /// - 属性读取失败不等同于空文件：保留原件并建立恢复保护。
    /// - 只有音频可读、sidecar 写入成功且 `.writing` 已解除，才返回 `.saved`（P1-R3-02）。
    func close() -> SegmentCloseOutcome {
        flushScratch()
        file = nil

        if writeFailed {
            if framesWritten > 0 {
                preserveForRecovery()
                return .failed(.partialWritePreserved)
            }
            cleanup()
            return .failed(.nothingWritten)
        }

        guard framesWritten > 0 else {
            cleanup()
            return .empty
        }

        // 摘掉 AVAudioFile 预留的 ~23KB free 原子，否则短句的存储开销会翻好几倍
        MP4Compactor.compact(url: url)

        if fault.injectUnreadableAudio {
            // 故障注入：非零但无法解码的音频
            try? Data(repeating: 0x5A, count: 2048).write(to: url)
        }

        guard isReadableAudio() else {
            preserveForRecovery()
            return .failed(.finalizePreserved)
        }
        guard let size = fileSize() else {
            // 读大小失败 ≠ 文件为空：保留原件并建立恢复保护（P0-R2-01）
            preserveForRecovery()
            return .failed(.fileInfoUnavailable)
        }
        guard size > 0, duration > 0 else {
            // 已经成功写入过帧却得到 0 字节：属于收尾异常，保留原件不删除。
            preserveForRecovery()
            return .failed(.finalizePreserved)
        }

        let info = SegmentInfo(
            url: url,
            startedAt: startedAt,
            duration: duration,
            bytes: size,
            sessionID: sessionID,
            sequence: sequence,
            wallEndedAt: Date(),
            schemaVersion: sessionID == nil ? nil : 2
        )
        let wroteSidecar = fault.failSidecarWrite ? false : SegmentInfo.writeSidecar(info)
        guard wroteSidecar else {
            // 音频本身可读，但没有元数据会被当成历史强杀残留补发：
            // 建立恢复保护，避免自动发送/清理，保留原件（P1-R3-02）。
            preserveForRecovery()
            return .failed(.metadataWriteFailed)
        }
        // 顺序要紧：先写完 sidecar 再摘占位文件。反过来的话，发送侧可能在
        // 「占位已摘、sidecar 还没落」的空隙里读到无元数据的分片，退到「从文件
        // 名猜时长」的老路径。先写后摘，摘的那一刻文件一定是完整的。
        guard removeWritingMarker() else {
            // 音频与 sidecar 都在，但占位没摘掉：启动清扫前不可见/不可发送。
            // 不报「已保存」为完整成功，避免用户看到保存成功却在列表找不到（P1-R3-02）。
            return .failed(.markerReleaseFailed)
        }
        return .saved(info)
    }

    /// 验证最终封装文件确实能打开、包含正长度且实际能读出有效 PCM 帧（P1-R3-02 / P1-R4-01）：
    /// 仅 `AVAudioFile(forReading:)` 成功且 `length > 0` 不足以证明音频数据可解码，
    /// 这里实际读取首段 PCM 帧，读失败或无帧视为不可读。
    private func isReadableAudio() -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let readable = try? AVAudioFile(forReading: url) else { return false }
        guard readable.length > 0 else { return false }
        let frames = AVAudioFrameCount(min(readable.length, 4096))
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: readable.processingFormat, frameCapacity: frames) else {
            return false
        }
        do {
            try readable.read(into: buffer)
        } catch {
            return false
        }
        return buffer.frameLength > 0
    }

    private func fileSize() -> Int? {
        if fault.failAttributeRead { return nil }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let number = attributes[.size] as? NSNumber else { return nil }
            return number.intValue
        } catch {
            return nil
        }
    }

    /// 为保留的异常录音建立恢复保护（P0-R3-01）：
    /// 先建立 `.recovery` 标记，成功后才解除 `.writing`；恢复标记失败则保留 `.writing`
    /// 作为保守保护（不发送、不自动清理、不可误删）。
    @discardableResult
    private func preserveForRecovery() -> Bool {
        guard establishRecoveryMarker() else { return false }
        _ = removeWritingMarker()
        return true
    }

    private func establishRecoveryMarker() -> Bool {
        if fault.failRecoveryMarkerCreation { return false }
        let marker = SegmentFilePolicy.recoveryMarkerURL(for: url)
        if FileManager.default.fileExists(atPath: marker.path) { return true }
        if FileManager.default.createFile(atPath: marker.path, contents: nil) { return true }
        // 建不了新文件（例如磁盘将满）时退而把现有 `.writing` 改名为 `.recovery`：
        // 改名不占新空间，同样能把「待恢复」持久化到下次启动之后。
        do {
            try FileManager.default.moveItem(at: markerURL, to: marker)
            return true
        } catch {
            return false
        }
    }

    /// 返回占位是否确实已解除（P1-R3-02）。
    private func removeWritingMarker() -> Bool {
        if fault.failMarkerRemoval { return false }
        let marker = markerURL
        guard FileManager.default.fileExists(atPath: marker.path) else { return true }
        do {
            try FileManager.default.removeItem(at: marker)
        } catch {
            return false
        }
        return !FileManager.default.fileExists(atPath: marker.path)
    }

    private func cleanup() {
        _ = removeWritingMarker()
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: SegmentFilePolicy.recoveryMarkerURL(for: url))
    }

    /// 文件名精确到毫秒。只用秒会导致「切段恰好落在同一秒」时相互覆盖，
    /// 这在音频回放或高速灌数据时是真实发生的。
    private static func fileName(for date: Date, directory: URL) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let base = "seg-\(formatter.string(from: date))"
        var candidate = "\(base).m4a"
        var counter = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path)
                || FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate + ".writing").path) {
            candidate = "\(base)-\(counter).m4a"
            counter += 1
        }
        return candidate
    }
}

struct SegmentInfo: Codable, Identifiable {
    var id: String { url.lastPathComponent }
    let url: URL
    let startedAt: Date
    let duration: Double
    let bytes: Int
    /// 没写完就被杀掉的分段：文件在、moov 没落盘，打不开也播不了，只能删
    var isDamaged: Bool = false
    /// 同一场连续录音的会话标识（自适应封存后同一场会话可持续产出多个片段）
    var sessionID: UUID? = nil
    /// 会话内片序，从 0 开始递增
    var sequence: Int? = nil
    /// 该片完成写入的现实时间
    var wallEndedAt: Date? = nil
    /// 协议版本（携带会话元数据时为 2）
    var schemaVersion: Int? = nil

    /// sidecar 里**只存文件名**。曾经的实现存绝对路径，App 一重装容器 UUID 就变，
    /// 整库侧写文件全部指向已删除的目录——列表看着有 12 段，点进去一段都打不开。
    private enum CodingKeys: String, CodingKey {
        case fileName
        case startedAt
        case duration
        case bytes
        /// 兼容旧版本写入的绝对路径
        case url
        case sessionID
        case sequence
        case wallEndedAt
        case schemaVersion
    }

    static var directory: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Segments", isDirectory: true)
    }

    init(
        url: URL,
        startedAt: Date,
        duration: Double,
        bytes: Int,
        isDamaged: Bool = false,
        sessionID: UUID? = nil,
        sequence: Int? = nil,
        wallEndedAt: Date? = nil,
        schemaVersion: Int? = nil
    ) {
        self.url = url
        self.startedAt = startedAt
        self.duration = duration
        self.bytes = bytes
        self.isDamaged = isDamaged
        self.sessionID = sessionID
        self.sequence = sequence
        self.wallEndedAt = wallEndedAt
        self.schemaVersion = schemaVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name: String
        if let stored = try container.decodeIfPresent(String.self, forKey: .fileName) {
            name = stored
        } else {
            // 旧格式：拿到绝对路径，只保留文件名部分
            let legacy = try container.decode(String.self, forKey: .url)
            name = URL(string: legacy)?.lastPathComponent
                ?? URL(fileURLWithPath: legacy).lastPathComponent
        }
        self.url = Self.directory.appendingPathComponent(name)
        self.startedAt = try container.decode(Date.self, forKey: .startedAt)
        self.duration = try container.decode(Double.self, forKey: .duration)
        self.bytes = try container.decode(Int.self, forKey: .bytes)
        self.isDamaged = false
        self.sessionID = try container.decodeIfPresent(UUID.self, forKey: .sessionID)
        self.sequence = try container.decodeIfPresent(Int.self, forKey: .sequence)
        self.wallEndedAt = try container.decodeIfPresent(Date.self, forKey: .wallEndedAt)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url.lastPathComponent, forKey: .fileName)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(duration, forKey: .duration)
        try container.encode(bytes, forKey: .bytes)
        try container.encodeIfPresent(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(sequence, forKey: .sequence)
        try container.encodeIfPresent(wallEndedAt, forKey: .wallEndedAt)
        try container.encodeIfPresent(schemaVersion, forKey: .schemaVersion)
    }

    /// 写入 sidecar 元数据，返回是否确实写盘成功（P1-R3-02）。
    @discardableResult
    static func writeSidecar(_ info: SegmentInfo) -> Bool {
        let sidecar = info.url.deletingPathExtension().appendingPathExtension("json")
        // 编解码策略必须和蓝牙传输用的一致（毫秒时间戳）。
        // 曾经这里用默认的 `JSONEncoder`（reference date 秒数），而读取端用
        // 毫秒时间戳，结果侧写文件**全部解不出来**，每次都静默退到「从文件名猜」。
        // 表面还能用，但 duration 和 bytes 永远是现场重算的，等于白写一份元数据。
        guard let data = try? LinkPayload.encoder.encode(info) else { return false }
        do {
            try data.write(to: sidecar, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 文件名形如 seg-20261116-193459-258.m4a，解析出起始时间。
    /// 具体规则在 Shared 的 `SegmentStamp`——手机端重放 Inbox 时要用同一份，
    /// 曾经这里和那边各写一份、各带一个同样的 bug（忘了剥扩展名）。
    static func date(fromFileName name: String) -> Date? {
        SegmentStamp.date(from: name)
    }
}
