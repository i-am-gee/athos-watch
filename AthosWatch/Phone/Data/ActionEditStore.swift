import Combine
import Foundation

/// 话题待办的本地用户覆盖层（编辑 / 新增 / 删除墓碑 / 关联承诺 / 等待中的创建命令）。
///
/// 存在独立文件 `Documents/topic-action-overrides-v1.json`，不回写 digest：
/// 重新整理模型结果时，由 `ActionOverlay.resolve` 按「精确 ID → 原文唯一匹配」恢复关联，
/// 无法唯一确定时保留为「待重新关联」，不丢用户修改。
@MainActor
final class ActionEditStore: ObservableObject {

    static let shared = ActionEditStore()

    @Published private(set) var records: [ActionOverrideRecord] = []
    /// 文件读取失败时进入只读保护，绝不用空数据覆盖原文件
    @Published private(set) var storeReadOnly = false
    @Published private(set) var lastError: String?
    /// 用户每次修改递增（漫画缓存失效与界面刷新用）
    @Published private(set) var revision = 0

    private var storeURL: URL
    private var calendar: Calendar

    /// 由 `CommandOutbox` 注入（review R2-04）：该来源待办是否仍有未终结的创建命令。
    /// 队列存在时以队列有效状态为准；队列尚未加载（独立测试/初始化早期）退回 `pendingCommandID` 标记。
    var commandBlocker: ((UUID) -> Bool)?

    /// 解析默认覆盖层路径：隔离演示（`-isolatedDemo`）在构造阶段就指向
    /// `Caches/AthosIsolatedDemo`，首次 `load()` 也不会读取正式 Documents 文件（review R01）。
    static func resolvedStoreURL(arguments: [String], documents: URL, caches: URL) -> URL {
        if arguments.contains("-isolatedDemo") {
            return caches
                .appendingPathComponent("AthosIsolatedDemo", isDirectory: true)
                .appendingPathComponent("topic-action-overrides-v1.json")
        }
        return documents.appendingPathComponent("topic-action-overrides-v1.json")
    }

    init(storeURL: URL? = nil, isolatedRoot: URL? = nil) {
        if let storeURL {
            self.storeURL = storeURL
        } else if let isolatedRoot {
            try? FileManager.default.createDirectory(at: isolatedRoot, withIntermediateDirectories: true)
            self.storeURL = isolatedRoot.appendingPathComponent("topic-action-overrides-v1.json")
        } else {
            #if DEBUG
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            let url = Self.resolvedStoreURL(
                arguments: ProcessInfo.processInfo.arguments,
                documents: documents,
                caches: caches
            )
            if url.deletingLastPathComponent().lastPathComponent == "AthosIsolatedDemo" {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            }
            self.storeURL = url
            #else
            self.storeURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("topic-action-overrides-v1.json")
            #endif
        }
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.timeZone = .current
        self.calendar = cal
        load()
    }

    #if DEBUG
    /// 隔离可写演示：只读写隔离目录中的待办覆盖层，不触碰真实文件。
    func activateIsolatedDemo(root: URL) {
        storeURL = root.appendingPathComponent("topic-action-overrides-v1.json")
        records = []
        storeReadOnly = false
        lastError = nil
        revision += 1
        load()
    }
    #endif

    // MARK: 读取

    func dayKey(_ day: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: day)
    }

    func resolution(for day: Date, topics: [TopicDisplayItem]) -> ActionDayResolution {
        ActionOverlay.resolve(dayKey: dayKey(day), topics: topics, records: records)
    }

    func record(localID: UUID) -> ActionOverrideRecord? {
        records.first { $0.id == localID }
    }

    func activeRecord(forSourceAction id: UUID) -> ActionOverrideRecord? {
        records.first { $0.id == id && !$0.isDeleted }
    }

    // MARK: 用户编辑

    @discardableResult
    func createManual(
        dayKey: String,
        sourceTopicID: String?,
        text: String,
        deadlineText: String? = nil,
        due: Date? = nil,
        dueCleared: Bool = false,
        evidenceSentenceIDs: [String] = []
    ) -> UUID? {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = "待办内容不能为空"
            return nil
        }
        let record = ActionOverrideRecord(
            origin: .manual,
            dayKey: dayKey,
            sourceTopicID: sourceTopicID,
            originalText: trimmed,
            due: due,
            deadlineText: clean(deadlineText),
            deadlineEdited: true,
            dueCleared: (due == nil && dueCleared) ? true : nil,
            evidenceSentenceIDs: evidenceSentenceIDs,
            updatedAt: Date()
        )
        guard mutate({ $0.append(record) }) else { return nil }
        return record.id
    }

    /// 为模型整理的待办创建覆盖记录（首次编辑/加入承诺前调用）；已有唯一记录直接返回。
    /// 读取与写入共用 `ActionOverlay.matches` 的完整唯一性判定（review R3-04）：
    /// 活动编辑与墓碑共同参与候选计数；存在歧义（多条记录同时命中）或唯一记录已删除时不恢复旧身份。
    @discardableResult
    func ensureRecord(dayKey: String, topicID: String, action: TopicActionItem) -> ActionOverrideRecord? {
        let candidates = records.filter {
            $0.dayKey == dayKey && $0.origin == .generated
                && ActionOverlay.matches(record: $0, topicID: topicID, action: action)
        }
        if candidates.count > 1 {
            lastError = "这条待办存在冲突的修改或删除记录，暂时无法操作"
            return nil
        }
        if let existing = candidates.first {
            guard !existing.isDeleted else {
                lastError = "这条待办已被删除"
                return nil
            }
            return existing
        }
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return nil
        }
        let record = ActionOverrideRecord(
            origin: .generated,
            dayKey: dayKey,
            sourceTopicID: topicID,
            sourceActionID: action.id,
            originalText: action.text,
            due: nil,
            deadlineText: clean(action.deadlineText),
            deadlineEdited: false,
            evidenceSentenceIDs: action.evidenceSentenceIDs,
            updatedAt: Date()
        )
        guard mutate({ $0.append(record) }) else { return nil }
        return record
    }

    /// 按解析后的待办项查找或创建对应覆盖记录（含重新整理后原文匹配恢复的记录）。
    @discardableResult
    func ensureRecord(dayKey: String, topicID: String, item: ResolvedActionItem) -> ActionOverrideRecord? {
        if let localID = item.localID,
           let existing = records.first(where: { $0.id == localID && $0.dayKey == dayKey && !$0.isDeleted }) {
            return existing
        }
        if item.isManual {
            return nil
        }
        if let sourceID = item.sourceActionID {
            return ensureRecord(
                dayKey: dayKey,
                topicID: topicID,
                action: TopicActionItem(
                    id: sourceID,
                    text: item.text,
                    evidenceSentenceIDs: item.evidenceSentenceIDs,
                    deadlineText: item.deadlineText
                )
            )
        }
        return nil
    }

    @discardableResult
    func update(
        localID: UUID,
        text: String?,
        deadlineText: String?,
        due: Date?,
        dueCleared: Bool = false,
        updatedAt: Date = Date()
    ) -> Bool {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return false
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed?.isEmpty != true else {
            lastError = "待办内容不能为空"
            return false
        }
        guard let target = records.first(where: { $0.id == localID && !$0.isDeleted }) else {
            lastError = "待办记录不存在或已删除"
            return false
        }
        guard !isCommandProtected(target) else {
            lastError = "这条待办已加入承诺并正在同步，暂不能修改"
            return false
        }
        return mutate { list in
            guard let index = list.firstIndex(where: { $0.id == localID && !$0.isDeleted }) else { return }
            if let trimmed {
                let base = list[index].originalText ?? list[index].editedText
                if list[index].originalText == nil { list[index].originalText = base }
                if trimmed == list[index].originalText {
                    list[index].editedText = nil
                } else {
                    list[index].editedText = trimmed
                }
            }
            list[index].deadlineText = clean(deadlineText)
            list[index].deadlineEdited = true
            list[index].due = due
            // review R05：明确清除截止时间才持久化标记；之后设置日期则清除标记；
            // 仅改正文（due 为 nil 且未显式传入清除）时保留原标记，避免再次编辑把清除记录冲掉。
            if due != nil {
                list[index].dueCleared = nil
            } else if dueCleared {
                list[index].dueCleared = true
            }
            list[index].editVersion += 1
            list[index].updatedAt = updatedAt
        }
    }

    /// 删除：保留墓碑，避免重新整理后同一来源再次出现。等待确认中的待办不允许删除。
    @discardableResult
    func delete(localID: UUID) -> Bool {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return false
        }
        guard let record = records.first(where: { $0.id == localID }) else {
            lastError = "待办记录不存在"
            return false
        }
        guard !record.isDeleted else { return false }
        // 以持久命令队列的有效状态统一决定删除权限（review R2-04）
        guard !isCommandProtected(record) else {
            lastError = "这条待办已加入承诺或正在同步，暂不能删除；可稍后再试或先取消加入"
            return false
        }
        return mutate { list in
            guard let index = list.firstIndex(where: { $0.id == localID }) else { return }
            list[index].isDeleted = true
            list[index].updatedAt = Date()
            list[index].editVersion += 1
            // 墓碑保留原文用于再次匹配隐藏；清掉编辑覆盖避免展示层误用
            if list[index].originalText == nil {
                list[index].originalText = list[index].editedText
            }
            list[index].editedText = nil
        }
    }

    /// 记录正在等待手表确认的命令；失败/重试时可清空。
    /// 目标不存在返回 false（review R2-05）；已处于目标状态幂等返回 true。
    @discardableResult
    func setPending(localID: UUID, commandID: UUID?) -> Bool {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return false
        }
        guard let index = records.firstIndex(where: { $0.id == localID && !$0.isDeleted }) else {
            lastError = "待办记录不存在或已删除"
            return false
        }
        guard records[index].pendingCommandID != commandID else { return true }
        return mutate { list in
            guard let i = list.firstIndex(where: { $0.id == localID }) else { return }
            list[i].pendingCommandID = commandID
            list[i].updatedAt = Date()
        }
    }

    /// 手表确认已创建（或关联到已有承诺）：锁定关联关系，后续展示「查看承诺」。
    @discardableResult
    func setLinked(localID: UUID, commitmentID: UUID) -> Bool {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未保存"
            return false
        }
        guard let index = records.firstIndex(where: { $0.id == localID && !$0.isDeleted }) else {
            lastError = "待办记录不存在或已删除，无法写入承诺关联"
            return false
        }
        if records[index].linkedCommitmentID == commitmentID && records[index].pendingCommandID == nil {
            return true
        }
        return mutate { list in
            guard let i = list.firstIndex(where: { $0.id == localID }) else { return }
            list[i].linkedCommitmentID = commitmentID
            list[i].pendingCommandID = nil
            list[i].updatedAt = Date()
        }
    }

    /// 命令保护：队列存在时看队列有效状态，否则退回本地等待标记（review R2-04）。
    private func isCommandProtected(_ record: ActionOverrideRecord) -> Bool {
        if let commandBlocker { return commandBlocker(record.id) }
        return record.pendingCommandID != nil
    }

    private func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: 持久化

    private func mutate(_ change: (inout [ActionOverrideRecord]) -> Void) -> Bool {
        var next = records
        let before = next
        change(&next)
        guard next != before else { return true }
        records = next
        guard save() else {
            records = before
            return false
        }
        revision += 1
        if !storeReadOnly { lastError = nil }
        return true
    }

    private func save() -> Bool {
        guard !storeReadOnly else {
            lastError = "待办记录当前只读（读取失败保护），未写入"
            return false
        }
        guard let data = LinkPayload.pack(records) else {
            lastError = "待办编辑编码失败"
            return false
        }
        do {
            try data.write(to: storeURL, options: .atomic)
            return true
        } catch {
            lastError = "待办编辑保存失败：\(error.localizedDescription)"
            return false
        }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return }
        guard let data = try? Data(contentsOf: storeURL) else {
            storeReadOnly = true
            lastError = "待办编辑记录读取失败，已暂停写入以免覆盖历史"
            return
        }
        guard let decoded = LinkPayload.unpack(data, as: [ActionOverrideRecord].self) else {
            storeReadOnly = true
            lastError = "待办编辑记录损坏，已暂停写入以免覆盖历史"
            return
        }
        records = decoded
    }
}
