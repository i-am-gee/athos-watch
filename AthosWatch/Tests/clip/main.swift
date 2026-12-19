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

func sentence(
    _ id: String,
    seg: String,
    offset: Double,
    duration: Double,
    text: String = "一句话"
) -> TranscriptSentence {
    TranscriptSentence(
        id: id,
        audioSegmentID: seg,
        audioOffset: offset,
        audioDuration: duration,
        text: text,
        wallTime: Date(timeIntervalSince1970: 1_800_000_000),
        isTimeEstimated: false,
        speaker: .me
    )
}

print("按媒体区间裁剪语音：单句 / 合并 / 不吞中间 / 校验 / 文件名")

// 1. 单句只包含选中区间；版本从句子 ID 与来源核对
do {
    let s1 = sentence("seg1#r2#0", seg: "seg1", offset: 1.0, duration: 2.5)
    let sources = ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2)]
    let plan = AudioClipPlanner.makePlan(sentences: [s1], selectedSentenceIDs: ["seg1#r2#0"], sources: sources)
    check("单句生成一个区间", plan.ranges.count == 1, "\(plan.ranges.count)")
    check("区间起点使用媒体时间 audioOffset",
          plan.ranges.first?.startSeconds == 1.0 && plan.ranges.first?.endSeconds == 3.5)
    check("区间保留来源版本", plan.ranges.first?.revision == 2)
    check("选中 1 句且可导出", plan.requestedCount == 1 && plan.includedCount == 1 && plan.isExportable && plan.issues.isEmpty)
    check("预计时长等于区间时长", abs(plan.estimatedDuration - 2.5) < 0.0001)
    check("句子 ID 版本解析", AudioClipPlanner.revision(inSentenceID: "seg1#r2#0") == 2
          && AudioClipPlanner.revision(inSentenceID: "bad-id") == nil)
}

// 2. 同文件重叠/相邻区间合并，不重复导出
do {
    let s1 = sentence("seg1#r2#0", seg: "seg1", offset: 0.0, duration: 1.5)
    let s2 = sentence("seg1#r2#1", seg: "seg1", offset: 1.4, duration: 1.6)
    let sources = ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2)]
    let plan = AudioClipPlanner.makePlan(sentences: [s1, s2], selectedSentenceIDs: nil, sources: sources)
    check("重叠区间合并为一段", plan.ranges.count == 1, "\(plan.ranges.count)")
    check("合并区间不拉长", plan.ranges.first?.startSeconds == 0.0 && plan.ranges.first?.endSeconds == 3.0)
    check("合并保留两句且不重复计时", plan.includedCount == 2 && abs(plan.estimatedDuration - 3.0) < 0.0001
          && plan.ranges.first?.sentenceIDs == ["seg1#r2#0", "seg1#r2#1"])
}

// 3. 不连续选择不吞中间未选内容；跨文件保持顺序
do {
    let s1 = sentence("seg1#r2#0", seg: "seg1", offset: 0.0, duration: 1.0)
    let s2 = sentence("seg1#r2#2", seg: "seg1", offset: 3.0, duration: 1.0)
    let s3 = sentence("seg2#r1#0", seg: "seg2", offset: 0.5, duration: 1.0)
    let sources = [
        "seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2),
        "seg2": AudioClipSource(segmentID: "seg2", mediaDuration: 5, revision: 1)
    ]
    let onlyFirstAndSecond = AudioClipPlanner.makePlan(
        sentences: [s1, s2, s3], selectedSentenceIDs: ["seg1#r2#0", "seg1#r2#2"], sources: sources
    )
    check("不连续选择拆成两段", onlyFirstAndSecond.ranges.count == 2, "\(onlyFirstAndSecond.ranges.count)")
    check("中间未选内容不被合并吞入",
          onlyFirstAndSecond.ranges[0].endSeconds == 1.0 && onlyFirstAndSecond.ranges[1].startSeconds == 3.0)
    check("未选句子不进入计划", onlyFirstAndSecond.requestedCount == 2 && onlyFirstAndSecond.includedCount == 2)

    let crossFile = AudioClipPlanner.makePlan(sentences: [s1, s2, s3], selectedSentenceIDs: nil, sources: sources)
    check("跨文件保持话题句子顺序", crossFile.ranges.map(\.segmentID) == ["seg1", "seg1", "seg2"])
    check("不同文件不合并", crossFile.ranges.count == 3)
}

// 3b. 交错/乱序输入与正间隙边界（review P1-08）
do {
    let gapA = sentence("seg1#r2#0", seg: "seg1", offset: 0.0, duration: 1.0)
    let gapB = sentence("seg1#r2#1", seg: "seg1", offset: 1.02, duration: 1.0)
    let sources = ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2)]
    let gapPlan = AudioClipPlanner.makePlan(sentences: [gapA, gapB], sources: sources)
    check("正间隙（20ms）不合并，不吞入未选音频", gapPlan.ranges.count == 2
          && gapPlan.ranges[0].endSeconds == 1.0 && gapPlan.ranges[1].startSeconds == 1.02,
          "\(gapPlan.ranges.count)")

    let interleaveSources = [
        "seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2),
        "seg2": AudioClipSource(segmentID: "seg2", mediaDuration: 10, revision: 1)
    ]
    let a1 = sentence("seg1#r2#0", seg: "seg1", offset: 0.0, duration: 2.0)
    let b1 = sentence("seg2#r1#0", seg: "seg2", offset: 0.0, duration: 1.0)
    let a2 = sentence("seg1#r2#1", seg: "seg1", offset: 1.5, duration: 2.0)
    let interleaved = AudioClipPlanner.makePlan(sentences: [a1, b1, a2], sources: interleaveSources)
    check("交错文件的同文件重叠区间只导出一份",
          interleaved.ranges.count == 2 && interleaved.ranges.map(\.segmentID) == ["seg1", "seg2"]
          && interleaved.ranges[0].startSeconds == 0.0 && interleaved.ranges[0].endSeconds == 3.5
          && interleaved.ranges[0].sentenceIDs == ["seg1#r2#0", "seg1#r2#1"],
          "\(interleaved.ranges)")
    check("交错合并不重复计时", abs(interleaved.estimatedDuration - 4.5) < 0.0001)

    let late = sentence("seg1#r2#0", seg: "seg1", offset: 5.0, duration: 2.0)
    let early = sentence("seg1#r2#1", seg: "seg1", offset: 0.0, duration: 2.0)
    let outOfOrder = AudioClipPlanner.makePlan(sentences: [late, early], sources: sources)
    check("乱序输入不重复且按首次出现顺序输出",
          outOfOrder.ranges.count == 2 && outOfOrder.ranges[0].startSeconds == 5.0
          && outOfOrder.ranges[1].startSeconds == 0.0
          && abs(outOfOrder.estimatedDuration - 4.0) < 0.0001)

    let sliver = sentence("seg1#r2#0", seg: "seg1", offset: 9.99, duration: 0.05)
    let clampedSliver = AudioClipPlanner.makePlan(sentences: [sliver], sources: sources)
    check("容差夹取后长度不足判越界", !clampedSliver.isExportable
          && clampedSliver.issues.contains(.outOfBounds(sentenceID: "seg1#r2#0", segmentID: "seg1")))
}

// 4. 缺失 / 已替换 / 版本不一致 / 越界 / 非法区间
do {
    let missing = sentence("gone#r1#0", seg: "gone", offset: 0, duration: 1)
    let present = sentence("seg1#r2#0", seg: "seg1", offset: 0, duration: 1)
    let sources = ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2)]
    let strict = AudioClipPlanner.makePlan(sentences: [missing, present], selectedSentenceIDs: nil, sources: sources)
    check("缺失原件默认阻止导出", !strict.isExportable && strict.ranges.isEmpty)
    check("缺失原件给出 missingSource", strict.issues.contains(.missingSource(sentenceID: "gone#r1#0", segmentID: "gone")))
    let partial = AudioClipPlanner.makePlan(sentences: [missing, present], selectedSentenceIDs: nil,
                                            sources: sources, allowPartial: true)
    check("允许仅导出可用片段后只含可用句",
          partial.isExportable && partial.includesPartial && partial.includedCount == 1 && partial.requestedCount == 2
          && partial.ranges.map(\.segmentID) == ["seg1"])

    let replaced = AudioClipPlanner.makePlan(
        sentences: [present], sources: ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2, isReplaced: true)]
    )
    check("已替换原件被拒绝", !replaced.isExportable
          && replaced.issues.contains(.replacedSource(sentenceID: "seg1#r2#0", segmentID: "seg1")))

    let unavailable = AudioClipPlanner.makePlan(
        sentences: [present], sources: ["seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2, isAvailable: false)]
    )
    check("文件不存在视为缺失", !unavailable.isExportable
          && unavailable.issues.contains(.missingSource(sentenceID: "seg1#r2#0", segmentID: "seg1")))

    let oldRevision = sentence("seg1#r1#0", seg: "seg1", offset: 0, duration: 1)
    let mismatch = AudioClipPlanner.makePlan(sentences: [oldRevision], sources: sources)
    check("转写版本不一致被拒绝", !mismatch.isExportable
          && mismatch.issues.contains(.revisionMismatch(sentenceID: "seg1#r1#0", segmentID: "seg1")))

    let outOfBounds = sentence("seg1#r2#0", seg: "seg1", offset: 9.5, duration: 1.0)
    let oob = AudioClipPlanner.makePlan(sentences: [outOfBounds], sources: sources)
    check("越界区间被拒绝", !oob.isExportable
          && oob.issues.contains(.outOfBounds(sentenceID: "seg1#r2#0", segmentID: "seg1")))

    let edge = sentence("seg1#r2#0", seg: "seg1", offset: 9.0, duration: 1.03)
    let clamped = AudioClipPlanner.makePlan(sentences: [edge], sources: sources)
    check("容差内的句尾夹到媒体总时长", clamped.isExportable && clamped.ranges.first?.endSeconds == 10.0)

    let invalid = sentence("seg1#r2#0", seg: "seg1", offset: 0, duration: 0.001)
    let bad = AudioClipPlanner.makePlan(sentences: [invalid], sources: sources, allowPartial: true)
    check("无效时长给出 invalidRange 且不导出", !bad.isExportable
          && bad.issues.contains(.invalidRange(sentenceID: "seg1#r2#0")))

    let empty = AudioClipPlanner.makePlan(sentences: [present], selectedSentenceIDs: [], sources: sources)
    check("空选择不可导出", empty.ranges.isEmpty && !empty.isExportable && empty.requestedCount == 0)
}

// 5. 文件名不含话题内容，只含日期时间
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let date = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 32))!
    let name = AudioClipPlanner.defaultFileName(startedAt: date, timeZone: cal.timeZone)
    check("默认文件名 Athos_yyyyMMdd_HHmm_片段.m4a", name == "Athos_20261218_0932_片段.m4a", name)
}

// 9. 分享日期范围按选中句子与结束时间计算（review F12）
do {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 59, second: 58))!
    let cross = TranscriptSentence(
        id: "seg-a#r1#0", audioSegmentID: "seg-a", audioOffset: 0, audioDuration: 10,
        text: "跨午夜的一句", wallTime: late, isTimeEstimated: false, speaker: .me
    )
    check("跨午夜单句按结束时间跨日",
          AudioClipDateRange.crossesMidnight([cross], calendar: cal)
          && AudioClipDateRange.bounds([cross])?.end == late.addingTimeInterval(10))
    let noon = TranscriptSentence(
        id: "seg-a#r1#1", audioSegmentID: "seg-a", audioOffset: 20, audioDuration: 3,
        text: "中午的一句", wallTime: late.addingTimeInterval(12 * 3600), isTimeEstimated: false, speaker: .me
    )
    check("只按传入的选中句子计算范围",
          AudioClipDateRange.crossesMidnight([noon], calendar: cal) == false
          && AudioClipDateRange.bounds([]) == nil)
    let explicitEnd = TranscriptSentence(
        id: "seg-a#r1#2", audioSegmentID: "seg-a", audioOffset: 30, audioDuration: 2,
        text: "句尾独立映射", wallTime: late, wallEndTime: late.addingTimeInterval(30),
        isTimeEstimated: false, speaker: .me
    )
    check("优先使用句尾独立映射 wallEndTime",
          AudioClipDateRange.bounds([explicitEnd])?.end == late.addingTimeInterval(30)
          && AudioClipDateRange.crossesMidnight([explicitEnd], calendar: cal))
}

// 10. 历史无来源摘要转写：可阅读但禁止按旧转写区间裁剪（review R3-06）
do {
    let verifiedSentence = sentence("seg1#r2#0", seg: "seg1", offset: 0, duration: 1)
    let legacySentence = sentence("seg2#r2#0", seg: "seg2", offset: 1, duration: 1)
    let legacySource = AudioClipSource(
        segmentID: "seg2", mediaDuration: 10, revision: 2,
        sourceDigest: nil, isTranscriptVerified: false
    )
    let strict = AudioClipPlanner.makePlan(
        sentences: [legacySentence],
        sources: ["seg2": legacySource]
    )
    check("历史无来源摘要转写默认阻止导出",
          !strict.isExportable && strict.ranges.isEmpty
          && strict.issues.contains(.unverifiedTranscript(sentenceID: "seg2#r2#0", segmentID: "seg2")))
    check("历史无来源摘要问题提示重新转写",
          AudioClipIssue.unverifiedTranscript(sentenceID: "seg2#r2#0", segmentID: "seg2").message.contains("重新转写"))
    let partial = AudioClipPlanner.makePlan(
        sentences: [legacySentence, verifiedSentence],
        sources: [
            "seg1": AudioClipSource(segmentID: "seg1", mediaDuration: 10, revision: 2, isTranscriptVerified: true),
            "seg2": legacySource
        ],
        allowPartial: true
    )
    check("仅导出可用片段时不包含未校验转写的来源",
          partial.isExportable && partial.includedCount == 1
          && partial.ranges.map(\.segmentID) == ["seg1"]
          && partial.issues.contains(.unverifiedTranscript(sentenceID: "seg2#r2#0", segmentID: "seg2")))
}

print("---------------------------------------------")
if failures == 0 {
    print("全部通过（\(total) 项）")
} else {
    print("失败 \(failures) / \(total) 项")
    exit(1)
}
