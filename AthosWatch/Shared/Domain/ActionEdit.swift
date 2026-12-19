import Foundation

/// 话题待办是模型整理出的派生数据，重新整理时 ID/文本都可能变化。
/// 用户对待办的修改、新增、删除与关联承诺放进独立覆盖层，不写回 digest。
///
/// 本文件只有纯值类型与匹配规则，手机端 `ActionEditStore` 负责读写文件。

public enum ActionOrigin: String, Codable {
    /// 由模型整理出的待办（用户修改/删除/加入承诺记录覆盖其上）
    case generated
    /// 用户在某话题下手动新增的待办
    case manual
}

public struct ActionOverrideRecord: Codable, Equatable, Identifiable {
    /// 用户侧稳定身份（本地 UUID）
    public var id: UUID
    public var origin: ActionOrigin
    /// `yyyy-MM-dd`
    public var dayKey: String
    public var sourceTopicID: String?
    public var sourceActionID: String?
    /// 首次编辑/关联时模型给出的原文
    public var originalText: String?
    /// 用户修改后的正文（nil 表示未修改）
    public var editedText: String?
    /// 用户明确确认的截止日期
    public var due: Date?
    /// 模型给出的自然语言日期提示（或用户输入）
    public var deadlineText: String?
    /// 用户是否明确编辑过截止提示（区分「从未修改」与「清空」；nil/false 视为未编辑）
    public var deadlineEdited: Bool?
    /// 用户是否明确清除了已设置的截止时间（review R05：清除后加入承诺不得再从日期提示回填）
    public var dueCleared: Bool?
    public var evidenceSentenceIDs: [String]
    /// 删除墓碑：保留记录，避免重新整理后同一来源又冒出来
    public var isDeleted: Bool
    /// 已关联的承诺（一键加入并确认后写入，或用户选择关联已有承诺）
    public var linkedCommitmentID: UUID?
    /// 正在等待手表确认的命令
    public var pendingCommandID: UUID?
    public var editVersion: Int
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        origin: ActionOrigin,
        dayKey: String,
        sourceTopicID: String? = nil,
        sourceActionID: String? = nil,
        originalText: String? = nil,
        editedText: String? = nil,
        due: Date? = nil,
        deadlineText: String? = nil,
        deadlineEdited: Bool? = nil,
        dueCleared: Bool? = nil,
        evidenceSentenceIDs: [String] = [],
        isDeleted: Bool = false,
        linkedCommitmentID: UUID? = nil,
        pendingCommandID: UUID? = nil,
        editVersion: Int = 1,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.origin = origin
        self.dayKey = dayKey
        self.sourceTopicID = sourceTopicID
        self.sourceActionID = sourceActionID
        self.originalText = originalText
        self.editedText = editedText
        self.due = due
        self.deadlineText = deadlineText
        self.deadlineEdited = deadlineEdited
        self.dueCleared = dueCleared
        self.evidenceSentenceIDs = evidenceSentenceIDs
        self.isDeleted = isDeleted
        self.linkedCommitmentID = linkedCommitmentID
        self.pendingCommandID = pendingCommandID
        self.editVersion = editVersion
        self.updatedAt = updatedAt
    }

    /// 当前展示/加入承诺使用的正文
    public var effectiveText: String {
        (editedText ?? originalText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 解析后的待办条目（模型待办 + 用户覆盖 / 手动新增 / 待重新关联）。
public struct ResolvedActionItem: Equatable, Identifiable {
    public let id: String
    public let localID: UUID?
    public let topicID: String
    public let text: String
    public let originalText: String?
    public let deadlineText: String?
    public let isEdited: Bool
    public let isManual: Bool
    public let linkedCommitmentID: UUID?
    public let pendingCommandID: UUID?
    /// 用户改过但重新整理后无法唯一匹配回任何新待办：仍展示，但不自动覆盖新待办
    public let needsRelink: Bool
    public let evidenceSentenceIDs: [String]
    public let sourceActionID: String?
}

public struct ActionDayResolution: Equatable {
    public let itemsByTopic: [String: [ResolvedActionItem]]
    public let unlinked: [ResolvedActionItem]

    public init(itemsByTopic: [String: [ResolvedActionItem]], unlinked: [ResolvedActionItem]) {
        self.itemsByTopic = itemsByTopic
        self.unlinked = unlinked
    }
}

public enum ActionOverlay {

    public static func normalize(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
    }

    private struct ActionKey: Hashable {
        let topicID: String
        let actionID: String
    }

    private struct ActionEntry {
        let topicID: String
        let topicIndex: Int
        let actionIndex: Int
        let action: TopicActionItem
        var key: ActionKey { ActionKey(topicID: topicID, actionID: action.id) }
    }

    /// 合并优先级（确定性，review P1-07）：
    /// 1. 同一话题内原待办 ID 精确匹配，且原文一致或证据句重叠（防止 ID 复用到别的事项）；
    /// 2. 否则在「原文规范化后相同」且全天内唯一匹配 → 恢复关联（话题/待办 ID 同时变化也可恢复）；
    /// 3. 删除墓碑使用与编辑相同的唯一性判断，绝不同名误伤多条；
    /// 4. 无法唯一匹配的编辑记录保留为「待重新关联」，不丢失也不乱配；
    /// 5. 手动新增的待办独立存在，重新整理不会删除。
    /// 解析层与写入层共用的身份匹配规则（review R2-01）：精确来源 ID + 原文一致或证据句重叠。
    /// ID 复用为完全不同的正文且证据不重叠时返回 false，旧编辑记录不得套用到新待办。
    public static func matches(
        record: ActionOverrideRecord,
        topicID: String,
        action: TopicActionItem
    ) -> Bool {
        guard record.sourceTopicID == topicID, record.sourceActionID == action.id else { return false }
        if let original = record.originalText, !normalize(original).isEmpty {
            if normalize(original) == normalize(action.text) { return true }
            guard !record.evidenceSentenceIDs.isEmpty, !action.evidenceSentenceIDs.isEmpty else {
                return false
            }
            return !Set(record.evidenceSentenceIDs).isDisjoint(with: Set(action.evidenceSentenceIDs))
        }
        return true
    }

    public static func resolve(
        dayKey: String,
        topics: [TopicDisplayItem],
        records: [ActionOverrideRecord]
    ) -> ActionDayResolution {
        let dayRecords = records.filter { $0.dayKey == dayKey }
        let active = dayRecords.filter { !$0.isDeleted }
        let tombstones = dayRecords.filter(\.isDeleted)

        var entries: [ActionEntry] = []
        var entryByKey: [ActionKey: ActionEntry] = [:]
        var entriesByNorm: [String: [ActionEntry]] = [:]
        for (topicIndex, topic) in topics.enumerated() {
            for (actionIndex, action) in topic.actionItems.enumerated() {
                let entry = ActionEntry(topicID: topic.id, topicIndex: topicIndex,
                                        actionIndex: actionIndex, action: action)
                entries.append(entry)
                entryByKey[entry.key] = entry
                let norm = normalize(action.text)
                if !norm.isEmpty { entriesByNorm[norm, default: []].append(entry) }
            }
        }

        func matchesExact(_ record: ActionOverrideRecord, _ entry: ActionEntry) -> Bool {
            matches(record: record, topicID: entry.topicID, action: entry.action)
        }

        // 统一匹配（review R2-01）：有效编辑与删除墓碑共同参与唯一性判断；
        // 同一条待办命中多条记录（编辑 + 墓碑）或多个待办争用同一原文时视为歧义，
        // 不应用任何一条——编辑记录保留为「待重新关联」，墓碑不误隐藏。
        let generated = (active + tombstones).filter { $0.origin == .generated }
        var recordForEntry: [ActionKey: ActionOverrideRecord] = [:]
        var assignedRecordIDs = Set<UUID>()
        var blockedKeys = Set<ActionKey>()

        // 1. 精确来源 ID（限定原话题，且原文一致或有证据重叠）
        var exactCandidates: [ActionKey: [ActionOverrideRecord]] = [:]
        for record in generated {
            guard let topicID = record.sourceTopicID, let actionID = record.sourceActionID else { continue }
            let key = ActionKey(topicID: topicID, actionID: actionID)
            guard let entry = entryByKey[key], matchesExact(record, entry) else { continue }
            exactCandidates[key, default: []].append(record)
        }
        for (key, candidates) in exactCandidates {
            if candidates.count == 1 {
                let record = candidates[0]
                recordForEntry[key] = record
                assignedRecordIDs.insert(record.id)
            } else {
                blockedKeys.insert(key)
            }
        }

        // 2. 原文在当天待办中唯一 + 未匹配记录中唯一 → 恢复关联（允许话题/待办 ID 同时变化）
        let remainingRecords = generated.filter { !assignedRecordIDs.contains($0.id) }
        var recordsByNorm: [String: [ActionOverrideRecord]] = [:]
        for record in remainingRecords {
            let norm = normalize(record.originalText ?? "")
            guard !norm.isEmpty else { continue }
            recordsByNorm[norm, default: []].append(record)
        }
        for (norm, candidates) in recordsByNorm {
            guard candidates.count == 1, let record = candidates.first,
                  let entries = entriesByNorm[norm], entries.count == 1 else { continue }
            let key = entries[0].key
            guard recordForEntry[key] == nil, !blockedKeys.contains(key) else { continue }
            recordForEntry[key] = record
            assignedRecordIDs.insert(record.id)
        }

        let editMap = recordForEntry.filter { !$0.value.isDeleted }
        let hiddenKeys = Set(recordForEntry.filter { $0.value.isDeleted }.keys)
        let editedRecordIDs = Set(editMap.values.map(\.id))

        var itemsByTopic: [String: [ResolvedActionItem]] = [:]
        for topic in topics {
            var items: [ResolvedActionItem] = []
            for (actionIndex, action) in topic.actionItems.enumerated() {
                let key = ActionKey(topicID: topic.id, actionID: action.id)
                if hiddenKeys.contains(key) { continue }
                let record = editMap[key]
                let deadline: String?
                if let record {
                    deadline = record.deadlineEdited == true
                        ? record.deadlineText
                        : (record.deadlineText ?? action.deadlineText)
                } else {
                    deadline = action.deadlineText
                }
                let text = record?.effectiveText.isEmpty == false ? (record?.effectiveText ?? action.text) : action.text
                items.append(ResolvedActionItem(
                    id: record?.id.uuidString ?? "\(topic.id)#\(action.id)",
                    localID: record?.id,
                    topicID: topic.id,
                    text: text,
                    originalText: record?.originalText ?? action.text,
                    deadlineText: deadline,
                    isEdited: record?.editedText != nil,
                    isManual: false,
                    linkedCommitmentID: record?.linkedCommitmentID,
                    pendingCommandID: record?.pendingCommandID,
                    needsRelink: false,
                    evidenceSentenceIDs: action.evidenceSentenceIDs,
                    sourceActionID: action.id
                ))
                _ = actionIndex
            }

            // 5. 本话题下手动新增的待办
            for record in active
            where record.origin == .manual && record.sourceTopicID == topic.id {
                let text = record.effectiveText
                guard !text.isEmpty else { continue }
                items.append(ResolvedActionItem(
                    id: record.id.uuidString,
                    localID: record.id,
                    topicID: topic.id,
                    text: text,
                    originalText: record.originalText,
                    deadlineText: record.deadlineText,
                    isEdited: record.editedText != nil,
                    isManual: true,
                    linkedCommitmentID: record.linkedCommitmentID,
                    pendingCommandID: record.pendingCommandID,
                    needsRelink: false,
                    evidenceSentenceIDs: record.evidenceSentenceIDs,
                    sourceActionID: record.sourceActionID
                ))
            }
            itemsByTopic[topic.id] = items
        }

        // 未匹配的编辑记录（待重新关联）+ 找不到所属话题的手动待办
        let topicIDs = Set(topics.map(\.id))
        let unlinked = active
            .filter { record in
                if record.origin == .manual {
                    return record.sourceTopicID == nil || !topicIDs.contains(record.sourceTopicID ?? "")
                }
                return !editedRecordIDs.contains(record.id)
            }
            .map { record in
                ResolvedActionItem(
                    id: record.id.uuidString,
                    localID: record.id,
                    topicID: record.sourceTopicID ?? "",
                    text: record.effectiveText,
                    originalText: record.originalText,
                    deadlineText: record.deadlineText,
                    isEdited: record.editedText != nil,
                    isManual: record.origin == .manual,
                    linkedCommitmentID: record.linkedCommitmentID,
                    pendingCommandID: record.pendingCommandID,
                    needsRelink: record.origin == .generated,
                    evidenceSentenceIDs: record.evidenceSentenceIDs,
                    sourceActionID: record.sourceActionID
                )
            }
            .filter { !$0.text.isEmpty }

        return ActionDayResolution(itemsByTopic: itemsByTopic, unlinked: unlinked)
    }
}
