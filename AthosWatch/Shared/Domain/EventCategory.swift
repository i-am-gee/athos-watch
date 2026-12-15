import Foundation

/// 当日事件的分类标签（工作 / 学习 / 生活 / 其他），只按关键词粗分。
///
/// 规则写在这里而不是界面里，一是 `make promises` 能直接断言，
/// 二是以后要换成模型分类时只动这一处。命中多个类别时取命中词最多的；
/// 平手按 rules 的顺序（工作 → 学习 → 生活）。
enum EventCategory: String, CaseIterable {
    case work
    case study
    case life
    case other

    var label: String {
        switch self {
        case .work: return "工作"
        case .study: return "学习"
        case .life: return "生活"
        case .other: return "其他"
        }
    }

    /// SF Symbol 名，界面直接用
    var symbol: String {
        switch self {
        case .work: return "briefcase.fill"
        case .study: return "book.fill"
        case .life: return "cup.and.saucer.fill"
        case .other: return "checkmark.seal.fill"
        }
    }

    static let rules: [(EventCategory, [String])] = [
        (.work, [
            "报价", "合同", "周报", "运营", "客户", "电话", "会议", "开会", "版本", "方案",
            "项目", "汇报", "老板", "领导", "经理", "总监", "同事", "邮件", "需求", "上线",
            "发版", "发布", "审批", "预算", "数据", "报表", "复盘", "对接", "供应商", "招聘",
            "面试", "材料", "排期", "评审", "工单"
        ]),
        (.study, [
            "英语", "课", "考试", "复习", "论文", "读书", "看书", "笔记", "作业", "练习",
            "演讲", "备考", "学习", "培训"
        ]),
        (.life, [
            "妈", "爸", "老婆", "老公", "孩子", "女儿", "儿子", "家", "饭", "吃", "体检",
            "医院", "医生", "药", "旅行", "机票", "酒店", "快递", "搬家", "生日", "礼物",
            "超市", "运动", "跑步", "健身", "睡觉", "洗衣", "打扫", "维生素", "牛奶", "行李",
            "看牙", "理发"
        ]),
    ]

    static func classify(_ text: String) -> EventCategory {
        var best: (category: EventCategory, hits: Int)?
        for (category, words) in rules {
            let hits = words.reduce(0) { $0 + (text.contains($1) ? 1 : 0) }
            if hits > 0, hits > (best?.hits ?? 0) {
                best = (category, hits)
            }
        }
        return best?.category ?? .other
    }
}
