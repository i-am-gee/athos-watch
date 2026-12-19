import Foundation

var failures = 0
var total = 0

func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
    total += 1
    if condition {
        print("  PASS  \(name)")
    } else {
        failures += 1
        print("  FAIL  \(name)  \(detail())")
    }
}

let dayKey = "2026-12-18"
let topicID = "topic-1"
let created = Date(timeIntervalSince1970: 1_800_000_000)

func topic(
    id: String = topicID,
    title: String = "报价方案",
    actions: [TopicActionItem]
) -> TopicDisplayItem {
    TopicDisplayItem(
        id: id,
        order: 0,
        title: title,
        summary: "确认报价结构与交付时间",
        startAt: created,
        endAt: created.addingTimeInterval(600),
        sentences: [],
        actionItems: actions,
        speakers: ["我"]
    )
}

print("待办覆盖层：精确匹配 / 原文重关联 / 墓碑 / 手动新增 / 待重新关联")

// 1. 精确 ID 匹配：应用用户修改并保留关联承诺
do {
    let linked = UUID()
    let a1 = TopicActionItem(id: "a1", text: "把报价发给小李", evidenceSentenceIDs: ["s1"], deadlineText: "周五")
    let a2 = TopicActionItem(id: "a2", text: "给王总回电话", evidenceSentenceIDs: ["s2"])
    let record = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "把报价发给小李", editedText: "把最终报价发给小李",
        deadlineText: "下周一", linkedCommitmentID: linked, editVersion: 2
    )
    let resolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1, a2])], records: [record])
    let items = resolution.itemsByTopic[topicID] ?? []
    check("原待办条数不变", items.count == 2)
    check("精确 ID 应用修改后正文", items.first?.text == "把最终报价发给小李" && items.first?.isEdited == true)
    check("保留用户确认的截止提示与关联承诺",
          items.first?.deadlineText == "下周一" && items.first?.linkedCommitmentID == linked)
    check("精确匹配带本地记录 ID", items.first?.localID == record.id)
    check("未修改待办保持原文且无本地记录", items.last?.text == "给王总回电话"
          && items.last?.isEdited == false && items.last?.localID == nil)
}

// 2. 重新整理后 ID 变化：原文规范化唯一匹配恢复关联
do {
    let newAction = TopicActionItem(id: "a1-regenerated", text: "把 报价 发给小李！", evidenceSentenceIDs: ["s1"])
    let record = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "把报价发给小李", editedText: "把最终报价发给小李"
    )
    let resolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [newAction])], records: [record])
    let items = resolution.itemsByTopic[topicID] ?? []
    check("规范化原文唯一匹配后仍应用修改",
          items.count == 1 && items[0].text == "把最终报价发给小李" && items[0].localID == record.id)
    check("匹配成功后不进入待重新关联", resolution.unlinked.isEmpty && items[0].needsRelink == false)
}

// 3. 原文不唯一：不误配，记录保留为待重新关联
do {
    let a1 = TopicActionItem(id: "x1", text: "发邮件", evidenceSentenceIDs: [])
    let a2 = TopicActionItem(id: "x2", text: "发邮件", evidenceSentenceIDs: [])
    let record = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "old",
        originalText: "发邮件", editedText: "发报价邮件"
    )
    let resolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1, a2])], records: [record])
    let items = resolution.itemsByTopic[topicID] ?? []
    check("原文重复时不覆盖任何生成待办", items.count == 2 && items.allSatisfy { $0.text == "发邮件" && !$0.isEdited })
    check("无法唯一匹配的编辑进入待重新关联",
          resolution.unlinked.count == 1 && resolution.unlinked.first?.needsRelink == true
          && resolution.unlinked.first?.text == "发报价邮件")
}

// 4. 删除墓碑：精确来源与重建后的同话题原文都被隐藏
do {
    let a1 = TopicActionItem(id: "a1", text: "把报价发给小李", evidenceSentenceIDs: [])
    let a2 = TopicActionItem(id: "a2", text: "订会议室", evidenceSentenceIDs: [])
    let tombstone = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "把报价发给小李", isDeleted: true
    )
    let exact = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1, a2])], records: [tombstone])
    check("墓碑隐藏对应原待办", (exact.itemsByTopic[topicID] ?? []).map(\.text) == ["订会议室"])

    let regenerated = TopicActionItem(id: "a1-new", text: "把报价发给小李", evidenceSentenceIDs: [])
    let rebuilt = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [regenerated, a2])], records: [tombstone])
    check("重新整理后同原文仍被墓碑隐藏", (rebuilt.itemsByTopic[topicID] ?? []).map(\.text) == ["订会议室"])
}

// 5. 手动新增待办独立存在，重新整理不会丢失
do {
    let a1 = TopicActionItem(id: "a1", text: "把报价发给小李", evidenceSentenceIDs: [])
    let manual = ActionOverrideRecord(
        origin: .manual, dayKey: dayKey, sourceTopicID: topicID,
        originalText: "买两杯咖啡", editedText: "买三杯咖啡"
    )
    let resolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1])], records: [manual])
    let items = resolution.itemsByTopic[topicID] ?? []
    check("手动新增追加在生成待办之后", items.count == 2 && items[1].isManual && items[0].isManual == false)
    check("手动新增使用编辑后正文", items[1].text == "买三杯咖啡" && items[1].isEdited && items[1].localID == manual.id)

    let orphan = ActionOverrideRecord(
        origin: .manual, dayKey: dayKey, sourceTopicID: "topic-gone", originalText: "整理发票"
    )
    let orphaned = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1])], records: [orphan])
    check("所属话题已不存在的手动待办进入未关联区而非丢失",
          orphaned.unlinked.count == 1 && orphaned.unlinked[0].isManual && orphaned.unlinked[0].needsRelink == false)
}

// 6. 其它日期、已删除的手动待办不参与当天解析
do {
    let otherDay = ActionOverrideRecord(origin: .generated, dayKey: "2026-12-17",
                                         sourceTopicID: topicID, sourceActionID: "a1",
                                         originalText: "把报价发给小李", editedText: "不应生效")
    let deletedManual = ActionOverrideRecord(origin: .manual, dayKey: dayKey, sourceTopicID: topicID,
                                             originalText: "已删手动", isDeleted: true)
    let a1 = TopicActionItem(id: "a1", text: "把报价发给小李", evidenceSentenceIDs: [])
    let resolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [a1])], records: [otherDay, deletedManual])
    let items = resolution.itemsByTopic[topicID] ?? []
    check("不同日期的覆盖记录不串用", items.count == 1 && items[0].text == "把报价发给小李" && resolution.unlinked.isEmpty)
}

// 6b. review P1-07：话题+待办 ID 同时变化、ID 复用、同名墓碑、明确清空截止提示
do {
    let movedAction = TopicActionItem(id: "new-action", text: "把报价发给小李", evidenceSentenceIDs: ["s1"])
    let movedRecord = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: "old-topic", sourceActionID: "old-action",
        originalText: "把报价发给小李", editedText: "把最终报价发给小李"
    )
    let moved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(id: "new-topic", actions: [movedAction])],
                                      records: [movedRecord])
    let movedItems = moved.itemsByTopic["new-topic"] ?? []
    check("话题与待办 ID 同时变化时按原文唯一恢复关联",
          movedItems.count == 1 && movedItems[0].text == "把最终报价发给小李"
          && movedItems[0].localID == movedRecord.id && moved.unlinked.isEmpty,
          "\(movedItems.map(\.text)) unlinked=\(moved.unlinked.count)")

    let reused = TopicActionItem(id: "a1", text: "完全不同的新事项", evidenceSentenceIDs: ["s99"])
    let oldRecord = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "旧事项", editedText: "旧事项改", evidenceSentenceIDs: ["s1"]
    )
    let reusedResolution = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [reused])],
                                                 records: [oldRecord])
    let reusedItems = reusedResolution.itemsByTopic[topicID] ?? []
    check("ID 被不同正文复用时不误应用修改",
          reusedItems.count == 1 && reusedItems[0].text == "完全不同的新事项"
          && reusedItems[0].localID == nil && reusedResolution.unlinked.count == 1)

    let dup1 = TopicActionItem(id: "d1", text: "发邮件", evidenceSentenceIDs: [])
    let dup2 = TopicActionItem(id: "d2", text: "发邮件", evidenceSentenceIDs: [])
    let dupTombstone = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "gone",
        originalText: "发邮件", isDeleted: true
    )
    let dupResolved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [dup1, dup2])],
                                            records: [dupTombstone])
    check("同名多条待办时墓碑不误隐藏多条",
          (dupResolved.itemsByTopic[topicID] ?? []).count == 2)

    let evict = TopicActionItem(id: "a1", text: "另一个事项", evidenceSentenceIDs: ["s2"])
    let staleDelete = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "被删事项", evidenceSentenceIDs: ["s1"], isDeleted: true
    )
    let staleResolved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [evict])],
                                              records: [staleDelete])
    check("ID 被复用且证据不重叠时旧墓碑不误删", (staleResolved.itemsByTopic[topicID] ?? []).count == 1)

    let action = TopicActionItem(id: "a1", text: "把报价发给小李", evidenceSentenceIDs: [], deadlineText: "周五")
    let cleared = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "把报价发给小李", deadlineText: nil, deadlineEdited: true
    )
    let clearedResolved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [action])],
                                                records: [cleared])
    check("用户明确清空截止提示后不回退到模型提示",
          clearedResolved.itemsByTopic[topicID]?.first?.deadlineText == nil)
}

// 6c. 编辑与墓碑冲突（review R2-01）
do {
    let action = TopicActionItem(id: "a1", text: "同一待办", evidenceSentenceIDs: ["s1"])
    let edit = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "同一待办", editedText: "我的修改", evidenceSentenceIDs: ["s1"]
    )
    let tomb = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "同一待办", evidenceSentenceIDs: ["s1"], isDeleted: true
    )
    let resolved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [action])],
                                         records: [edit, tomb])
    let items = resolved.itemsByTopic[topicID] ?? []
    check("编辑与墓碑冲突时不隐藏也不套用旧编辑",
          items.count == 1 && items[0].text == "同一待办" && items[0].localID == nil,
          "\(items)")
    check("冲突的编辑记录进入待重新关联",
          resolved.unlinked.contains(where: { $0.localID == edit.id }))
}

// 6d. 真实 ActionEditStore 写入层：ID 复用不取回旧记录 + 目标不存在返回失败（review R2-01/R2-05）
MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-action-store-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ActionEditStore(storeURL: dir.appendingPathComponent("overrides.json"))
    let oldAction = TopicActionItem(id: "a1", text: "旧正文", evidenceSentenceIDs: ["s1"])
    let old = store.ensureRecord(dayKey: dayKey, topicID: topicID, action: oldAction)
    check("真实存储：首次编辑创建覆盖记录", old != nil)
    let edited = old.map { store.update(localID: $0.id, text: "旧正文改", deadlineText: nil, due: nil) } ?? false
    check("真实存储：修改成功", edited)

    let newAction = TopicActionItem(id: "a1", text: "全新正文", evidenceSentenceIDs: ["s2"])
    let fresh = store.ensureRecord(dayKey: dayKey, topicID: topicID, action: newAction)
    check("真实存储：ID 复用不同正文不复用旧记录",
          fresh != nil && fresh?.id != old?.id && fresh?.effectiveText == "全新正文",
          "\(String(describing: fresh?.id)) / \(String(describing: old?.id))")
    check("真实存储：旧编辑记录保留不变",
          old.map { store.record(localID: $0.id)?.effectiveText == "旧正文改" } ?? false)

    let topics = [topic(actions: [newAction])]
    let resolved = ActionOverlay.resolve(dayKey: dayKey, topics: topics, records: store.records)
    let items = resolved.itemsByTopic[topicID] ?? []
    check("真实存储：解析层按新正文匹配新记录且旧编辑待重新关联",
          items.count == 1 && items[0].text == "全新正文" && items[0].localID == fresh?.id
          && resolved.unlinked.contains(where: { $0.localID == old?.id }),
          "\(items.map(\.text)) unlinked=\(resolved.unlinked.count)")

    check("真实存储：setPending 目标不存在返回 false",
          !store.setPending(localID: UUID(), commandID: nil))
    check("真实存储：setLinked 目标不存在返回 false",
          !store.setLinked(localID: UUID(), commitmentID: UUID()))
    check("真实存储：update 不存在的目标返回 false",
          !store.update(localID: UUID(), text: "x", deadlineText: nil, due: nil))
    let freshID = fresh?.id
    check("真实存储：setLinked 写盘后关联生效",
          freshID.map { store.setLinked(localID: $0, commitmentID: UUID()) } ?? false)
}


// 6e. review R3-04：编辑与墓碑冲突时真实写入层不得恢复旧编辑身份
MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-action-conflict-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("overrides.json")
    let action = TopicActionItem(id: "a1", text: "同一待办", evidenceSentenceIDs: ["s1"])
    let edit = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "同一待办", editedText: "我的修改", evidenceSentenceIDs: ["s1"], editVersion: 2
    )
    let tomb = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "a1",
        originalText: "同一待办", evidenceSentenceIDs: ["s1"], isDeleted: true, editVersion: 2
    )
    try? LinkPayload.pack([edit, tomb])?.write(to: url)
    let store = ActionEditStore(storeURL: url)
    let resolved = ActionOverlay.resolve(dayKey: dayKey, topics: [topic(actions: [action])],
                                         records: store.records)
    let items = resolved.itemsByTopic[topicID] ?? []
    check("真实存储：冲突项解析为原文且无本地记录",
          items.count == 1 && items[0].text == "同一待办" && items[0].localID == nil,
          "\(items.map(\.text)) id=\(String(describing: items.first?.localID))")
    let edited = store.ensureRecord(dayKey: dayKey, topicID: topicID, action: action)
    check("真实存储：冲突项点击编辑被拒绝且不取回旧编辑",
          edited == nil && (store.lastError?.contains("冲突") ?? false),
          "record=\(String(describing: edited?.id)) err=\(String(describing: store.lastError))")
    let fromItem = items.first.flatMap { store.ensureRecord(dayKey: dayKey, topicID: topicID, item: $0) }
    check("真实存储：冲突项按解析结果查找也不恢复旧身份", fromItem == nil)
    check("真实存储：冲突操作未改写原记录且不新建记录",
          store.records.count == 2
          && store.records.contains(where: { $0.id == edit.id && $0.editedText == "我的修改" && !$0.isDeleted })
          && store.records.contains(where: { $0.id == tomb.id && $0.isDeleted }))
    check("真实存储：冲突项本地记录为空时不存在可删除身份",
          items.first?.localID == nil && !store.delete(localID: UUID()))
}

// 6f. review R05：明确清除截止时间后持久化 dueCleared；重新设置日期则清除标记
MainActor.assumeIsolated {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-action-duecleared-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ActionEditStore(storeURL: dir.appendingPathComponent("overrides.json"))
    let action = TopicActionItem(id: "dc1", text: "发报价", evidenceSentenceIDs: ["s1"])
    guard let created = store.ensureRecord(dayKey: dayKey, topicID: topicID, action: action) else {
        check("明确清除截止时间写入 dueCleared", false, "无法创建记录")
        return
    }
    let id = created.id
    guard store.update(localID: id, text: "发报价", deadlineText: "明天", due: nil, dueCleared: true) else {
        check("明确清除截止时间写入 dueCleared", false, "无法更新记录")
        return
    }
    check("明确清除截止时间写入 dueCleared",
          store.record(localID: id)?.dueCleared == true && store.record(localID: id)?.due == nil)
    let due = Date(timeIntervalSince1970: 1_800_000_000)
    _ = store.update(localID: id, text: "发报价", deadlineText: "明天", due: nil, dueCleared: false)
    check("再次只改正文保存仍保留清除标记（R05 复核）",
          store.record(localID: id)?.dueCleared == true && store.record(localID: id)?.due == nil)
    _ = store.update(localID: id, text: "发报价", deadlineText: "明天", due: due, dueCleared: false)
    check("重新选择日期后清除 dueCleared",
          store.record(localID: id)?.dueCleared == nil && store.record(localID: id)?.due == due)
    // 新建手动待办时直接清除日期提示解析出的日期
    if let manualID = store.createManual(
        dayKey: dayKey, sourceTopicID: topicID, text: "手动待办", deadlineText: "周五",
        due: nil, dueCleared: true, evidenceSentenceIDs: []
    ) {
        check("手动新增支持持久化清除标记（R05 复核）",
              store.record(localID: manualID)?.dueCleared == true && store.record(localID: manualID)?.due == nil)
    } else {
        check("手动新增支持持久化清除标记（R05 复核）", false, "createManual 失败")
    }
    if let manualDue = store.createManual(
        dayKey: dayKey, sourceTopicID: topicID, text: "手动带日期", deadlineText: "周五",
        due: due, dueCleared: true, evidenceSentenceIDs: []
    ) {
        check("手动新增选择日期时不写清除标记",
              store.record(localID: manualDue)?.dueCleared == nil && store.record(localID: manualDue)?.due == due)
    } else {
        check("手动新增选择日期时不写清除标记", false, "createManual 失败")
    }
}

// 6g. review R01 复核：隔离演示的默认路径在构造阶段就指向隔离目录，不读取正式 Documents 覆盖层
MainActor.assumeIsolated {
    let docs = URL(fileURLWithPath: "/tmp/athos-formal-documents", isDirectory: true)
    let caches = URL(fileURLWithPath: "/tmp/athos-caches", isDirectory: true)
    let isolated = ActionEditStore.resolvedStoreURL(arguments: ["app", "-isolatedDemo"], documents: docs, caches: caches)
    check("隔离演示默认路径指向隔离目录而非正式 Documents",
          isolated.path == "/tmp/athos-caches/AthosIsolatedDemo/topic-action-overrides-v1.json",
          isolated.path)
    let normal = ActionEditStore.resolvedStoreURL(arguments: ["app"], documents: docs, caches: caches)
    check("普通启动仍使用正式 Documents 覆盖层",
          normal.path == "/tmp/athos-formal-documents/topic-action-overrides-v1.json", normal.path)
    // 隔离目录已有覆盖记录时，构造即只读隔离文件，不触碰正式文件内容
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-action-isolated-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let formal = ActionOverrideRecord(
        origin: .generated, dayKey: dayKey, sourceTopicID: topicID, sourceActionID: "formal",
        originalText: "正式记录", deadlineText: nil
    )
    if let packed = LinkPayload.pack([formal]) {
        try? packed.write(to: tmp.appendingPathComponent("topic-action-overrides-v1.json"))
    }
    let store = ActionEditStore(isolatedRoot: tmp.appendingPathComponent("AthosIsolatedDemo"))
    check("隔离构造不加载正式覆盖层记录", store.records.isEmpty, "records=\(store.records.count)")
}

// 7. 规范化
do {
    check("规范化忽略空白与标点", ActionOverlay.normalize("把 报价发给小李！") == "把报价发给小李")
    check("规范化忽略大小写", ActionOverlay.normalize("Send Quote") == "sendquote")
}

print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(total) 项）")
} else {
    print("失败 \(failures) / \(total) 项")
    exit(1)
}
