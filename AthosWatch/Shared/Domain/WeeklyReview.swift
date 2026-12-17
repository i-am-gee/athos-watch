import Foundation

/// 每周复盘。核心原则：只统计能回到原话的事实，不做情绪化总结。
///
/// 统一统计范围：只统计**本人**、**有效**（进行中或已完成）的承诺。
/// 历史待确认、对方请求、已移除、被修订取代的条目都不进入任何指标或原话清单。
struct WeeklyReview {

    struct Metrics {
        /// 本周答应（本周创建的有效本人承诺）
        var created: Int = 0
        /// 答应时就没有截止时间的（originDue == nil）
        var createdWithoutDue: Int = 0
        /// 本周创建、后来真实改过日期的承诺数（按 `.dueChanged` 修订时间统计）
        var rescheduled: Int = 0
        /// 其中「一开始就没定时间」的
        var rescheduledFromNoDue: Int = 0
        /// 本周完成的有效本人承诺（含没有截止时间的）
        var done: Int = 0
        /// 其中超过截止时间才完成的
        var doneLate: Int = 0
        var topCounterparty: (name: String, count: Int)?

        var noDueRate: Double {
            created == 0 ? 0 : Double(createdWithoutDue) / Double(created)
        }

        /// 没定时间的承诺后来被改掉的比例——这是「当场定下时间」的最强论据
        var churnAfterNoDue: Double {
            createdWithoutDue == 0 ? 0 : Double(rescheduledFromNoDue) / Double(createdWithoutDue)
        }
    }

    let weekStart: Date
    let weekEnd: Date
    let metrics: Metrics

    static func compute(
        commitments: [Commitment],
        weekOf reference: Date,
        calendar: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
            c.firstWeekday = 2
            return c
        }()
    ) -> WeeklyReview {
        let weekday = calendar.component(.weekday, from: reference)
        let daysFromMonday = (weekday == 1) ? 6 : weekday - 2
        let startOfDay = calendar.startOfDay(for: reference)
        let start = calendar.date(byAdding: .day, value: -daysFromMonday, to: startOfDay) ?? startOfDay
        let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start

        var metrics = Metrics()
        var counterparties: [String: Int] = [:]

        // 所有指标共用同一范围：本人、有效（active / done）。
        let validMine = commitments.filter {
            $0.promisor.isMe && ($0.status == .active || $0.status == .done)
        }

        for commitment in validMine {
            let createdInWeek = commitment.createdAt >= start && commitment.createdAt < end
            if createdInWeek {
                metrics.created += 1
                if !commitment.hadDueAtCreation { metrics.createdWithoutDue += 1 }
                if let name = commitment.promisee {
                    counterparties[name, default: 0] += 1
                }
                // 真实改期看修订记录，不看 updatedAt（完成等操作也会改 updatedAt）。
                let realReschedulesInWeek = commitment.revisions.contains { revision in
                    guard case .dueChanged = revision.change, revision.isReversed != true else { return false }
                    return revision.at >= start && revision.at < end
                }
                if realReschedulesInWeek {
                    metrics.rescheduled += 1
                    if !commitment.hadDueAtCreation { metrics.rescheduledFromNoDue += 1 }
                }
            }

            if commitment.status == .done, commitment.updatedAt >= start, commitment.updatedAt < end {
                metrics.done += 1
                if let due = commitment.due, commitment.updatedAt > due { metrics.doneLate += 1 }
            }
        }

        metrics.topCounterparty = counterparties.max { $0.value < $1.value }.map { ($0.key, $0.value) }

        return WeeklyReview(weekStart: start, weekEnd: end, metrics: metrics)
    }

    /// 一句话结论。数字为零时也要说实话，不要为了好看编一句。
    var headline: String {
        if metrics.created > 0 {
            var text = "本周答应了 \(metrics.created) 件事，完成了 \(metrics.done) 件。"
            if metrics.createdWithoutDue > 0 {
                text += "其中 \(metrics.createdWithoutDue) 件答应时没定时间"
                if metrics.rescheduledFromNoDue > 0 {
                    text += "，后来有 \(metrics.rescheduledFromNoDue) 件改了日期"
                }
                text += "。"
            }
            return text
        }
        if metrics.done > 0 {
            return "本周完成了 \(metrics.done) 件以前答应的事。"
        }
        return "本周还没有记到明确承诺。"
    }

    /// 基于数据的建议，只在数据足够时才说。
    var advice: String? {
        guard metrics.createdWithoutDue > 0 else { return nil }
        return "下次答应时，可以顺手说清交付时间。"
    }
}
