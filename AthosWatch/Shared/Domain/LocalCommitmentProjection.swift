import Foundation

/// 本机已加入、但尚未被手表权威承诺列表接替的承诺展示投影（纯逻辑）。
///
/// 数据来源是 `CommandOutbox` 中持久化的创建命令，不新建第二份本地承诺账本。
/// 用户点击「加入承诺」并完成本地落盘后即可看到记录；手表连接且条件满足时由
/// 既有命令队列自动同步，正式承诺到达后由权威承诺无缝接替。
public enum LocalCommitmentRawState: String, Equatable {
    case waiting
    case pending
    case needsRetry
    case needsLink
    case failed
}

public struct LocalCommitmentSnapshot: Equatable {
    public let commandID: UUID
    public let sourceActionID: UUID?
    public let proposedCommitmentID: UUID
    public let resolvedCommitmentID: UUID?
    public let action: String
    public let due: Date?
    public let createdAt: Date
    public let sourceDay: Date
    public let state: LocalCommitmentRawState
    public let targetLedgerBound: Bool

    public init(
        commandID: UUID,
        sourceActionID: UUID?,
        proposedCommitmentID: UUID,
        resolvedCommitmentID: UUID? = nil,
        action: String,
        due: Date? = nil,
        createdAt: Date,
        sourceDay: Date,
        state: LocalCommitmentRawState,
        targetLedgerBound: Bool
    ) {
        self.commandID = commandID
        self.sourceActionID = sourceActionID
        self.proposedCommitmentID = proposedCommitmentID
        self.resolvedCommitmentID = resolvedCommitmentID
        self.action = action
        self.due = due
        self.createdAt = createdAt
        self.sourceDay = sourceDay
        self.state = state
        self.targetLedgerBound = targetLedgerBound
    }
}

public enum LocalCommitmentSyncState: Equatable {
    case queued
    case syncing
    case needsBinding
    case retrying
    case needsLocalLink
    case failed

    /// 面向用户的非阻塞状态文案。正常路径不再出现「等待连接手表」「等待手表确认」。
    public var label: String {
        switch self {
        case .queued: return "已加入 · 待同步"
        case .syncing: return "已加入 · 同步中"
        case .needsBinding: return "已加入 · 仅本机"
        case .retrying: return "已加入 · 同步暂未完成"
        case .needsLocalLink: return "已同步 · 本机记录待修复"
        case .failed: return "同步未完成，需要处理"
        }
    }
}

public struct LocalCommitmentProjection: Identifiable, Equatable {
    public let id: UUID
    public let commandID: UUID
    public let sourceActionID: UUID?
    public let proposedCommitmentID: UUID
    public let resolvedCommitmentID: UUID?
    public let action: String
    public let due: Date?
    public let createdAt: Date
    public let sourceDay: Date
    public let syncState: LocalCommitmentSyncState

    public var statusText: String { syncState.label }
    public var isSyncedToWatch: Bool {
        switch syncState {
        case .syncing, .needsLocalLink: return true
        default: return false
        }
    }
    public var needsManualSyncAction: Bool {
        switch syncState {
        case .queued, .needsBinding, .retrying, .failed: return true
        case .syncing, .needsLocalLink: return false
        }
    }
}

/// 已同步成功但本机待办关联待补写的记录（`.needsLink`）。
/// 正式账本已接替展示时不能藏起来：问题中心会按它显示告警，弹层必须提供修复入口（review R13）。
public struct LocalCommitmentRepairItem: Identifiable, Equatable {
    public let commandID: UUID
    public let sourceActionID: UUID?
    public let action: String
    public let due: Date?
    public let sourceDay: Date
    public let createdAt: Date
    public var id: UUID { commandID }

    public init(
        commandID: UUID,
        sourceActionID: UUID?,
        action: String,
        due: Date?,
        sourceDay: Date,
        createdAt: Date
    ) {
        self.commandID = commandID
        self.sourceActionID = sourceActionID
        self.action = action
        self.due = due
        self.sourceDay = sourceDay
        self.createdAt = createdAt
    }
}

/// 本机加入记录的完整展示口径（review R13 复核）：
/// 顶栏徽标、问题中心告警与修复弹层都必须从这一处取数，避免三处统计口径不一致。
public struct LocalCommitmentDisplay: Equatable {
    public let active: [LocalCommitmentProjection]
    public let attention: [LocalCommitmentProjection]
    /// 被正式承诺列表去重隐藏、但仍需修复本机关联的 `.needsLink` 记录。
    public let repairs: [LocalCommitmentRepairItem]

    /// 弹层实际展示的记录总条数（顶栏图标徽标数）。
    public var totalCount: Int { active.count + attention.count + repairs.count }

    /// 弹层中可修复/待修复的本机关联记录数（问题中心告警数）。
    public var linkRepairCount: Int {
        active.filter { $0.syncState == .needsLocalLink }.count + repairs.count
    }
}

public enum LocalCommitmentProjectionBuilder {

    public struct Result: Equatable {
        public let active: [LocalCommitmentProjection]
        /// 同步失效等需要用户处理的记录（仍保留冻结内容与来源，不静默消失）。
        public let attention: [LocalCommitmentProjection]
    }

    /// 统一生成弹层/顶栏/问题中心共用的展示结果：正式承诺列表去重后，
    /// 把被隐藏的 `.needsLink` 补进 `repairs`，保证告警条数与弹层可修复条数一致。
    public static func display(
        records: [LocalCommitmentSnapshot],
        officialCommitmentIDs: Set<UUID>
    ) -> LocalCommitmentDisplay {
        let result = make(records: records, officialCommitmentIDs: officialCommitmentIDs)
        let visible = Set((result.active + result.attention).map(\.commandID))
        let repairs = pendingLinkRepairs(records: records, visibleCommandIDs: visible)
        return LocalCommitmentDisplay(active: result.active, attention: result.attention, repairs: repairs)
    }

    /// 投影已隐藏、但问题中心仍计入告警的 `.needsLink` 待修复记录。
    /// 正式承诺列表仍按权威 ID 去重；这里只把被去重掉的待修复命令补回弹层，
    /// 让「问题中心告警」与「修复弹层内容」保持一致，并提供重试入口（review R13）。
    public static func pendingLinkRepairs(
        records: [LocalCommitmentSnapshot],
        visibleCommandIDs: Set<UUID>
    ) -> [LocalCommitmentRepairItem] {
        var seen = Set<UUID>()
        var items: [LocalCommitmentRepairItem] = []
        for record in records {
            guard record.state == .needsLink,
                  !visibleCommandIDs.contains(record.commandID),
                  seen.insert(record.commandID).inserted else { continue }
            let action = record.action.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { continue }
            items.append(LocalCommitmentRepairItem(
                commandID: record.commandID,
                sourceActionID: record.sourceActionID,
                action: action,
                due: record.due,
                sourceDay: record.sourceDay,
                createdAt: record.createdAt
            ))
        }
        return items.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.commandID.uuidString < rhs.commandID.uuidString
        }
    }

    /// 合并命令队列与权威承诺列表：
    /// - 已由权威列表落账（或已关联到权威承诺）的记录不重复展示；
    /// - 失败记录归入需要处理的区域，不冒充已生效承诺；
    /// - 活动记录按创建时间倒序，保持稳定展示身份。
    public static func make(
        records: [LocalCommitmentSnapshot],
        officialCommitmentIDs: Set<UUID>
    ) -> Result {
        var active: [LocalCommitmentProjection] = []
        var attention: [LocalCommitmentProjection] = []
        var seenCommands = Set<UUID>()
        for record in records {
            guard seenCommands.insert(record.commandID).inserted else { continue }
            let action = record.action.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !action.isEmpty else { continue }
            if let resolved = record.resolvedCommitmentID, officialCommitmentIDs.contains(resolved) {
                continue
            }
            let state = syncState(for: record)
            let item = LocalCommitmentProjection(
                id: record.sourceActionID ?? record.commandID,
                commandID: record.commandID,
                sourceActionID: record.sourceActionID,
                proposedCommitmentID: record.proposedCommitmentID,
                resolvedCommitmentID: record.resolvedCommitmentID,
                action: action,
                due: record.due,
                createdAt: record.createdAt,
                sourceDay: record.sourceDay,
                syncState: state
            )
            if state == .failed {
                attention.append(item)
            } else if record.state != .needsLink || !officialCommitmentIDs.contains(record.resolvedCommitmentID ?? record.proposedCommitmentID) {
                active.append(item)
            }
        }
        // 同一来源待办只保留一条展示（防御历史/异常残留的多条命令导致重复行与重复 ID）：
        // 有效记录优先于失败记录，同组内取最新创建的一条。
        func dedupe(_ items: [LocalCommitmentProjection]) -> [LocalCommitmentProjection] {
            var best: [UUID: LocalCommitmentProjection] = [:]
            for item in items {
                if let existing = best[item.id] {
                    if item.createdAt > existing.createdAt { best[item.id] = item }
                } else {
                    best[item.id] = item
                }
            }
            return Array(best.values)
        }
        let activeIDs = Set(active.map(\.id))
        let dedupedActive = dedupe(active)
        // 已有有效记录的来源，不再同时出现在需要处理区
        let dedupedAttention = dedupe(attention.filter { !activeIDs.contains($0.id) })
        active = dedupedActive.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.commandID.uuidString < rhs.commandID.uuidString
        }
        attention = dedupedAttention.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.commandID.uuidString < rhs.commandID.uuidString
        }
        return Result(active: active, attention: attention)
    }

    public static func syncState(for record: LocalCommitmentSnapshot) -> LocalCommitmentSyncState {
        switch record.state {
        case .waiting:
            return record.targetLedgerBound ? .queued : .needsBinding
        case .pending:
            return .syncing
        case .needsRetry:
            return .retrying
        case .needsLink:
            return .needsLocalLink
        case .failed:
            return .failed
        }
    }
}
