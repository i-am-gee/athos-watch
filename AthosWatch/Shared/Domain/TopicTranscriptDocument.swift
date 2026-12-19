import Foundation

/// 话题文字稿的纯逻辑构建与可验证文本整理。
///
/// 原始转写永远保留原文；整理稿只做确定性的格式/标点/断句清理与分节，
/// 不新增事实、不改写金额/日期/数量/否定词，未知说话人不冒充「我」或具体姓名。

public enum TopicTranscriptMode: String, CaseIterable, Identifiable {
    case organized = "整理稿"
    case raw = "原始转写"

    public var id: String { rawValue }
}

public struct TopicTranscriptParagraph: Equatable {
    public let sourceSentenceIDs: [String]
    public let sourceText: String
    public let displayText: String
    public let timeLabel: String
    public let isEstimated: Bool

    public var text: String { displayText }
}

public struct TopicTranscriptAction: Equatable {
    public let text: String
    public let deadlineText: String?
    public let isEdited: Bool
    public let isManual: Bool
    public let sourceActionID: String?

    public var annotatedText: String {
        var value = text
        if let deadlineText, !deadlineText.isEmpty {
            value += "（期限：\(deadlineText)）"
        }
        if isEdited && !isManual {
            value += "（已修改）"
        }
        return value
    }
}

public struct TopicTranscriptDocument: Equatable {
    public let title: String
    public let dateLine: String
    public let summary: String
    public let paragraphs: [TopicTranscriptParagraph]
    public let actions: [TopicTranscriptAction]
    public let userNotes: [TopicTranscriptAction]
    public let notes: [String]
    public let isPartial: Bool

    public var hasActions: Bool { !actions.isEmpty || !userNotes.isEmpty }

    public func rendered(
        mode: TopicTranscriptMode,
        includeSummary: Bool = true,
        includeActions: Bool = true
    ) -> String {
        var lines: [String] = [title, dateLine, ""]
        if mode == .organized {
            if includeSummary, !summary.isEmpty {
                lines.append("内容摘要")
                lines.append(summary)
                lines.append("")
            }
            lines.append("主要内容")
            if paragraphs.isEmpty {
                lines.append("（暂无可用原话）")
            } else {
                for paragraph in paragraphs {
                    let prefix = paragraph.timeLabel.isEmpty ? "" : "[\(paragraph.timeLabel)] "
                    let suffix = paragraph.isEstimated ? "（时间估算）" : ""
                    lines.append("\(prefix)\(paragraph.displayText)\(suffix)")
                }
            }
            if includeActions, !actions.isEmpty {
                lines.append("")
                lines.append("后续事项")
                for action in actions {
                    lines.append("• \(action.annotatedText)")
                }
            }
            if includeActions, !userNotes.isEmpty {
                lines.append("")
                lines.append("我的补充")
                for action in userNotes {
                    lines.append("• \(action.annotatedText)")
                }
            }
            if !notes.isEmpty {
                lines.append("")
                lines.append(notes.joined(separator: "\n"))
            }
            lines.append("")
            lines.append("由 Athos 根据本机转写整理")
        } else {
            lines.append("原始转写")
            for paragraph in paragraphs {
                let prefix = paragraph.timeLabel.isEmpty ? "" : "[\(paragraph.timeLabel)] "
                let suffix = paragraph.isEstimated ? "（时间估算）" : ""
                lines.append("\(prefix)\(paragraph.sourceText)\(suffix)")
            }
            if !notes.isEmpty {
                lines.append("")
                lines.append(notes.joined(separator: "\n"))
            }
        }
        return lines.joined(separator: "\n")
    }
}

public enum TranscriptTextQuality {

    /// 仅做保守的展示清理：去除中文之间的异常空格、连续重复标点、标点前空格。
    /// 数字、英文、金额、否定词和原文顺序不被改写。
    public static func normalizeDisplay(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }
        // 连续空白压成一个空格
        result = replacing(result, pattern: #"[ \t]{2,}"#, with: " ")
        // 中文与中文之间的空格移除（不动中文与数字/英文之间的空格）
        result = replacing(result, pattern: #"(?<=[\u4e00-\u9fff])[ \t]+(?=[\u4e00-\u9fff])"#, with: "")
        // 中文与中文标点之间的空格移除
        result = replacing(result, pattern: #"[ \t]+(?=[，。！？；：、])"#, with: "")
        result = replacing(result, pattern: #"(?<=[，。！？；：、])[ \t]+"#, with: "")
        // 连续重复标点合并为一个（保留一个）
        result = replacing(result, pattern: #"([，。！？；：、])\1+"#, with: "$1")
        // 混用标点：中文逗号/句号后紧跟英文标点等常见 ASR 重复
        result = replacing(result, pattern: #"，[ \t]*,"#, with: "，")
        result = replacing(result, pattern: #"。[ \t]*\."#, with: "。")
        if let last = result.last, !"。！？…".contains(last) {
            result.append("。")
        }
        return result
    }

    /// 事实保护自检：原文中的数字、金额、日期、百分比、否定词不得在展示文本中消失。
    /// 这是保守的启发式校验；用于测试与构建前保护，不能替代人工复核。
    public static func preservesKeyFacts(source: String, display: String) -> Bool {
        let tokens = keyFactTokens(source)
        let normalizedDisplay = display.replacingOccurrences(of: " ", with: "")
        for token in tokens where !normalizedDisplay.contains(token.replacingOccurrences(of: " ", with: "")) {
            return false
        }
        return true
    }

    public static func keyFactTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        let patterns = [
            #"\d[\d,.]*%?"#,
            #"(?:不|没|没有|别|未|勿)"#,
            #"[¥$€£]\s?\d[\d,.]*"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, options: [], range: range) {
                if let r = Range(match.range, in: text) {
                    tokens.append(String(text[r]))
                }
            }
        }
        return tokens
    }

    private static func replacing(_ text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }
}

public enum TopicTranscriptBuilder {

    public static func make(
        topic: TopicDisplayItem,
        day: Date,
        actions: [ResolvedActionItem],
        isPartial: Bool,
        completenessNotes: [String] = [],
        calendar: Calendar = .current
    ) -> TopicTranscriptDocument {
        var cal = calendar
        cal.locale = Locale(identifier: "zh_CN")
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = cal.timeZone
        formatter.dateFormat = "yyyy年M月d日"

        let clock = DateFormatter()
        clock.calendar = cal
        clock.locale = Locale(identifier: "zh_CN")
        clock.timeZone = cal.timeZone
        clock.dateFormat = "HH:mm"

        let start = topic.sentences.map(\.wallTime).min() ?? topic.startAt
        let end = topic.sentences.map { max($0.endWallTime, $0.wallTime) }.max() ?? topic.endAt
        let dateText = formatter.string(from: day)
        let timeText = start == end ? clock.string(from: start)
            : "\(clock.string(from: start))–\(clock.string(from: end))"
        let dateLine = "\(dateText) \(timeText)"

        let paragraphs = topic.sentences.compactMap { sentence -> TopicTranscriptParagraph? in
            let raw = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let display = TranscriptTextQuality.normalizeDisplay(raw)
            guard TranscriptTextQuality.preservesKeyFacts(source: raw, display: display) else {
                // 事实保护不通过时退回原文（只去掉首尾空白），绝不为了通顺丢事实
                return TopicTranscriptParagraph(
                    sourceSentenceIDs: [sentence.id],
                    sourceText: raw,
                    displayText: raw,
                    timeLabel: clock.string(from: sentence.wallTime),
                    isEstimated: sentence.isTimeEstimated || sentence.isEndTimeEstimated
                )
            }
            return TopicTranscriptParagraph(
                sourceSentenceIDs: [sentence.id],
                sourceText: raw,
                displayText: display,
                timeLabel: clock.string(from: sentence.wallTime),
                isEstimated: sentence.isTimeEstimated || sentence.isEndTimeEstimated
            )
        }

        let usableActions = actions.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let generated = usableActions.filter { !$0.isManual }.map { item in
            TopicTranscriptAction(
                text: item.text.trimmingCharacters(in: .whitespacesAndNewlines),
                deadlineText: item.deadlineText,
                isEdited: item.isEdited,
                isManual: item.isManual,
                sourceActionID: item.sourceActionID
            )
        }
        let manual = usableActions.filter(\.isManual).map { item in
            TopicTranscriptAction(
                text: item.text.trimmingCharacters(in: .whitespacesAndNewlines),
                deadlineText: item.deadlineText,
                isEdited: item.isEdited,
                isManual: true,
                sourceActionID: item.sourceActionID
            )
        }

        var notes: [String] = []
        if isPartial { notes.append("基于部分转写内容，可能不完整。") }
        if paragraphs.contains(where: \.isEstimated) { notes.append("部分句子的时间为估算。") }
        notes.append(contentsOf: completenessNotes.filter { !$0.isEmpty })

        return TopicTranscriptDocument(
            title: topic.title,
            dateLine: dateLine,
            summary: topic.summary,
            paragraphs: paragraphs,
            actions: generated,
            userNotes: manual,
            notes: notes,
            isPartial: isPartial
        )
    }
}

/// 文字稿来源签名（review R03）：预览打开时记录，复制/分享/保存前与当前最新状态比对。
/// 覆盖录音删除/替换、重新转写（来源身份/摘要/revision）、话题重新整理、待办编辑/删除与来源句变化。
public enum TopicTranscriptSourceSignature {

    public static func make(
        topic: TopicDisplayItem,
        day: Date,
        actions: [ResolvedActionItem],
        isPartial: Bool,
        notes: [String],
        sources: [String: AudioClipSource] = [:],
        calendar: Calendar = .current
    ) -> String {
        let field = "\u{241F}"
        var parts: [String] = [
            "day", TopicClipRules.dayKey(for: day, calendar: calendar),
            "partial", isPartial ? "1" : "0"
        ]
        parts.append(["T", topic.id, String(topic.order), topic.title, topic.summary,
                      String(topic.startAt.timeIntervalSince1970),
                      String(topic.endAt.timeIntervalSince1970),
                      topic.speakers.joined(separator: ",")].joined(separator: field))
        for sentence in topic.sentences {
            parts.append([
                "S", sentence.id, sentence.audioSegmentID,
                String(sentence.audioOffset), String(sentence.audioDuration),
                sentence.text,
                String(sentence.wallTime.timeIntervalSince1970),
                sentence.wallEndTime.map { String($0.timeIntervalSince1970) } ?? "",
                sentence.isTimeEstimated ? "est" : "exact",
                sentence.isEndTimeEstimated ? "endEst" : "endExact",
                speakerKey(sentence.speaker),
                sentence.timeZoneID ?? ""
            ].joined(separator: field))
        }
        var seenSegments = Set<String>()
        for sentence in topic.sentences where seenSegments.insert(sentence.audioSegmentID).inserted {
            if let source = sources[sentence.audioSegmentID] {
                parts.append([
                    "M", source.segmentID, String(source.revision),
                    source.sourceDigest ?? "-",
                    String(source.mediaDuration),
                    source.isAvailable ? "available" : "missing",
                    source.isReplaced ? "replaced" : "current",
                    source.isTranscriptVerified ? "verified" : "unverified"
                ].joined(separator: field))
            } else {
                parts.append(["M", sentence.audioSegmentID, "absent"].joined(separator: field))
            }
        }
        for action in actions {
            parts.append([
                "A", action.id, action.topicID, action.text, action.originalText ?? "",
                action.deadlineText ?? "",
                action.isEdited ? "e" : "", action.isManual ? "m" : "",
                action.needsRelink ? "relink" : "",
                action.linkedCommitmentID?.uuidString ?? "",
                action.pendingCommandID?.uuidString ?? "",
                action.sourceActionID ?? "",
                action.evidenceSentenceIDs.joined(separator: ",")
            ].joined(separator: field))
        }
        for note in notes {
            parts.append(["N", note].joined(separator: field))
        }
        return TopicClipRules.sha256Hex(parts.joined(separator: "\u{241D}"))
    }

    private static func speakerKey(_ speaker: Speaker) -> String {
        switch speaker {
        case .me: return "me"
        case .other(let name): return "other:\(name ?? "")"
        case .unknown: return "unknown"
        }
    }
}
