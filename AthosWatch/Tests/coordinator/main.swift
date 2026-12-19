import AVFoundation
import Combine
import Foundation

/// 隔离测试替身：仅提供协调器需要的录音库字段。
@MainActor
final class AudioLibrary {
    static let shared = AudioLibrary()

    struct Item {
        let id: String
        let url: URL
        let duration: Double
        let revision: Int
        let sourceDigest: String?
        let recordReplaced: Bool
        let transcriptSourceVerified: Bool
    }

    var items: [Item] = []
}

/// 隔离测试替身：协调器只读取演示标记与日期快照/状态。
@MainActor
final class TopicStore {
    static let shared = TopicStore()

    var isDemoMode = false
    var allowsIsolatedDemoWrites = false

    enum DayStatus: Equatable {
        case idle
        case organizing
        case ready
        case failed(String)
    }

    var snapshotsByDay: [Date: TopicDaySnapshot] = [:]
    var statusByDay: [Date: DayStatus] = [:]

    func snapshot(for day: Date) -> TopicDaySnapshot? {
        snapshotsByDay[Calendar.current.startOfDay(for: day)]
    }

    func status(for day: Date) -> DayStatus {
        statusByDay[Calendar.current.startOfDay(for: day)] ?? .idle
    }
}

/// 话题语音协调器集成回归（review 第二轮整改第三批）：
/// 真实 `TopicClipCoordinator` + 真实 `TopicClipCache` + 真实 `AudioClipExporter`（AVFoundation 实际导出），
/// 覆盖 R01 分享前来源/缓存复核、R02 部分导出必须用户确认且预热不降级、R08 后台串行预热队列与按日缓存失效。
@main
struct CoordinatorCheck {
    static var total = 0
    static var failed = 0

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        total += 1
        if condition {
            print("  PASS  \(name)")
        } else {
            failed += 1
            print("  FAIL  \(name)  \(detail())")
        }
    }

    static let sampleRate = 44_100.0

    static func synthesize(url: URL, seconds: Double) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        let totalFrames = Int(seconds * sampleRate)
        var written = 0
        while written < totalFrames {
            let count = min(44_100, totalFrames - written)
            buffer.frameLength = AVAudioFrameCount(count)
            let channel = buffer.floatChannelData![0]
            for index in 0..<count {
                let t = Double(written + index) / sampleRate
                channel[index] = Float(sin(2 * Double.pi * 330 * t) * 0.05)
            }
            try file.write(from: buffer)
            written += count
        }
    }

    @MainActor
    static func waitFor(_ timeout: TimeInterval = 12, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return condition()
    }

    @MainActor
    static func main() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("athos-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let audioURL = root.appendingPathComponent("seg-test.m4a")
        do {
            try synthesize(url: audioURL, seconds: 8)
        } catch {
            print("FAIL  合成测试音频失败：\(error)")
            exit(1)
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10))!
        let dayKey = TopicClipRules.dayKey(for: day, calendar: calendar)

        func item(revision: Int = 1) -> AudioLibrary.Item {
            AudioLibrary.Item(
                id: "seg-test", url: audioURL, duration: 8, revision: revision,
                sourceDigest: nil, recordReplaced: false, transcriptSourceVerified: true
            )
        }
        func sentence(_ id: String, seg: String = "seg-test", offset: Double,
                      duration: Double = 1, text: String) -> TranscriptSentence {
            TranscriptSentence(
                id: id, audioSegmentID: seg, audioOffset: offset, audioDuration: duration,
                text: text, wallTime: day.addingTimeInterval(offset), isTimeEstimated: false,
                speaker: .unknown
            )
        }
        func topic(_ id: String, _ sentences: [TranscriptSentence], order: Int = 0) -> TopicDisplayItem {
            TopicDisplayItem(
                id: id, order: order, title: "话题 \(id)", summary: "摘要",
                startAt: day, endAt: day.addingTimeInterval(30),
                sentences: sentences, actionItems: [], speakers: []
            )
        }
        func setSnapshot(_ topics: [TopicDisplayItem]) {
            TopicStore.shared.snapshotsByDay[Calendar.current.startOfDay(for: day)] = TopicDaySnapshot(
                day: day, topics: topics, ignoredSentenceIDs: [], isStale: false
            )
        }

        let fullTopic = topic("topic-full", [
            sentence("s1", offset: 0.2, text: "周五前确认名单"),
            sentence("s2", offset: 2.0, text: "周二下午过流程")
        ])
        let otherTopic = topic("topic-other", [
            sentence("s3", offset: 4.0, text: "下午三点同步进度")
        ], order: 1)
        let partialTopic = topic("topic-partial", [
            sentence("s4", offset: 0.2, text: "这句有录音"),
            sentence("s5", seg: "seg-missing", offset: 0.2, text: "这句缺录音")
        ])

        // 1. R01：真实导出 → 缓存清单/文件 → 分享前复核
        do {
            AudioLibrary.shared.items = [item()]
            setSnapshot([fullTopic])
            let cache = TopicClipCache(root: root.appendingPathComponent("cache1"), budgetBytes: 64 * 1024 * 1024)
            let coordinator = TopicClipCoordinator(exporter: AudioClipExporter(), cache: cache)
            coordinator.prepare(day: day, dayKey: dayKey, topic: fullTopic)
            let ready = await waitFor {
                if case .ready = coordinator.state(dayKey: dayKey, topic: fullTopic) { return true }
                return false
            }
            check("真实导出并写入长期缓存", ready)
            if case .ready(let url, let fromCache, let isPartial) = coordinator.state(dayKey: dayKey, topic: fullTopic) {
                check("首次生成来自真实导出且完整",
                      !fromCache && !isPartial && FileManager.default.fileExists(atPath: url.path))
                let sources = AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
                let cacheKey = TopicClipRules.cacheKey(dayKey: dayKey, topic: fullTopic, sources: sources)
                check("缓存目录含清单与音频文件",
                      FileManager.default.fileExists(atPath: cache.audioURL(forKey: cacheKey).path)
                      && cache.manifest(forKey: cacheKey) != nil)
                let verified = coordinator.verifyReady(day: day, dayKey: dayKey, topicID: fullTopic.id)
                check("分享前复核通过并返回缓存文件",
                      verified != nil && verified?.path == cache.audioURL(forKey: cacheKey).path)

                // 新协调器命中缓存，不重复导出
                let second = TopicClipCoordinator(exporter: AudioClipExporter(), cache: cache)
                second.prepare(day: day, dayKey: dayKey, topic: fullTopic)
                if case .ready(_, let hitCache, _) = second.state(dayKey: dayKey, topic: fullTopic) {
                    check("再次打开命中长期缓存", hitCache)
                } else {
                    check("再次打开命中长期缓存", false, "\(second.state(dayKey: dayKey, topic: fullTopic))")
                }

                // 原始录音版本变化：旧切片一律拒绝分享
                AudioLibrary.shared.items = [item(revision: 2)]
                check("原始录音版本变化后旧切片被拒绝分享",
                      coordinator.verifyReady(day: day, dayKey: dayKey, topicID: fullTopic.id) == nil)
                if case .failed(let message) = coordinator.state(dayKey: dayKey, topic: fullTopic) {
                    check("失效后状态提示重新生成", message.contains("重新生成"), message)
                } else {
                    check("失效后状态提示重新生成", false)
                }

                // 恢复来源后重新生成，再破坏缓存文件内容：复核必须拦截
                AudioLibrary.shared.items = [item()]
                coordinator.prepare(day: day, dayKey: dayKey, topic: fullTopic, force: true)
                let regenerated = await waitFor {
                    if case .ready(_, _, let partial) = coordinator.state(dayKey: dayKey, topic: fullTopic) {
                        return !partial
                    }
                    return false
                }
                check("来源恢复后可重新生成缓存", regenerated)
                try? "corrupted".write(to: cache.audioURL(forKey: cacheKey), atomically: true, encoding: .utf8)
                check("缓存音频被篡改时复核拒绝分享",
                      coordinator.verifyReady(day: day, dayKey: dayKey, topicID: fullTopic.id) == nil)
                check("缓存损坏会清掉失效缓存", cache.manifest(forKey: cacheKey) == nil)
            } else {
                check("首次生成应处于 ready", false, "\(coordinator.state(dayKey: dayKey, topic: fullTopic))")
            }
        }

        // 2. R02：部分导出必须用户明确确认；预热不降级；确认仅对当时来源有效
        do {
            AudioLibrary.shared.items = [item()]
            setSnapshot([partialTopic])
            let cache = TopicClipCache(root: root.appendingPathComponent("cache2"), budgetBytes: 64 * 1024 * 1024)
            let coordinator = TopicClipCoordinator(exporter: AudioClipExporter(), cache: cache)

            coordinator.prewarm(day: day, dayKey: dayKey, topics: [partialTopic])
            try? await Task.sleep(nanoseconds: 500_000_000)
            if case .idle = coordinator.state(dayKey: dayKey, topic: partialTopic) {
                check("后台预热不会自动降级为部分导出", true)
            } else {
                check("后台预热不会自动降级为部分导出", false, "\(coordinator.state(dayKey: dayKey, topic: partialTopic))")
            }

            coordinator.prepare(day: day, dayKey: dayKey, topic: partialTopic)
            let needsConfirm = await waitFor {
                if case .needsConfirmation = coordinator.state(dayKey: dayKey, topic: partialTopic) { return true }
                return false
            }
            check("严格计划失败进入待确认状态", needsConfirm)
            if case .needsConfirmation(let info) = coordinator.state(dayKey: dayKey, topic: partialTopic) {
                check("待确认展示总句数/可用句数/缺失句数/缺失原因/预计时长",
                      info.totalSentences == 2 && info.availableSentences == 1 && info.missingSentences == 1
                      && !info.missingReasons.isEmpty && info.estimatedDuration > 0,
                      "\(info)")
                check("未确认前不产生可分享文件",
                      coordinator.verifyReady(day: day, dayKey: dayKey, topicID: partialTopic.id) == nil)
            } else {
                check("待确认统计应可读取", false)
            }

            coordinator.confirmPartial(day: day, dayKey: dayKey, topicID: partialTopic.id)
            let partialReady = await waitFor {
                if case .ready(_, _, let partial) = coordinator.state(dayKey: dayKey, topic: partialTopic),
                   partial { return true }
                return false
            }
            check("用户确认后才生成部分片段", partialReady)
            check("已确认的部分片段在来源不变时可分享",
                  coordinator.verifyReady(day: day, dayKey: dayKey, topicID: partialTopic.id) != nil)

            AudioLibrary.shared.items = [item(revision: 2)]
            check("部分片段来源变化后同样拒绝分享",
                  coordinator.verifyReady(day: day, dayKey: dayKey, topicID: partialTopic.id) == nil)

            // 待确认期间来源变化：确认必须失效
            AudioLibrary.shared.items = [item()]
            coordinator.prepare(day: day, dayKey: dayKey, topic: partialTopic, force: true)
            _ = await waitFor {
                if case .needsConfirmation = coordinator.state(dayKey: dayKey, topic: partialTopic) { return true }
                return false
            }
            AudioLibrary.shared.items = [item(revision: 3)]
            coordinator.confirmPartial(day: day, dayKey: dayKey, topicID: partialTopic.id)
            if case .failed = coordinator.state(dayKey: dayKey, topic: partialTopic) {
                check("待确认期间来源变化后确认失效", true)
            } else {
                check("待确认期间来源变化后确认失效", false, "\(coordinator.state(dayKey: dayKey, topic: partialTopic))")
            }
            AudioLibrary.shared.items = [item()]
        }

        // 3. R08：后台预热按队列串行完成全部待缓存话题；失效其他日期不影响本日缓存
        do {
            AudioLibrary.shared.items = [item()]
            setSnapshot([fullTopic, otherTopic])
            let cache = TopicClipCache(root: root.appendingPathComponent("cache3"), budgetBytes: 64 * 1024 * 1024)
            let coordinator = TopicClipCoordinator(exporter: AudioClipExporter(), cache: cache)
            coordinator.prewarm(day: day, dayKey: dayKey, topics: [fullTopic, otherTopic])
            let bothReady = await waitFor(25) {
                if case .ready = coordinator.state(dayKey: dayKey, topic: fullTopic),
                   case .ready = coordinator.state(dayKey: dayKey, topic: otherTopic) {
                    return true
                }
                return false
            }
            check("预热队列串行完成全部待缓存话题", bothReady,
                  "full=\(coordinator.state(dayKey: dayKey, topic: fullTopic)) other=\(coordinator.state(dayKey: dayKey, topic: otherTopic))")
            let sources = AudioClipExporter.catalog(items: AudioLibrary.shared.items).sources
            check("两条话题切片均已写入长期缓存",
                  cache.cachedClip(dayKey: dayKey, topic: fullTopic, sources: sources) != nil
                  && cache.cachedClip(dayKey: dayKey, topic: otherTopic, sources: sources) != nil)

            coordinator.invalidate(dayKey: "2026-12-19")
            check("失效其他日期不删除本日有效缓存",
                  cache.cachedClip(dayKey: dayKey, topic: fullTopic, sources: sources) != nil)
        }

        print("---------------------------------------------")
        print(failed == 0 ? "全部通过（\(total) 项）" : "失败 \(failed) / \(total) 项")
        exit(failed == 0 ? 0 : 1)
    }
}
