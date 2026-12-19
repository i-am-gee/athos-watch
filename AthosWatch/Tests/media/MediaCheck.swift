import AVFoundation
import Foundation

/// 测试替身：AudioClipExporter.catalog(items:) 仅读取这些属性；macOS 命令行回归不编译 UIKit 的录音库。
enum AudioLibrary {
    struct Item {
        let id: String
        let url: URL
        let duration: Double
        let revision: Int
        let sourceDigest: String?
        let recordReplaced: Bool
        let transcriptSourceVerified: Bool
    }
}

/// 真实媒体导出回归（E4 必做真实媒体测试）：
/// 用 AVFoundation 合成不同频率的测试音，经由真实 `AudioClipExporter`（AVMutableComposition +
/// AVAssetExportSession M4A）导出，再用 `AVAssetReader` 解码输出 PCM 做频谱判定。
@main
struct MediaCheck {
    static var total = 0
    static var failed = 0

    static func check(_ ok: Bool, _ message: String, detail: String = "") {
        total += 1
        if !ok { failed += 1 }
        let line = detail.isEmpty ? message : "\(message)   ← \(detail)"
        print("  \(ok ? "PASS" : "FAIL")  \(line)")
    }

    // MARK: - 合成音源

    static let sampleRate = 44100.0

    /// 写入一段 m4a：tones 为按顺序拼接的 (频率, 秒数)。
    static func synthesize(url: URL, tones: [(hz: Double, seconds: Double)]) throws {
        try? FileManager.default.removeItem(at: url)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        for tone in tones {
            let frames = AVAudioFrameCount(tone.seconds * sampleRate)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            let ptr = buffer.floatChannelData![0]
            for i in 0..<Int(frames) {
                let phase = 2.0 * Double.pi * tone.hz * Double(i) / sampleRate
                ptr[i] = 0.45 * Float(sin(phase))
            }
            try file.write(from: buffer)
        }
    }

    // MARK: - 解码与频率判定

    struct PCM {
        let samples: [Float]
        let sampleRate: Double
    }

    static func decode(url: URL) async throws -> PCM {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw NSError(domain: "MediaCheck", code: 1) }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        reader.startReading()
        var samples: [Float] = []
        var sampleRate = sampleRate
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                        totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer else { continue }
            let count = length / MemoryLayout<Float>.size
            let floats = UnsafeRawPointer(pointer).bindMemory(to: Float.self, capacity: count)
            // 以首帧 format description 的采样率/声道数解码声道交错数据
            if let desc = CMSampleBufferGetFormatDescription(buffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                sampleRate = asbd.mSampleRate
                let channels = max(1, Int(asbd.mChannelsPerFrame))
                if channels == 1 {
                    samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: count))
                } else {
                    var i = 0
                    while i < count {
                        samples.append(floats[i])
                        i += channels
                    }
                }
            } else {
                samples.append(contentsOf: UnsafeBufferPointer(start: floats, count: count))
            }
        }
        return PCM(samples: samples, sampleRate: sampleRate)
    }

    /// 某时间窗内目标频率的能量占比（Goertzel 简化：直接正交累积）。
    static func energy(_ pcm: PCM, from: Double, to: Double, hz: Double) -> Double {
        let start = max(0, Int(from * pcm.sampleRate))
        let end = min(pcm.samples.count, Int(to * pcm.sampleRate))
        guard end > start else { return 0 }
        var re = 0.0
        var im = 0.0
        for i in start..<end {
            let t = Double(i - start) / pcm.sampleRate
            let angle = 2.0 * Double.pi * hz * t
            re += Double(pcm.samples[i]) * cos(angle)
            im += Double(pcm.samples[i]) * sin(angle)
        }
        let n = Double(end - start)
        return (re * re + im * im) / (n * n)
    }

    /// 判定窗口内主导频率；返回 (频率, 该频率能量, 次高能量比)。
    static func dominant(in pcm: PCM, from: Double, to: Double, candidates: [Double]) -> (hz: Double, energy: Double, ratio: Double) {
        let values = candidates.map { (hz: $0, e: energy(pcm, from: from, to: to, hz: $0)) }
        let sorted = values.sorted { $0.e > $1.e }
        let top = sorted[0]
        let second = sorted.dropFirst().first?.e ?? 0
        let ratio = second > 0 ? top.e / second : Double.infinity
        return (top.hz, top.e, ratio)
    }

    static func frequencyLabel(_ hz: Double) -> String { String(format: "%.0fHz", hz) }

    // MARK: - 主流程

    @MainActor
    static func main() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athos-media-check-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let urlA = dir.appendingPathComponent("seg-A.m4a")
        let urlB = dir.appendingPathComponent("seg-B.m4a")
        let urlC = dir.appendingPathComponent("seg-C.m4a")
        do {
            // A：0–2s 440Hz，2–4s 660Hz（用于验证同一文件内按偏移取不同内容）
            try synthesize(url: urlA, tones: [(440, 2.0), (660, 2.0)])
            // B：0–2s 880Hz（未选中/夹在中间）
            try synthesize(url: urlB, tones: [(880, 2.0)])
            // C：0–2s 660Hz
            try synthesize(url: urlC, tones: [(660, 2.0)])
        } catch {
            print("FAIL 合成测试音失败：\(error)")
            exit(1)
        }

        func duration(of url: URL) async -> Double {
            let asset = AVURLAsset(url: url)
            return ((try? await asset.load(.duration))?.seconds) ?? 0
        }
        let durA = await duration(of: urlA)
        let durB = await duration(of: urlB)
        let durC = await duration(of: urlC)
        check(abs(durA - 4.0) < 0.15 && abs(durB - 2.0) < 0.15 && abs(durC - 2.0) < 0.15,
              "合成测试音频时长符合预期", detail: "A=\(String(format: "%.2f", durA)) B=\(String(format: "%.2f", durB)) C=\(String(format: "%.2f", durC))")

        let digestA = TranscriptFingerprint.file(at: urlA)
        let digestB = TranscriptFingerprint.file(at: urlB)
        let digestC = TranscriptFingerprint.file(at: urlC)
        let urls: [String: URL] = ["A": urlA, "B": urlB, "C": urlC]
        let sources: [String: AudioClipSource] = [
            "A": AudioClipSource(segmentID: "A", mediaDuration: durA, revision: 1, sourceDigest: digestA),
            "B": AudioClipSource(segmentID: "B", mediaDuration: durB, revision: 1, sourceDigest: digestB),
            "C": AudioClipSource(segmentID: "C", mediaDuration: durC, revision: 1, sourceDigest: digestC)
        ]
        let base = Date()
        func sentence(_ id: String, _ segment: String, _ start: Double, _ len: Double) -> TranscriptSentence {
            TranscriptSentence(
                id: id, audioSegmentID: segment, audioOffset: start, audioDuration: len,
                text: "测试原话 \(id)", wallTime: base.addingTimeInterval(start),
                isTimeEstimated: false, speaker: .me
            )
        }
        let candidates = [440.0, 660.0, 880.0]
        let exporter = AudioClipExporter()

        // 1. 跨文件按顺序拼接，未选中的 880Hz 不混入
        do {
            let sentences = [
                sentence("A#r1#1", "A", 0.0, 1.0),
                sentence("B#r1#1", "B", 0.0, 1.0),
                sentence("C#r1#1", "C", 0.0, 1.0)
            ]
            let plan = AudioClipPlanner.makePlan(sentences: sentences,
                                                 selectedSentenceIDs: ["A#r1#1", "C#r1#1"],
                                                 sources: sources)
            check(plan.isExportable && plan.ranges.count == 2 && abs(plan.estimatedDuration - 2.0) < 0.01,
                  "跨文件计划为两段且总时长 2.0s",
                  detail: "ranges=\(plan.ranges.map { "\($0.segmentID):\($0.duration)" })")
            let result = try await exporter.export(plan: plan, fileName: "clip1.m4a",
                                                   sourceURLs: urls, sources: sources)
            check(FileManager.default.fileExists(atPath: result.url.path), "导出文件存在")
            let pcm = try await decode(url: result.url)
            let outDuration = Double(pcm.samples.count) / pcm.sampleRate
            check(abs(outDuration - 2.0) <= 0.2, "导出时长符合计划（±0.2s）",
                  detail: String(format: "实际 %.2f s", outDuration))
            let first = dominant(in: pcm, from: 0.15, to: 0.85, candidates: candidates)
            let second = dominant(in: pcm, from: 1.15, to: 1.85, candidates: candidates)
            check(first.hz == 440 && first.ratio > 4, "第一段为 440Hz（A 文件选中区间）",
                  detail: "\(frequencyLabel(first.hz)) ratio=\(String(format: "%.1f", first.ratio))")
            check(second.hz == 660 && second.ratio > 4, "第二段为 660Hz（C 文件选中区间）",
                  detail: "\(frequencyLabel(second.hz)) ratio=\(String(format: "%.1f", second.ratio))")
            let leakB = energy(pcm, from: 0.15, to: 1.85, hz: 880)
            let toneA = energy(pcm, from: 0.15, to: 1.85, hz: 440)
            check(leakB < toneA * 0.05, "未选中的 880Hz 区间没有混入（能量泄漏 < 5%）",
                  detail: String(format: "880=%.5f 440=%.5f", leakB, toneA))
            // 导出结果可被独立复核
            try exporter.revalidate(result, sources: sources, sourceURLs: urls)
            check(true, "导出完成后 revalidate 通过（来源未被篡改）")
        } catch {
            check(false, "跨文件导出失败：\(error)")
        }

        // 2. 交错来源 A、B、A 仍按句子真实顺序输出（A 内不同偏移对应不同频率）
        do {
            let sentences = [
                sentence("A#r1#1", "A", 0.0, 1.0),
                sentence("B#r1#1", "B", 0.0, 1.0),
                sentence("A#r1#2", "A", 2.5, 1.0)
            ]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: sources)
            check(plan.isExportable && plan.ranges.count == 3,
                  "交错来源计划保持三段顺序",
                  detail: plan.ranges.map { "\($0.segmentID)@\($0.startSeconds)" }.joined(separator: ","))
            let result = try await exporter.export(plan: plan, fileName: "clip2.m4a",
                                                   sourceURLs: urls, sources: sources)
            let pcm = try await decode(url: result.url)
            let outDuration = Double(pcm.samples.count) / pcm.sampleRate
            check(abs(outDuration - 3.0) <= 0.25, "交错导出时长 3.0s（±0.25s）",
                  detail: String(format: "实际 %.2f s", outDuration))
            let w1 = dominant(in: pcm, from: 0.15, to: 0.85, candidates: candidates)
            let w2 = dominant(in: pcm, from: 1.15, to: 1.85, candidates: candidates)
            let w3 = dominant(in: pcm, from: 2.15, to: 2.85, candidates: candidates)
            check(w1.hz == 440 && w2.hz == 880 && w3.hz == 660,
                  "输出顺序为 440Hz → 880Hz → 660Hz（A[0s] → B → A[2.5s]）",
                  detail: "\(frequencyLabel(w1.hz)) → \(frequencyLabel(w2.hz)) → \(frequencyLabel(w3.hz))")
            check(w1.ratio > 4 && w2.ratio > 4 && w3.ratio > 4, "三段主导频率均清晰（能量比 > 4）",
                  detail: String(format: "%.1f / %.1f / %.1f", w1.ratio, w2.ratio, w3.ratio))
        } catch {
            check(false, "交错来源导出失败：\(error)")
        }

        // 3. 同文件重叠句合并，不重复输出
        do {
            let sentences = [
                sentence("A#r1#1", "A", 0.0, 1.0),
                sentence("A#r1#2", "A", 0.5, 1.0)
            ]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: sources)
            check(plan.ranges.count == 1 && abs(plan.estimatedDuration - 1.5) < 0.01,
                  "同文件重叠区间合并为 1.5s 单段", detail: "ranges=\(plan.ranges.count)")
            let result = try await exporter.export(plan: plan, fileName: "clip3.m4a",
                                                   sourceURLs: urls, sources: sources)
            let pcm = try await decode(url: result.url)
            let outDuration = Double(pcm.samples.count) / pcm.sampleRate
            check(abs(outDuration - 1.5) <= 0.2, "重叠合并后导出时长 1.5s（±0.2s）",
                  detail: String(format: "实际 %.2f s", outDuration))
        } catch {
            check(false, "重叠合并导出失败：\(error)")
        }

        // 4. 导出完成前最新来源被替换 → 拒绝提交旧结果
        do {
            let sentences = [sentence("A#r1#1", "A", 0.0, 1.0)]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: sources)
            let replacedSources: [String: AudioClipSource] = [
                "A": AudioClipSource(segmentID: "A", mediaDuration: durA, revision: 1, sourceDigest: digestA, isReplaced: true)
            ]
            do {
                _ = try await exporter.export(plan: plan, fileName: "clip4.m4a",
                                              sourceURLs: urls, sources: sources,
                                              latestSources: { (replacedSources, urls) })
                check(false, "最新来源已替换仍被提交（应拒绝）")
            } catch let error as AudioClipExporter.ExportError {
                check(error == .sourceChanged("A"), "最新来源被替换时导出拒绝提交", detail: "\(error)")
            }
            // 取消/失败后共享临时目录中不应留下本次半成品
            let shareRoot = ShareFileStore.root
            let jobDirs: [URL] = (try? FileManager.default.contentsOfDirectory(at: shareRoot, includingPropertiesForKeys: nil)) ?? []
            var leftovers: [URL] = []
            for job in jobDirs {
                let files: [URL] = (try? FileManager.default.contentsOfDirectory(at: job, includingPropertiesForKeys: nil)) ?? []
                leftovers.append(contentsOf: files)
            }
            check(!leftovers.contains { $0.lastPathComponent.contains("clip4") },
                  "拒绝提交后无 clip4 半成品残留")
        } catch {
            check(false, "来源替换故障注入异常：\(error)")
        }

        // 5. 导出成功后原件被替换 → revalidate 拦截正式分享
        do {
            let sentences = [sentence("A#r2#1", "A", 0.0, 1.0)]
            let rev2 = ["A": AudioClipSource(segmentID: "A", mediaDuration: durA, revision: 2, sourceDigest: digestA)]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: rev2)
            let result = try await exporter.export(plan: plan, fileName: "clip5.m4a",
                                                   sourceURLs: urls, sources: rev2)
            do {
                try exporter.revalidate(result, sources: sources, sourceURLs: urls)
                check(false, "原件版本变化后 revalidate 未拦截（应拒绝）")
            } catch let error as AudioClipExporter.ExportError {
                check(error == .sourceChanged("A"), "导出后来源版本变化时 revalidate 拦截", detail: "\(error)")
            }
        } catch {
            check(false, "revalidate 场景导出异常：\(error)")
        }

        // 6. 未校验转写来源拒绝按旧区间裁剪
        do {
            let sentences = [sentence("A#r1#1", "A", 0.0, 1.0)]
            let unverified: [String: AudioClipSource] = [
                "A": AudioClipSource(segmentID: "A", mediaDuration: durA, revision: 1,
                                     sourceDigest: digestA, isTranscriptVerified: false)
            ]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: unverified)
            check(!plan.isExportable, "未校验转写来源的计划不可导出")
            check(plan.issues.contains(.unverifiedTranscript(sentenceID: "A#r1#1", segmentID: "A")),
                  "问题类型为 unverifiedTranscript")
            do {
                _ = try await exporter.export(plan: plan, fileName: "clip6.m4a",
                                              sourceURLs: urls, sources: unverified)
                check(false, "未校验转写来源竟被导出（应拒绝）")
            } catch let error as AudioClipExporter.ExportError {
                check(error == .emptyPlan, "严格模式下未校验转写计划被导出器拒绝", detail: "\(error)")
            }
            // 即使显式允许部分导出，未校验转写也不会进入可用区间
            let partial = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil,
                                                    sources: unverified, allowPartial: true)
            check(!partial.isExportable && partial.ranges.isEmpty,
                  "部分模式下未校验转写来源仍不生成可导出区间")
            // 纵深防御：即便调用方绕过规划器构造计划，冻结来源时仍按来源身份拒绝
            let forged = AudioClipPlan(
                ranges: [AudioClipRange(segmentID: "A", startSeconds: 0, endSeconds: 1,
                                        sentenceIDs: ["A#r1#1"], revision: 1)],
                issues: [], requestedCount: 1, includedCount: 1, includesPartial: true
            )
            do {
                _ = try AudioClipExporter.freezeSources(plan: forged, sources: unverified, sourceURLs: urls)
                check(false, "伪造计划绕过了未校验转写拦截（应拒绝）")
            } catch let error as AudioClipExporter.ExportError {
                check(error == .unverifiedTranscript("A"), "冻结来源时按身份拒绝未校验转写", detail: "\(error)")
            }
        } catch {
            check(false, "未校验转写场景异常：\(error)")
        }

        // 7. 来源摘要与实际文件不一致 → 导出前拒绝
        do {
            let sentences = [sentence("A#r1#1", "A", 0.0, 1.0)]
            let tampered: [String: AudioClipSource] = [
                "A": AudioClipSource(segmentID: "A", mediaDuration: durA, revision: 1, sourceDigest: "0000deadbeef")
            ]
            let plan = AudioClipPlanner.makePlan(sentences: sentences, selectedSentenceIDs: nil, sources: tampered)
            do {
                _ = try await exporter.export(plan: plan, fileName: "clip7.m4a",
                                              sourceURLs: urls, sources: tampered)
                check(false, "摘要不一致仍被导出（应拒绝）")
            } catch let error as AudioClipExporter.ExportError {
                check(error == .sourceChanged("A"), "来源摘要与实际文件不一致时拒绝导出", detail: "\(error)")
            }
        } catch {
            check(false, "摘要不一致场景异常：\(error)")
        }

        print("---------------------------------------------")
        print("真实媒体导出检查 \(total) 项，失败 \(failed) 项")
        if failed > 0 { exit(1) }
    }
}
