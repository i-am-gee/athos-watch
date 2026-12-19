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

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
calendar.locale = Locale(identifier: "zh_CN")

let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18))!
let dayKey = "2026-12-18"

func at(_ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: hour, minute: minute))!
}

func sentence(_ id: String, _ text: String, hour: Int, seg: String, offset: Double, duration: Double) -> TranscriptSentence {
    TranscriptSentence(
        id: id, audioSegmentID: seg, audioOffset: offset, audioDuration: duration,
        text: text, wallTime: at(hour), isTimeEstimated: false, speaker: .me
    )
}

let s0 = sentence("seg-a#r1#0", "早上我们把报价方案过了一遍", hour: 9, seg: "seg-a", offset: 2, duration: 3)
let s1 = sentence("seg-a#r1#1", "下午把方案初稿写出来", hour: 14, seg: "seg-a", offset: 10, duration: 3)
let s2 = sentence("seg-b#r1#0", "晚上提醒小李确认预算", hour: 20, seg: "seg-b", offset: 0, duration: 4)

func topic(_ id: String, title: String, summary: String, sentences: [TranscriptSentence], startHour: Int) -> TopicDisplayItem {
    TopicDisplayItem(
        id: id, order: 0, title: title, summary: summary,
        startAt: at(startHour), endAt: at(startHour).addingTimeInterval(900),
        sentences: sentences, actionItems: [], speakers: ["我"]
    )
}

func action(_ text: String, manual: Bool = false) -> ResolvedActionItem {
    ResolvedActionItem(
        id: "action-\(text)", localID: UUID(), topicID: "topic-1", text: text, originalText: text,
        deadlineText: nil, isEdited: false, isManual: manual, linkedCommitmentID: nil,
        pendingCommandID: nil, needsRelink: false, evidenceSentenceIDs: [], sourceActionID: nil
    )
}

let t1 = topic("topic-1", title: "报价方案讨论", summary: "确认报价结构与交付时间", sentences: [s0], startHour: 9)
let t2 = topic("topic-2", title: "初稿进度", summary: "下午完成初稿", sentences: [s1], startHour: 14)
let t3 = topic("topic-3", title: "预算确认", summary: "提醒小李核对预算", sentences: [s2], startHour: 20)

let realTexts = Set([s0.text, s1.text, s2.text])
let allSentenceIDs = Set([s0.id, s1.id, s2.id])

print("每日漫画：确定性分镜 / 真实来源 / 待整理 / 指纹失效 / 缓存预算")

// 1. 单话题四格以内
do {
    let input = DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: [t1], sentences: [s0, s1], actions: [], isPartialContent: false
    )
    guard let comic = DailyComicPlanner.plan(input) else {
        check("单话题应生成漫画", false)
        exit(1)
    }
    check("单话题标题来自话题标题", comic.title == t1.title)
    check("分镜不超过四格", (1...4).contains(comic.panels.count), "\(comic.panels.count)")
    check("第一格是开场", comic.panels.first?.kind == .opening)
    check("非待整理状态", comic.isPendingOrganization == false && comic.notes.isEmpty)
    check("所有句子引用都来自当天真实句子",
          comic.panels.flatMap(\.sentenceIDs).allSatisfy { allSentenceIDs.contains($0) })
    check("引用原话的格子只使用真实原话",
          comic.panels.compactMap(\.quote).allSatisfy { realTexts.contains($0) })
    check("所有格子归属该话题", comic.panels.allSatisfy { $0.topicID == t1.id })
    check("同一输入重复规划结果一致", DailyComicPlanner.plan(input) == comic)
    check("指纹非空且为十六进制", !comic.inputFingerprint.isEmpty
          && comic.inputFingerprint.allSatisfy { "0123456789abcdef".contains($0) })
}

// 2. 无 digest：仅真实原话简版，标注待整理
do {
    let input = DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: nil, sentences: [s0, s1, s2], actions: [], isPartialContent: false
    )
    guard let comic = DailyComicPlanner.plan(input) else {
        check("无话题但有原话应生成简版", false)
        exit(1)
    }
    check("无话题时标注待整理", comic.isPendingOrganization == true)
    check("待整理提示出现在 notes", comic.notes.contains("待整理 · 先看今天的真实原话"))
    check("简版仅由原话格组成", comic.panels.allSatisfy { $0.kind == .quote })
    check("简版引用真实句子且不编造原话",
          comic.panels.allSatisfy { $0.quote != nil && realTexts.contains($0.quote!) }
          && comic.panels.flatMap(\.sentenceIDs).allSatisfy { allSentenceIDs.contains($0) })
    check("简版最多四格", comic.panels.count <= 4)

    let empty = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                                topics: nil, sentences: [], actions: [], isPartialContent: false)
    check("无话题且无原话返回 nil（不虚构内容）", DailyComicPlanner.plan(empty) == nil)
}

// 3. 部分转写与缺口提示
do {
    let input = DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: [t1], sentences: [s0], actions: [], isPartialContent: true,
        completenessNotes: ["有一段录音还在等待转写"]
    )
    let comic = DailyComicPlanner.plan(input)
    check("部分转写标注 isPartialContent", comic?.isPartialContent == true)
    check("部分转写说明写入 notes", comic?.notes.contains("基于部分转写内容") == true)
    check("完整性提示保留在 notes", comic?.notes.contains("有一段录音还在等待转写") == true)
}

// 4. 多话题：最多四格，覆盖首尾话题
do {
    let topics = [t1, t2, t3]
    let withActions = DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: topics, sentences: [s0, s1, s2],
        actions: [action("把预算表发给小王", manual: true)], isPartialContent: false
    )
    let comic = DailyComicPlanner.plan(withActions)
    check("多话题最多四格且至少两格", comic.map { (2...4).contains($0.panels.count) } == true)
    check("多话题首格为开场", comic?.panels.first?.kind == .opening)
    check("有待办时最后一格为接下来", comic?.panels.last?.kind == .nextSteps)
    check("手动待办进入清单并标注我的记录",
          comic?.panels.last?.actions == ["把预算表发给小王"] && comic?.panels.last?.isUserNote == true)
    check("多话题原话均来自真实句子",
          (comic?.panels.compactMap(\.quote) ?? []).allSatisfy { realTexts.contains($0) })

    let six = (0..<6).map { index in
        topic("t\(index)", title: "话题 \(index)", summary: "摘要 \(index)",
              sentences: [sentence("s\(index)", "第 \(index) 句原话", hour: 8 + index * 2, seg: "seg", offset: Double(index), duration: 1)],
              startHour: 8 + index * 2)
    }
    let sixComic = DailyComicPlanner.plan(DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: six, sentences: six.flatMap(\.sentences), actions: [], isPartialContent: false
    ))
    check("六话题仍压到四格", sixComic?.panels.count == 4, "\(sixComic?.panels.count ?? -1)")
    let chosenTopics = sixComic?.panels.compactMap(\.topicID) ?? []
    check("分散采样保留首尾话题", chosenTopics.first == "t0" && chosenTopics.last == "t5", "\(chosenTopics)")
}

// 5. 指纹随输入变化（缓存失效）
do {
    let base = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                               topics: [t1], sentences: [s0], actions: [], isPartialContent: false)
    let baseComic = DailyComicPlanner.plan(base)!
    let editedSentence = sentence("seg-a#r1#0", "早上我们把报价方案过了一遍，还加了交付时间", hour: 9,
                                  seg: "seg-a", offset: 2, duration: 3)
    let textChanged = DailyComicPlanner.plan(DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: [topic("topic-1", title: t1.title, summary: t1.summary, sentences: [editedSentence], startHour: 9)],
        sentences: [editedSentence], actions: [], isPartialContent: false
    ))!
    check("原话变化导致指纹失效", textChanged.inputFingerprint != baseComic.inputFingerprint)

    let actionChanged = DailyComicPlanner.plan(DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: [t1], sentences: [s0], actions: [action("新加入的待办", manual: true)], isPartialContent: false
    ))!
    check("待办变化导致指纹失效", actionChanged.inputFingerprint != baseComic.inputFingerprint)

    let partialChanged = DailyComicPlanner.plan(DailyComicInput(
        day: day, dayKey: dayKey, calendar: calendar,
        topics: [t1], sentences: [s0], actions: [], isPartialContent: true
    ))!
    check("部分转写状态变化导致指纹失效", partialChanged.inputFingerprint != baseComic.inputFingerprint)

    let otherDay = DailyComicPlanner.plan(DailyComicInput(
        day: day.addingTimeInterval(86400), dayKey: "2026-12-19", calendar: calendar,
        topics: [t1], sentences: [s0], actions: [], isPartialContent: false
    ))!
    check("日期变化导致指纹失效", otherDay.inputFingerprint != baseComic.inputFingerprint)
}

// 6. 场景只按时段
do {
    check("05 点早晨", DailyComicPlanner.scene(for: at(5), calendar: calendar) == .morning)
    check("10 点早晨", DailyComicPlanner.scene(for: at(10), calendar: calendar) == .morning)
    check("11 点白天", DailyComicPlanner.scene(for: at(11), calendar: calendar) == .daytime)
    check("16 点白天", DailyComicPlanner.scene(for: at(16), calendar: calendar) == .daytime)
    check("17 点傍晚", DailyComicPlanner.scene(for: at(17), calendar: calendar) == .evening)
    check("21 点傍晚", DailyComicPlanner.scene(for: at(21), calendar: calendar) == .evening)
    check("22 点夜间", DailyComicPlanner.scene(for: at(22), calendar: calendar) == .night)
    check("03 点夜间", DailyComicPlanner.scene(for: at(3), calendar: calendar) == .night)
}

// 7. 缓存预算淘汰：最久未修改优先，保留集合不动
do {
    let mb = 1024 * 1024
    let entries = [
        ComicCacheEntry(key: "a", bytes: 60 * mb, modifiedAt: Date(timeIntervalSince1970: 300)),
        ComicCacheEntry(key: "b", bytes: 40 * mb, modifiedAt: Date(timeIntervalSince1970: 100)),
        ComicCacheEntry(key: "c", bytes: 30 * mb, modifiedAt: Date(timeIntervalSince1970: 200))
    ]
    let evicted = ComicCachePolicy.evictions(entries: entries, budgetBytes: 100 * mb)
    check("超预算先淘汰最久未修改", evicted == ["b"], "\(evicted)")
    let kept = ComicCachePolicy.evictions(entries: entries, budgetBytes: 100 * mb, keeping: ["b"])
    check("保留集合中的文件不淘汰", kept == ["c"], "\(kept)")
    let under = ComicCachePolicy.evictions(entries: entries, budgetBytes: 200 * mb)
    check("预算内不淘汰", under.isEmpty)
    check("默认预算 100MB", ComicCachePolicy.defaultBudgetBytes == 100 * mb)
}

// 8. review F15/F16：来源签名参与指纹，模板版本与稳定顺序
do {
    let base = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                               topics: [t1], sentences: [s0, s1], actions: [],
                               isPartialContent: false, completenessNotes: ["会话完整"],
                               sourceSignature: "sig-a")
    let changed = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                                  topics: [t1], sentences: [s0, s1], actions: [],
                                  isPartialContent: false, completenessNotes: ["会话完整"],
                                  sourceSignature: "sig-b")
    let c1 = DailyComicPlanner.plan(base)
    let c2 = DailyComicPlanner.plan(changed)
    check("全部来源签名变化导致指纹失效（即使选中分镜相同）",
          c1 != nil && c2 != nil && c1?.inputFingerprint != c2?.inputFingerprint)
    check("同输入重复规划得到相同指纹与分镜",
          DailyComicPlanner.plan(base)?.inputFingerprint == c1?.inputFingerprint
          && DailyComicPlanner.plan(base)?.panels == c1?.panels)
    check("漫画模板版本已更新", DailyComicPlanner.templateVersion == 3
          && c1?.templateVersion == 3)
    check("每格带确定性视觉计划",
          (c1?.panels ?? []).allSatisfy { $0.visualPlan != nil }
          && DailyComicPlanner.plan(base)?.panels.map(\.visualPlan)
              == c1?.panels.map(\.visualPlan))
    check("视觉计划姿态景别构图有变化", {
        let plans = c1?.panels.compactMap(\.visualPlan) ?? []
        guard plans.count >= 2 else { return false }
        return Set(plans.map(\.pose)).count >= 2 || Set(plans.map(\.composition)).count >= 2
    }())
    check("指纹显式包含来源签名与模板版本",
          DailyComicPlanner.fingerprint(dayKey: dayKey, title: "t", panels: [], pending: false,
                                        partial: false, template: 2, sourceSignature: "sig-a")
          != DailyComicPlanner.fingerprint(dayKey: dayKey, title: "t", panels: [], pending: false,
                                           partial: false, template: 2, sourceSignature: "sig-b"))
}

// 9. 来源签名覆盖真实来源字段（review F16）与跨日失效（review R2-06）
do {
    let endTime = at(9, 30).addingTimeInterval(4)
    func makeSentence(
        id: String = "seg-a#r1#0",
        seg: String = "seg-a",
        text: String = "明天把方案发给小李",
        wall: Date? = nil,
        wallEnd: Date? = nil,
        endEstimated: Bool = false,
        estimated: Bool = false,
        speaker: Speaker = .other(name: "小李"),
        zone: String? = "Asia/Shanghai"
    ) -> TranscriptSentence {
        TranscriptSentence(
            id: id, audioSegmentID: seg, audioOffset: 2, audioDuration: 3, text: text,
            wallTime: wall ?? at(9, 30), wallEndTime: wallEnd, isEndTimeEstimated: endEstimated,
            isTimeEstimated: estimated, speaker: speaker, timeZoneID: zone
        )
    }
    func makeTopic(
        sentences: [TranscriptSentence],
        title: String = "发方案",
        summary: String = "今天确认发送方案",
        order: Int = 0,
        speakers: [String] = ["小李"],
        actions: [TopicActionItem]? = nil
    ) -> TopicDisplayItem {
        TopicDisplayItem(
            id: "t1", order: order, title: title, summary: summary,
            startAt: at(9), endAt: at(10), sentences: sentences,
            actionItems: actions ?? [TopicActionItem(id: "a1", text: "把方案发给小李", evidenceSentenceIDs: [sentences[0].id], deadlineText: "明天")],
            speakers: speakers
        )
    }
    let s = makeSentence(wallEnd: endTime)
    let t = makeTopic(sentences: [s])
    let a = ResolvedActionItem(
        id: "local-1", localID: UUID(), topicID: "t1", text: "把方案发给小李",
        originalText: "把方案发给小李", deadlineText: "明天", isEdited: false,
        isManual: false, linkedCommitmentID: nil, pendingCommandID: nil,
        needsRelink: false, evidenceSentenceIDs: [s.id], sourceActionID: "a1"
    )
    func signature(
        sentence: TranscriptSentence? = nil,
        topic: TopicDisplayItem? = nil,
        action: ResolvedActionItem? = nil,
        notes: [String] = ["会话完整"],
        partial: Bool = false
    ) -> String {
        DailyComicSourceSignature.make(
            sentences: [sentence ?? s],
            topics: [topic ?? t],
            actions: [action ?? a],
            notes: notes,
            partial: partial
        )
    }
    let base = signature()
    check("来源签名：同输入确定", base == signature())
    check("来源签名：非空", !base.isEmpty)

    check("来源签名覆盖：原话正文", signature(sentence: makeSentence(text: "改了口播", wallEnd: endTime)) != base)
    check("来源签名覆盖：原话墙上时间",
          signature(sentence: makeSentence(wall: at(9, 31), wallEnd: at(9, 31).addingTimeInterval(4))) != base)
    check("来源签名覆盖：原话结束时间",
          signature(sentence: makeSentence(wallEnd: endTime.addingTimeInterval(1))) != base)
    check("来源签名覆盖：结束时间为估算",
          signature(sentence: makeSentence(wallEnd: endTime, endEstimated: true)) != base)
    check("来源签名覆盖：时间来自估算",
          signature(sentence: makeSentence(wallEnd: endTime, estimated: true)) != base)
    check("来源签名覆盖：发言人",
          signature(sentence: makeSentence(wallEnd: endTime, speaker: .me)) != base)
    check("来源签名覆盖：时区",
          signature(sentence: makeSentence(wallEnd: endTime, zone: "UTC")) != base)
    check("来源签名覆盖：原话音频段/偏移",
          signature(sentence: TranscriptSentence(id: "seg-a#r1#0", audioSegmentID: "seg-b", audioOffset: 2,
                                                audioDuration: 3, text: "明天把方案发给小李",
                                                wallTime: at(9, 30), wallEndTime: endTime,
                                                isTimeEstimated: false, speaker: .other(name: "小李"),
                                                timeZoneID: "Asia/Shanghai")) != base)

    let tTitle = makeTopic(sentences: [s], title: "改标题")
    check("来源签名覆盖：话题标题", signature(topic: tTitle) != base)
    let tSummary = makeTopic(sentences: [s], summary: "改摘要")
    check("来源签名覆盖：话题摘要", signature(topic: tSummary) != base)
    let tOrder = makeTopic(sentences: [s], order: 1)
    check("来源签名覆盖：话题顺序", signature(topic: tOrder) != base)
    let tSpeakers = makeTopic(sentences: [s], speakers: ["我", "小李"])
    check("来源签名覆盖：话题说话人", signature(topic: tSpeakers) != base)
    let s2 = makeSentence(id: "seg-a#r1#1", wall: at(9, 40))
    let tMembership = makeTopic(sentences: [s, s2])
    check("来源签名覆盖：话题句子归属与顺序",
          DailyComicSourceSignature.make(sentences: [s, s2], topics: [tMembership], actions: [a],
                                         notes: ["会话完整"], partial: false) != base)
    let tAction = makeTopic(sentences: [s], actions: [TopicActionItem(id: "a1", text: "把方案发给小李",
                                                                     evidenceSentenceIDs: [s.id], deadlineText: "周五")])
    check("来源签名覆盖：话题待办截止提示", signature(topic: tAction) != base)

    check("来源签名覆盖：待办编辑标记",
          signature(action: ResolvedActionItem(id: "local-1", localID: nil, topicID: "t1", text: "把方案发给小李",
                                               originalText: "把方案发给小李", deadlineText: "明天", isEdited: true,
                                               isManual: false, linkedCommitmentID: nil, pendingCommandID: nil,
                                               needsRelink: false, evidenceSentenceIDs: [s.id],
                                               sourceActionID: "a1")) != base)
    check("来源签名覆盖：手动待办标记",
          signature(action: ResolvedActionItem(id: "local-1", localID: nil, topicID: "t1", text: "把方案发给小李",
                                               originalText: "把方案发给小李", deadlineText: "明天", isEdited: false,
                                               isManual: true, linkedCommitmentID: nil, pendingCommandID: nil,
                                               needsRelink: false, evidenceSentenceIDs: [s.id],
                                               sourceActionID: "a1")) != base)
    let linked = UUID()
    check("来源签名覆盖：关联承诺",
          signature(action: ResolvedActionItem(id: "local-1", localID: nil, topicID: "t1", text: "把方案发给小李",
                                               originalText: "把方案发给小李", deadlineText: "明天", isEdited: false,
                                               isManual: false, linkedCommitmentID: linked,
                                               pendingCommandID: nil, needsRelink: false,
                                               evidenceSentenceIDs: [s.id], sourceActionID: "a1")) != base)
    check("来源签名覆盖：等待命令",
          signature(action: ResolvedActionItem(id: "local-1", localID: nil, topicID: "t1", text: "把方案发给小李",
                                               originalText: "把方案发给小李", deadlineText: "明天", isEdited: false,
                                               isManual: false, linkedCommitmentID: nil,
                                               pendingCommandID: UUID(), needsRelink: false,
                                               evidenceSentenceIDs: [s.id], sourceActionID: "a1")) != base)
    check("来源签名覆盖：待重新关联",
          signature(action: ResolvedActionItem(id: "local-1", localID: nil, topicID: "t1", text: "把方案发给小李",
                                               originalText: "把方案发给小李", deadlineText: "明天", isEdited: false,
                                               isManual: false, linkedCommitmentID: nil, pendingCommandID: nil,
                                               needsRelink: true, evidenceSentenceIDs: [s.id],
                                               sourceActionID: "a1")) != base)
    check("来源签名覆盖：完整性提示", signature(notes: ["会话完整", "有一段缺片"]) != base)
    check("来源签名覆盖：部分转写标记", signature(partial: true) != base)

    // 跨午夜录音失效覆盖全部相关日期（review R2-06）
    let lateStart = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 59, second: 58))!
    let crossDays = DailyComicInvalidation.days(startedAt: lateStart, wallEndedAt: nil, duration: 10, calendar: calendar)
    check("跨午夜录音失效覆盖两天",
          crossDays.count == 2
          && crossDays[0] == calendar.startOfDay(for: lateStart)
          && crossDays[1] == calendar.startOfDay(for: lateStart.addingTimeInterval(10)),
          "days=\(crossDays)")
    let sameDay = DailyComicInvalidation.days(startedAt: at(9), wallEndedAt: at(9, 5), duration: 300, calendar: calendar)
    check("同一天录音只失效一天", sameDay == [day])
    let wallEnd = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 0, minute: 10))!
    let crossByWallEnd = DailyComicInvalidation.days(startedAt: lateStart, wallEndedAt: wallEnd, duration: 5, calendar: calendar)
    check("按实际结束时间失效跨夜两天", crossByWallEnd.count == 2)
}


// 10. review R3-07：在途合并与展示有效性规则
do {
    var cal = Calendar(identifier: .gregorian)
    cal.locale = Locale(identifier: "zh_CN")
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let dayA = cal.date(from: DateComponents(year: 2026, month: 12, day: 18))!
    let dayB = cal.date(from: DateComponents(year: 2026, month: 12, day: 19))!

    check("同代数同指纹且非强制时合并在途任务",
          ComicRequestPolicy.shouldJoinInFlight(existingGeneration: 2, currentGeneration: 2,
                                               existingFingerprint: "fp1", desiredFingerprint: "fp1",
                                               forceRegenerate: false))
    check("输入指纹变化时不合并旧任务",
          !ComicRequestPolicy.shouldJoinInFlight(existingGeneration: 2, currentGeneration: 2,
                                                 existingFingerprint: "fp1", desiredFingerprint: "fp2",
                                                 forceRegenerate: false))
    check("强制重生成不合并旧任务",
          !ComicRequestPolicy.shouldJoinInFlight(existingGeneration: 2, currentGeneration: 2,
                                                 existingFingerprint: "fp1", desiredFingerprint: "fp1",
                                                 forceRegenerate: true))
    check("生成代数变化时不合并旧任务",
          !ComicRequestPolicy.shouldJoinInFlight(existingGeneration: 1, currentGeneration: 2,
                                                 existingFingerprint: "fp1", desiredFingerprint: "fp1",
                                                 forceRegenerate: false))
    check("无目标指纹时不合并旧任务",
          !ComicRequestPolicy.shouldJoinInFlight(existingGeneration: 2, currentGeneration: 2,
                                                 existingFingerprint: "fp1", desiredFingerprint: nil,
                                                 forceRegenerate: false))

    check("同日同指纹且文件齐全时结果可分享",
          ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                              imageExists: true, thumbnailExists: true,
                                              targetDay: dayA, desiredFingerprint: "fp1", calendar: cal))
    check("切换日期后旧结果不可分享",
          !ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                               imageExists: true, thumbnailExists: true,
                                               targetDay: dayB, desiredFingerprint: "fp1", calendar: cal))
    check("输入指纹变化后旧结果不可分享",
          !ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                               imageExists: true, thumbnailExists: true,
                                               targetDay: dayA, desiredFingerprint: "fp2", calendar: cal))
    check("成图文件缺失时旧结果不可分享",
          !ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                               imageExists: false, thumbnailExists: true,
                                               targetDay: dayA, desiredFingerprint: "fp1", calendar: cal))
    check("缩略图缺失或无目标指纹时旧结果不可分享",
          !ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                               imageExists: true, thumbnailExists: false,
                                               targetDay: dayA, desiredFingerprint: "fp1", calendar: cal)
          && !ComicRequestPolicy.displayIsCurrent(resultDay: dayA, resultFingerprint: "fp1",
                                                  imageExists: true, thumbnailExists: true,
                                                  targetDay: dayA, desiredFingerprint: nil, calendar: cal))
}

// 11. 漫画 2.0 验收补充：中间高优先话题入选 / 重复不占多格 / 单话题不补满 / 旧模板指纹 / 部分转写
do {
    func makeTopic(_ index: Int, title: String, summary: String, sentences: [TranscriptSentence]) -> TopicDisplayItem {
        var cal = calendar
        cal.locale = Locale(identifier: "zh_CN")
        let start = at(8).addingTimeInterval(Double(index) * 1800)
        return TopicDisplayItem(
            id: "mid-\(index)", order: index, title: title, summary: summary,
            startAt: start, endAt: start.addingTimeInterval(1500),
            sentences: sentences, actionItems: [], speakers: []
        )
    }
    var topics20: [TopicDisplayItem] = []
    for i in 0..<20 {
        let id = "m20-\(i)#r1#0"
        let text = i == 10 ? "下周一之前必须确认最终名单" : "闲聊一句"
        let s = TranscriptSentence(
            id: id, audioSegmentID: "seg-m20-\(i)", audioOffset: Double(i), audioDuration: 3,
            text: text, wallTime: at(8).addingTimeInterval(Double(i) * 1800),
            isTimeEstimated: false, speaker: .me
        )
        if i == 10 {
            let s2nd = TranscriptSentence(
                id: "m20-\(i)#r1#1", audioSegmentID: "seg-m20-\(i)", audioOffset: Double(i) + 4,
                audioDuration: 3, text: "确认后我周五前发给同事 A", wallTime: at(8).addingTimeInterval(Double(i) * 1800 + 60),
                isTimeEstimated: false, speaker: .me
            )
            topics20.append(makeTopic(i, title: "中间重要话题", summary: "确认决定：下周一前定稿并发给同事 A，截止周五之前",
                                      sentences: [s, s2nd]))
        } else {
            topics20.append(makeTopic(i, title: "闲聊话题 \(i)", summary: "", sentences: [s]))
        }
    }
    let input20 = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: topics20,
                                  sentences: topics20.flatMap(\.sentences), actions: [],
                                  isPartialContent: false, completenessNotes: [], sourceSignature: "sig-20")
    let comic20 = DailyComicPlanner.plan(input20)
    let captions = (comic20?.panels ?? []).map(\.caption)
    check("20 个话题中位于中间的高优先级话题能够入选", captions.contains("中间重要话题"),
          "captions=\(captions)")
    check("20 个话题规划仍不超过 4 格", (comic20?.panels.count ?? 99) <= 4)

    // 重复原话不重复占用多格（无话题待整理简版）
    let dupSentence = TranscriptSentence(
        id: "dup#r1#0", audioSegmentID: "seg-dup", audioOffset: 0, audioDuration: 3,
        text: "周五前确认最终名单", wallTime: at(9), isTimeEstimated: false, speaker: .me
    )
    let dupSentence2 = TranscriptSentence(
        id: "dup#r1#1", audioSegmentID: "seg-dup", audioOffset: 5, audioDuration: 3,
        text: "周五前 确认最终名单", wallTime: at(9).addingTimeInterval(60), isTimeEstimated: false, speaker: .me
    )
    let dupInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: nil,
                                   sentences: [dupSentence, dupSentence2], actions: [],
                                   isPartialContent: false, completenessNotes: [], sourceSignature: "sig-dup")
    let dupComic = DailyComicPlanner.plan(dupInput)
    check("相同原话规范化后不重复占用多格", dupComic?.panels.count == 1,
          "panels=\(dupComic?.panels.count ?? -1)")

    // 重复行动不重复列出
    let dupAction = ResolvedActionItem(
        id: "act-dup", localID: nil, topicID: "topic-1", text: "把名单发给同事 A",
        originalText: "把名单发给同事 A", deadlineText: "周五之前", isEdited: false,
        isManual: false, linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
        evidenceSentenceIDs: [s0.id], sourceActionID: nil
    )
    let dupAction2 = ResolvedActionItem(
        id: "act-dup-2", localID: nil, topicID: "topic-1", text: "把名单发给同事 A",
        originalText: "把名单发给同事 A", deadlineText: "周五之前", isEdited: true,
        isManual: false, linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
        evidenceSentenceIDs: [s1.id], sourceActionID: nil
    )
    let actInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: [t1],
                                   sentences: [s0], actions: [dupAction, dupAction2],
                                   isPartialContent: false, completenessNotes: [], sourceSignature: "sig-act")
    let actComic = DailyComicPlanner.plan(actInput)
    let nextActions = (actComic?.panels ?? []).filter { $0.kind == .nextSteps }.flatMap(\.actions)
    check("相同行动不重复列出", nextActions.filter { $0.contains("把名单发给同事 A") }.count == 1,
          "actions=\(nextActions)")

    // 单话题无摘要无待办：不强行补满 4 格
    let singleInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                                      topics: [makeTopic(0, title: "简短同步", summary: "",
                                                         sentences: [sentence("one#r1#0", "进度先同步到这儿", hour: 9, seg: "seg-one", offset: 0, duration: 3)])],
                                      sentences: [], actions: [],
                                      isPartialContent: false, completenessNotes: [], sourceSignature: "sig-one")
    let singleComic = DailyComicPlanner.plan(singleInput)
    check("单话题不强行补满 4 格", singleComic != nil && (1...3).contains(singleComic!.panels.count),
          "panels=\(singleComic?.panels.count ?? -1)")

    // 旧模板版本 2 与版本 3 指纹不同（旧成图不能复用）
    let fpTemplate2 = DailyComicPlanner.fingerprint(dayKey: dayKey, title: "t", panels: [],
                                                    pending: false, partial: false, template: 2,
                                                    sourceSignature: "sig")
    let fpTemplate3 = DailyComicPlanner.fingerprint(dayKey: dayKey, title: "t", panels: [],
                                                    pending: false, partial: false, template: 3,
                                                    sourceSignature: "sig")
    check("模板版本 2 成图不能作为版本 3 结果使用", fpTemplate2 != fpTemplate3)

    // 部分转写明确标注
    let partialInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: [t2],
                                       sentences: [s1], actions: [],
                                       isPartialContent: true, completenessNotes: ["有一段录音缺片"],
                                       sourceSignature: "sig-partial")
    let partialComic = DailyComicPlanner.plan(partialInput)
    check("部分转写状态在漫画中明确标注",
          partialComic?.isPartialContent == true && (partialComic?.notes.contains("基于部分转写内容") == true)
          && (partialComic?.notes.contains("有一段录音缺片") == true))
}

// R09：整页视觉规划约束（四格至少 3 种姿态/景别，相邻构图不同）
do {
    let kinds: [ComicPanelKind] = [.opening, .discussion, .quote, .nextSteps]
    let page = ComicVisualPlanner.planPage(kinds: kinds)
    check("四格整页至少三种姿态", Set(page.map(\.pose)).count >= 3, "poses=\(page.map(\.pose))")
    check("四格整页至少三种景别", Set(page.map(\.shot)).count >= 3, "shots=\(page.map(\.shot))")
    check("四格相邻构图各不相同", zip(page, page.dropFirst()).allSatisfy { $0.composition != $1.composition },
          "comp=\(page.map(\.composition))")
    check("四格相邻姿态与景别各不相同", zip(page, page.dropFirst()).allSatisfy { $0.pose != $1.pose && $0.shot != $1.shot })
    check("整页视觉规划确定性", page == ComicVisualPlanner.planPage(kinds: kinds))
    let three = ComicVisualPlanner.planPage(kinds: [.opening, .discussion, .quote])
    check("三格整页至少两种姿态与景别", Set(three.map(\.pose)).count >= 2 && Set(three.map(\.shot)).count >= 2)
    let one = ComicVisualPlanner.planPage(kinds: [.opening])
    check("单格视觉规划保持居中构图", one.count == 1 && one[0].composition == .centered)
}

// R09：真实单话题四格反例（标题+摘要+原话+待办）不再只有两种姿态
do {
    let qa = sentence("seg-rich#r1#0", "周五前把最终名单发给我", hour: 9, seg: "seg-rich", offset: 0, duration: 3)
    let qb = sentence("seg-rich#r1#1", "另外周二下午一起过一遍流程", hour: 9, seg: "seg-rich", offset: 4, duration: 3)
    let richTopic = topic("topic-rich", title: "名单与流程", summary: "确认名单与流程安排",
                          sentences: [qa, qb], startHour: 9)
    let richAction = ResolvedActionItem(
        id: "rich-action", localID: nil, topicID: "topic-rich", text: "周五前发出名单",
        originalText: "周五前发出名单", deadlineText: "周五", isEdited: false, isManual: false,
        linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
        evidenceSentenceIDs: [qa.id], sourceActionID: nil
    )
    let richInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: [richTopic],
                                    sentences: [qa, qb], actions: [richAction],
                                    isPartialContent: false, completenessNotes: [], sourceSignature: "sig-rich")
    let richComic = DailyComicPlanner.plan(richInput)
    let panels = richComic?.panels ?? []
    let plans = panels.compactMap(\.visualPlan)
    check("单话题四格生成 4 格且有视觉计划", panels.count == 4 && plans.count == 4, "panels=\(panels.count)")
    check("反例四格至少三种姿态", Set(plans.map(\.pose)).count >= 3, "poses=\(plans.map(\.pose))")
    check("反例四格至少三种景别", Set(plans.map(\.shot)).count >= 3, "shots=\(plans.map(\.shot))")
    check("反例四格相邻构图不同", zip(plans, plans.dropFirst()).allSatisfy { $0.composition != $1.composition })
}

// R10：多话题原话去重与行动重要性排序
do {
    let shared = sentence("seg-shared#r1#0", "周五前一起确认名单", hour: 10, seg: "seg-shared", offset: 0, duration: 3)
    let altA = sentence("seg-da#r1#0", "先把名单整理出来", hour: 10, seg: "seg-da", offset: 0, duration: 3)
    let altB = sentence("seg-db#r1#0", "周二下午过流程", hour: 11, seg: "seg-db", offset: 0, duration: 3)
    let dupT1 = topic("topic-dup-1", title: "名单确认", summary: "确认名单", sentences: [shared, altA], startHour: 10)
    let dupT2 = topic("topic-dup-2", title: "流程确认", summary: "确认流程", sentences: [shared, altB], startHour: 11)
    let dupInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar, topics: [dupT1, dupT2],
                                   sentences: [shared, altA, altB], actions: [],
                                   isPartialContent: false, completenessNotes: [], sourceSignature: "sig-dup-quote")
    let dupComic = DailyComicPlanner.plan(dupInput)
    let quotes = (dupComic?.panels ?? []).compactMap(\.quote)
    check("多话题同一原话不重复占格", !quotes.isEmpty && Set(quotes).count == quotes.count, "quotes=\(quotes)")
    check("去重后仍保留最佳原话", quotes.contains("周五前一起确认名单"), "quotes=\(quotes)")

    func act(_ id: String, _ topicID: String, _ text: String, deadline: String? = nil,
             manual: Bool = false, edited: Bool = false, evidence: [String] = []) -> ResolvedActionItem {
        ResolvedActionItem(id: id, localID: nil, topicID: topicID, text: text, originalText: text,
                           deadlineText: deadline, isEdited: edited, isManual: manual,
                           linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
                           evidenceSentenceIDs: evidence, sourceActionID: nil)
    }
    let low = act("low", "topic-1", "普通待办")
    let manual = act("manual", "topic-2", "手动加入的重要待办", deadline: "明天", manual: true)
    let edited = act("edited", "topic-3", "编辑过的重要待办", deadline: "明天", edited: true)
    let evidenced = act("evidenced", "topic-1", "有原话证据的待办", deadline: "周五", evidence: [s0.id])
    let priorityInput = DailyComicInput(day: day, dayKey: dayKey, calendar: calendar,
                                        topics: [t1, t2, t3], sentences: [s0, s1, s2],
                                        actions: [low, evidenced, edited, manual],
                                        isPartialContent: false, completenessNotes: [], sourceSignature: "sig-priority")
    let priorityComic = DailyComicPlanner.plan(priorityInput)
    let next = (priorityComic?.panels ?? []).first { $0.kind == .nextSteps }
    check("行动按重要度取前三（手动/编辑/证据优先）",
          next?.sourceActionIDs == ["manual", "edited", "evidenced"], "ids=\(next?.sourceActionIDs ?? [])")
    check("行动格来源话题与最高优先级行动一致", next?.topicID == "topic-2", "topic=\(next?.topicID ?? "nil")")
    check("行动格来源话题包含全部入选行动来源", {
        let sources = Set(next?.sourceTopicIDs ?? [])
        return sources.isSuperset(of: ["topic-1", "topic-2", "topic-3"])
    }())
    check("低优先级行动不占用前三条", !(next?.actions.contains("普通待办") ?? true))
    let panelQuotes = (priorityComic?.panels ?? []).compactMap(\.quote)
    check("行动格不重复使用已出现的原话", Set(panelQuotes).count == panelQuotes.count, "quotes=\(panelQuotes)")
}

print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(total) 项）")
} else {
    print("失败 \(failures) / \(total) 项")
    exit(1)
}
