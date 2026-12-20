import Foundation

// 会话内语义换题边界 + 手表自适应封存策略 纯逻辑回归
var checks = 0
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if ok {
        print("ok   \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail())")
    }
}

// MARK: - SessionTopicDetector

func sentence(_ index: Int, _ text: String, at start: TimeInterval, length: TimeInterval = 1.5) -> SessionTopicSentence {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    return SessionTopicSentence(
        id: "s\(index)",
        text: text,
        start: base.addingTimeInterval(start),
        end: base.addingTimeInterval(start + length),
        segmentID: "seg1"
    )
}

do {
    check("空输入：无边界、无范围",
          SessionTopicDetector.boundaries(in: []).isEmpty && SessionTopicDetector.ranges(in: []).isEmpty)

    let sameTopic = [
        sentence(0, "今天厨房出菜速度有点慢", at: 0),
        sentence(1, "厨房出菜慢是因为备菜不够", at: 3),
        sentence(2, "我们让厨房提前备菜提升出菜效率", at: 6),
        sentence(3, "后厨备菜先按昨天的销量准备", at: 9),
        sentence(4, "这样出菜速度应该会快一些", at: 12),
        sentence(5, "厨房出菜的问题明天再跟进", at: 15),
    ]
    check("同一话题连续说：不误切",
          SessionTopicDetector.boundaries(in: sameTopic).isEmpty
          && SessionTopicDetector.ranges(in: sameTopic) == [0..<6],
          "\(SessionTopicDetector.boundaries(in: sameTopic))")

    // 3 句（≥3 句、≥8 秒）后停顿 10 秒，换到完全无关的新话题，并继续说 2 句
    let pauseSwitch = [
        sentence(0, "门店周末营业额比上周高", at: 0),
        sentence(1, "周末客流主要来自家庭聚餐", at: 3),
        sentence(2, "营业额目标下周再上调一点", at: 6.6),
        sentence(3, "机票改签手续费怎么算", at: 18),
        sentence(4, "航班延误保险能不能报销", at: 21),
        sentence(5, "出差酒店发票记得开公司抬头", at: 24),
    ]
    let pauseBounds = SessionTopicDetector.boundaries(in: pauseSwitch)
    check("停顿≥8秒且词面不重合：切出新话题", pauseBounds.first?.sentenceIndex == 3,
          "\(pauseBounds)")
    check("切分范围覆盖全部句子且连续",
          SessionTopicDetector.ranges(in: pauseSwitch) == [0..<3, 3..<6],
          "\(SessionTopicDetector.ranges(in: pauseSwitch))")

    // 停顿很长但仍在说同一件事：不应切
    let pauseSame = [
        sentence(0, "门店周末营业额比上周高", at: 0),
        sentence(1, "周末营业额主要来自家庭聚餐", at: 3),
        sentence(2, "营业额目标下周再上调一点", at: 6),
        sentence(3, "周末营业额提升靠家庭聚餐套餐", at: 20),
        sentence(4, "下个月营业额目标继续上调", at: 23),
        sentence(5, "大家关注营业额和聚餐套餐", at: 26),
    ]
    check("停顿长但词面重合：不误切",
          SessionTopicDetector.boundaries(in: pauseSame).isEmpty,
          "\(SessionTopicDetector.boundaries(in: pauseSame))")

    // 提示语 + 词面不重合
    let cueSwitch = [
        sentence(0, "门店周末营业额比上周高", at: 0),
        sentence(1, "周末客流主要来自家庭聚餐", at: 3),
        sentence(2, "营业额目标下周再上调一点", at: 6.6),
        sentence(3, "接下来聊聊机票改签手续费", at: 9),
        sentence(4, "航班延误保险能不能报销", at: 12),
        sentence(5, "出差酒店发票记得开公司抬头", at: 15),
    ]
    let cueBounds = SessionTopicDetector.boundaries(in: cueSwitch)
    check("换题提示语：识别为话题边界", cueBounds.first?.sentenceIndex == 3,
          "\(cueBounds)")
    check("换题提示语：原因标注为提示语", cueBounds.first?.reason == "出现换题提示语",
          "\(cueBounds.first?.reason ?? "nil")")

    // 连续讲话（无停顿、无提示语）：前 4 句共 8.6 秒，后 3 句无关
    let continuous = [
        sentence(0, "门店周末营业额比上周高", at: 0, length: 2.0),
        sentence(1, "周末客流主要来自家庭聚餐", at: 2.2, length: 2.0),
        sentence(2, "营业额目标下周再上调一点", at: 4.4, length: 2.0),
        sentence(3, "营业额提升靠套餐和会员活动", at: 6.6, length: 2.0),
        sentence(4, "航班延误保险能不能报销", at: 8.8, length: 2.0),
        sentence(5, "航班延误险怎么报销", at: 11.0, length: 2.0),
        sentence(6, "出差酒店发票开公司抬头", at: 13.2, length: 2.0),
    ]
    let lines = SessionTopicDetector.boundaries(in: continuous)
    check("连续讲话无停顿：也能检测到换题", lines.first?.sentenceIndex == 4,
          "\(lines)")

    // 旧话题只有 7.5 秒（不足 8 秒）：不能在第 3 句后提前切，至少要满足最短时长后才允许切
    let shortOld = [
        sentence(0, "门店周末营业额比上周高", at: 0),
        sentence(1, "周末客流主要来自家庭聚餐", at: 3),
        sentence(2, "营业额目标下周再上调一点", at: 6),
        sentence(3, "机票改签手续费怎么算", at: 18),
        sentence(4, "航班延误保险能不能报销", at: 21),
        sentence(5, "出差酒店发票记得开公司抬头", at: 24),
    ]
    let shortOldBounds = SessionTopicDetector.boundaries(in: shortOld)
    check("旧话题不足 8 秒：不在第 3 句后提前切",
          shortOldBounds.first?.sentenceIndex != 3 && (shortOldBounds.first.map { $0.sentenceIndex >= 4 } ?? true)
          ,
          "\(shortOldBounds)")

    // 提示语出现在第二句候选里，不能把切点提前到前一句（上一句仍是旧话题）
    let cueNext = [
        sentence(0, "门店周末营业额比上周高", at: 0),
        sentence(1, "周末客流主要来自家庭聚餐", at: 3),
        sentence(2, "营业额目标下周再上调一点", at: 6.6),
        sentence(3, "机票改签手续费怎么算", at: 9),
        sentence(4, "接下来聊聊航班延误保险", at: 12),
        sentence(5, "出差酒店发票开公司抬头", at: 15),
    ]
    let cueNextBounds = SessionTopicDetector.boundaries(in: cueNext)
    check("提示语只看切点那一句：提示语在第二句候选时切点落在它自己，不提前到前一句",
          cueNextBounds.first?.sentenceIndex == 4,
          "\(cueNextBounds)")

    // 三句不足 8 秒：受最短话题时长约束，不切
    let tooShort = [
        sentence(0, "门店周末营业额比上周高", at: 0, length: 1),
        sentence(1, "周末客流来自家庭聚餐", at: 1.2, length: 1),
        sentence(2, "营业额目标下周上调", at: 2.4, length: 1),
        sentence(3, "换个话题聊聊机票改签", at: 3.6, length: 1),
        sentence(4, "航班延误保险报销", at: 4.8, length: 1),
    ]
    check("话题不足 8 秒：不切",
          SessionTopicDetector.boundaries(in: tooShort).isEmpty,
          "\(SessionTopicDetector.boundaries(in: tooShort))")

    // 句子太少（< 6 句）直接返回空
    check("句子数不足：不检测",
          SessionTopicDetector.boundaries(in: Array(pauseSwitch.prefix(5))).isEmpty
          && SessionTopicDetector.ranges(in: Array(pauseSwitch.prefix(5))) == [0..<5])

    // 词面特征
    let tokens = SessionTopicDetector.tokens(in: "We should Check Menu 出菜速度 OK")
    check("分词：英文转小写并保留长度≥2的词",
          tokens.contains("we") && tokens.contains("should") && tokens.contains("check") && tokens.contains("menu")
          && tokens.contains("ok"),
          "\(tokens)")
    check("分词：中文保留二字组与单字", tokens.contains("出菜") && tokens.contains("菜速") && tokens.contains("速"),
          "\(tokens)")
    check("分词：停用词二元组「我们」「这个」不进入特征",
          !tokens.contains("我们") && !tokens.contains("这个"),
          "\(tokens)")
}

// MARK: - SegmentRotationPolicy（手表自适应封存）

do {
    let legacy = SonicGateConfig()
    check("默认配置：自适应关闭、上限 600 秒", !legacy.adaptiveSealEnabled && legacy.maxSegmentSeconds == 600)
    check("默认配置：不足硬上限不封存",
          SegmentRotationPolicy.decide(wallSeconds: 599, recordedSeconds: 300, silenceSeconds: 60, config: legacy) == .keep)
    check("默认配置：到硬上限封存",
          SegmentRotationPolicy.decide(wallSeconds: 600, recordedSeconds: 300, silenceSeconds: 0, config: legacy) == .seal)

    var adaptive = SonicGateConfig()
    adaptive.adaptiveSealEnabled = true
    adaptive.maxSegmentSeconds = 180
    adaptive.softTargetRecordedSeconds = 75
    adaptive.naturalPauseSeconds = 3
    adaptive.silenceSealSeconds = 45
    adaptive.minimumSealContentSeconds = 3

    check("自适应：有效录音未达软目标且无停顿 → 继续录",
          SegmentRotationPolicy.decide(wallSeconds: 60, recordedSeconds: 74.9, silenceSeconds: 2, config: adaptive) == .keep)
    check("自适应：达软目标但停顿不足 3 秒 → 等自然停顿",
          SegmentRotationPolicy.decide(wallSeconds: 90, recordedSeconds: 80, silenceSeconds: 2.9, config: adaptive) == .keep)
    check("自适应：达软目标且自然停顿 3 秒 → 封存",
          SegmentRotationPolicy.decide(wallSeconds: 90, recordedSeconds: 80, silenceSeconds: 3, config: adaptive) == .seal)
    check("自适应：内容太短遇静默不封存",
          SegmentRotationPolicy.decide(wallSeconds: 50, recordedSeconds: 2.9, silenceSeconds: 46, config: adaptive) == .keep)
    check("自适应：有足够内容持续静默 44 秒 → 继续等",
          SegmentRotationPolicy.decide(wallSeconds: 50, recordedSeconds: 4, silenceSeconds: 44, config: adaptive) == .keep)
    check("自适应：有足够内容持续静默 45 秒 → 封存",
          SegmentRotationPolicy.decide(wallSeconds: 50, recordedSeconds: 4, silenceSeconds: 45, config: adaptive) == .seal)
    check("自适应：一直说话到 180 秒硬上限 → 必须封存",
          SegmentRotationPolicy.decide(wallSeconds: 180, recordedSeconds: 170, silenceSeconds: 0, config: adaptive) == .seal)
    check("非法负数输入：不封存",
          SegmentRotationPolicy.decide(wallSeconds: -1, recordedSeconds: 10, silenceSeconds: 10, config: adaptive) == .keep
          && SegmentRotationPolicy.decide(wallSeconds: 10, recordedSeconds: -1, silenceSeconds: 10, config: adaptive) == .keep
          && SegmentRotationPolicy.decide(wallSeconds: 10, recordedSeconds: 10, silenceSeconds: -1, config: adaptive) == .keep)
    check("自适应：硬上限 180 秒才切，不再固定 10 分钟",
          SegmentRotationPolicy.decide(wallSeconds: 179.9, recordedSeconds: 179.9, silenceSeconds: 0, config: adaptive) == .keep
          && SegmentRotationPolicy.decide(wallSeconds: 180, recordedSeconds: 180, silenceSeconds: 0, config: adaptive) == .seal)
}

print("---------------------------------------------")
print("检查 \(checks) 项，失败 \(failures) 项")
if failures > 0 { exit(1) }
