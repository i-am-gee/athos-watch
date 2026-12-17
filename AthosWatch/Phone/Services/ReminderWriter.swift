import EventKit
import Foundation

/// 把承诺写进系统提醒事项。
///
/// 自动同步（`autoSyncCommitments`）只在用户主动开启后、由 `ReminderSyncCoordinator`
/// 对新记下的明确承诺调用；保留 `write(title:notes:due:)` 供用户主动「写成提醒事项」
/// 与 `-reminderProbe` 自检使用。
enum ReminderWriter {

    enum Failure: LocalizedError {
        case denied
        case noCalendar
        case notFound
        case queryFailed
        case saveFailed(String)

        var errorDescription: String? {
            switch self {
            case .denied: return "没有提醒事项权限，无法写入"
            case .noCalendar: return "系统里没有默认的提醒事项列表"
            case .notFound: return "系统提醒已不存在"
            case .queryFailed: return "读取系统提醒失败"
            case .saveFailed(let message): return "写入失败：\(message)"
            }
        }
    }

    /// 系统提醒里只同步标题与截止时间；用 Athos 来源标记支持崩溃恢复与去重。
    static func markerURL(for id: UUID) -> URL {
        URL(string: "athos://promise/\(id.uuidString.lowercased())")!
    }

    static func reminderID(fromMarkerURL url: URL?) -> UUID? {
        guard let url, url.scheme == "athos", url.host == "promise" else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }

    struct StoredReminder: Equatable {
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
    }

    static func requestStore() async throws -> EKEventStore {
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToReminders()
        guard granted else { throw Failure.denied }
        return store
    }

    /// 返回系统分配的标识符，便于后续把「已完成」同步回去
    @discardableResult
    static func write(
        title: String,
        notes: String,
        due: Date?,
        store: EKEventStore? = nil
    ) async throws -> String {
        // ?? 的右边是 autoclosure，不能在里面 await
        let eventStore: EKEventStore
        if let store { eventStore = store } else { eventStore = try await requestStore() }
        let store = eventStore

        guard let calendar = store.defaultCalendarForNewReminders() else {
            throw Failure.noCalendar
        }

        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = calendar
        if let due {
            reminder.dueDateComponents = dueComponents(due)
        }

        do {
            try store.save(reminder, commit: true)
        } catch {
            throw Failure.saveFailed(error.localizedDescription)
        }
        return reminder.calendarItemIdentifier
    }

    /// 自动同步创建：只写标题与截止时间，不复制原话备注；写入 Athos 来源标记用于去重。
    @discardableResult
    static func create(
        promiseID: UUID,
        title: String,
        due: Date?,
        store: EKEventStore
    ) throws -> String {
        guard let calendar = store.defaultCalendarForNewReminders() else {
            throw Failure.noCalendar
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.calendar = calendar
        reminder.url = markerURL(for: promiseID)
        if let due {
            reminder.dueDateComponents = dueComponents(due)
        }
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw Failure.saveFailed(error.localizedDescription)
        }
        return reminder.calendarItemIdentifier
    }

    static func update(
        identifier: String,
        title: String,
        due: Date?,
        store: EKEventStore
    ) throws {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw Failure.notFound
        }
        reminder.title = title
        if let due {
            reminder.dueDateComponents = dueComponents(due)
        } else {
            reminder.dueDateComponents = nil
        }
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw Failure.saveFailed(error.localizedDescription)
        }
    }

    static func markCompleted(identifier: String, store: EKEventStore) throws {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw Failure.notFound
        }
        reminder.isCompleted = true
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw Failure.saveFailed(error.localizedDescription)
        }
    }

    static func remove(identifier: String, store: EKEventStore) throws {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else {
            throw Failure.notFound
        }
        do {
            try store.remove(reminder, commit: true)
        } catch {
            throw Failure.saveFailed(error.localizedDescription)
        }
    }

    static func storedReminder(identifier: String, store: EKEventStore) -> StoredReminder? {
        guard let reminder = store.calendarItem(withIdentifier: identifier) as? EKReminder else { return nil }
        return snapshot(reminder)
    }

    /// 崩溃恢复：EventKit 已保存但本地映射未写入时，先按 Athos 来源标记找回来，避免重复创建。
    static func findByMarker(_ promiseID: UUID, store: EKEventStore) async throws -> StoredReminder? {
        let all = try await fetchAll(store: store)
        return all.first { ReminderWriter.reminderID(fromMarkerURL: $0.url) == promiseID }
    }

    /// 系统提醒完整指纹：标题、截止时间（分钟精度）、备注、来源标记、完成状态、闹钟、
    /// 所属列表、优先级、重复规则与地点（P0-R04）。
    static func fingerprint(of reminder: StoredReminder) -> String {
        ReminderSyncPolicy.fingerprint(
            title: reminder.title,
            due: reminder.due,
            notes: reminder.notes,
            markerURL: reminder.url,
            isCompleted: reminder.isCompleted,
            alarmSummary: reminder.alarmSummary,
            calendarID: reminder.calendarID,
            priority: reminder.priority,
            recurrenceSummary: reminder.recurrenceSummary,
            locationSummary: reminder.locationSummary
        )
    }

    static func snapshot(_ reminder: EKReminder) -> StoredReminder {
        let alarms = (reminder.alarms ?? []).map { alarm -> String in
            let base: String
            if let absolute = alarm.absoluteDate {
                base = "abs:\(Int(absolute.timeIntervalSince1970))"
            } else {
                base = "rel:\(Int(alarm.relativeOffset))"
            }
            if let location = alarm.structuredLocation {
                return base + "@" + locationSignature(location, proximity: alarm.proximity)
            }
            return base
        }.sorted().joined(separator: ",")
        let rules = (reminder.recurrenceRules ?? []).map { rule -> String in
            let days = (rule.daysOfTheWeek ?? []).map { "\($0.dayOfTheWeek.rawValue):\($0.weekNumber)" }.joined(separator: ".")
            return "f\(rule.frequency.rawValue)/i\(rule.interval)/n\(rule.recurrenceEnd?.occurrenceCount ?? 0)/d\(days)"
        }.sorted().joined(separator: ";")
        let location: String = (reminder.alarms ?? []).compactMap { alarm in
            alarm.structuredLocation.map { locationSignature($0, proximity: alarm.proximity) }
        }.sorted().joined(separator: ";")
        return StoredReminder(
            identifier: reminder.calendarItemIdentifier,
            title: reminder.title ?? "",
            due: reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
            notes: reminder.notes,
            isCompleted: reminder.isCompleted,
            url: reminder.url,
            markerID: reminderID(fromMarkerURL: reminder.url),
            alarmSummary: alarms,
            calendarID: reminder.calendar?.calendarIdentifier ?? "",
            priority: reminder.priority,
            recurrenceSummary: rules,
            locationSummary: location
        )
    }

    private static func locationSignature(_ location: EKStructuredLocation, proximity: EKAlarmProximity) -> String {
        let geo = location.geoLocation
        let coords = geo.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" } ?? "-"
        return "\(location.title ?? "")|\(coords)|\(Int(location.radius))|\(proximity.rawValue)"
    }

    /// 读回指定标题的提醒，用于自检「到底有没有真的写进去」
    static func find(title: String, store: EKEventStore) async -> [StoredReminder] {
        let all = (try? await fetchAll(store: store)) ?? []
        return all.filter { $0.title == title }
    }

    /// 返回 nil 表示 EventKit 查询失败，不能当成「系统提醒不存在」（P1-08）。
    private static func fetchAll(store: EKEventStore) async throws -> [StoredReminder] {
        let reminders: [EKReminder]? = await withCheckedContinuation { continuation in
            let predicate = store.predicateForReminders(in: nil)
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: reminders)
            }
        }
        guard let reminders else { throw Failure.queryFailed }
        return reminders.map(snapshot)
    }

    private static func dueComponents(_ date: Date) -> DateComponents {
        Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }
}
