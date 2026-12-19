import Foundation

var passed = 0
var failed = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if condition() {
        passed += 1
    } else {
        failed += 1
        print("  FAIL  \(name) \(detail())")
    }
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
let day = Date(timeIntervalSince1970: 1_799_990_000)

// 1. 干净状态没有任何问题
do {
    let issues = ActiveIssueCoordinator.issues(for: IssueSnapshot(day: day), now: now)
    check("无异常时列表为空", issues.isEmpty)
    check("空列表严重度为 nil", ActiveIssueList.highestSeverity(issues) == nil)
}

// 2. 存储只读是最高优先级问题
do {
    let snapshot = IssueSnapshot(
        day: day, storeReadOnly: true, storeError: "记录损坏只读",
        dayFailedMessage: "整理失败", dayNotes: ["缺片提示"], isStale: true, isOrganizing: false,
        pendingTranscription: true, failedTranscription: true, partialTranscription: true,
        modelUnavailable: true, actionStoreReadOnly: true, actionStoreError: "待办只读",
        failedCommitmentCount: 2, commitmentAttentionCount: 0
    )
    let issues = ActiveIssueCoordinator.issues(for: snapshot, now: now)
    check("存储只读为严重并排在最前两项", issues.prefix(2).map(\.id).contains("storage-read-only") && issues.first(where: { $0.id == "storage-read-only" })?.severity == .critical)
    check("严重程度最高为 critical", ActiveIssueList.highestSeverity(issues) == .critical)
    let ids = Set(issues.map(\.id))
    check("覆盖全部来源", ids.isSuperset(of: [
        "storage-read-only", "day-failed", "day-stale", "transcription-failed",
        "transcription-pending", "transcription-partial", "commitment-failed",
        "action-store-read-only", "model-unavailable", "day-notes"
    ]))
    check("问题去重且稳定", Set(issues.map(\.id)).count == issues.count)
    check("严重项全部排在提醒前", {
        var seenWarning = false
        for issue in issues {
            if issue.severity == .warning { seenWarning = true }
            if issue.severity == .critical && seenWarning { return false }
        }
        return true
    }())
    check("每个可操作问题有标题", issues.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty })
}

// 3. 分类动作正确
do {
    let failed = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, dayFailedMessage: "校验失败"), now: now
    )
    check("整理失败可重试", failed.first?.actionKind == .organize && failed.first?.severity == .critical)

    let stale = ActiveIssueCoordinator.issues(for: IssueSnapshot(day: day, isStale: true), now: now)
    check("过期可重新整理", stale.first?.actionKind == .organize && stale.first?.severity == .warning)

    let pending = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, pendingTranscription: true), now: now
    )
    check("待转写去录音页", pending.first?.actionKind == .openAudio)

    let failedT = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, failedTranscription: true), now: now
    )
    check("转写失败去录音页", failedT.first?.actionKind == .openAudio)

    let partial = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, partialTranscription: true), now: now
    )
    check("识别缺口去录音页", partial.first?.actionKind == .openAudio)

    let commitments = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, failedCommitmentCount: 3), now: now
    )
    check("承诺未同步可查看承诺",
          commitments.contains { $0.id == "commitment-failed" && $0.actionKind == .openPromises }
          && commitments.first(where: { $0.id == "commitment-failed" })?.title.contains("3") == true)

    let model = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, modelUnavailable: true), now: now
    )
    check("模型未就绪引导去录音页设置", model.first?.actionKind == .openSettings)
    check("模型未就绪说明 Qwen3-4B 本机方案",
          model.first?.detail.contains("Qwen3-4B") == true)

    let modelFailed = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, modelUnavailable: false, modelFailedReason: "下载超时"), now: now
    )
    check("模型失败提示原因与设置入口",
          modelFailed.first?.id == "model-failed"
          && modelFailed.first?.detail.contains("下载超时") == true
          && modelFailed.first?.actionKind == .openSettings)

    let notes = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, dayNotes: ["缺片提示", "  "]), now: now
    )
    check("补充提示只收录非空内容",
          notes.count == 1 && notes.first?.id == "day-notes" && notes.first?.detail == "缺片提示")
}

// 4. 排序与去重规则
do {
    let older = ActiveIssue(id: "b", severity: .warning, title: "旧", detail: "", category: .sync, occurredAt: now.addingTimeInterval(-100))
    let newer = ActiveIssue(id: "a", severity: .warning, title: "新", detail: "", category: .sync, occurredAt: now)
    let critical = ActiveIssue(id: "c", severity: .critical, title: "严重", detail: "", category: .storage, occurredAt: now.addingTimeInterval(-200))
    let normalized = ActiveIssueList.normalize([older, newer, critical])
    check("严重优先，其次按最近时间", normalized.map(\.id) == ["c", "a", "b"])
    let duplicateLower = ActiveIssue(id: "c", severity: .warning, title: "弱", detail: "", category: .storage, occurredAt: now)
    let merged = ActiveIssueList.normalize([duplicateLower, critical])
    check("同 ID 保留更严重/更新条目", merged.count == 1 && merged.first?.severity == .critical)
}

// 5. 日志解析与脱敏
do {
    let raw = """
    2026-12-18T10:00:00.000+08:00  手机：话题整理失败，文件 /Users/ghost/Library/foo.json 与 file:///var/mobile/Containers/x.m4a
    2026-12-18T10:01:00+08:00  手机：同步提醒 id 123e4567-e89b-12d3-a456-426614174000 完成
    not a log line
    2026-12-18T10:02:00.000+08:00  手机：转写成功 12 句
    """
    let entries = DiagnosticLogParser.parse(raw, now: now)
    check("解析有效日志行", entries.count == 3)
    check("按时间倒序", entries.first?.message.contains("转写成功") == true)
    check("脱敏移除本地路径", entries.allSatisfy { !$0.message.contains("/Users/") && !$0.message.contains("file://") })
    check("脱敏移除 UUID", entries.allSatisfy { !$0.message.contains("123e4567-e89b-12d3-a456-426614174000") })
    check("路径替换为占位", entries.contains { $0.message.contains("[本地路径]") })
    check("错误级别识别", entries.contains { $0.level == .error })
    check("分类识别", entries.contains { $0.category == .topic } && entries.contains { $0.category == .transcription })
    check("脱敏文本不泄露 mac 用户名", DiagnosticLogParser.redact("失败 /Users/ghost/Desktop/a").contains("ghost") == false)
}

// 6. 日志保留策略（7 天 / 2000 条 / 2 MiB，先达到者为准）与写入前脱敏
do {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func line(_ date: Date, _ message: String) -> String {
        formatter.string(from: date) + "  " + message
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let fresh = now.addingTimeInterval(-6 * 24 * 3600)
    let old = now.addingTimeInterval(-8 * 24 * 3600)
    let mixed = [line(old, "旧错误"), line(fresh, "新提醒")].joined(separator: "\n") + "\n"
    let prunedAge = DiagnosticLogRetention.prune(mixed, now: now)
    check("超过 7 天的日志被淘汰", !prunedAge.contains("旧错误"))
    check("7 天内的日志保留", prunedAge.contains("新提醒"))
    check("裁剪结果保留行尾换行", prunedAge.hasSuffix("\n"))

    let many = (0..<2005).map { line(now, "条目\($0)") }.joined(separator: "\n") + "\n"
    let prunedCount = DiagnosticLogRetention.prune(many, now: now)
    let lines = prunedCount.split(separator: "\n").map(String.init)
    check("超过 2000 条只保留最近 2000 条", lines.count == 2000)
    check("保留的是最新的条目", lines.first?.contains("条目5") == true && lines.last?.contains("条目2004") == true)
    check("更早的条目被淘汰", !prunedCount.contains("条目4\n") && !prunedCount.contains("条目0"))

    let pad = String(repeating: "字", count: 900)
    let huge = (0..<100).map { line(now, "大条目\($0) " + pad) }.joined(separator: "\n") + "\n"
    let prunedBytes = DiagnosticLogRetention.prune(huge, now: now, maxBytes: 30_000)
    check("超过字节预算时裁剪到预算内", prunedBytes.utf8.count <= 30_000)
    check("字节裁剪保留最新内容", prunedBytes.contains("大条目99"))
    check("字节裁剪淘汰最旧内容", !prunedBytes.contains("大条目0 "))

    check("空日志裁剪仍为空", DiagnosticLogRetention.prune("", now: now) == "")
    check("无时间戳行不被误删", DiagnosticLogRetention.prune("无时间戳\n", now: now) == "无时间戳\n")

    let redacted = DiagnosticLogParser.redact("读取 /Users/ghost/Documents/transcripts.json 与 seg-20261214-165600-000.m4a 失败")
    check("写入/展示脱敏隐藏真实文件名", !redacted.contains("transcripts.json") && !redacted.contains("seg-20261214-165600-000.m4a"))
    check("脱敏替换为文件占位", redacted.contains("[文件]"))
    check("普通数量与版本号不被误伤", DiagnosticLogParser.redact("Qwen3-4B 增长 12.5% 共 200ms") == "Qwen3-4B 增长 12.5% 共 200ms")
}

// 7. 真实日志写入 → 读取 → 解析 → 过期裁剪 → 旧格式丢弃（review R04/R05）
do {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("athos-linklog-\(UUID().uuidString)", isDirectory: true)
    let url = dir.appendingPathComponent("link.log")
    defer { try? FileManager.default.removeItem(at: dir) }

    LinkLog.write("话题：整理完成 3 个话题，耗时 1200ms", to: url, now: now)
    LinkLog.write("手机：联系人 13800138000 / zhangsan@example.com / 文件 会议纪要-王小明.m4a / 说话人：王小明",
                  to: url, now: now.addingTimeInterval(1))
    let raw = LinkLog.read(from: url)
    let entries = DiagnosticLogParser.parse(raw, now: now.addingTimeInterval(2))
    check("真实写入的日志可被解析器读取", entries.count == 2, "entries=\(entries.count)")
    check("写入时间戳为完整 ISO 8601（含日期与时区）",
          raw.contains("T") && (raw.contains("+") || raw.hasSuffix("Z\n") || raw.contains("Z  ")))
    check("真实写入前脱敏手机号/邮箱/中文文件名/中文姓名",
          !raw.contains("13800138000") && !raw.contains("zhangsan@example.com")
          && !raw.contains("会议纪要-王小明.m4a") && !raw.contains("说话人：王小明"),
          raw)
    check("脱敏占位保留事件语义", raw.contains("[号码]") && raw.contains("[邮箱]")
          && raw.contains("[文件]") && raw.contains("[姓名]"))
    check("中文姓名字段与会议引语脱敏",
          DiagnosticLogParser.redact("负责人：李四，会议内容「明天确认报价并通知客户」已记录")
          .contains("[姓名]") && DiagnosticLogParser.redact("会议内容「明天确认报价并通知客户」")
          .contains("[内容]"))

    // 旧版纯时间行（无日期）与坏行在归一化时丢弃，新格式行保留并重新脱敏
    let legacyURL = dir.appendingPathComponent("legacy.log")
    let legacyFormatter = ISO8601DateFormatter()
    legacyFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds, .withTimeZone]
    let recentLine = legacyFormatter.string(from: now.addingTimeInterval(-60))
        + "  手机：有效旧行 13900139000\n"
    let legacy = "15:23:17.123+08:00  手机：旧版纯时间行含 13800138000\n"
        + "not a log line\n"
        + recentLine
    try! legacy.write(to: legacyURL, atomically: true, encoding: .utf8)
    LinkLog.write("手机：新增事件", to: legacyURL, now: now)
    let migrated = LinkLog.read(from: legacyURL)
    check("旧格式无日期行与坏行被丢弃", !migrated.contains("旧版纯时间行") && !migrated.contains("not a log line"))
    check("新格式历史行保留并重新脱敏",
          migrated.contains("有效旧行") && !migrated.contains("13900139000") && migrated.contains("新增事件"))

    // 超过 7 天的行在真实写入触发裁剪时被移除
    let oldURL = dir.appendingPathComponent("old.log")
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds, .withTimeZone]
    let oldDay = now.addingTimeInterval(-9 * 24 * 3600)
    let oldText = formatter.string(from: oldDay) + "  手机：过期事件\n"
        + formatter.string(from: now) + "  手机：当天事件\n"
    try! oldText.write(to: oldURL, atomically: true, encoding: .utf8)
    LinkLog.write("手机：触发裁剪", to: oldURL, now: now)
    let pruned = LinkLog.read(from: oldURL)
    check("真实日志超过 7 天自动裁剪", !pruned.contains("过期事件") && pruned.contains("当天事件"))
}

// 8. 告警首次发现时间、恢复与承诺关注（review R14）
do {
    let t0 = now.addingTimeInterval(-3600)
    let first = ActiveIssueCoordinator.issues(for: IssueSnapshot(day: day, pendingTranscription: true), now: t0)
    let again = ActiveIssueCoordinator.issues(for: IssueSnapshot(day: day, pendingTranscription: true),
                                              now: now, previous: first)
    check("持续存在的问题沿用首次发现时间",
          first.first?.occurredAt == t0 && again.first?.occurredAt == t0)

    let tracker = ActiveIssueTracker()
    let before = tracker.update(IssueSnapshot(day: day, partialTranscription: true), now: t0)
    let after = tracker.update(IssueSnapshot(day: day, partialTranscription: true), now: now)
    check("tracker 持续问题时间不漂移",
          before.first?.occurredAt == t0 && after.first?.occurredAt == t0)
    let recovered = tracker.update(IssueSnapshot(day: day), now: now)
    check("恢复后告警自动消失", recovered.isEmpty && tracker.current.isEmpty)

    let attention = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, commitmentAttentionCount: 2), now: now
    )
    check("本机待修复承诺触发告警",
          attention.contains { $0.id == "commitment-attention" && $0.actionKind == .openPromises
              && $0.title.contains("2") })
}

// 9. 日志类告警查看/清空后消警，其余告警不消警（DiagnosticAckPolicy）
do {
    let snapshot = IssueSnapshot(
        day: day, storeReadOnly: true, storeError: "记录只读",
        dayFailedMessage: "整理失败", dayNotes: ["有 1 条待办被略去"],
        pendingTranscription: true
    )
    let issues = ActiveIssueCoordinator.issues(for: snapshot, now: now)
    let logBound = issues.filter(DiagnosticAckPolicy.isLogBound)
    check("只有动作是查看日志的问题属于日志类告警",
          !logBound.isEmpty && logBound.allSatisfy { $0.actionKind == .openLog }
          && logBound.contains(where: { $0.id == "day-notes" }))
    let storageError = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, storeError: "记录只读"), now: now
    )
    check("存储保存异常提示动作是查看日志",
          storageError.contains { $0.id == "storage-error" && DiagnosticAckPolicy.isLogBound($0) })
    check("存储恢复/整理失败/转写类告警不算日志类",
          issues.filter { ["storage-read-only", "day-failed", "transcription-pending"].contains($0.id) }
              .allSatisfy { !DiagnosticAckPolicy.isLogBound($0) })

    let acked = DiagnosticAckPolicy.acknowledgedKeys(afterViewing: issues, existing: [])
    check("查看后记录当前日志类告警的键", acked.count == logBound.count)
    let visible = DiagnosticAckPolicy.visible(issues, acknowledged: acked)
    check("已读日志类告警不再展示，其余告警保留",
          visible.allSatisfy { !DiagnosticAckPolicy.isLogBound($0) }
          && visible.contains(where: { $0.id == "storage-read-only" })
          && visible.contains(where: { $0.id == "day-failed" }))

    let changedNote = ActiveIssueCoordinator.issues(
        for: IssueSnapshot(day: day, dayNotes: ["新增一条降级说明"])
    )
    check("日志类告警正文变化后重新提醒",
          DiagnosticAckPolicy.visible(changedNote, acknowledged: acked).contains(where: { $0.id == "day-notes" }))
    check("日志类告警正文不变则保持已读",
          DiagnosticAckPolicy.visible(
              ActiveIssueCoordinator.issues(for: IssueSnapshot(day: day, dayNotes: ["有 1 条待办被略去"])),
              acknowledged: acked
          ).isEmpty)

    // 上限裁剪：只保留排序后的最后 200 个键，且重复确认幂等
    var many: [ActiveIssue] = []
    for index in 0..<205 {
        many.append(ActiveIssue(
            id: "note-\(index)", severity: .warning, title: "提示", detail: "正文 \(index)",
            category: .topic, actionTitle: "查看运行日志", actionKind: .openLog, occurredAt: now
        ))
    }
    let capped = DiagnosticAckPolicy.acknowledgedKeys(afterViewing: many, existing: [])
    check("已读键最多保留 200 个",
          capped.count == DiagnosticAckPolicy.maxStoredKeys
          && capped == DiagnosticAckPolicy.acknowledgedKeys(afterViewing: many, existing: capped))
    check("已读键稳定且不包含日志正文", capped.allSatisfy { !$0.contains("正文") })
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
