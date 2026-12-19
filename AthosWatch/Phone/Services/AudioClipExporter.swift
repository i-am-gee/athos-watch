import AVFoundation
import Combine
import Foundation

/// 临时分享文件的目录管理：`tmp/AthosShare/<jobID>/`。
/// 单次导出独立目录；分享/保存结束或启动清扫时释放，绝不触碰 `Documents/Received` 原件。
enum ShareFileStore {

    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AthosShare", isDirectory: true)
    }

    static func makeJobDirectory() throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// 删除原件等隐私敏感动作：清理全部临时分享副本（review P1-09）。
    static func removeAll() {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for child in children {
            try? fm.removeItem(at: child)
        }
    }

    /// 启动时清扫超过 maxAge（默认 24 小时）且不属于活动任务的残留目录，返回清理数量。
    @discardableResult
    static func sweepStale(
        olderThan maxAge: TimeInterval = 24 * 3600,
        keeping: Set<String> = [],
        now: Date = Date()
    ) -> Int {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var removed = 0
        for child in children {
            guard !keeping.contains(child.lastPathComponent) else { continue }
            let values = try? child.resourceValues(forKeys: [.contentModificationDateKey])
            let modified = values?.contentModificationDate ?? .distantFuture
            if now.timeIntervalSince(modified) > maxAge {
                try? fm.removeItem(at: child)
                removed += 1
            }
        }
        return removed
    }
}

/// 按裁剪计划用 AVFoundation 真正裁剪并跨文件拼接音频，输出 M4A（临时文件）。
/// 同一时间只允许一个主动导出任务；取消或失败会清理未完成文件，不动原件。
///
/// 来源冻结（review R2-08）：导出开始时为计划中实际使用的每个录音段冻结
/// 文件 URL、版本、时长与实际文件内容摘要（即使来源描述未带摘要也计算并冻结）；
/// 导出完成及分享前均重新核对当前来源与冻结基准一致。
@MainActor
final class AudioClipExporter: ObservableObject {

    static let shared = AudioClipExporter()

    enum ExportError: LocalizedError, Equatable {
        case emptyPlan
        case busy
        case missingSource(String)
        case unverifiedTranscript(String)
        case noAudioTrack(String)
        case sourceChanged(String)
        case compositionFailed
        case exportFailed(String)
        case cancelled
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .emptyPlan: return "没有可导出的语音片段。"
            case .busy: return "正在导出上一段语音，请稍候。"
            case .missingSource(let id): return "录音「\(id)」不在手机上，无法导出。"
            case .unverifiedTranscript(let id):
                return "录音「\(id)」的历史转写缺少来源校验，不能按句子裁剪分享；请重新转写后再试。"
            case .noAudioTrack(let id): return "录音「\(id)」没有可用的音轨。"
            case .sourceChanged(let id): return "录音「\(id)」在导出前发生了变化，请重新选择。"
            case .compositionFailed: return "无法拼接所选语音片段。"
            case .exportFailed(let reason): return "导出失败：\(reason)"
            case .cancelled: return "已取消导出。"
            case .verificationFailed: return "导出的语音片段未通过校验，未生成分享文件。"
            }
        }
    }

    /// 导出开始时冻结的单个来源身份（review R2-08）。
    struct SourceIdentity: Equatable {
        let segmentID: String
        let url: URL
        let digest: String
        let revision: Int
        let mediaDuration: Double
    }

    /// 一次成功导出的结果：临时文件 + 冻结的来源基准。
    struct ExportResult: Equatable {
        let url: URL
        let plan: AudioClipPlan
        let frozen: [String: SourceIdentity]
    }

    @Published private(set) var isExporting = false
    /// 真实导出进度（0…1）；系统尚未报告时为 nil，界面用不确定进度指示
    @Published private(set) var progress: Double?
    @Published private(set) var activeJobID: UUID?

    private var session: AVAssetExportSession?
    private var cancelled = false

    /// 从录音库条目构造来源描述与文件 URL（只读原件）。
    static func catalog(items: [AudioLibrary.Item]) -> (sources: [String: AudioClipSource], urls: [String: URL]) {
        #if DEBUG
        // 隔离可写演示：真实录音库为空时用合成演示音频，让演示话题可走真实切片与复核。
        if items.isEmpty, let demo = IsolatedDemoAudio.catalog() { return demo }
        #endif
        var sources: [String: AudioClipSource] = [:]
        var urls: [String: URL] = [:]
        for item in items {
            let available = FileManager.default.fileExists(atPath: item.url.path)
            sources[item.id] = AudioClipSource(
                segmentID: item.id,
                mediaDuration: item.duration,
                revision: item.revision,
                sourceDigest: item.sourceDigest,
                isAvailable: available,
                isReplaced: item.recordReplaced,
                isTranscriptVerified: item.transcriptSourceVerified
            )
            urls[item.id] = item.url
        }
        return (sources, urls)
    }

    /// 导出开始时为计划中实际使用的来源冻结身份。
    /// 每个区间都独立核对来源描述与当前文件内容摘要；摘要缺失时计算并冻结，后续据此比较。
    nonisolated static func freezeSources(
        plan: AudioClipPlan,
        sources: [String: AudioClipSource],
        sourceURLs: [String: URL]
    ) throws -> [String: SourceIdentity] {
        var frozen: [String: SourceIdentity] = [:]
        for range in plan.ranges {
            guard range.duration > 0.01 else { throw ExportError.verificationFailed }
            if let existing = frozen[range.segmentID] {
                guard existing.revision == range.revision else {
                    throw ExportError.sourceChanged(range.segmentID)
                }
                continue
            }
            guard let url = sourceURLs[range.segmentID],
                  FileManager.default.fileExists(atPath: url.path) else {
                throw ExportError.missingSource(range.segmentID)
            }
            guard let source = sources[range.segmentID], source.isAvailable else {
                throw ExportError.missingSource(range.segmentID)
            }
            guard !source.isReplaced else { throw ExportError.sourceChanged(range.segmentID) }
            guard source.isTranscriptVerified else { throw ExportError.unverifiedTranscript(range.segmentID) }
            guard source.revision == range.revision else { throw ExportError.sourceChanged(range.segmentID) }
            guard source.mediaDuration.isFinite, source.mediaDuration > 0,
                  range.endSeconds <= source.mediaDuration + 0.05 else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            guard let digest = TranscriptFingerprint.file(at: url), !digest.isEmpty else {
                throw ExportError.missingSource(range.segmentID)
            }
            if let expected = source.sourceDigest, expected != digest {
                throw ExportError.sourceChanged(range.segmentID)
            }
            frozen[range.segmentID] = SourceIdentity(
                segmentID: range.segmentID,
                url: url,
                digest: digest,
                revision: source.revision,
                mediaDuration: source.mediaDuration
            )
        }
        return frozen
    }

    /// 独立复核：当前来源描述、文件位置与真实文件摘要必须与冻结基准完全一致。
    nonisolated static func verifyFrozen(
        _ frozen: [String: SourceIdentity],
        plan: AudioClipPlan,
        sources: [String: AudioClipSource],
        sourceURLs: [String: URL]
    ) throws {
        for range in plan.ranges {
            guard let identity = frozen[range.segmentID] else { throw ExportError.verificationFailed }
            guard let url = sourceURLs[range.segmentID], url == identity.url,
                  FileManager.default.fileExists(atPath: url.path) else {
                throw ExportError.missingSource(range.segmentID)
            }
            guard let source = sources[range.segmentID], source.isAvailable else {
                throw ExportError.missingSource(range.segmentID)
            }
            guard !source.isReplaced else { throw ExportError.sourceChanged(range.segmentID) }
            guard source.isTranscriptVerified else { throw ExportError.unverifiedTranscript(range.segmentID) }
            guard source.revision == identity.revision, source.revision == range.revision else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            guard source.mediaDuration.isFinite, source.mediaDuration > 0,
                  range.endSeconds <= min(source.mediaDuration, identity.mediaDuration) + 0.05 else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            guard let digest = TranscriptFingerprint.file(at: url), digest == identity.digest else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            if let expected = source.sourceDigest, expected != digest {
                throw ExportError.sourceChanged(range.segmentID)
            }
        }
    }

    private func checkCancelled() throws {
        if cancelled || Task.isCancelled { throw ExportError.cancelled }
    }

    /// 导出计划中的区间到临时目录，返回输出文件与冻结来源基准。
    /// 未交付（取消/失败/校验失败）的临时目录由本方法负责清理（review R2-08）。
    func export(
        plan: AudioClipPlan,
        fileName: String,
        sourceURLs: [String: URL],
        sources: [String: AudioClipSource],
        latestSources: (() -> (sources: [String: AudioClipSource], sourceURLs: [String: URL]))? = nil
    ) async throws -> ExportResult {
        guard plan.isExportable, !plan.ranges.isEmpty else { throw ExportError.emptyPlan }
        guard !isExporting else { throw ExportError.busy }
        isExporting = true
        progress = nil
        cancelled = false
        let jobID = UUID()
        activeJobID = jobID
        var directory: URL?
        var delivered = false
        defer {
            isExporting = false
            progress = nil
            activeJobID = nil
            session = nil
            if !delivered, let directory { ShareFileStore.remove(directory) }
        }

        let dir: URL
        do {
            dir = try ShareFileStore.makeJobDirectory()
        } catch {
            throw ExportError.exportFailed(error.localizedDescription)
        }
        directory = dir
        let outputURL = dir.appendingPathComponent(fileName)

        // 导出开始时冻结来源身份（摘要缺失时计算并冻结，review R2-08）
        let frozen = try Self.freezeSources(plan: plan, sources: sources, sourceURLs: sourceURLs)
        try checkCancelled()

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ExportError.compositionFailed }

        var cursor = CMTime.zero
        for range in plan.ranges {
            try checkCancelled()
            guard let url = sourceURLs[range.segmentID],
                  FileManager.default.fileExists(atPath: url.path) else {
                throw ExportError.missingSource(range.segmentID)
            }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            try checkCancelled()
            let sourceDuration = duration.seconds
            guard sourceDuration.isFinite, range.endSeconds <= sourceDuration + 0.08 else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first else {
                throw ExportError.noAudioTrack(range.segmentID)
            }
            try checkCancelled()
            guard sourceDuration.isFinite, range.duration > 0.01,
                  range.startSeconds >= 0, range.endSeconds <= sourceDuration + 0.08 else {
                throw ExportError.sourceChanged(range.segmentID)
            }
            let start = CMTime(seconds: range.startSeconds, preferredTimescale: 600)
            let rangeDuration = CMTime(seconds: range.duration, preferredTimescale: 600)
            try track.insertTimeRange(CMTimeRange(start: start, duration: rangeDuration),
                                      of: sourceTrack, at: cursor)
            cursor = CMTimeAdd(cursor, rangeDuration)
        }
        guard cursor.seconds > 0 else { throw ExportError.emptyPlan }

        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw ExportError.exportFailed("当前设备不支持 M4A 导出")
        }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        exportSession.outputURL = outputURL
        exportSession.outputFileType = .m4a
        exportSession.shouldOptimizeForNetworkUse = false
        session = exportSession

        let poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let value = exportSession.progress
                if value > 0.01, value < 0.999 {
                    self?.progress = Double(value)
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        defer { poller.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            exportSession.exportAsynchronously {
                switch exportSession.status {
                case .completed:
                    continuation.resume()
                case .cancelled:
                    continuation.resume(throwing: ExportError.cancelled)
                default:
                    let reason = exportSession.error?.localizedDescription ?? "未知错误"
                    continuation.resume(throwing: ExportError.exportFailed(reason))
                }
            }
        }
        try checkCancelled()

        // 导出后校验：文件存在、可读、有时长且与计划时长一致
        guard FileManager.default.fileExists(atPath: outputURL.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else {
            throw ExportError.verificationFailed
        }
        let exportedTime = try await AVURLAsset(url: outputURL).load(.duration)
        try checkCancelled()
        let exportedDuration = exportedTime.seconds
        let expected = plan.estimatedDuration
        guard exportedDuration.isFinite, exportedDuration > 0,
              abs(exportedDuration - expected) <= max(0.35, expected * 0.08) else {
            throw ExportError.verificationFailed
        }
        // 完成前独立复核最新来源与冻结身份一致（review R2-08 / B4.7）：
        // 导出期间录音库可能被同步/转写更新，必须重新读取当前状态而不是只看开始时的旧值。
        let current = latestSources?()
        let verifiedSources = current?.sources ?? sources
        let verifiedURLs = current?.sourceURLs ?? sourceURLs
        try Self.verifyFrozen(frozen, plan: plan, sources: verifiedSources, sourceURLs: verifiedURLs)
        try checkCancelled()
        progress = 1
        delivered = true
        return ExportResult(url: outputURL, plan: plan, frozen: frozen)
    }

    /// 生成后可试听/分享前再次核对来源：当前来源必须与导出开始时冻结的身份一致，
    /// 失效时调用方必须丢弃导出结果（review P1-08/R2-08）。
    func revalidate(
        _ result: ExportResult,
        sources: [String: AudioClipSource],
        sourceURLs: [String: URL]
    ) throws {
        guard FileManager.default.fileExists(atPath: result.url.path) else {
            throw ExportError.verificationFailed
        }
        try Self.verifyFrozen(result.frozen, plan: result.plan,
                              sources: sources, sourceURLs: sourceURLs)
    }

    func cancel() {
        cancelled = true
        session?.cancelExport()
    }
}
