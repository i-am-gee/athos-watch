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

var calendar = Calendar(identifier: .gregorian)
calendar.locale = Locale(identifier: "zh_CN")
calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 0))!
let t930 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 30))!

func sentence(id: String, text: String, offset: Double, duration: Double = 5, estimated: Bool = false) -> TranscriptSentence {
    TranscriptSentence(
        id: id, audioSegmentID: "seg", audioOffset: offset, audioDuration: duration,
        text: text, wallTime: t930.addingTimeInterval(offset),
        isTimeEstimated: estimated, speaker: .unknown
    )
}
func action(_ text: String, deadline: String? = nil, manual: Bool = false, edited: Bool = false, id: String? = nil) -> ResolvedActionItem {
    ResolvedActionItem(
        id: id ?? "action-\(text)", localID: nil, topicID: "topic-1", text: text,
        originalText: text, deadlineText: deadline, isEdited: edited, isManual: manual,
        linkedCommitmentID: nil, pendingCommandID: nil, needsRelink: false,
        evidenceSentenceIDs: [id ?? "s1"], sourceActionID: id
    )
}

// 1. 整理稿保守清理：不改事实
do {
    check("中文间空格移除", TranscriptTextQuality.normalizeDisplay("今天 我们 讨论 预算") == "今天我们讨论预算。")
    check("重复标点合并", TranscriptTextQuality.normalizeDisplay("好的，，，明天见！！！") == "好的，明天见！")
    check("标点前空格移除", TranscriptTextQuality.normalizeDisplay("金额是 500 元 ，对吗 ？") == "金额是 500 元，对吗？")
    check("英文单词内部不被拆开", TranscriptTextQuality.normalizeDisplay("用 SwiftUI 做界面") == "用 SwiftUI 做界面。")
    check("数字与百分比保留", TranscriptTextQuality.normalizeDisplay("增长 12.5% 到 30%") == "增长 12.5% 到 30%。")
    check("空文本仍为空", TranscriptTextQuality.normalizeDisplay("  \n ") == "")
    check("已有句末标点不重复添加", TranscriptTextQuality.normalizeDisplay("就这样。") == "就这样。")
    check("事实保护：数字丢失判失败", !TranscriptTextQuality.preservesKeyFacts(source: "预算是 1200 元", display: "预算是元"))
    check("事实保护：否定词丢失判失败", !TranscriptTextQuality.preservesKeyFacts(source: "明天不要发给他", display: "明天发给他"))
    check("事实保护：货币金额保留", TranscriptTextQuality.preservesKeyFacts(source: "费用 ¥500 下周转", display: "费用 ¥500 下周转。"))
    check("事实保护：标点空格变化不影响", TranscriptTextQuality.preservesKeyFacts(source: "3 个 方案", display: "3个方案。"))
}

// 2. 文档结构与渲染
let messy = sentence(id: "seg#r1#0", text: " 今天 我们 过了一遍 预算 ， 总额 1200 元 ， 不要 超支 ", offset: 0)
let second = sentence(id: "seg#r1#1", text: "下周一 前 把 方案 发给 小王", offset: 60, estimated: true)
let topic = TopicDisplayItem(
    id: "topic-1", order: 0, title: "预算与下周一方案",
    summary: "聊了预算上限和交付方案", startAt: t930, endAt: t930.addingTimeInterval(60),
    sentences: [messy, second], actionItems: [], speakers: []
)

do {
    let doc = TopicTranscriptBuilder.make(
        topic: topic, day: day,
        actions: [action("把预算表发给小王", deadline: "下周一", edited: true), action("自己记一条", manual: true)],
        isPartial: true, completenessNotes: ["有一段录音缺片"], calendar: calendar
    )
    check("整理稿标题来自话题", doc.title == "预算与下周一方案")
    check("日期行包含日期与时间", doc.dateLine.contains("2026年12月18日") && doc.dateLine.contains("09:30"))
    check("摘要单独保留", doc.summary == "聊了预算上限和交付方案")
    check("段落保留全部句子", doc.paragraphs.count == 2)
    check("段落展示文本已清理空格", doc.paragraphs[0].displayText == "今天我们过了一遍预算，总额 1200 元，不要超支。")
    check("段落保留时间标签", doc.paragraphs[0].timeLabel == "09:30" && doc.paragraphs[1].timeLabel == "09:31")
    check("估算时间标记保留", doc.paragraphs[1].isEstimated == true)
    check("整理稿包含主要分节", {
        let text = doc.rendered(mode: .organized)
        return text.contains("内容摘要") && text.contains("主要内容") && text.contains("后续事项")
            && text.contains("我的补充") && text.contains("由 Athos 根据本机转写整理")
    }())
    check("整理稿保留原话时间与内容", {
        let text = doc.rendered(mode: .organized)
        return text.contains("[09:30] 今天我们过了一遍预算") && text.contains("（时间估算）")
    }())
    check("待办标注期限与已修改", {
        let text = doc.rendered(mode: .organized)
        return text.contains("• 把预算表发给小王（期限：下周一）（已修改）")
    }())
    check("手动记录归入我的补充", doc.userNotes.count == 1 && doc.userNotes.first?.text == "自己记一条")
    check("部分转写提示保留", doc.rendered(mode: .organized).contains("基于部分转写内容可能不完整")
          || doc.rendered(mode: .organized).contains("基于部分转写内容，可能不完整。"))
    check("完整性提示保留", doc.rendered(mode: .organized).contains("有一段录音缺片"))

    let raw = doc.rendered(mode: .raw)
    check("原始转写不含整理摘要", !raw.contains("内容摘要") && raw.contains("原始转写"))
    check("原始转写逐字保留原句", raw.contains("今天 我们 过了一遍 预算 ， 总额 1200 元 ， 不要 超支"))
    check("原始转写不给句子加句号", raw.contains("下周一 前 把 方案 发给 小王"))
    check("整理稿与原始转写不同", raw != doc.rendered(mode: .organized))
}

// 3. 无待办 / 无摘要 / 空句子
do {
    let plain = TopicDisplayItem(
        id: "topic-2", order: 0, title: "闲聊", summary: "",
        startAt: t930, endAt: t930.addingTimeInterval(10),
        sentences: [sentence(id: "seg#r1#2", text: "", offset: 0)], actionItems: [], speakers: []
    )
    let doc = TopicTranscriptBuilder.make(topic: plain, day: day, actions: [], isPartial: false, calendar: calendar)
    check("空白句子被跳过", doc.paragraphs.isEmpty)
    let text = doc.rendered(mode: .organized)
    check("无原话给出占位", text.contains("（暂无可用原话）"))
    check("无摘要时不输出内容摘要", !text.contains("内容摘要"))
    check("无待办时不输出后续事项", !text.contains("后续事项") && !text.contains("我的补充"))
    check("非部分转写不附部分提示", !text.contains("基于部分转写"))
}

// 4. 只有手工待办时也有「我的补充」
do {
    let doc = TopicTranscriptBuilder.make(
        topic: topic, day: day, actions: [action("自己记一条", manual: true)],
        isPartial: false, calendar: calendar
    )
    check("仅手工待办仍有后续分节", !doc.actions.isEmpty == false && doc.hasActions)
    let text = doc.rendered(mode: .organized)
    check("手工待办不进入生成待办", !text.contains("后续事项") && text.contains("我的补充"))
    check("手工待办不标注已修改", doc.userNotes.first?.annotatedText == "自己记一条")
}

// 5. 合成对照语料（30+ 组）：覆盖数字、否定、相对日期、专有术语、混合语言、重复与空白异常
// 每条同时断言：整理稿展示文本符合预期 + 关键事实 100% 保留 + 原话逐字可追溯（sourceText 不被改写）
struct CorpusCase {
    let category: String
    let raw: String
    let expected: String
}
let corpus: [CorpusCase] = [
    CorpusCase(category: "数字", raw: "预算 是 1200 元", expected: "预算是 1200 元。"),
    CorpusCase(category: "数字", raw: "增长 12.5% 到 30%", expected: "增长 12.5% 到 30%。"),
    CorpusCase(category: "金额", raw: "费用 ¥500 下周转", expected: "费用 ¥500 下周转。"),
    CorpusCase(category: "金额", raw: "预算 1,200 元 含税", expected: "预算 1,200 元含税。"),
    CorpusCase(category: "日期", raw: "明天下午 3 点 开会", expected: "明天下午 3 点开会。"),
    CorpusCase(category: "日期", raw: "下午 4:30 前 回复", expected: "下午 4:30 前回复。"),
    CorpusCase(category: "日期", raw: "周三 之前 完成 3 个 页面", expected: "周三之前完成 3 个页面。"),
    CorpusCase(category: "日期", raw: "下周 一 前 把 方案 发给 小王", expected: "下周一前把方案发给小王。"),
    CorpusCase(category: "否定", raw: "不要 把 密码 发出去", expected: "不要把密码发出去。"),
    CorpusCase(category: "否定", raw: "没 确认 之前 别 提交", expected: "没确认之前别提交。"),
    CorpusCase(category: "否定", raw: "不，不是 这个 意思", expected: "不，不是这个意思。"),
    CorpusCase(category: "否定", raw: "没有 问题 就 这样", expected: "没有问题就这样。"),
    CorpusCase(category: "否定", raw: "重启 服务 不要 超过 5 分钟", expected: "重启服务不要超过 5 分钟。"),
    CorpusCase(category: "术语", raw: "联系 王总 确认 KPI", expected: "联系王总确认 KPI。"),
    CorpusCase(category: "术语", raw: "Qwen3-4B 在 本机 运行", expected: "Qwen3-4B 在本机运行。"),
    CorpusCase(category: "术语", raw: "合同 编号 A-1024 的 附件", expected: "合同编号 A-1024 的附件。"),
    CorpusCase(category: "术语", raw: "张经理 确认 过 这个 报价", expected: "张经理确认过这个报价。"),
    CorpusCase(category: "术语", raw: "他 说 没问题 ， 但 我 没 答应", expected: "他说没问题，但我没答应。"),
    CorpusCase(category: "混排", raw: "先用 SwiftUI 做界面", expected: "先用 SwiftUI 做界面。"),
    CorpusCase(category: "混排", raw: "把 PDF 和 Excel 发到邮箱", expected: "把 PDF 和 Excel 发到邮箱。"),
    CorpusCase(category: "混排", raw: "API 的 SLA 是 99.9%", expected: "API 的 SLA 是 99.9%。"),
    CorpusCase(category: "混排", raw: "响 应 时间 小于 200ms", expected: "响应时间小于 200ms。"),
    CorpusCase(category: "混排", raw: "用 50% 的 预算 买 服务器", expected: "用 50% 的预算买服务器。"),
    CorpusCase(category: "重复标点", raw: "好的，，，明天见！！！", expected: "好的，明天见！"),
    CorpusCase(category: "重复标点", raw: "金额是 500 元 ，对吗 ？", expected: "金额是 500 元，对吗？"),
    CorpusCase(category: "重复标点", raw: "这 是 什么 。。 意思？？", expected: "这是什么。意思？"),
    CorpusCase(category: "空白异常", raw: "今天 我们 过了一遍 预算 ， 总额 1200 元", expected: "今天我们过了一遍预算，总额 1200 元。"),
    CorpusCase(category: "空白异常", raw: "用  两个  空格", expected: "用两个空格。"),
    CorpusCase(category: "重复表达", raw: "那 那 个 方案", expected: "那那个方案。"),
    CorpusCase(category: "重复表达", raw: "真 的 真的 很 重要", expected: "真的真的很重要。"),
    CorpusCase(category: "重复表达", raw: "这 个 方案 还要 再 讨论 一次", expected: "这个方案还要再讨论一次。"),
    CorpusCase(category: "数字", raw: "大概 3—5 天", expected: "大概 3—5 天。")
]
var corpusExpectedPass = 0
var corpusFactsPass = 0
var corpusTracePass = 0
for (index, item) in corpus.enumerated() {
    let display = TranscriptTextQuality.normalizeDisplay(item.raw)
    if display == item.expected { corpusExpectedPass += 1 } else {
        print("  FAIL  语料[\(index)] \(item.category) 期望「\(item.expected)」实际「\(display)」")
    }
    if TranscriptTextQuality.preservesKeyFacts(source: item.raw, display: display) {
        corpusFactsPass += 1
    } else {
        print("  FAIL  语料[\(index)] 关键事实保护失败：\(item.raw)")
    }
    let s = sentence(id: "seg#r1#\(index)", text: item.raw, offset: Double(index))
    let t = TopicDisplayItem(
        id: "topic-corpus-\(index)", order: index, title: item.category, summary: "",
        startAt: t930, endAt: t930, sentences: [s], actionItems: [], speakers: []
    )
    let d = TopicTranscriptBuilder.make(topic: t, day: day, actions: [], isPartial: false, calendar: calendar)
    let p = d.paragraphs.first
    let ok = p?.sourceSentenceIDs == [s.id] && p?.sourceText == item.raw && p?.displayText == display
        && d.rendered(mode: .raw).contains(item.raw)
    if ok { corpusTracePass += 1 } else {
        print("  FAIL  语料[\(index)] 来源追溯失败：\(item.raw)")
    }
}
check("合成语料 32 组：整理文本全部符合预期", corpusExpectedPass == corpus.count, "通过 \(corpusExpectedPass)/\(corpus.count)")
check("合成语料：关键事实保护 100%", corpusFactsPass == corpus.count, "通过 \(corpusFactsPass)/\(corpus.count)")
check("合成语料：引语来源追溯 100%", corpusTracePass == corpus.count, "通过 \(corpusTracePass)/\(corpus.count)")

// 6. 窗口重叠去重（TranscriptMerge）与真实强调保留
do {
    func p(_ text: String, _ start: Double, _ duration: Double = 2) -> ParagraphGrouper.Sentence {
        ParagraphGrouper.Sentence(text: text, start: start, duration: duration)
    }
    let primary = [p("我们下周一上午十点开会", 0), p("讨论门店试点名单", 3)]
    let overlap = [p("我们下周一上午十点开会", 0.1), p("记得带上报价单", 4)]
    let merged = TranscriptMerge.merge(primary: primary, supplement: overlap)
    check("窗口重叠重复片段被消除", merged.filter { $0.text.contains("下周一上午十点开会") }.count == 1,
          "实际 \(merged.map(\.text))")
    check("重叠之外的新内容被保留", merged.contains { $0.text.contains("记得带上报价单") })
    let emphasis = TranscriptMerge.merge(
        primary: [p("好的", 10, 1)],
        supplement: [p("好的", 15, 1)]
    )
    check("不同时间的真实强调重复不被误删", emphasis.count == 2, "\(emphasis.count) 句")
}

// 7. 长文本整理前后对照（10 组；断言可读性约束并供人工复核）
struct LongSample {
    let raw: String
}
let longSamples: [LongSample] = [
    LongSample(raw: "今天 我们 先 过 一下 这个 季度 的 预算 ， 市场 费用 大概 是 12 万 ， 研发 那边 是 35 万 ， 不能 超过 这个 数"),
    LongSample(raw: "张经理 说 下周一 上午 十点 在 会议室 二 讨论 门店 试点 名单 ， 最好 周五 之前 把 初稿 发 到 群里"),
    LongSample(raw: "这个 方案 我们 已经 改 了 三 版 了 ， 客户 还是 不 太 满意 ， 主要 是 交付 时间 和 报价 都 要 再 谈"),
    LongSample(raw: "提醒 大家 一下 ， 报销 单 最晚 在 本月 25 号 前 提交 ， 过期 就 不能 走 这个 季度 的 账 了"),
    LongSample(raw: "昨天 和 供应商 开 了 会 ， 他们 答应 在 12 月 20 日 前 把 样品 寄 到 公司 ， 运费 由 他们 承担"),
    LongSample(raw: "这个 接口 的 响应 时间 现在 是 200ms 左右 ， 我们 希望 能 压 到 100ms 以内 ， 同时 不能 影响 稳定性"),
    LongSample(raw: "小王 你 负责 联系 客户 确认 需求 ， 小李 你 把 测试 报告 整理 好 ， 周四 下午 我们 一起 对 一下 进度"),
    LongSample(raw: "我 觉得 这个 风险 还是 要 提前 说 清楚 ， 如果 审批 没 过 ， 整个 项目 的 上线 时间 都 要 往后 推"),
    LongSample(raw: "关于 新 员工 的 培训 安排 ， 第一 周 主要 是 熟悉 系统 和 流程 ， 第二 周 再 分配 具体 的 项目 任务"),
    LongSample(raw: "上次 提到 的 那个 报价 问题 ， 我们 跟 财务 核对 过 了 ， 确实 是 少 算 了 一项 安装 费用 ， 需要 重新 报 价")
]
var longFactsPass = 0
var longReadablePass = 0
for (index, sample) in longSamples.enumerated() {
    let display = TranscriptTextQuality.normalizeDisplay(sample.raw)
    if TranscriptTextQuality.preservesKeyFacts(source: sample.raw, display: display) { longFactsPass += 1 }
    let noDoubleSpace = !display.contains("  ")
    let chineseAdjacentSpace = display.range(of: #"(?<=[\u4e00-\u9fff])[ \t]+(?=[\u4e00-\u9fff])"#, options: .regularExpression) == nil
    let endsProperly = ["。", "！", "？"].contains(String(display.suffix(1)))
    let compactEnough = display.count <= sample.raw.count + 1 && display.count >= sample.raw.count * 55 / 100
    if noDoubleSpace && chineseAdjacentSpace && endsProperly && compactEnough { longReadablePass += 1 }
    print("  L\(index + 1) 原始(\(sample.raw.count)字)：\(sample.raw)")
    print("  L\(index + 1) 整理(\(display.count)字)：\(display)")
}
check("长文本 10 组：关键事实全部保留", longFactsPass == longSamples.count, "通过 \(longFactsPass)/\(longSamples.count)")
check("长文本 10 组：可读性约束全部满足（无多余空格/句末规范/长度不膨胀）", longReadablePass == longSamples.count,
      "通过 \(longReadablePass)/\(longSamples.count)")

// 8. 整理稿与原始转写分离（语料样本也成立）
do {
    let raw = "今天 我们 过了一遍 预算 ， 总额 1200 元"
    let s = sentence(id: "seg#r1#99", text: raw, offset: 0)
    let t = TopicDisplayItem(id: "topic-sep", order: 0, title: "预算", summary: "",
                             startAt: t930, endAt: t930, sentences: [s], actionItems: [], speakers: [])
    let d = TopicTranscriptBuilder.make(topic: t, day: day, actions: [action("把预算表发给小王")],
                                        isPartial: false, calendar: calendar)
    let organized = d.rendered(mode: .organized)
    let rawText = d.rendered(mode: .raw)
    check("整理稿不改写原始转写样本", rawText.contains(raw) && !rawText.contains("今天我们过了一遍预算"))
    check("整理稿正文包含整理后的展示句", organized.contains("今天我们过了一遍预算，总额 1200 元。"))
    check("整理稿不新增无来源事实（正文与待办的事实词均来自原文）", {
        let factsSource = Set(TranscriptTextQuality.keyFactTokens(raw + "把预算表发给小王"))
        let body = d.paragraphs.map(\.displayText).joined()
            + d.actions.map(\.text).joined() + d.userNotes.map(\.text).joined()
        let factsOrganized = Set(TranscriptTextQuality.keyFactTokens(body))
        return factsOrganized.isSubset(of: factsSource)
    }())
}

// 9. 文字稿预览来源签名（review R03）
do {
    let s1 = sentence(id: "seg#r1#0", text: "周五前确认名单", offset: 0)
    let s2 = sentence(id: "seg#r1#1", text: "周二下午过流程", offset: 6)
    let t = TopicDisplayItem(id: "topic-sig", order: 0, title: "名单与流程", summary: "确认名单与流程",
                             startAt: t930, endAt: t930.addingTimeInterval(20),
                             sentences: [s1, s2], actionItems: [], speakers: [])
    let act = action("周五前发出名单", deadline: "周五")
    let src: [String: AudioClipSource] = ["seg": AudioClipSource(segmentID: "seg", mediaDuration: 30, revision: 1, sourceDigest: "dig-1", isAvailable: true, isReplaced: false, isTranscriptVerified: true)]
    func sig(_ topic: TopicDisplayItem = t, actions: [ResolvedActionItem] = [act], partial: Bool = false,
             notes: [String] = [], sources: [String: AudioClipSource] = src) -> String {
        TopicTranscriptSourceSignature.make(topic: topic, day: day, actions: actions,
                                            isPartial: partial, notes: notes, sources: sources, calendar: calendar)
    }
    let base = sig()
    check("文字稿来源签名稳定", base == sig())
    let changedText = TopicDisplayItem(id: t.id, order: 0, title: t.title, summary: t.summary,
                                       startAt: t.startAt, endAt: t.endAt,
                                       sentences: [sentence(id: "seg#r1#0", text: "周五前确认最终名单", offset: 0), s2],
                                       actionItems: [], speakers: [])
    check("原话变化使签名变化", base != sig(changedText))
    let changedMedia = ["seg": AudioClipSource(segmentID: "seg", mediaDuration: 30, revision: 2, sourceDigest: "dig-1", isAvailable: true, isReplaced: false, isTranscriptVerified: true)]
    check("转写版本变化使签名变化", base != sig(sources: changedMedia))
    let replacedMedia = ["seg": AudioClipSource(segmentID: "seg", mediaDuration: 30, revision: 1, sourceDigest: "dig-1", isAvailable: true, isReplaced: true, isTranscriptVerified: true)]
    check("录音被替换使签名变化", base != sig(sources: replacedMedia))
    check("待办编辑变化使签名变化", base != sig(actions: [action("周五前发出最终名单", deadline: "周五", edited: true)]))
    check("部分转写标记变化使签名变化", base != sig(partial: true))
    check("补充提示变化使签名变化", base != sig(notes: ["有一段录音缺片"]))
    check("缺少来源记录也使签名变化", base != sig(sources: [:]))
}

print("---------------------------------------------")
print(failed == 0 ? "全部通过（\(passed) 项）" : "失败 \(failed) / \(passed + failed) 项")
exit(failed == 0 ? 0 : 1)
