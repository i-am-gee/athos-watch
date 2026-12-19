import Foundation

// MARK: - 录音

enum RecordingPhase: Equatable {
    case idle
    case starting
    case listening
    case recording
    /// 来电或其他应用抢占后暂停：采集未恢复前不能显示「监听中」（P1-09）。
    case interrupted

    var isActive: Bool {
        self == .listening || self == .recording || self == .interrupted
    }

    var title: String {
        switch self {
        case .listening: return WatchCopy.listening
        case .recording: return WatchCopy.recording
        case .interrupted: return WatchCopy.interrupted
        case .idle, .starting: return ""
        }
    }
}

enum RecordingNotice: Equatable {
    case none
    case saved(seconds: Double)
    case noSpeech
}

/// 首页录音区的纯展示状态。由 `RecordingController` 派生（见 `RootView`），
/// 或由 DEBUG 场景直接构造，不保存任何第二份权威数据。
struct RecordingViewState: Equatable {
    var phase: RecordingPhase = .idle
    var sessionSeconds: Double = 0
    /// 本轮是否已经进入过 `.recording`（门控打开过）。
    var hasDetectedSpeech: Bool = false
    /// 本轮开启 ≥4 秒且从未检测到人声。
    var waitingForSpeech: Bool = false
    /// 第一次进入监听态时的简短说明。
    var firstTimeListening: Bool = false
    var notice: RecordingNotice = .none
}

// MARK: - 承诺

struct PromiseCardModel: Identifiable, Equatable {
    let id: UUID
    let title: String
    let dueText: String
    let rescheduleCount: Int
    /// 生成卡片时看到的状态与主体；用户操作提交时用它校验目标没有过期。
    let anchor: PromiseAnchor
    /// 由手机待办手动加入的承诺：界面标注来源，不伪装成录音里识别出来的。
    var isManual: Bool = false

    var showsReschedule: Bool { rescheduleCount > 0 }

    func context(_ action: PromiseAction) -> PromiseActionContext {
        PromiseActionContext(id: id, action: action, anchor: anchor)
    }
    var rescheduleText: String { "已改期 \(rescheduleCount) 次" }
    var statusText: String { WatchCopy.detailStatusActive }
}

struct PromiseDetailModel: Equatable {
    let id: UUID
    let title: String
    let dueText: String
    let rescheduleCount: Int
    let utterances: [String]
    /// 当前状态快照；nil 表示已不在可操作范围（完成 / 移除 / 归档）。打开确认框时捕获。
    let anchor: PromiseAnchor?
    var isManual: Bool = false

    var isHandled: Bool { anchor == nil }

    var statusText: String {
        anchor == nil ? WatchCopy.promiseHandled : WatchCopy.detailStatusActive
    }

    var rescheduleText: String? {
        rescheduleCount > 0 ? "已改期 \(rescheduleCount) 次" : nil
    }
}

// MARK: - 复盘

struct WeeklyReviewModel: Equatable {
    let periodText: String
    let created: Int
    let createdWithoutDue: Int
    let rescheduled: Int
    let done: Int

    var isEmpty: Bool { created == 0 && done == 0 }

    static func make(from review: WeeklyReview) -> WeeklyReviewModel {
        WeeklyReviewModel(
            periodText: WatchCopy.weekRange(weekStart: review.weekStart, weekEnd: review.weekEnd),
            created: review.metrics.created,
            createdWithoutDue: review.metrics.createdWithoutDue,
            rescheduled: review.metrics.rescheduled,
            done: review.metrics.done
        )
    }
}

// MARK: - 同步

struct SyncStatusModel: Equatable {
    enum Connection: Equatable {
        case preparing
        case connected
        case offline
    }

    let connection: Connection
    let pendingCount: Int
    /// 最近一次明确事件（落地回执 / 核验失败 / 清理失败 / 转写）。
    let notice: String?
    let noticeIsWarning: Bool

    var connectionText: String {
        switch connection {
        case .preparing: return WatchCopy.syncPreparing
        case .connected: return WatchCopy.syncPhoneConnected
        case .offline: return WatchCopy.syncPhoneOffline
        }
    }

    var pendingText: String? {
        pendingCount > 0 ? "待发送 \(pendingCount) 段" : nil
    }

    /// 积压说明随连接状态派生，不再在「手机已连接」时提示恢复连接（P2-02-R2）。
    var pendingHint: String {
        switch connection {
        case .preparing:
            return SyncHintPolicy.pendingHint(activated: false, reachable: false)
        case .connected:
            return SyncHintPolicy.pendingHint(activated: true, reachable: true)
        case .offline:
            return SyncHintPolicy.pendingHint(activated: true, reachable: false)
        }
    }
}

// MARK: - 本地录音

struct LibraryItemModel: Identifiable, Equatable {
    let id: String
    let startedAt: Date
    let duration: Double
    let bytes: Int
    let isDamaged: Bool

    var subtitle: String {
        isDamaged ? WatchCopy.libraryDamaged : WatchCopy.clock(duration)
    }
}

// MARK: - 从现有模型派生（只读，不另存权威状态）

@MainActor
enum WatchPresentation {

    static func recordingState(
        controller: RecordingController,
        isStarting: Bool,
        hasDetectedSpeech: Bool,
        notice: RecordingNotice,
        hasListenedOnce: Bool
    ) -> RecordingViewState {
        let phase: RecordingPhase
        if controller.isRunning {
            phase = livePhase(controller)
        } else if isStarting {
            phase = .starting
        } else {
            phase = .idle
        }
        let waiting = phase == .listening && !hasDetectedSpeech && controller.sessionSeconds >= 4
        return RecordingViewState(
            phase: phase,
            sessionSeconds: controller.sessionSeconds,
            hasDetectedSpeech: hasDetectedSpeech,
            waitingForSpeech: waiting,
            firstTimeListening: phase == .listening && !hasListenedOnce,
            notice: phase == .idle ? notice : .none
        )
    }

    /// 当前录音阶段：中断优先于门控状态，避免把已中断误显示为「监听中」。
    static func livePhase(_ controller: RecordingController) -> RecordingPhase {
        guard controller.isRunning else { return .idle }
        if controller.isInterrupted { return .interrupted }
        return controller.gateState == .recording ? .recording : .listening
    }

    /// 只为本人进行中的承诺生成卡片；历史待确认已归档，完成/移除/被取代不再显示。
    static func card(for commitment: Commitment, title: String, now: Date = Date()) -> PromiseCardModel? {
        guard commitment.promisor.isMe, commitment.status == .active else { return nil }
        return PromiseCardModel(
            id: commitment.id,
            title: title,
            dueText: WatchCopy.dueText(commitment.due, now: now),
            rescheduleCount: commitment.rescheduleCount,
            anchor: PromiseAnchor(commitment),
            isManual: commitment.isManual
        )
    }

    /// 「接下来」列表。排序：已到期 → 有明确时间升序 → 无明确时间按创建时间倒序。
    static func split(_ ledger: WatchLedger, now: Date = Date()) -> [PromiseCardModel] {
        let active = ledger.allCommitments.filter { $0.promisor.isMe && $0.status == .active }
        let sorted = active.sorted { lhs, rhs in
            let leftOverdue = lhs.due.map { $0 < now } ?? false
            let rightOverdue = rhs.due.map { $0 < now } ?? false
            if leftOverdue != rightOverdue { return leftOverdue }
            switch (lhs.due, rhs.due) {
            case let (left?, right?):
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.createdAt > rhs.createdAt
            }
        }
        return sorted.compactMap { card(for: $0, title: ledger.title(for: $0), now: now) }
    }

    static func detail(for commitment: Commitment, ledger: WatchLedger, now: Date = Date()) -> PromiseDetailModel {
        let card = card(for: commitment, title: ledger.title(for: commitment), now: now)
        return PromiseDetailModel(
            id: commitment.id,
            title: ledger.title(for: commitment),
            dueText: WatchCopy.dueText(commitment.due, now: now),
            rescheduleCount: commitment.rescheduleCount,
            utterances: ledger.utteranceTexts(for: commitment),
            anchor: card == nil ? nil : PromiseAnchor(commitment),
            isManual: commitment.isManual
        )
    }

    static func sync(link: WatchLink) -> SyncStatusModel {
        let connection: SyncStatusModel.Connection
        if !link.isActivated {
            connection = .preparing
        } else if link.isReachable {
            connection = .connected
        } else {
            connection = .offline
        }
        var notice: String?
        var warning = false
        if let receipt = link.lastReceipt {
            switch receipt.outcome {
            case .landed:
                notice = WatchCopy.syncReceiptLanded
            case .keptLocal:
                notice = WatchCopy.syncReceiptKept
            case .mismatch:
                notice = WatchCopy.syncReceiptMismatch
                warning = true
            case .purgeFailed:
                notice = WatchCopy.syncPurgeFailed
                warning = true
            }
        }
        return SyncStatusModel(connection: connection, pendingCount: link.pendingCount, notice: notice, noticeIsWarning: warning)
    }

    static func transcriptNotice(_ event: TranscriptUIEvent) -> String {
        switch event.complete {
        case .some(true): return WatchCopy.syncTranscriptFull
        case .some(false): return WatchCopy.syncTranscriptPartial
        case .none: return WatchCopy.syncTranscriptLegacy
        }
    }

    static func libraryItem(from info: SegmentInfo) -> LibraryItemModel {
        LibraryItemModel(
            id: info.url.lastPathComponent,
            startedAt: info.startedAt,
            duration: info.duration,
            bytes: info.bytes,
            isDamaged: info.isDamaged
        )
    }
}
