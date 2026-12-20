import Foundation
import Combine

/// 会话级话题协调器：监听手表同一场会话内的转写，按规则检测话题切换；
/// 一旦确认前一个话题已封口（后续句子已进入新话题），立刻触发对应日期的话题分析。
///
/// 与分析流程解耦：这里只决定「什么时候该分析」，真正的校验/落盘仍走
/// `TopicStore.analyzeSettledTopic(days:)` → `TopicDigestService`，复用既有证据校验。
@MainActor
final class SessionTopicCoordinator: ObservableObject {

    static let shared = SessionTopicCoordinator()

    /// 已封口并触发分析的话题数量（界面与诊断使用）。
    @Published private(set) var settledTopicCount = 0
    @Published private(set) var lastSettledAt: Date?

    private var analyzedSignatures: Set<String> = []
    private var signatureOrder: [String] = []
    private let signatureLimit = 500
    /// 已排队、等待 TopicStore 确认接收的签名（防止同一封口话题重复排队）。
    private var pendingSignatures: Set<String> = []
    private var pendingTasks: [Task<Void, Never>] = []

    private init() {}

    /// 某段录音的转写保存后调用。
    func transcriptDidUpdate(segmentID: String) {
        let library = AudioLibrary.shared
        guard let target = library.items.first(where: { $0.id == segmentID }),
              let sessionID = target.sessionID else { return }

        let sorted = library.items
            .filter { $0.sessionID == sessionID && !$0.chunks.isEmpty }
            .sorted { lhs, rhs in
                let l = lhs.sequence ?? Int.max
                let r = rhs.sequence ?? Int.max
                if l != r { return l < r }
                return lhs.startedAt < rhs.startedAt
            }
        // 只取序号连续的会话前缀：中间缺片/未转写时停在前一片，
        // 不把缺口两侧直接相邻当作连续对话来判断换题。
        var items: [AudioLibrary.Item] = []
        var nextSequence = 0
        for item in sorted {
            if let sequence = item.sequence {
                // 必须从 0 开始的严格连续前缀：缺 0 号、跳号或重复都停在前一片
                guard sequence == nextSequence else { break }
                nextSequence = sequence + 1
            }
            items.append(item)
        }
        guard items.count >= 1 else { return }

        var sentences: [SessionTopicSentence] = []
        for item in items {
            let descriptor = SegmentDescriptor(
                id: item.id,
                startedAt: item.startedAt,
                duration: item.duration,
                bytes: item.bytes,
                digest: item.sourceDigest,
                sessionID: item.sessionID,
                sequence: item.sequence,
                wallEndedAt: item.wallEndedAt,
                timelineSpans: item.timelineSpans,
                timeZoneID: item.timeZoneID,
                schemaVersion: item.schemaVersion
            )
            for (index, chunk) in item.chunks.enumerated() {
                let startMapped = AssembledSession.wallTime(for: descriptor, mediaOffset: chunk.start)
                let endMapped = AssembledSession.wallEndTime(
                    for: descriptor,
                    mediaOffset: chunk.start,
                    duration: chunk.duration
                )
                sentences.append(SessionTopicSentence(
                    id: "\(item.id)#r\(item.revision)#\(index)",
                    text: chunk.text,
                    start: min(startMapped.date, endMapped.date),
                    end: max(endMapped.date, startMapped.date.addingTimeInterval(0.05)),
                    segmentID: item.id
                ))
            }
        }
        sentences.sort { $0.start < $1.start }

        let ranges = SessionTopicDetector.ranges(in: sentences)
        // 最后一个范围仍在进行中（尚未确认换题），只有前面已封口的话题立即分析。
        guard ranges.count >= 2 else { return }
        for range in ranges.dropLast() {
            let slice = Array(sentences[range])
            guard let first = slice.first, let last = slice.last else { continue }
            let signature = "\(sessionID.uuidString)|\(first.id)|\(last.id)|\(slice.count)|\(last.text.prefix(16))"
            guard !analyzedSignatures.contains(signature), !pendingSignatures.contains(signature) else { continue }
            pendingSignatures.insert(signature)

            let calendar = Calendar.current
            let days = Array(Set(slice.map { calendar.startOfDay(for: $0.start) })).sorted()
            LinkLog.write("话题：会话 \(sessionID.uuidString.prefix(8)) 检测到话题切换，触发已封口话题的分析（\(slice.count) 句，\(days.count) 天）")
            let task = Task { @MainActor [weak self] in
                let accepted = await TopicStore.shared.analyzeSettledTopic(days: days)
                guard let self else { return }
                self.pendingSignatures.remove(signature)
                // 只有真正被接收执行才记为已完成；模型未就绪/只读/取消时保留重试资格
                if accepted {
                    self.remember(signature)
                    self.settledTopicCount += 1
                    self.lastSettledAt = Date()
                }
            }
            pendingTasks.append(task)
        }
    }

    func reset() {
        pendingTasks.forEach { $0.cancel() }
        pendingTasks.removeAll()
        pendingSignatures.removeAll()
        analyzedSignatures.removeAll()
        signatureOrder.removeAll()
        settledTopicCount = 0
        lastSettledAt = nil
    }

    private func remember(_ signature: String) {
        analyzedSignatures.insert(signature)
        signatureOrder.append(signature)
        if signatureOrder.count > signatureLimit {
            let overflow = signatureOrder.count - signatureLimit
            for old in signatureOrder.prefix(overflow) {
                analyzedSignatures.remove(old)
            }
            signatureOrder.removeFirst(overflow)
        }
    }
}
