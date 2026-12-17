import Foundation

/// 本地来源索引：记录「哪一段录音的哪一版转写产生了哪条结论」。
/// 只服务手表修订对账与用户纠正后的保护，不进入快照、不显示为候选项。
struct ExtractionRecord: Codable, Equatable, Identifiable {
    enum Decision: String, Codable {
        case created
        /// 同一原话再次支持已有承诺（不是新建）：作为独立证据参与撤销保护
        case supported
        /// 真实改期证据
        case rescheduled
        /// 完整稿纠正识别日期而保留原 UUID 的来源记录
        case corrected
        case ignored
    }

    var id: UUID = UUID()
    let segmentID: String
    let revision: Int
    let utteranceID: UUID
    let start: Double
    let end: Double
    /// 保留疑问等语义的规范化文本，用于新旧稿对比（与 `TranscriptMerge.normalized` 不同：
    /// 不吞掉问号，避免「我明天发报价」和「我明天发报价？」被当成同一句）。
    let semanticKey: String
    var commitmentID: UUID?
    var decision: Decision
    /// 用户亲手完成/移除/修订取代过之后为 true：后续修订不得重新生成来源相同的条目。
    var userOverridden: Bool
    /// 已被更高版本修订处理过（取代或确认保留），不再重复处理。
    var reconciledRevision: Int?

    /// 语义键：去空白与普通标点，保留问号/感叹号，小写化。
    static func semanticKey(for text: String) -> String {
        var output = ""
        for character in text.lowercased() {
            if character.isWhitespace { continue }
            if "，。、；：,.;:~·".contains(character) { continue }
            if character == "?" { output.append("？"); continue }
            output.append(character)
        }
        return output
    }

    /// 两条语义键是否指向同一句话：必须时间重叠，且文本相同；
    /// 近似匹配时否定、疑问、人称与日期特征必须一致，不能被文本相似度掩盖（P1-03）。
    func matches(textKey: String, start: Double, end: Double) -> Bool {
        let overlap = max(0, min(self.end, end) - max(self.start, start))
        let shorter = min(self.end - self.start, end - start)
        guard shorter > 0, overlap / shorter >= 0.5 else { return false }
        if semanticKey == textKey { return true }
        guard !ExtractionRecord.semanticConflict(semanticKey, textKey) else { return false }
        return ExtractionRecord.textSimilarity(semanticKey, textKey) >= 0.80
    }

    /// 近似文本比对前先拦下语义特征相反/不同的句子。
    static func semanticConflict(_ lhs: String, _ rhs: String) -> Bool {
        func hasNegation(_ text: String) -> Bool {
            text.contains("不") || text.contains("没") || text.contains("未")
                || text.contains("别") || text.contains("勿")
        }
        func isQuestion(_ text: String) -> Bool {
            text.contains("？") || text.contains("?") || text.hasSuffix("吗") || text.hasSuffix("呢")
        }
        /// 日期特征必须保留顺序与重复次数（「12号」与「21号」不能视为相同）。
        func dateSignature(_ text: String) -> String {
            let allowed = Set("0123456789一二三四五六七八九十百千万零两周末天今明昨后前月年号点分")
            return String(text.filter { allowed.contains($0) })
        }
        func party(_ text: String) -> String? {
            guard let range = text.range(of: #"(?:给|跟|和|向|对)([\u4e00-\u9fa5]{1,3})"#, options: .regularExpression) else { return nil }
            let match = String(text[range])
            return String(match.dropFirst())
        }
        if hasNegation(lhs) != hasNegation(rhs) { return true }
        if isQuestion(lhs) != isQuestion(rhs) { return true }
        if lhs.contains("我") != rhs.contains("我") { return true }
        if lhs.contains("你") != rhs.contains("你") { return true }
        if dateSignature(lhs) != dateSignature(rhs) { return true }
        if let a = party(lhs), let b = party(rhs), a != b { return true }
        return false
    }

    static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = bigrams(lhs)
        let b = bigrams(rhs)
        guard !a.isEmpty, !b.isEmpty else { return lhs == rhs ? 1 : 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    private static func bigrams(_ text: String) -> Set<String> {
        let chars = Array(text)
        guard chars.count >= 2 else { return Set(chars.map(String.init)) }
        var result = Set<String>()
        for index in 0..<(chars.count - 1) {
            result.insert(String(chars[index...(index + 1)]))
        }
        return result
    }
}
