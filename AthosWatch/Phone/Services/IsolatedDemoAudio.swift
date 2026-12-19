#if DEBUG
import AVFoundation
import Foundation

/// 隔离可写演示环境（仅 DEBUG，启动参数 `-isolatedDemo` 配合 `-seedTopicDemo`）。
///
/// 生成一段合成的演示音频并只写入 `Caches/AthosIsolatedDemo/`，让演示话题能够走真实的
/// 话题语音切片、分享复核与部分导出确认流程；演示承诺加入的待办/队列写入也落在同一隔离目录，
/// 不触碰真实录音库、待办覆盖层与命令队列文件。
@MainActor
enum IsolatedDemoAudio {

    static let segmentID = "seg-demo-session"
    static let mediaDuration: Double = 68

    static func prepareRoot() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AthosIsolatedDemo", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// 生成（或复用）演示音频：68 秒 220Hz 低音量 AAC，足以覆盖全部演示句子的媒体区间。
    static func audioURL() -> URL? {
        let root = prepareRoot()
        let url = root.appendingPathComponent("seg-demo-session.m4a")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let temp = root.appendingPathComponent("seg-demo-session.tmp.m4a")
        try? FileManager.default.removeItem(at: temp)
        let sampleRate = 44_100.0
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        do {
            let file = try AVAudioFile(forWriting: temp, settings: settings)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else {
                try? FileManager.default.removeItem(at: temp)
                return nil
            }
            let totalFrames = Int(sampleRate * mediaDuration)
            var written = 0
            while written < totalFrames {
                let count = min(44_100, totalFrames - written)
                buffer.frameLength = AVAudioFrameCount(count)
                if let channel = buffer.floatChannelData?[0] {
                    for index in 0..<count {
                        let t = Double(written + index) / sampleRate
                        channel[index] = Float(sin(2 * Double.pi * 220 * t) * 0.04)
                    }
                }
                try file.write(from: buffer)
                written += count
            }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temp, to: url)
            return url
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return nil
        }
    }

    static func catalog() -> (sources: [String: AudioClipSource], urls: [String: URL])? {
        guard TopicStore.shared.allowsIsolatedDemoWrites, let url = audioURL() else { return nil }
        let source = AudioClipSource(
            segmentID: segmentID,
            mediaDuration: mediaDuration,
            revision: 0,
            sourceDigest: nil,
            isAvailable: true,
            isReplaced: false,
            isTranscriptVerified: true
        )
        return ([segmentID: source], [segmentID: url])
    }
}
#endif
