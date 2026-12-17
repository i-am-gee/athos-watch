import EventKit
import Foundation
import SwiftUI
import UIKit

/// 自动同步「答应的事」到 Apple 提醒事项（EventKit 适配层）。
///
/// 决策与安全保护全部在 `ReminderSyncEngine`（Shared/Domain，可命令行回归）：
/// 开关关闭时完全不访问 EventKit；首次开启/首次收到快照/换表/映射缺失只建基线；
/// 只操作 Athos 创建且用户未改过的提醒；异步返回后再次校验开关、取消、账本实例与任务代次。
@MainActor
final class ReminderSyncCoordinator: ObservableObject {

    static let shared = ReminderSyncCoordinator()

    @Published private(set) var lastNotice: String?
    @Published private(set) var lastNoticeIsWarning = false
    @Published private(set) var canRetry = false
    @Published private(set) var needsSettingsShortcut = false
    /// 每次同步轮次后自增，驱动依赖 `status(for:)` 的卡片 badge 刷新。
    @Published private(set) var statusVersion = 0

    private lazy var engine: ReminderSyncEngine = ReminderSyncEngine(
        remote: EventKitReminderRemote(),
        stateStore: UserDefaultsReminderStateStore(),
        isEnabled: { AppSettings.shared.autoSyncCommitments },
        setDisabled: { AppSettings.shared.autoSyncCommitments = false },
        latestSnapshotLedgerID: { [weak self] in self?.latestSnapshot?.ledgerID }
    )
    private var latestSnapshot: LedgerSnapshot?
    private var task: Task<Void, Never>?
    private var generation = 0
    private var needsAnotherPass = false
    private var isRequestingAccess = false

    private init() {}

    /// 供卡片 badge 调用：nil 表示没有需要展示的同步状态。
    func status(for id: UUID) -> String? {
        engine.status(for: id)
    }

    // MARK: 生命周期

    /// 用户主动打开「自动同步答应的事」：先进入基线保护状态再申请权限，
    /// 授权等待期间到达的新快照也只建基线，不提前导出（P1-08）。
    func enableFromUser() {
        engine.armForNewBaseline()
        lastNotice = nil
        lastNoticeIsWarning = false
        canRetry = false
        needsSettingsShortcut = false
        isRequestingAccess = true
        Task { @MainActor in
            let store = EKEventStore()
            let granted = (try? await store.requestFullAccessToReminders()) ?? false
            isRequestingAccess = false
            guard granted else {
                AppSettings.shared.autoSyncCommitments = false
                lastNotice = ReminderSyncEngine.Notice.permission
                lastNoticeIsWarning = true
                needsSettingsShortcut = true
                canRetry = false
                return
            }
            // 重新开启也以当前权威快照建立基线：期间已有的历史不补写。
            engine.armForNewBaseline()
            lastNotice = nil
            lastNoticeIsWarning = false
            needsSettingsShortcut = false
            canRetry = false
            schedule()
        }
    }

    /// 用户关闭开关：停止后续同步并作废旧任务代次，不删除已有系统提醒。
    func stop() {
        generation += 1
        isRequestingAccess = false
        task?.cancel()
        task = nil
        needsAnotherPass = false
    }

    func retry() {
        guard AppSettings.shared.autoSyncCommitments else { return }
        lastNotice = nil
        lastNoticeIsWarning = false
        canRetry = false
        needsSettingsShortcut = false
        engine.prepareRetry()
        schedule()
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: 输入

    /// `PromiseStore.apply(snapshot)` 调用。开关关闭时不触碰 EventKit。
    func process(snapshot: LedgerSnapshot) {
        latestSnapshot = snapshot
        guard AppSettings.shared.autoSyncCommitments else { return }
        // 旧规则手表或没有账本实例的快照永远不自动导出。
        guard (snapshot.extractionPolicyVersion ?? 0) >= 1, snapshot.ledgerID != nil else { return }
        schedule()
    }

    private func schedule() {
        guard latestSnapshot != nil, !isRequestingAccess else { return }
        if task != nil {
            needsAnotherPass = true
            return
        }
        let currentGeneration = generation
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            // 轮次开始前再取一次最新快照：调度期间可能刚换了账本。
            guard let snapshot = self.latestSnapshot else { return }
            let outcome = await self.engine.runPass(snapshot: snapshot)
            // 旧任务（已取消/关闭后重开）不得清理新任务或发布过期结果。
            guard !Task.isCancelled, currentGeneration == self.generation else { return }
            self.task = nil
            if let update = outcome.noticeUpdate {
                self.lastNotice = update.text
                self.lastNoticeIsWarning = update.isWarning
                self.canRetry = update.canRetry
                self.needsSettingsShortcut = update.needsSettingsShortcut
            }
            self.statusVersion += 1
            if self.needsAnotherPass {
                self.needsAnotherPass = false
                self.schedule()
            }
        }
    }
}

/// EventKit 适配：把 `ReminderWriter` 的实现转成引擎需要的远端接口。
@MainActor
private final class EventKitReminderRemote: ReminderSyncRemote {

    private let store = EKEventStore()

    func authorizationStatus() -> ReminderSyncAuthorization {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess ? .fullAccess : .notFullAccess
    }

    func findByMarker(_ promiseID: UUID) async throws -> ReminderSyncRemoteItem? {
        do {
            return try await ReminderWriter.findByMarker(promiseID, store: store).map(Self.convert)
        } catch let failure as ReminderWriter.Failure {
            throw Self.translate(failure)
        } catch {
            throw ReminderSyncRemoteError.queryFailed
        }
    }

    func item(identifier: String) throws -> ReminderSyncRemoteItem? {
        guard authorizationStatus() == .fullAccess else { throw ReminderSyncRemoteError.denied }
        guard let reminder = ReminderWriter.storedReminder(identifier: identifier, store: store) else {
            return nil
        }
        return Self.convert(reminder)
    }

    func create(promiseID: UUID, title: String, due: Date?) throws -> String {
        do {
            return try ReminderWriter.create(promiseID: promiseID, title: title, due: due, store: store)
        } catch let failure as ReminderWriter.Failure {
            throw Self.translate(failure)
        } catch {
            throw ReminderSyncRemoteError.saveFailed(error.localizedDescription)
        }
    }

    func update(identifier: String, title: String, due: Date?) throws {
        do {
            try ReminderWriter.update(identifier: identifier, title: title, due: due, store: store)
        } catch let failure as ReminderWriter.Failure {
            throw Self.translate(failure)
        } catch {
            throw ReminderSyncRemoteError.saveFailed(error.localizedDescription)
        }
    }

    func markCompleted(identifier: String) throws {
        do {
            try ReminderWriter.markCompleted(identifier: identifier, store: store)
        } catch let failure as ReminderWriter.Failure {
            throw Self.translate(failure)
        } catch {
            throw ReminderSyncRemoteError.saveFailed(error.localizedDescription)
        }
    }

    func remove(identifier: String) throws {
        do {
            try ReminderWriter.remove(identifier: identifier, store: store)
        } catch let failure as ReminderWriter.Failure {
            throw Self.translate(failure)
        } catch {
            throw ReminderSyncRemoteError.saveFailed(error.localizedDescription)
        }
    }

    private static func convert(_ reminder: ReminderWriter.StoredReminder) -> ReminderSyncRemoteItem {
        ReminderSyncRemoteItem(
            identifier: reminder.identifier,
            title: reminder.title,
            due: reminder.due,
            notes: reminder.notes,
            isCompleted: reminder.isCompleted,
            url: reminder.url,
            markerID: reminder.markerID,
            alarmSummary: reminder.alarmSummary,
            calendarID: reminder.calendarID,
            priority: reminder.priority,
            recurrenceSummary: reminder.recurrenceSummary,
            locationSummary: reminder.locationSummary
        )
    }

    private static func translate(_ failure: ReminderWriter.Failure) -> ReminderSyncRemoteError {
        switch failure {
        case .denied: return .denied
        case .noCalendar: return .noCalendar
        case .notFound: return .notFound
        case .queryFailed: return .queryFailed
        case .saveFailed(let message): return .saveFailed(message)
        }
    }
}
