import Foundation

/// 提醒事项自动同步的纯规则：把「已有映射 + 快照里的承诺」推导成一次动作。
/// 实际 EventKit 读写在手机端 `ReminderSyncCoordinator`，这里只保证决策可被命令行回归。
enum ReminderSyncPlan: Equatable {
    /// 新建一条系统提醒
    case create
    /// 更新已有提醒（标题/截止时间变化）
    case update
    /// 把已有提醒标记为完成
    case complete
    /// 移除 Athos 创建且未被用户改过的提醒
    case remove
    /// 不动
    case none
}

struct ReminderSyncInput: Equatable {
    var status: CommitmentStatus?
    var promisorIsMe: Bool
    var hasMapping: Bool
    var userDeleted: Bool
    /// 全局首次基线模式：当前快照只建立基线，不补写历史。
    var baseline: Bool
    /// 该条承诺本身就是开启同步/首次快照时的历史条目（基线条目），永久不自动写入。
    var isHistoricalBaseline: Bool = false
    var lastFingerprint: String?
    var newFingerprint: String
}

enum ReminderSyncPolicy {

    /// 系统提醒的 Athos 来源标记（与 EventKit 写入共用同一格式）。
    static func markerURL(for id: UUID) -> URL {
        URL(string: "athos://promise/\(id.uuidString.lowercased())")!
    }

    static func promiseID(fromMarkerURL url: URL?) -> UUID? {
        guard let url, url.scheme == "athos", url.host == "promise" else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }

    /// 系统提醒里只同步动作标题与截止时间，不写原话，减少私人对话外泄。
    /// 截止时间按分钟精度比较：EventKit 保存的 due 也只有到分钟。
    /// 指纹同时覆盖用户可能自行修改的字段：所属列表、优先级、重复规则、地点、闹钟（P0-R04）。
    static func fingerprint(
        title: String,
        due: Date?,
        notes: String? = nil,
        markerURL: URL? = nil,
        isCompleted: Bool = false,
        alarmSummary: String = "",
        calendarID: String = "",
        priority: Int = 0,
        recurrenceSummary: String = "",
        locationSummary: String = ""
    ) -> String {
        let duePart = due.map { String(Int(($0.timeIntervalSince1970 / 60).rounded(.down))) } ?? "none"
        let notesPart: String
        if let notes {
            var hash: UInt64 = 1469598103934665603
            for byte in notes.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1099511628211
            }
            notesPart = "\(notes.utf8.count):\(hash)"
        } else {
            notesPart = "0"
        }
        let rulePart = recurrenceSummary.isEmpty ? "-" : "h\(fnv64(recurrenceSummary))"
        let placePart = locationSummary.isEmpty ? "-" : "h\(fnv64(locationSummary))"
        return "\(title)|\(duePart)|\(notesPart)|\(markerURL?.absoluteString ?? "none")|\(isCompleted ? 1 : 0)|\(alarmSummary)|\(calendarID)|\(priority)|\(rulePart)|\(placePart)"
    }

    private static func fnv64(_ text: String) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return hash
    }

    static func plan(_ input: ReminderSyncInput) -> ReminderSyncPlan {
        guard input.promisorIsMe, let status = input.status else { return .none }
        if input.isHistoricalBaseline { return .none }
        switch status {
        case .active:
            if input.hasMapping {
                return input.lastFingerprint == input.newFingerprint ? .none : .update
            }
            // 第一次收到快照 / 刚开启自动同步：以当前快照为基线，不批量导出历史；
            // 用户已自行删除系统提醒的记录不再自动重建。
            if input.baseline || input.userDeleted { return .none }
            return .create
        case .done:
            return input.hasMapping ? .complete : .none
        case .dropped, .superseded:
            return input.hasMapping ? .remove : .none
        case .needsConfirmation:
            // 旧版本待确认条目永久归档：不自动激活，也不同步到提醒事项。
            return .none
        }
    }
}
