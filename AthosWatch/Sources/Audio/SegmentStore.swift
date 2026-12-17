import AVFoundation
import Foundation

/// 读取并管理 Documents/Segments 下的录音分段。
/// 只依赖 sidecar JSON，不读音频本身，所以列表刷新很便宜。
@MainActor
final class SegmentStore: ObservableObject {

    @Published private(set) var segments: [SegmentInfo] = []
    @Published private(set) var totalBytes: Int = 0
    @Published private(set) var totalDuration: Double = 0
    /// 目录里到底有多少文件（可能远多于列表展示条数）
    @Published private(set) var totalCount: Int = 0

    /// 一次最多列多少条。手表屏幕滚动几十条已经是极限，也避免卡顿。
    let displayLimit = 60

    let directory: URL

    init() {
        directory = SegmentInfo.directory
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        )) ?? []

        // 以音频文件本身为准，而不是以 sidecar 为准。
        // 反面教材：App 被强杀时最后一段的 json 根本没写出来，只读 json 会让这段
        // 29KB 的残废文件在界面上完全消失——用户既看不到也删不掉，只能等它占空间。
        // 正在写入的切片（旁边有 .writing 占位）不进列表：它还没有 moov，
        // 会被误判成损坏文件，用户可能把本次仍在采集的录音删掉（P0-01）。
        let audioFiles = SegmentFilePolicy.visibleAudioFiles(
            files.filter { $0.pathExtension == "m4a" }
        )
        .sorted { $0.lastPathComponent > $1.lastPathComponent }

        let decoder = LinkPayload.decoder
        var entries: [SegmentInfo] = []
        var bytes = 0
        var seconds = 0.0

        for url in audioFiles {
            let sidecar = url.deletingPathExtension().appendingPathExtension("json")
            var info: SegmentInfo

            if let data = try? Data(contentsOf: sidecar),
               let decoded = try? decoder.decode(SegmentInfo.self, from: data) {
                info = decoded
            } else {
                // 没有元数据：从文件名取时间，从文件本身验证可读性
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let started = SegmentInfo.date(fromFileName: url.lastPathComponent)
                    ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? Date(timeIntervalSince1970: 0)
                let readable = (try? AVAudioFile(forReading: url)).map { file in
                    Double(file.length) / file.processingFormat.sampleRate
                }
                info = SegmentInfo(
                    url: url,
                    startedAt: started,
                    duration: readable ?? 0,
                    bytes: size,
                    isDamaged: readable == nil
                )
            }

            bytes += info.bytes
            seconds += info.duration
            if entries.count < displayLimit {
                entries.append(info)
            }
        }

        totalCount = audioFiles.count
        totalBytes = bytes
        totalDuration = seconds
        // 损坏段置顶：它占空间、播不了、只能靠左滑删，埋在一堆正常段中间等于没人发现
        segments = entries.sorted {
            if $0.isDamaged != $1.isDamaged { return $0.isDamaged }
            return $0.startedAt > $1.startedAt
        }
    }

    var damagedCount: Int {
        segments.filter(\.isDamaged).count
    }

    /// 删除一段：先复查写入标记，再删音频；只有音频确实删除成功后才清 sidecar。
    /// 返回是否确实删掉了（文件本来就不存在且没有写入标记视为已删除）。
    /// 失败时保留列表与元数据，以实际文件为准（P0-01）。
    @discardableResult
    func delete(_ info: SegmentInfo) -> Bool {
        // 统一走 `SegmentFileDeletion`：与详情页、自动清理共用同一套保护与顺序语义。
        let outcome = SegmentFileDeletion.delete(audioURL: info.url)
        reload()
        return outcome.succeeded
    }

    func deleteDamaged() {
        for info in segments where info.isDamaged { _ = delete(info) }
    }

    func deleteAll() {
        for info in segments { _ = delete(info) }
    }
}

/// 试听：手表扬声器或已连接的蓝牙耳机。
@MainActor
final class SegmentPlayer: NSObject, ObservableObject {

    @Published private(set) var playingURL: URL?

    private var player: AVAudioPlayer?
    /// 只有本播放器确实激活过音频会话，才有资格在停止时释放它（P1-04）。
    private var ownsAudioSession = false

    /// 试听 / 停止。返回 false 表示这段临时无法播放（文件损坏或音频会话不可用）。
    @discardableResult
    func toggle(_ url: URL) -> Bool {
        if playingURL == url {
            stop()
            return true
        }
        stop()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [])
        do {
            try session.setActive(true)
        } catch {
            return false
        }
        ownsAudioSession = true
        guard let created = try? AVAudioPlayer(contentsOf: url) else {
            stop()
            return false
        }
        created.delegate = self
        guard created.play() else {
            stop()
            return false
        }
        player = created
        playingURL = url
        return true
    }

    func stop() {
        player?.stop()
        player = nil
        playingURL = nil
        // 没有播放行为时安全返回：绝不把录音采集正在使用的共享音频会话停掉。
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

extension SegmentPlayer: AVAudioPlayerDelegate {}
