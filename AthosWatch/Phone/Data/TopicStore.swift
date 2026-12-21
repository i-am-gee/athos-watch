import Combine
import Foundation
import UIKit

/// 手机端的话题整理主存储（V2 第一稿）。
///
/// 职责：
///   - 把 `AudioLibrary` 里已转写的句子转成带媒体/墙上定位的 `TranscriptSentence`；
///   - 按**实际映射后的句子墙上时间**分日（跨午夜录音归到真正说话的那天，R08）；
///   - 用会话聚合器识别会话缺片/重复片序（全量会话口径，R07），提示交给模型与界面；
///   - 用本机语义模型生成话题草稿，经 `TopicDigestValidator` 校验后才落盘；
///   - 持久化「话题 digest」这一派生层，不改写原始转写与录音；
///   - 向界面提供按天的话题时间线快照，只增量重建受影响的日期（R15）。
///
/// Round 2 整改（R02–R04/R07/R08/R11/R12/R15）：
///   - 每日期维护输入版本号，索引同步与自动整理调度分离，失败退出路径也检查新版本；
///   - 存储健康/备份错误（`lastError`）与分日期整理错误（`dayErrors`/`statusByDay`）分开；
///   - 删除/替换音频后失去来源的 digest 同步清理；
///   - 同会话跨天原话作为上下文传给模型，但不改变当日覆盖范围；
///   - 演示模式完全不读取真实录音库/存储、不执行真实整理。
@MainActor
final class TopicStore: ObservableObject {

    static let shared = TopicStore()

    enum DayStatus: Equatable {
        case idle
        case organizing
        case ready
        case failed(String)

        var isOrganizing: Bool { self == .organizing }
    }

    @Published private(set) var snapshots: [Date: TopicDaySnapshot] = [:]
    @Published private(set) var statusByDay: [Date: DayStatus] = [:]
    /// 存储健康/备份错误（损坏、只读、写盘失败等）；不再被每次整理开始清空（R04）
    @Published private(set) var lastError: String?
    /// 分日期整理错误（模型不可用/校验失败/保存失败等），互不覆盖
    @Published private(set) var dayErrors: [Date: String] = [:]
    /// 存储只读（损坏文件保护），界面据此展示恢复入口并避免无效整理
    @Published private(set) var storeReadOnly = false
    /// 页面刷新脉冲：任何一次同步/状态变化都会递增，供界面在无快照变化时也能重算状态提示（X08）。
    @Published private(set) var stateRevision = 0
    /// 演示数据模式（DEBUG 截图）：不读真实存储、不订阅录音库、不写盘、不执行真实整理（R12）。
    private(set) var isDemoMode = false
    /// 隔离可写演示（仅 DEBUG，`-isolatedDemo`）：允许演示数据加入承诺并生成真实语音切片；
    /// 所有写入都落在 `Caches/AthosIsolatedDemo`，不触碰真实录音、待办与队列。
    private(set) var isolatedDemoWritable = false
    var allowsIsolatedDemoWrites: Bool { isDemoMode && isolatedDemoWritable }

    private let calendar: Calendar
    private let storeURL: URL
    private var stored: [String: ConversationDigest] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var organizeTasks: [Date: Task<Void, Never>] = [:]
    /// 每个日期输入（原话或会话完整性）变化时递增（R03）
    private var dayVersions: [Date: Int] = [:]
    /// 已经确认「当前版本不需要整理」的日期；输入版本变化或 digest 更新时失效。
    /// 避免每次切到话题页 `focus` → `scheduleAutoOrganize` 都对所有历史日期重算句子指纹。
    private var freshDayVersions: [Date: Int] = [:]
    private var focusSchedulingTask: Task<Void, Never>?
    /// 等待重跑标记（运行中收到新触发 / 模型调用期间输入变化）
    private var needsReorganize: Set<Date> = []
    /// 同一版本自动整理失败后不再无限自动重试；手动整理/模型恢复时清除
    private var autoFailureVersion: [Date: Int] = [:]
    /// 用户当前在话题页查看的日期：自动整理优先处理它，其次按日期从新到旧
    private(set) var preferredDay: Date?
    /// 正在整理日期的进度说明（如「正在识别原话（2/9）」「正在整理话题（1/2）」），只用于界面提示
    @Published private(set) var organizingProgress: [Date: String] = [:]

    // MARK: 句子索引缓存（R15）

    private struct CachedItem {
        let signature: String
        let sentences: [TranscriptSentence]
    }

    private var itemCache: [String: CachedItem] = [:]
    private var descriptorsByItem: [String: SegmentDescriptor] = [:]
    private var sentencesByDay: [Date: [TranscriptSentence]] = [:]
    private var daysByItem: [String: Set<Date>] = [:]
    private var statusesByDay: [Date: [TopicSessionStatus]] = [:]
    private var statusFingerprintByDay: [Date: String] = [:]
    private var notesByDay: [Date: [String]] = [:]
    /// 每个日期实际使用的同会话跨天上下文指纹（X04：上下文原话变化也要使旧摘要过期并重跑）。
    private var contextFingerprintByDay: [Date: String] = [:]
    /// 按日期维护的转写状态索引（review R13）：日期密度、待办/失败/部分转写提示直接查索引，
    /// 不再每次密度计算都遍历整个录音库。
    private struct TranscriptionPresence {
        var pending = false
        var failed = false
        var partial = false
    }
    private var transcriptionPresenceByDay: [Date: TranscriptionPresence] = [:]
    /// 尚未产生转写分片的录音所在日期（`availableDays` 用）。
    private var pendingItemDays: Set<Date> = []

    private static let emptyStatusFingerprint = TopicDigestFingerprint.make(statuses: [])
    private static let emptyContextFingerprint = TopicDigestFingerprint.make([])

    #if DEBUG
    private var demoSnapshot: (day: Date, snapshot: TopicDaySnapshot)?
    #endif

    private init(
        calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: "zh_CN")
            calendar.timeZone = .current
            return calendar
        }(),
        storeURL: URL? = nil
    ) {
        self.calendar = calendar
        self.storeURL = storeURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("conversation-topics-v2.json")
        let demo: Bool
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // 只有显式 `-seedTopicDemo` 才进演示数据；`-uiScenario topics` 只是打开话题页，
        // 仍走真实存储与真实录音库（空库时才能拍到真实的空状态）。
        demo = args.contains("-seedTopicDemo")
        #else
        demo = false
        #endif
        isDemoMode = demo
        if demo {
            // 隔离真实存储：不读 loadDigests、不订阅录音库、不重建真实快照
            #if DEBUG
            seedDemoForPreview()
            isolatedDemoWritable = ProcessInfo.processInfo.arguments.contains("-isolatedDemo")
            #endif
        } else {
            loadDigests()
            // 冷启动默认停在话题页时，没有任何页面调用过录音库 reload；
            // 不先重建索引，items 为空会导致首页看不到转写、也不会自动整理。
            AudioLibrary.shared.reload()
            observeLibrary()
            refreshFromLibrary(triggerOrganize: true)
        }
    }

    // MARK: - 句子索引与时间线读取

    private func descriptor(for item: AudioLibrary.Item) -> SegmentDescriptor {
        SegmentDescriptor(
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
    }

    /// 内容签名：转写内容/时间映射/会话元数据/音频内容身份真的变了才重新生成句子（R15/R02-A）。
    private func signature(for item: AudioLibrary.Item) -> String {
        var parts: [String] = [
            item.id,
            "\(item.startedAt.timeIntervalSince1970)",
            "\(item.duration)",
            "r\(item.revision)",
            item.sessionID?.uuidString ?? "-",
            item.sequence.map(String.init) ?? "-",
            item.wallEndedAt.map { "\($0.timeIntervalSince1970)" } ?? "-",
            item.timeZoneID ?? "-",
            item.schemaVersion.map(String.init) ?? "-",
            item.sourceDigest ?? "-",
            item.recordReplaced ? "replaced" : "current"
        ]
        if let spans = item.timelineSpans {
            parts.append(spans.map { "\($0.mediaStart)-\($0.mediaEnd)@\($0.wallStart.timeIntervalSince1970)" }.joined(separator: ","))
        } else {
            parts.append("nospans")
        }
        for chunk in item.chunks {
            parts.append("\(chunk.start)+\(chunk.duration)|\(chunk.text)")
        }
        return parts.joined(separator: "\u{1F}")
    }

    /// 把一段已转写录音转成句子列表（ID 在同一转写版本内稳定：`段ID#r<revision>#句序号`）。
    /// 句首/句尾分别映射，保存独立 `wallEndTime` 与估算标记（R06）；携带原始采集时区（R08）。
    private func makeSentences(from item: AudioLibrary.Item) -> [TranscriptSentence] {
        guard !item.chunks.isEmpty, !item.recordReplaced else { return [] }
        let descriptor = descriptor(for: item)
        return item.chunks.enumerated().map { index, chunk in
            let startMapped = AssembledSession.wallTime(for: descriptor, mediaOffset: chunk.start)
            let endMapped = AssembledSession.wallEndTime(
                for: descriptor,
                mediaOffset: chunk.start,
                duration: chunk.duration
            )
            return TranscriptSentence(
                id: "\(item.id)#r\(item.revision)#\(index)",
                audioSegmentID: item.id,
                audioOffset: chunk.start,
                audioDuration: chunk.duration,
                text: chunk.text,
                wallTime: startMapped.date,
                wallEndTime: endMapped.date >= startMapped.date ? endMapped.date : nil,
                isEndTimeEstimated: endMapped.isEstimated,
                isTimeEstimated: startMapped.isEstimated,
                // 当前转写链路尚未接入说话人分离；不默认冒充「我」（R13 规则层保守处理）
                speaker: .unknown,
                timeZoneID: item.timeZoneID
            )
        }
    }

    /// 同步录音库到句子索引，返回句子内容/完整性提示发生变化的日期；同时递增这些日期的输入版本号（R03）。
    @discardableResult
    private func synchronizeIndex() -> Set<Date> {
        let library = AudioLibrary.shared
        let items = library.items
        var newCache: [String: CachedItem] = [:]
        var newDescriptors: [String: SegmentDescriptor] = [:]
        for item in items {
            let sig = signature(for: item)
            newDescriptors[item.id] = descriptor(for: item)
            if let cached = itemCache[item.id], cached.signature == sig {
                newCache[item.id] = cached
            } else {
                newCache[item.id] = CachedItem(signature: sig, sentences: makeSentences(from: item))
            }
        }

        var newByDay: [Date: [TranscriptSentence]] = [:]
        var newDaysByItem: [String: Set<Date>] = [:]
        for (id, cached) in newCache {
            for sentence in cached.sentences {
                let day = calendar.startOfDay(for: sentence.wallTime)
                newByDay[day, default: []].append(sentence)
                newDaysByItem[id, default: []].insert(day)
            }
        }
        for day in newByDay.keys {
            newByDay[day]?.sort { lhs, rhs in
                if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
                if lhs.audioSegmentID != rhs.audioSegmentID { return lhs.audioSegmentID < rhs.audioSegmentID }
                return lhs.audioOffset < rhs.audioOffset
            }
        }

        // R07：全量按会话聚合一次完整性，再把同一结果投影到它涉及的每一天，保留会话归属，
        // 避免跨午夜会话按日截取 descriptor 后误判缺片。
        let sessions = ConversationSessionAssembler.assemble(Array(newDescriptors.values))
        var newStatusesByDay: [Date: [TopicSessionStatus]] = [:]
        for session in sessions {
            let status = session.topicSessionStatus()
            var days = Set<Date>()
            for segment in session.segments {
                if let itemDays = newDaysByItem[segment.id], !itemDays.isEmpty {
                    days.formUnion(itemDays)
                } else {
                    // 尚未转写/无句子的段按录音开始日期归日
                    days.insert(calendar.startOfDay(for: segment.startedAt))
                }
            }
            guard status.hasCompletenessIssue else { continue }
            for day in days {
                newStatusesByDay[day, default: []].append(status)
            }
        }
        for day in newStatusesByDay.keys {
            newStatusesByDay[day]?.sort { $0.sessionID < $1.sessionID }
        }
        let allStatusDays = Set(newStatusesByDay.keys).union(statusesByDay.keys)
        var newStatusFP: [Date: String] = [:]
        for day in allStatusDays {
            newStatusFP[day] = TopicDigestFingerprint.make(statuses: newStatusesByDay[day] ?? [])
        }
        var newNotes: [Date: [String]] = [:]
        for (day, statuses) in newStatusesByDay {
            let notes = statuses.compactMap(\.note)
            if !notes.isEmpty { newNotes[day] = notes }
        }

        // X04：同会话跨天上下文也参与输入指纹；任何一天的上下文变化都会让另一天重新整理
        var newContextFP: [Date: String] = [:]
        for day in newByDay.keys {
            let context = contextSentences(forDay: day, byDay: newByDay, descriptors: newDescriptors)
            newContextFP[day] = TopicDigestFingerprint.make(context)
        }

        // 哪些日期发生了变化：句子指纹、完整性提示、会话状态指纹或跨天上下文变化
        let allDays = Set(sentencesByDay.keys).union(newByDay.keys)
            .union(notesByDay.keys).union(newNotes.keys)
            .union(statusFingerprintByDay.keys).union(newStatusFP.keys)
            .union(contextFingerprintByDay.keys).union(newContextFP.keys)
        var affected = Set<Date>()
        for day in allDays {
            let oldFP = sentencesByDay[day].map(TopicDigestFingerprint.make) ?? ""
            let newFP = newByDay[day].map(TopicDigestFingerprint.make) ?? ""
            let oldStatusFP = statusFingerprintByDay[day] ?? Self.emptyStatusFingerprint
            let newStatus = newStatusFP[day] ?? Self.emptyStatusFingerprint
            let oldContextFP = contextFingerprintByDay[day] ?? Self.emptyContextFingerprint
            let newContext = newContextFP[day] ?? Self.emptyContextFingerprint
            if oldFP != newFP || oldStatusFP != newStatus
                || oldContextFP != newContext
                || (notesByDay[day] ?? []) != (newNotes[day] ?? []) {
                affected.insert(day)
            }
        }
        for day in affected {
            dayVersions[day, default: 0] += 1
            freshDayVersions.removeValue(forKey: day)
        }

        // R13：按日维护转写状态索引（与 touches 口径一致：句子所在日期 + 录音开始日期）。
        var presence: [Date: TranscriptionPresence] = [:]
        var newPendingItemDays = Set<Date>()
        for item in items {
            let startDay = calendar.startOfDay(for: item.startedAt)
            if item.chunks.isEmpty { newPendingItemDays.insert(startDay) }
            var days: Set<Date> = [startDay]
            if let itemDays = newDaysByItem[item.id] { days.formUnion(itemDays) }
            for day in days {
                switch item.status {
                case .pending:
                    presence[day, default: TranscriptionPresence()].pending = true
                case .failed:
                    presence[day, default: TranscriptionPresence()].failed = true
                case .partial:
                    presence[day, default: TranscriptionPresence()].partial = true
                default:
                    break
                }
            }
        }

        itemCache = newCache
        descriptorsByItem = newDescriptors
        sentencesByDay = newByDay
        daysByItem = newDaysByItem
        statusesByDay = newStatusesByDay
        statusFingerprintByDay = newStatusFP
        notesByDay = newNotes
        contextFingerprintByDay = newContextFP
        transcriptionPresenceByDay = presence
        pendingItemDays = newPendingItemDays
        return affected
    }

    /// R02-B：清理不再对应任何原话的派生 digest（录音删除/内容替换后失去来源），返回被清理的日期。
    private func purgeOrphanDigests() -> Set<Date> {
        var orphanKeys: [String] = []
        var orphanDays = Set<Date>()
        for key in stored.keys {
            guard let day = parseDayKey(key) else { continue }
            let dayStart = calendar.startOfDay(for: day)
            if (sentencesByDay[dayStart] ?? []).isEmpty {
                orphanKeys.append(key)
                orphanDays.insert(dayStart)
            }
        }
        guard !orphanKeys.isEmpty else { return [] }
        var backup: [String: ConversationDigest] = [:]
        for key in orphanKeys {
            backup[key] = stored.removeValue(forKey: key)
        }
        if !saveDigests() {
            // 写盘失败回滚，避免内存/磁盘不一致
            for (key, digest) in backup {
                stored[key] = digest
            }
            orphanDays.removeAll()
        }
        return orphanDays
    }

    /// 用最新索引重建受影响日期的快照；输入变化时清除该日期的旧失败状态，等待重新整理。
    private func refreshFromLibrary(triggerOrganize: Bool) {
        guard !isDemoMode else { return }
        defer { stateRevision &+= 1 }
        // X06：录音目录读取失败时保留上次可信索引与快照；「读不到」不等于「录音全被删除」，
        // 此时禁止清理派生 digest 或把日期当作空日期。
        guard AudioLibrary.shared.readState == .loaded else {
            LinkLog.write("话题：录音目录读取失败，保留上次索引与话题快照（不清理派生记录）")
            return
        }
        let affected = synchronizeIndex()
        let purged = purgeOrphanDigests()
        for day in affected.union(purged) {
            if statusByDay[day] != .organizing {
                statusByDay[day] = .idle
            }
            rebuildSnapshot(for: day)
        }
        for day in affected where statusByDay[day] == nil {
            statusByDay[day] = .idle
        }
        guard triggerOrganize, TopicModelProvider.isAvailable, !storeReadOnly else { return }
        scheduleAutoOrganize()
    }

    /// 自动整理调度：按日期版本号判断是否有原话但缺少有效 digest / digest 过期；
    /// 同一版本失败不无限自动重试（R03）。索引同步不再消耗更新。
    ///
    /// 一次只启动一天：优先用户正在看的日期，其余按日期从新到旧；当天任务结束后在
    /// `runOrganize` 收尾里再次调度下一天，避免一次性把所有历史日期排进同一队列。
    private func scheduleAutoOrganize() {
        guard !isDemoMode, TopicModelProvider.isAvailable, !storeReadOnly else { return }
        #if DEBUG
        // `-smokeTopicModel` 验收要独占模型队列，不自动整理真实录音日期。
        if ProcessInfo.processInfo.arguments.contains("-smokeTopicModel") { return }
        #endif
        guard organizeTasks.isEmpty else { return }
        let preferred = preferredDay.map { calendar.startOfDay(for: $0) }
        let days = sentencesByDay.keys
            .filter { !(sentencesByDay[$0] ?? []).isEmpty }
            .sorted { lhs, rhs in
                if lhs == preferred { return true }
                if rhs == preferred { return false }
                return lhs > rhs
            }
        for day in days {
            let version = dayVersions[day] ?? 0
            if autoFailureVersion[day] == version { continue }
            if freshDayVersions[day] == version { continue }
            let list = sentencesByDay[day] ?? []
            let fp = statusFingerprintByDay[day] ?? Self.emptyStatusFingerprint
            let contextFP = contextFingerprintByDay[day] ?? Self.emptyContextFingerprint
            let digest = stored[dayKey(day)]
            let stale = digest == nil
                || digest!.isStale(for: list, sessionStatusFingerprint: fp, contextFingerprint: contextFP)
            guard stale else {
                freshDayVersions[day] = version
                continue
            }
            Task { await self.organize(day: day) }
            return
        }
    }

    func sentences(on day: Date) -> [TranscriptSentence] {
        let dayStart = calendar.startOfDay(for: day)
        if isDemoMode {
            #if DEBUG
            if let demoSnapshot, calendar.isDate(demoSnapshot.day, inSameDayAs: dayStart) {
                return demoSnapshot.snapshot.topics.flatMap(\.sentences)
            }
            #endif
        }
        return sentencesByDay[dayStart] ?? []
    }

    /// 话题页可选的日期：有句子的日子（按墙上时间）+ 有已存摘要的日子 + 待/失败转写录音的日子。
    func availableDays() -> [Date] {
        #if DEBUG
        if let demoSnapshot { return [demoSnapshot.day] }
        #endif
        guard !isDemoMode else { return [] }
        let days = Set(sentencesByDay.keys)
            .union(stored.keys.compactMap { parseDayKey($0) })
            .union(pendingItemDays)
        return days.sorted(by: >)
    }

    /// 会话完整性提示（展示与测试用）。
    func completenessNotes(on day: Date) -> [String] {
        notesByDay[calendar.startOfDay(for: day)] ?? []
    }

    /// 录音转写保存或更新后调用：刷新受影响日期（含跨天）；模型可用且话题缺失/过期时自动重新整理。
    func transcriptionDidChange(for day: Date) {
        guard !isDemoMode else { return }
        refreshFromLibrary(triggerOrganize: true)
    }

    func snapshot(for day: Date) -> TopicDaySnapshot? {
        let dayStart = calendar.startOfDay(for: day)
        #if DEBUG
        if let demoSnapshot, calendar.isDate(demoSnapshot.day, inSameDayAs: dayStart) {
            return demoSnapshot.snapshot
        }
        #endif
        return snapshots[dayStart]
    }

    func status(for day: Date) -> DayStatus {
        statusByDay[calendar.startOfDay(for: day)] ?? .idle
    }

    func error(on day: Date) -> String? {
        dayErrors[calendar.startOfDay(for: day)]
    }

    private func touches(_ item: AudioLibrary.Item, day dayStart: Date) -> Bool {
        if isDemoMode { return false }
        if daysByItem[item.id]?.contains(dayStart) == true { return true }
        return calendar.isDate(item.startedAt, inSameDayAs: dayStart)
    }

    private func transcriptionPresence(on day: Date) -> TranscriptionPresence {
        guard !isDemoMode else { return TranscriptionPresence() }
        return transcriptionPresenceByDay[calendar.startOfDay(for: day)] ?? TranscriptionPresence()
    }

    func hasPendingTranscription(on day: Date) -> Bool {
        transcriptionPresence(on: day).pending
    }

    func hasFailedTranscription(on day: Date) -> Bool {
        transcriptionPresence(on: day).failed
    }

    /// 兼容旧调用：未完成 = 待转写或转写失败。
    func hasUnfinishedTranscription(on day: Date) -> Bool {
        hasPendingTranscription(on: day) || hasFailedTranscription(on: day)
    }

    func hasPartialTranscription(on day: Date) -> Bool {
        transcriptionPresence(on: day).partial
    }

    /// 日期密度：只采用当前有效话题快照的话题数量，不用录音数/句子数替代。
    func density(for day: Date) -> TopicDayDensity {
        let dayStart = calendar.startOfDay(for: day)
        #if DEBUG
        if isDemoMode {
            if let demo = demoSnapshot, calendar.isDate(demo.day, inSameDayAs: dayStart) {
                return TopicDensityRules.density(
                    day: dayStart, topicCount: demo.snapshot.topics.count, state: .ready
                )
            }
            return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .empty)
        }
        #endif
        guard !isDemoMode else {
            return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .empty)
        }
        let status = status(for: dayStart)
        if status == .organizing {
            return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .organizing)
        }
        if case .failed = status {
            return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .failed)
        }
        if let snapshot = snapshot(for: dayStart) {
            if snapshot.isStale {
                return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .stale)
            }
            return TopicDensityRules.density(
                day: dayStart,
                topicCount: snapshot.topics.count,
                state: hasPartialTranscription(on: dayStart) ? .partial : .ready
            )
        }
        return TopicDensityRules.density(day: dayStart, topicCount: nil, state: .empty)
    }

    /// 连续自然日密度（含无录音的空日）。
    func densities(from start: Date, through end: Date) -> [TopicDayDensity] {
        TopicDensityRules.dayRange(from: start, through: end, calendar: calendar)
            .map { density(for: $0) }
    }

    /// 会话完整性状态（全量会话口径，R07）。
    private func sessionStatuses(for day: Date) -> [TopicSessionStatus] {
        statusesByDay[calendar.startOfDay(for: day)] ?? []
    }

    /// 同一会话跨天原话（X04）：优先取紧邻当日边界的原话（当天之前由近到远 + 当天之后由近到远），
    /// 上限 1200 字；不进入当日覆盖范围，只帮助模型理解承接、修改与撤回关系。
    private func contextSentences(
        forDay dayStart: Date,
        byDay: [Date: [TranscriptSentence]],
        descriptors: [String: SegmentDescriptor]
    ) -> [TranscriptSentence] {
        let daySegmentIDs = Set((byDay[dayStart] ?? []).map(\.audioSegmentID))
        var sessionIDs = Set<UUID>()
        for id in daySegmentIDs {
            if let sid = descriptors[id]?.sessionID { sessionIDs.insert(sid) }
        }
        guard !sessionIDs.isEmpty else { return [] }
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? dayStart.addingTimeInterval(86_400)
        var before: [TranscriptSentence] = []
        var after: [TranscriptSentence] = []
        for (otherDay, list) in byDay where otherDay != dayStart {
            for sentence in list {
                guard let sid = descriptors[sentence.audioSegmentID]?.sessionID,
                      sessionIDs.contains(sid) else { continue }
                if sentence.wallTime < dayStart {
                    before.append(sentence)
                } else if sentence.wallTime >= dayEnd {
                    after.append(sentence)
                }
            }
        }
        before.sort { $0.wallTime > $1.wallTime }
        after.sort { $0.wallTime < $1.wallTime }
        var picked: [TranscriptSentence] = []
        var chars = 0
        let limit = 1200
        for list in [before, after] {
            for sentence in list {
                let cost = sentence.text.count + 24
                if chars + cost > limit { break }
                picked.append(sentence)
                chars += cost
            }
        }
        return picked.sorted { lhs, rhs in
            if lhs.wallTime != rhs.wallTime { return lhs.wallTime < rhs.wallTime }
            return lhs.id < rhs.id
        }
    }

    private func contextText(for day: Date) -> (text: String, fingerprint: String)? {
        let dayStart = calendar.startOfDay(for: day)
        let context = contextSentences(
            forDay: dayStart, byDay: sentencesByDay, descriptors: descriptorsByItem
        )
        guard !context.isEmpty else { return nil }
        let lines = context.map { sentence in
            "· \(Self.contextStamp(sentence.wallTime, timeZoneID: sentence.timeZoneID)) \(sentence.speaker.displayName)：\(sentence.text)"
        }
        let text = """
        【同一会话跨天上下文】以下原话与今天属于同一场连续录音会话，但不在今天的时间线范围内：
        \(lines.joined(separator: "\n"))
        仅用于理解今天原话的承接、修改或撤回关系；不要为这些上下文原话生成今天的话题，也不要改变今天原话的句子编号与覆盖范围。
        """
        return (text, TopicDigestFingerprint.make(context))
    }

    private static func contextStamp(_ date: Date, timeZoneID: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        return formatter.string(from: date)
    }

    // MARK: - 组织话题

    /// 回到前台 / 模型恢复可用时调用：重新扫描有原话但缺有效 digest 的日期。
    /// 已经失败过的版本不会因为进页面/回前台/重启页面就清掉失败标记重跑（失败状态保持稳定，
    /// 等用户点「重试整理」、模型恢复就绪或转写内容真的变化后再自动整理）。
    func refresh() {
        guard !isDemoMode else { return }
        AudioLibrary.shared.reload()
        refreshFromLibrary(triggerOrganize: true)
    }

    /// 本机模型从未就绪变为就绪（下载完成/载入成功/重试成功）时调用：
    /// 之前失败的日期重新获得自动整理资格。
    func modelDidBecomeReady() {
        guard !isDemoMode else { return }
        autoFailureVersion.removeAll()
        refresh()
    }

    /// 用户在日期条上切换日期：把该日期设为当前优先整理的日期，并尝试调度。
    /// 调度放到下一轮事件循环，避免 Tab 切到话题页的当帧被整库指纹扫描卡住。
    func focus(on day: Date) {
        guard !isDemoMode else { return }
        preferredDay = calendar.startOfDay(for: day)
        guard focusSchedulingTask == nil else { return }
        focusSchedulingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard let self else { return }
            self.focusSchedulingTask = nil
            self.scheduleAutoOrganize()
        }
    }

    /// 某天当前整理进度说明（无则为 nil）。
    func progress(for day: Date) -> String? {
        organizingProgress[calendar.startOfDay(for: day)]
    }

    func organize(day: Date) async {
        let dayStart = calendar.startOfDay(for: day)
        if isDemoMode {
            statusByDay[dayStart] = .failed("演示数据仅供预览，不执行真实整理")
            return
        }
        if storeReadOnly {
            let message = lastError ?? "话题记录当前只读，无法保存整理结果；请先处理存储恢复后再试"
            dayErrors[dayStart] = message
            statusByDay[dayStart] = .failed(message)
            return
        }
        // 同一时间只允许一个整理任务；同一天运行中再收到触发只记「待重跑」，结束后用最新输入再整理一次（R03）。
        // 手动重试先清该日失败标记（即使此刻别的日期在整理，收尾后的自动调度仍会排上它）。
        autoFailureVersion.removeValue(forKey: dayStart)
        if let running = organizeTasks[dayStart] {
            needsReorganize.insert(dayStart)
            await running.value
            return
        }
        // 任意日期互斥：`scheduleAutoOrganize()` 连续调用时可能在首个任务登记前就排了多天，
        // 这些迟到的 `organize(day:)` 不能再起第二天并行整理（共用同一个本机模型与断点），
        // 直接返回，由当前任务收尾后的 `scheduleAutoOrganize()` 按优先级重新调度。
        guard organizeTasks.isEmpty else { return }
        let task = Task { @MainActor in
            await self.runOrganize(day: dayStart)
        }
        organizeTasks[dayStart] = task
        refreshIdleTimer()
        await task.value
    }

    /// 会话内检测到语义切换、前一话题已封口后调用：把这些日期设为优先整理对象，
    /// 等待当前整理任务结束后立即排上，生成对应话题的分析。复用 `organize(day:)` 的
    /// 互斥、断点续跑与原话证据校验。
    /// 返回是否已被接收执行：模型不可用、只读或被取消时返回 false，
    /// 调用方据此保留可重试状态，避免「标记已触发但实际未分析」。
    @discardableResult
    func analyzeSettledTopic(days: [Date]) async -> Bool {
        guard !isDemoMode, TopicModelProvider.isAvailable, !storeReadOnly else { return false }
        let normalized = Array(Set(days.map { calendar.startOfDay(for: $0) })).sorted()
        guard !normalized.isEmpty else { return false }
        preferredDay = normalized.last
        for day in normalized {
            guard !Task.isCancelled else { return false }
            // 其它日期正在整理：等它收尾（不丢弃封口事件），再排这一天。
            while let running = organizeTasks.values.first {
                await running.value
                guard !Task.isCancelled else { return false }
            }
            guard !Task.isCancelled, !storeReadOnly else { return false }
            await organize(day: day)
        }
        return !Task.isCancelled
    }

    /// 整理期间保持屏幕常亮：本机模型串行整理一天可能数分钟，设备自动锁屏后 App 被挂起/回收，
    /// 会中断任务且此前的分段/内容进度不保留，下次又从头开始。整理全部结束后恢复系统自动锁屏；
    /// 退后台或回前台时由 App 入口再次调用，保证状态与 `organizeTasks` 一致。
    func refreshIdleTimer() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-smokeTopicModel") {
            ScreenAwakeKeeper.set("organize", false)
            return
        }
        #endif
        // 与转写任务共用「按原因登记」：转写期间清的应是整理这一份原因，
        // 不能直接把整机常亮关掉（本机转写补转时屏幕同样不能锁）。
        ScreenAwakeKeeper.set("organize", !organizeTasks.isEmpty)
    }

    private func runOrganize(day dayStart: Date) async {
        defer {
            organizingProgress[dayStart] = nil
            organizeTasks[dayStart] = nil
            // 当前日期整理结束后再调度下一个待整理日期（优先 preferredDay，其次从新到旧）
            scheduleAutoOrganize()
            refreshIdleTimer()
        }
        repeat {
            needsReorganize.remove(dayStart)
            let startVersion = dayVersions[dayStart] ?? 0
            statusByDay[dayStart] = .organizing
            organizingProgress[dayStart] = "正在准备原话…"
            dayErrors[dayStart] = nil

            refreshFromLibrary(triggerOrganize: false)
            guard !storeReadOnly else {
                let message = lastError ?? "话题记录当前只读，无法保存整理结果"
                dayErrors[dayStart] = message
                statusByDay[dayStart] = .failed(message)
                return
            }
            let currentSentences = sentences(on: dayStart)
            guard !currentSentences.isEmpty else {
                let message = "这一天还没有可整理的转写内容"
                dayErrors[dayStart] = message
                statusByDay[dayStart] = .failed(message)
                return
            }
            let statuses = sessionStatuses(for: dayStart)
            let context = contextText(for: dayStart)
            let contextFP = contextFingerprintByDay[dayStart] ?? Self.emptyContextFingerprint
            let fingerprintBefore = TopicDigestFingerprint.make(currentSentences)
                + "|" + TopicDigestFingerprint.make(statuses: statuses)
                + "|" + contextFP

            do {
                let model = try TopicModelProvider.makeDefault()
                let key = dayKey(dayStart)
                let modelID = model.modelID
                LinkLog.write("话题：开始整理 \(key)，原话 \(currentSentences.count) 句")
                let resumed = loadCheckpoint(dayKey: key, fingerprint: fingerprintBefore, modelID: modelID)
                if let resumed {
                    LinkLog.write("话题：从断点继续 \(key)：已完成分段 \(resumed.partitions.count) 段、话题内容 \(resumed.topics.count) 个")
                }
                // 跨输入内容缓存：当日新增/重转导致指纹变化、断点失效时，未受影响的分段/话题仍可复用
                let contentCache = loadContentCache(dayKey: key, modelID: modelID)
                if resumed == nil && (!contentCache.chunks.isEmpty || !contentCache.topics.isEmpty) {
                    LinkLog.write("话题：内容缓存可用 \(key)：分段 \(contentCache.chunks.count) 段、话题 \(contentCache.topics.count) 个")
                }
                let digest = try await TopicDigestService.organize(
                    sentences: currentSentences,
                    sessionStatuses: statuses,
                    model: model,
                    algorithmVersion: Self.algorithmVersion,
                    calendar: calendar,
                    extraInstructions: context?.text,
                    contextFingerprint: contextFP,
                    progress: { [weak self] stage in
                        Task { @MainActor in
                            self?.organizingProgress[dayStart] = stage
                        }
                    },
                    checkpoint: resumed,
                    cachedChunks: contentCache.chunks,
                    cachedTopics: contentCache.topics,
                    onCheckpoint: { [weak self] checkpoint in
                        Task { @MainActor in
                            self?.saveCheckpoint(checkpoint, dayKey: key, fingerprint: fingerprintBefore, modelID: modelID)
                        }
                    }
                )
                // 模型调用期间输入发生变化（新增/删除/重转/完整性或跨天上下文变化）：丢弃旧结果，用最新输入重跑（R03）。
                refreshFromLibrary(triggerOrganize: false)
                let latest = sentences(on: dayStart)
                let latestStatuses = sessionStatuses(for: dayStart)
                let latestContextFP = contextFingerprintByDay[dayStart] ?? Self.emptyContextFingerprint
                let fingerprintAfter = TopicDigestFingerprint.make(latest)
                    + "|" + TopicDigestFingerprint.make(statuses: latestStatuses)
                    + "|" + latestContextFP
                let versionAfter = dayVersions[dayStart] ?? 0
                if fingerprintAfter != fingerprintBefore || versionAfter != startVersion
                    || needsReorganize.contains(dayStart) {
                    needsReorganize.insert(dayStart)
                    continue
                }
                // 只有真正落盘成功才算 .ready（R04）
                if storeDigest(digest, for: dayStart) {
                    clearCheckpoint(dayKey: key)
                    dayErrors[dayStart] = nil
                    statusByDay[dayStart] = .ready
                    autoFailureVersion.removeValue(forKey: dayStart)
                    let actions = digest.topics.reduce(0) { $0 + $1.actionItems.count }
                    LinkLog.write("话题：整理完成 \(dayKey(dayStart))，话题 \(digest.topics.count) 个，待办 \(actions) 条")
                } else {
                    let reason = lastError ?? "话题记录保存失败，旧记录未改动"
                    dayErrors[dayStart] = reason
                    statusByDay[dayStart] = .failed(reason)
                    LinkLog.write("话题：整理结果保存失败 \(dayKey(dayStart))：\(reason)")
                    return
                }
            } catch {
                let message: String
                if let unavailable = error as? TopicModelUnavailableError {
                    message = unavailable.message
                } else if let service = error as? TopicDigestServiceError {
                    message = Self.describe(service)
                } else {
                    message = error.localizedDescription
                }
                // R03-A：失败前检查等待中的新版本/新输入；有新版本就继续重跑，不能直接吞掉更新
                refreshFromLibrary(triggerOrganize: false)
                let latestVersion = dayVersions[dayStart] ?? 0
                if needsReorganize.contains(dayStart) || latestVersion != startVersion {
                    needsReorganize.insert(dayStart)
                    continue
                }
                autoFailureVersion[dayStart] = latestVersion
                dayErrors[dayStart] = message
                statusByDay[dayStart] = .failed(message)
                LinkLog.write("话题：整理失败 \(dayKey(dayStart))：\(message)")
                return
            }
        } while needsReorganize.contains(dayStart)
    }

    private static let algorithmVersion = TopicDigestValidator.currentAlgorithmVersion

    private static func describe(_ error: TopicDigestServiceError) -> String {
        switch error {
        case .unavailable:
            return "本机语义模型暂时不可用"
        case .generationFailed(let reason):
            return "本机整理失败：\(reason)"
        case .parsing:
            return "整理结果格式异常，已丢弃本次结果，请重试"
        case .invalidInput(_, let reason):
            return "转写时间或定位数据异常（\(reason)），已跳过本次整理"
        case .validation(let validation):
            switch validation {
            case .uncoveredSentences(let ids):
                return "整理结果漏掉了 \(ids.count) 句原话，已丢弃本次结果"
            case .actionWithoutEvidence, .actionUnknownEvidence, .actionEvidenceOutsideTopic:
                return "整理结果里有缺少原话依据的待办，已丢弃本次结果"
            case .actionUnsupportedEvidence(let i, let a, let reason):
                return "第 \(i + 1) 个话题第 \(a + 1) 条待办的证据不成立（\(reason)），已丢弃本次结果"
            case .summaryUnsupportedToken(let i, let token):
                return "第 \(i + 1) 个话题的摘要出现原话没有的「\(token)」，已丢弃本次结果"
            case .outputBudgetExceeded(let reason):
                return "整理结果超出输出预算（\(reason)），已丢弃本次结果，请重试"
            default:
                return "整理结果未通过证据校验，已丢弃本次结果"
            }
        }
    }

    // MARK: - 落盘

    private struct StoredDigest: Codable {
        let dayKey: String
        var digest: ConversationDigest
    }

    private struct StoredOrganizeCheckpoint: Codable {
        let dayKey: String
        let fingerprint: String
        let algorithmVersion: Int
        let modelID: String
        var checkpoint: TopicDigestService.OrganizeCheckpoint
    }

    /// 跨输入复用的内容缓存（按内容键）：当日新增/重转原话时整日输入指纹变化、运行断点失效，
    /// 但未受影响的分段与话题内容仍可按键直接复用，避免每来一条新录音就把整天重新跑一遍模型。
    private struct StoredContentCache: Codable {
        var dayKey: String
        var algorithmVersion: Int
        var modelID: String
        var chunks: [TopicDigestService.OrganizeCheckpoint.Chunk]
        var topics: [TopicDigestService.OrganizeCheckpoint.Topic]
    }

    /// 断点文件与 digest 同目录：`topic-organize-checkpoint-<dayKey>.json`（每天一份，互不覆盖）。
    private func checkpointURL(dayKey: String) -> URL {
        storeURL.deletingLastPathComponent()
            .appendingPathComponent("topic-organize-checkpoint-\(dayKey).json")
    }

    /// 内容缓存与运行断点分开存：整理成功后运行断点会清掉，但内容缓存保留供当天后续新增/重转复用。
    private func contentCacheURL(dayKey: String) -> URL {
        storeURL.deletingLastPathComponent()
            .appendingPathComponent("topic-content-cache-\(dayKey).json")
    }

    private func loadContentCache(
        dayKey: String,
        modelID: String
    ) -> (chunks: [TopicDigestService.OrganizeCheckpoint.Chunk], topics: [TopicDigestService.OrganizeCheckpoint.Topic]) {
        guard let data = try? Data(contentsOf: contentCacheURL(dayKey: dayKey)),
              let stored = try? JSONDecoder().decode(StoredContentCache.self, from: data),
              stored.dayKey == dayKey,
              stored.algorithmVersion == Self.algorithmVersion,
              stored.modelID == modelID else {
            return ([], [])
        }
        return (stored.chunks, stored.topics)
    }

    /// 把本次断点里新完成的带键条目并入当天内容缓存；同一键覆盖更新，并限制总量防止无限增长。
    private func updateContentCache(
        _ checkpoint: TopicDigestService.OrganizeCheckpoint,
        dayKey: String,
        modelID: String
    ) {
        guard !isDemoMode else { return }
        var stored: StoredContentCache
        if let data = try? Data(contentsOf: contentCacheURL(dayKey: dayKey)),
           let existing = try? JSONDecoder().decode(StoredContentCache.self, from: data),
           existing.dayKey == dayKey,
           existing.algorithmVersion == Self.algorithmVersion,
           existing.modelID == modelID {
            stored = existing
        } else {
            stored = StoredContentCache(
                dayKey: dayKey,
                algorithmVersion: Self.algorithmVersion,
                modelID: modelID,
                chunks: [],
                topics: []
            )
        }
        for chunk in checkpoint.chunks where chunk.key != nil {
            if let index = stored.chunks.lastIndex(where: { $0.key == chunk.key }) {
                stored.chunks[index] = chunk
            } else {
                stored.chunks.append(chunk)
            }
        }
        for topic in checkpoint.topics where topic.key != nil {
            if let index = stored.topics.lastIndex(where: { $0.key == topic.key }) {
                stored.topics[index] = topic
            } else {
                stored.topics.append(topic)
            }
        }
        if stored.chunks.count > 120 { stored.chunks = Array(stored.chunks.suffix(120)) }
        if stored.topics.count > 60 { stored.topics = Array(stored.topics.suffix(60)) }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: contentCacheURL(dayKey: dayKey), options: .atomic)
    }

    /// 只有同一天、同一输入指纹、同一算法版本、同一模型的断点才会被继续使用；
    /// 其余（含损坏）一律忽略，从头整理。
    private func loadCheckpoint(
        dayKey: String,
        fingerprint: String,
        modelID: String
    ) -> TopicDigestService.OrganizeCheckpoint? {
        guard let data = try? Data(contentsOf: checkpointURL(dayKey: dayKey)),
              let stored = try? JSONDecoder().decode(StoredOrganizeCheckpoint.self, from: data) else {
            return nil
        }
        guard stored.dayKey == dayKey,
              stored.fingerprint == fingerprint,
              stored.algorithmVersion == Self.algorithmVersion,
              stored.modelID == modelID else {
            return nil
        }
        return stored.checkpoint
    }

    private func saveCheckpoint(
        _ checkpoint: TopicDigestService.OrganizeCheckpoint,
        dayKey: String,
        fingerprint: String,
        modelID: String
    ) {
        guard !isDemoMode else { return }
        let stored = StoredOrganizeCheckpoint(
            dayKey: dayKey,
            fingerprint: fingerprint,
            algorithmVersion: Self.algorithmVersion,
            modelID: modelID,
            checkpoint: checkpoint
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? data.write(to: checkpointURL(dayKey: dayKey), options: .atomic)
        // 同时把新完成的内容条目并入当天内容缓存（与运行断点分开存，整理成功后仍保留）
        updateContentCache(checkpoint, dayKey: dayKey, modelID: modelID)
    }

    private func clearCheckpoint(dayKey: String) {
        guard !isDemoMode else { return }
        try? FileManager.default.removeItem(at: checkpointURL(dayKey: dayKey))
        // 旧版单文件断点（无日期后缀）已不再使用，顺手清掉
        let legacy = storeURL.deletingLastPathComponent().appendingPathComponent("topic-organize-checkpoint.json")
        try? FileManager.default.removeItem(at: legacy)
    }

    private func dayKey(_ day: Date) -> String {        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    private func loadDigests() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else {
            stored = [:]
            return
        }
        guard let data = try? Data(contentsOf: storeURL) else {
            storeReadOnly = true
            lastError = "话题记录读取失败，已暂停写入以免覆盖历史（可重建话题记录，原文件会先备份）"
            return
        }
        do {
            let list = try LinkPayload.decoder.decode([StoredDigest].self, from: data)
            stored = Dictionary(list.map { ($0.dayKey, $0.digest) }, uniquingKeysWith: { _, latest in latest })
        } catch {
            storeReadOnly = true
            // 保留损坏文件副本，方便后续恢复；本次不覆盖。备份失败也要如实提示（R04）。
            let backup = storeURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))")
            do {
                try FileManager.default.copyItem(at: storeURL, to: backup)
                lastError = "话题记录损坏，已备份到 \(backup.lastPathComponent)，暂不覆盖（可重建话题记录）"
            } catch {
                lastError = "话题记录损坏，且备份失败（\(error.localizedDescription)），已暂停写入"
            }
        }
    }

    /// 明确由用户触发的恢复入口（R04）：先备份原文件，再重建空的派生记录并退出只读。
    @discardableResult
    func resetCorruptStore() -> Bool {
        guard !isDemoMode else { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: storeURL.path) {
            let backup = storeURL.appendingPathExtension("recovery-\(Int(Date().timeIntervalSince1970))")
            do {
                try fm.copyItem(at: storeURL, to: backup)
                lastError = "已备份原话题记录到 \(backup.lastPathComponent)，正在重建"
            } catch {
                lastError = "恢复失败：无法备份原话题记录（\(error.localizedDescription)）"
                return false
            }
        }
        stored = [:]
        snapshots = [:]
        statusByDay = [:]
        dayErrors = [:]
        storeReadOnly = false
        if !saveDigests() {
            storeReadOnly = true
            lastError = "恢复失败：新话题记录写入失败（\(lastError ?? "未知原因")）"
            return false
        }
        lastError = nil
        autoFailureVersion.removeAll()
        freshDayVersions.removeAll()
        refreshFromLibrary(triggerOrganize: true)
        return true
    }

    private func saveDigests() -> Bool {
        guard !storeReadOnly else {
            lastError = "话题记录当前为只读（读取失败保护），未写入新结果"
            return false
        }
        let list = stored.map { StoredDigest(dayKey: $0.key, digest: $0.value) }
            .sorted { $0.dayKey < $1.dayKey }
        let data: Data
        do {
            data = try LinkPayload.encoder.encode(list)
        } catch {
            lastError = "话题记录编码失败（\(error.localizedDescription)），未写入"
            return false
        }
        do {
            try data.write(to: storeURL, options: .atomic)
            return true
        } catch {
            lastError = "话题记录写入失败（\(error.localizedDescription)）"
            return false
        }
    }

    /// 返回是否落盘成功；失败时回滚内存并保留具体原因（R04）。
    @discardableResult
    private func storeDigest(_ digest: ConversationDigest, for day: Date) -> Bool {
        let key = dayKey(day)
        let old = stored[key]
        stored[key] = digest
        if !saveDigests() {
            if let old { stored[key] = old } else { stored.removeValue(forKey: key) }
            if lastError == nil { lastError = "话题记录写入失败" }
            return false
        }
        if !storeReadOnly { lastError = nil }
        freshDayVersions.removeValue(forKey: calendar.startOfDay(for: day))
        rebuildSnapshot(for: day)
        return true
    }

    private func rebuildSnapshot(for day: Date) {
        let dayStart = calendar.startOfDay(for: day)
        let list = sentencesByDay[dayStart] ?? []
        guard !list.isEmpty, let digest = stored[dayKey(dayStart)] else {
            snapshots.removeValue(forKey: dayStart)
            return
        }
        let sessionFingerprint = statusFingerprintByDay[dayStart] ?? Self.emptyStatusFingerprint
        snapshots[dayStart] = TopicTimelineLayout.snapshot(
            for: dayStart,
            sentences: list,
            digest: digest,
            calendar: calendar,
            completenessNotes: notesByDay[dayStart] ?? [],
            sessionStatusFingerprint: sessionFingerprint
        )
    }

    private func parseDayKey(_ key: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: key)
    }

    private func observeLibrary() {
        AudioLibrary.shared.$items
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.isDemoMode else { return }
                self.refreshFromLibrary(triggerOrganize: true)
            }
            .store(in: &cancellables)
    }

    // MARK: - DEBUG 截图用演示数据（不写盘、不参与真实转写）

    #if DEBUG
    private func seedDemoForPreview() {
        let day = calendar.startOfDay(for: Date())
        func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            calendar.date(byAdding: .second, value: second,
                          to: calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!)!
        }
        func line(_ id: String, _ text: String, _ time: Date, _ speaker: Speaker, offset: Double) -> TranscriptSentence {
            TranscriptSentence(
                id: id, audioSegmentID: "seg-demo-session", audioOffset: offset, audioDuration: 4,
                text: text, wallTime: time, isTimeEstimated: false, speaker: speaker
            )
        }
        let sentences: [TranscriptSentence] = [
            line("d1", "试点门店名单你确定了吗？", at(9, 32, 15), .other(name: "同事 A"), offset: 0),
            line("d2", "北京先选五家，望京和国贸各一家。", at(9, 32, 21), .me, offset: 6),
            line("d3", "那周五之前能给我完整名单吗？", at(9, 32, 31), .other(name: "同事 A"), offset: 16),
            line("d4", "可以，我周五之前把试点名单发给你。", at(9, 32, 38), .me, offset: 23),
            line("d5", "培训安排谁来跟？", at(9, 34, 5), .other(name: "同事 B"), offset: 50),
            line("d6", "我负责约下周的门店培训，周一下午先对一版流程。", at(9, 34, 12), .me, offset: 57),
            line("d7", "供应商那边报价调整确认了吗？", at(14, 20, 10), .other(name: "供应商 张总"), offset: 0),
            line("d8", "我周四前确认付款周期，并让对方重新报价。", at(14, 20, 18), .me, offset: 8),
            line("d9", "行，我让财务核对一下，明天下午回复你最终报价。", at(14, 20, 26), .other(name: "供应商 张总"), offset: 16),
            line("d10", "周末天气怎么样？", at(19, 5, 3), .other(name: "家人"), offset: 0),
            line("d11", "预报说周六晴天，温度挺舒服的。", at(19, 5, 11), .other(name: "家人"), offset: 8),
            line("d12", "那周末在家晒晒太阳，挺好的。", at(19, 5, 20), .me, offset: 17)
        ]
        let draft = TopicDigestDraft(
            topics: [
                TopicDraft(
                    title: "北京门店试点名单与培训安排",
                    summary: "确定北京先选五家门店试点（望京、国贸各一家），我周五前把名单发给同事A；周一下午先对培训流程，再约下周门店培训。",
                    sentenceIDs: ["d1", "d2", "d3", "d4", "d5", "d6"],
                    actionItems: [
                        TopicActionDraft(text: "周五前把试点门店名单发给同事A", evidenceSentenceIDs: ["d3", "d4"], deadlineText: "周五之前"),
                        TopicActionDraft(text: "周一下午先对一版培训流程，并约下周门店培训", evidenceSentenceIDs: ["d6"], deadlineText: "周一下午")
                    ]
                ),
                TopicDraft(
                    title: "供应商报价调整与付款周期",
                    summary: "我周四前确认付款周期并请供应商重新报价；对方让财务核对后，明天下午回复最终报价。",
                    sentenceIDs: ["d7", "d8", "d9"],
                    actionItems: [
                        TopicActionDraft(text: "周四前确认付款周期", evidenceSentenceIDs: ["d8"], deadlineText: "周四前")
                    ]
                ),
                TopicDraft(
                    title: "周末天气与休闲安排",
                    summary: "聊了周末天气：预报周六晴天、温度舒服，适合在家晒太阳，只是闲聊，没有约定要做的事。",
                    sentenceIDs: ["d10", "d11", "d12"],
                    actionItems: []
                )
            ]
        )
        guard let digest = try? TopicDigestValidator.validate(draft: draft, sentences: sentences, modelID: "demo-preview") else {
            // 演示数据必须自身通过证据校验；不通过时宁可空着也不展示伪造的演示摘要。
            return
        }
        let snapshot = TopicTimelineLayout.snapshot(
            for: day, sentences: sentences, digest: digest, calendar: calendar,
            completenessNotes: ["演示数据：仅用于预览话题时间线布局，非真实录音"]
        )
        demoSnapshot = (day, snapshot)
    }
    #endif
}
