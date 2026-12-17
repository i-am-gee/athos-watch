import Foundation

// MARK: - 提醒事项同步的纯逻辑引擎（可注入替身进行回归测试）
//
// 这里承载「自动把答应的事同步到系统提醒事项」的全部决策与安全保护：
//   - 首次开启 / 首次快照 / 换表 / 映射损坏 → 只建基线，不导出历史；
//   - 旧规则手表快照（extractionPolicyVersion < 1）或缺少账本实例 → 不写入；
//   - 只操作仍带 Athos 来源标记、属于该承诺、且用户未改过的系统提醒；
//   - 用户改过备注/闹钟/URL/完成状态 → 保留并提示，不覆盖也不删除；
//   - 每次异步查询与写入返回后重新检查开关与取消状态；
//   - 崩溃恢复：映射未落盘时按来源标记找回，不重复创建。
// 手机端 `ReminderSyncCoordinator` 只负责 EventKit 适配、权限申请与界面发布。

enum ReminderSyncAuthorization: Equatable {
    case fullAccess
    case notFullAccess
}

enum ReminderSyncRemoteError: Error, Equatable {
    case denied
    case noCalendar
    case notFound
    case queryFailed
    case saveFailed(String)
}

struct ReminderSyncRemoteItem: Equatable {
    let identifier: String
    let title: String
    let due: Date?
    let notes: String?
    let isCompleted: Bool
    let url: URL?
    let markerID: UUID?
    let alarmSummary: String
    let calendarID: String
    let priority: Int
    let recurrenceSummary: String
    let locationSummary: String

    init(
        identifier: String,
        title: String,
        due: Date?,
        notes: String?,
        isCompleted: Bool,
        url: URL?,
        markerID: UUID?,
        alarmSummary: String,
        calendarID: String = "",
        priority: Int = 0,
        recurrenceSummary: String = "",
        locationSummary: String = ""
    ) {
        self.identifier = identifier
        self.title = title
        self.due = due
        self.notes = notes
        self.isCompleted = isCompleted
        self.url = url
        self.markerID = markerID
        self.alarmSummary = alarmSummary
        self.calendarID = calendarID
        self.priority = priority
        self.recurrenceSummary = recurrenceSummary
        self.locationSummary = locationSummary
    }

    /// 系统提醒完整指纹（标题、分钟级截止时间、备注、来源 URL、完成状态、闹钟、
    /// 所属列表、优先级、重复规则、地点）：任何一项被用户修改都不会被自动删除。
    var fingerprint: String {
        ReminderSyncPolicy.fingerprint(
            title: title,
            due: due,
            notes: notes,
            markerURL: url,
            isCompleted: isCompleted,
            alarmSummary: alarmSummary,
            calendarID: calendarID,
            priority: priority,
            recurrenceSummary: recurrenceSummary,
            locationSummary: locationSummary
        )
    }
}

@MainActor
protocol ReminderSyncRemote: AnyObject {
    func authorizationStatus() -> ReminderSyncAuthorization
    func findByMarker(_ promiseID: UUID) async throws -> ReminderSyncRemoteItem?
    /// 读取指定提醒；nil 表示确实不存在，读取失败/无权限必须抛错（P1-08）。
    func item(identifier: String) throws -> ReminderSyncRemoteItem?
    func create(promiseID: UUID, title: String, due: Date?) throws -> String
    func update(identifier: String, title: String, due: Date?) throws
    func markCompleted(identifier: String) throws
    func remove(identifier: String) throws
}

struct ReminderSyncEntry: Codable, Equatable {
    enum State: String, Codable {
        /// 首次快照/开启时已存在的历史条目：永久不自动写入
        case baseline
        /// 已创建/已同步
        case synced
        /// 用户自行删除了系统提醒：不再自动创建
        case userDeleted
        /// 用户编辑过系统提醒：保守保留，不覆盖、不移除
        case userModified
        /// 已完成，系统提醒已打勾
        case completed
        /// 上次写入失败，可重试
        case failed
    }

    var identifier: String?
    var lastFingerprint: String?
    var state: State
}

struct ReminderSyncPersistedState: Equatable {
    var mappingData: Data?
    var needsBaseline: Bool?
    var ledgerID: String?
}

@MainActor
protocol ReminderSyncStateStoring: AnyObject {
    func load() -> ReminderSyncPersistedState
    func save(mapping: [String: ReminderSyncEntry], needsBaseline: Bool, ledgerID: UUID?)
}

/// 正式环境：沿用既有 UserDefaults 键，兼容旧版本已存映射。
@MainActor
final class UserDefaultsReminderStateStore: ReminderSyncStateStoring {
    static let mappingKey = "athos.reminderSync.mapping.v1"
    static let baselineKey = "athos.reminderSync.needsBaseline.v1"
    static let instanceKey = "athos.reminderSync.ledgerID.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> ReminderSyncPersistedState {
        ReminderSyncPersistedState(
            mappingData: defaults.data(forKey: Self.mappingKey),
            needsBaseline: defaults.object(forKey: Self.baselineKey) != nil ? defaults.bool(forKey: Self.baselineKey) : nil,
            ledgerID: defaults.string(forKey: Self.instanceKey)
        )
    }

    func save(mapping: [String: ReminderSyncEntry], needsBaseline: Bool, ledgerID: UUID?) {
        if let data = try? JSONEncoder().encode(mapping) {
            defaults.set(data, forKey: Self.mappingKey)
        }
        defaults.set(needsBaseline, forKey: Self.baselineKey)
        if let ledgerID {
            defaults.set(ledgerID.uuidString, forKey: Self.instanceKey)
        } else {
            defaults.removeObject(forKey: Self.instanceKey)
        }
    }
}

/// 一次同步轮次的结果：界面发布层据此更新提示。
struct ReminderSyncNoticeUpdate: Equatable {
    let text: String?
    let isWarning: Bool
    let canRetry: Bool
    let needsSettingsShortcut: Bool
}

struct ReminderSyncOutcome: Equatable {
    var noticeUpdate: ReminderSyncNoticeUpdate?
    var sawSuccess = false
}

@MainActor
final class ReminderSyncEngine {

    enum Notice {
        static let synced = "已同步到提醒事项"
        static let permission = "承诺已记录，未获得提醒事项权限"
        static let noCalendar = "承诺已记录，请先设置提醒事项列表"
        static let failed = "承诺已记录，提醒事项同步失败"
        static let modified = "系统提醒已修改，未自动移除"
        static let missing = "系统提醒已不存在"
    }

    private let remote: any ReminderSyncRemote
    private let stateStore: any ReminderSyncStateStoring
    private let isEnabled: () -> Bool
    private let setDisabled: () -> Void
    /// 当前最新快照所属账本：异步查询期间换账本或标记为无效时，旧轮次不得继续写入（P1-08）。
    private let latestSnapshotLedgerID: (() -> UUID?)?

    private(set) var statusByCommitment: [UUID: String] = [:]

    private var mapping: [String: ReminderSyncEntry] = [:]
    private var needsBaseline = true
    private var ledgerID: UUID?

    init(
        remote: any ReminderSyncRemote,
        stateStore: any ReminderSyncStateStoring,
        isEnabled: @escaping () -> Bool,
        setDisabled: @escaping () -> Void,
        latestSnapshotLedgerID: (() -> UUID?)? = nil
    ) {
        self.remote = remote
        self.stateStore = stateStore
        self.isEnabled = isEnabled
        self.setDisabled = setDisabled
        self.latestSnapshotLedgerID = latestSnapshotLedgerID
        restore()
    }

    private func restore() {
        let loaded = stateStore.load()
        var corrupted = false
        if let data = loaded.mappingData {
            if let decoded = try? JSONDecoder().decode([String: ReminderSyncEntry].self, from: data) {
                mapping = decoded
            } else {
                corrupted = true
            }
        } else {
            // 映射缺失但基线/实例标记仍存在（字段组合不一致）：无法证明历史已导出，
            // 必须重建基线，不能把历史当成新承诺批量写入（P0-R03 / FIX28）。
            corrupted = true
        }
        if let flag = loaded.needsBaseline {
            needsBaseline = flag
        }
        if let raw = loaded.ledgerID, let id = UUID(uuidString: raw) {
            ledgerID = id
        }
        // 映射损坏/缺失或无法证明属于同一账本实例：禁止导出/删除，只允许重新建基线。
        if corrupted || ledgerID == nil {
            mapping = [:]
            statusByCommitment = [:]
            needsBaseline = true
        }
    }

    private func persist() {
        stateStore.save(mapping: mapping, needsBaseline: needsBaseline, ledgerID: ledgerID)
    }

    /// 用户主动开启：以当前快照重新建立基线，期间已有的历史不补写。
    func armForNewBaseline() {
        needsBaseline = true
        persist()
    }

    /// 用户点重试：保留失败状态直到本轮真正成功，避免重试前就显示「已同步」（P1-08）。
    func prepareRetry() {
        for (key, entry) in mapping where entry.state == .failed {
            if let id = UUID(uuidString: key) {
                statusByCommitment.removeValue(forKey: id)
            }
            // 保持 .failed：写入成功后会更新为 synced；再次失败仍显示同步失败。
            _ = entry
        }
        persist()
    }

    /// 供卡片 badge 调用：nil 表示没有需要展示的同步状态。
    func status(for id: UUID) -> String? {
        if let status = statusByCommitment[id] { return status }
        switch mapping[id.uuidString]?.state {
        case .synced: return "已同步"
        case .userModified: return "提醒已修改"
        case .failed: return "同步失败"
        default: return nil
        }
    }

    /// 执行一轮自动同步。返回需要发布的提示与是否成功写入。
    func runPass(snapshot: LedgerSnapshot) async -> ReminderSyncOutcome {
        guard isEnabled(), (snapshot.extractionPolicyVersion ?? 0) >= 1, let snapshotLedgerID = snapshot.ledgerID else {
            return ReminderSyncOutcome()
        }
        if ledgerID != snapshotLedgerID {
            // 换表/重装/另一份账本：旧映射不再可信，清空映射并重建基线，不删也不建系统提醒。
            mapping = [:]
            statusByCommitment = [:]
            needsBaseline = true
            ledgerID = snapshotLedgerID
            persist()
        }
        guard remote.authorizationStatus() == .fullAccess else {
            setDisabled()
            return ReminderSyncOutcome(
                noticeUpdate: ReminderSyncNoticeUpdate(text: Notice.permission, isWarning: true,
                                                       canRetry: false, needsSettingsShortcut: true)
            )
        }

        // 首次收到快照 / 开启自动同步：只记录基线，不补写历史。
        if needsBaseline {
            for commitment in snapshot.commitments where commitment.promisor.isMe {
                let key = commitment.id.uuidString
                if mapping[key] == nil {
                    mapping[key] = ReminderSyncEntry(identifier: nil, lastFingerprint: nil, state: .baseline)
                }
            }
            needsBaseline = false
            persist()
            return ReminderSyncOutcome()
        }

        let passLedgerID = snapshotLedgerID
        func stillValid() -> Bool {
            guard !Task.isCancelled, isEnabled(), ledgerID == passLedgerID else { return false }
            if let latest = latestSnapshotLedgerID, latest() != passLedgerID { return false }
            return true
        }

        var sawSuccess = false
        var failureNotices: [String] = []
        func recordFailure(_ text: String) {
            if !failureNotices.contains(text) { failureNotices.append(text) }
        }

        pass: for commitment in snapshot.commitments where commitment.promisor.isMe {
            // 异步查询/写入返回后随时可能已关闭开关、取消任务、换账本或目标被移除。
            guard stillValid() else { break pass }
            let key = commitment.id.uuidString
            let entry = mapping[key]

            // 用户编辑过的系统提醒保守保留；用户已删除的记录不再自动创建。
            if entry?.state == .userModified { continue }
            if entry?.state == .userDeleted, commitment.status == .active { continue }

            let title = Self.displayTitle(for: commitment)
            let desiredMarker = ReminderSyncPolicy.markerURL(for: commitment.id)
            let fingerprint = ReminderSyncPolicy.fingerprint(
                title: title,
                due: commitment.due,
                notes: nil,
                markerURL: desiredMarker,
                isCompleted: false,
                alarmSummary: ""
            )
            let input = ReminderSyncInput(
                status: commitment.status,
                promisorIsMe: commitment.promisor.isMe,
                hasMapping: entry?.identifier != nil,
                userDeleted: entry?.state == .userDeleted,
                baseline: false,
                isHistoricalBaseline: entry?.state == .baseline,
                lastFingerprint: entry?.lastFingerprint,
                newFingerprint: fingerprint
            )
            let plan = ReminderSyncPolicy.plan(input)

            switch plan {
            case .none:
                continue

            case .create:
                // 崩溃恢复：系统提醒已保存但映射未保存时，先按来源标记找回，避免重复创建。
                do {
                    if let existing = try await remote.findByMarker(commitment.id) {
                        guard stillValid() else { break pass }
                        if existing.fingerprint == fingerprint {
                            mapping[key] = ReminderSyncEntry(identifier: existing.identifier,
                                                             lastFingerprint: fingerprint, state: .synced)
                            statusByCommitment[commitment.id] = "已同步"
                            persist()
                            sawSuccess = true
                        } else {
                            // 来源标记还在但内容被外部改过：绝不覆盖或删除。
                            markUserModified(key: key, id: commitment.id, entry: entry, remote: existing)
                            recordFailure(Notice.modified)
                        }
                        continue
                    }
                } catch {
                    recordFailure(notice(for: error as? ReminderSyncRemoteError))
                    continue
                }
                guard stillValid() else { break pass }
                do {
                    let identifier = try remote.create(promiseID: commitment.id, title: title, due: commitment.due)
                    mapping[key] = ReminderSyncEntry(identifier: identifier, lastFingerprint: fingerprint, state: .synced)
                    statusByCommitment[commitment.id] = "已同步"
                    persist()
                    guard stillValid() else { break pass }
                    sawSuccess = true
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                }

            case .update:
                guard let identifier = entry?.identifier else { continue }
                let current: ReminderSyncRemoteItem?
                do {
                    current = try fetchItem(identifier: identifier)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                    continue
                }
                guard let current else {
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                    continue
                }
                guard owns(current, commitmentID: commitment.id),
                      entry?.lastFingerprint == current.fingerprint else {
                    markUserModified(key: key, id: commitment.id, entry: entry, remote: current)
                    recordFailure(Notice.modified)
                    continue
                }
                do {
                    try remote.update(identifier: identifier, title: title, due: commitment.due)
                    guard stillValid() else { break pass }
                    mapping[key] = ReminderSyncEntry(identifier: identifier, lastFingerprint: fingerprint, state: .synced)
                    statusByCommitment[commitment.id] = "已同步"
                    persist()
                    sawSuccess = true
                } catch ReminderSyncRemoteError.notFound {
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                }

            case .complete:
                guard let identifier = entry?.identifier, entry?.state != .completed else { continue }
                let current: ReminderSyncRemoteItem?
                do {
                    current = try fetchItem(identifier: identifier)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                    continue
                }
                guard let current else {
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                    continue
                }
                // 用户已经在系统里自己打勾：不重复写系统提醒，只记下已完成状态。
                if current.isCompleted, owns(current, commitmentID: commitment.id) {
                    mapping[key] = ReminderSyncEntry(identifier: identifier,
                                                     lastFingerprint: current.fingerprint,
                                                     state: .completed)
                    statusByCommitment[commitment.id] = "已完成"
                    persist()
                    sawSuccess = true
                    continue
                }
                guard owns(current, commitmentID: commitment.id),
                      entry?.lastFingerprint == current.fingerprint else {
                    markUserModified(key: key, id: commitment.id, entry: entry, remote: current)
                    recordFailure(Notice.modified)
                    continue
                }
                do {
                    try remote.markCompleted(identifier: identifier)
                    let completedFingerprint = ReminderSyncPolicy.fingerprint(
                        title: current.title,
                        due: current.due,
                        notes: current.notes,
                        markerURL: current.url,
                        isCompleted: true,
                        alarmSummary: current.alarmSummary,
                        calendarID: current.calendarID,
                        priority: current.priority,
                        recurrenceSummary: current.recurrenceSummary,
                        locationSummary: current.locationSummary
                    )
                    mapping[key] = ReminderSyncEntry(identifier: identifier,
                                                     lastFingerprint: completedFingerprint,
                                                     state: .completed)
                    statusByCommitment[commitment.id] = "已完成"
                    persist()
                    guard stillValid() else { break pass }
                    sawSuccess = true
                } catch ReminderSyncRemoteError.notFound {
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                }

            case .remove:
                guard let identifier = entry?.identifier else { continue }
                let current: ReminderSyncRemoteItem?
                do {
                    current = try fetchItem(identifier: identifier)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                    continue
                }
                guard let current else {
                    // 用户自己删了系统提醒：保留「用户删除」记录，后续恢复该承诺也不重建（P0-R04）。
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                    continue
                }
                guard owns(current, commitmentID: commitment.id),
                      entry?.lastFingerprint == current.fingerprint else {
                    markUserModified(key: key, id: commitment.id, entry: entry, remote: current)
                    recordFailure(Notice.modified)
                    continue
                }
                do {
                    try remote.remove(identifier: identifier)
                    mapping.removeValue(forKey: key)
                    statusByCommitment.removeValue(forKey: commitment.id)
                    persist()
                    guard stillValid() else { break pass }
                } catch ReminderSyncRemoteError.notFound {
                    markUserDeleted(key: key, id: commitment.id, entry: entry)
                } catch {
                    recordFailure(handle(error as? ReminderSyncRemoteError, id: commitment.id, key: key,
                                         entry: entry, fingerprint: fingerprint))
                }
            }
        }

        if !failureNotices.isEmpty {
            let primary = failureNotices.first { $0 == Notice.permission }
                ?? failureNotices.first { $0 == Notice.noCalendar }
                ?? failureNotices.first { $0 == Notice.modified }
                ?? Notice.failed
            let canRetry = failureNotices.contains { $0 == Notice.noCalendar || $0 == Notice.failed }
            let needsSettings = primary == Notice.permission || primary == Notice.noCalendar
            return ReminderSyncOutcome(
                noticeUpdate: ReminderSyncNoticeUpdate(
                    text: primary,
                    isWarning: true,
                    canRetry: canRetry,
                    needsSettingsShortcut: needsSettings
                ),
                sawSuccess: sawSuccess
            )
        }
        if sawSuccess {
            return ReminderSyncOutcome(
                noticeUpdate: ReminderSyncNoticeUpdate(
                    text: Notice.synced,
                    isWarning: false,
                    canRetry: false,
                    needsSettingsShortcut: false
                ),
                sawSuccess: true
            )
        }
        return ReminderSyncOutcome(sawSuccess: false)
    }

    // MARK: 辅助

    private func notice(for failure: ReminderSyncRemoteError?) -> String {
        switch failure {
        case .noCalendar: return Notice.noCalendar
        case .denied: return Notice.permission
        case .queryFailed: return Notice.failed
        case .saveFailed, .notFound, .none: return Notice.failed
        }
    }

    private func fetchItem(identifier: String) throws -> ReminderSyncRemoteItem? {
        guard remote.authorizationStatus() == .fullAccess else { throw ReminderSyncRemoteError.denied }
        return try remote.item(identifier: identifier)
    }

    private func handle(
        _ failure: ReminderSyncRemoteError?,
        id: UUID,
        key: String,
        entry: ReminderSyncEntry?,
        fingerprint: String
    ) -> String {
        switch failure {
        case .noCalendar:
            return Notice.noCalendar
        case .denied:
            setDisabled()
            return Notice.permission
        case .notFound:
            markUserDeleted(key: key, id: id, entry: entry)
            return Notice.missing
        case .queryFailed:
            return Notice.failed
        case .saveFailed, .none:
            // 失败条目保留原映射，后续重试仍可依据指纹判断。
            mapping[key] = ReminderSyncEntry(identifier: entry?.identifier,
                                             lastFingerprint: entry?.lastFingerprint ?? fingerprint,
                                             state: .failed)
            persist()
            return Notice.failed
        }
    }

    private func markUserDeleted(key: String, id: UUID, entry: ReminderSyncEntry?) {
        mapping[key] = ReminderSyncEntry(identifier: nil, lastFingerprint: entry?.lastFingerprint, state: .userDeleted)
        statusByCommitment.removeValue(forKey: id)
        persist()
    }

    private func markUserModified(key: String, id: UUID, entry: ReminderSyncEntry?, remote: ReminderSyncRemoteItem?) {
        let fingerprint = remote?.fingerprint ?? entry?.lastFingerprint
        mapping[key] = ReminderSyncEntry(identifier: remote?.identifier ?? entry?.identifier,
                                         lastFingerprint: fingerprint, state: .userModified)
        statusByCommitment[id] = "提醒已修改"
        persist()
    }

    /// 只允许操作经 Athos 创建且仍挂在本承诺 UUID 上的系统提醒。
    private func owns(_ remote: ReminderSyncRemoteItem, commitmentID: UUID) -> Bool {
        guard let markerID = remote.markerID,
              markerID == commitmentID,
              remote.url == ReminderSyncPolicy.markerURL(for: commitmentID) else { return false }
        return true
    }

    /// 自动导出只写清洗后的动作短语，不回退整句原话（隐私）。
    static func displayTitle(for commitment: Commitment) -> String {
        let trimmed = commitment.action.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Athos 承诺" : trimmed
    }
}
