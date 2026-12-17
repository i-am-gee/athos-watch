import Foundation

/// 转写术语表（热词）：在设置里维护，转写时作为识别的上下文提示，
/// 帮助英文缩写、人名、产品名等同音/专有名词识别准确。
///
/// 纯逻辑放在 `Shared/Domain`，便于 `make promises` 回归；手机端两个
/// Apple 引擎都用同一份解析结果：
/// - `SpeechAnalyzer`：`AnalysisContext.contextualStrings[.general]`
/// - `SFSpeechRecognizer`：`SFSpeechRecognitionRequest.contextualStrings`
///
/// WhisperKit 不走 prompt（实测 promptTokens 会破坏词级时间戳），
/// 所以术语表只注入 Apple 引擎；Whisper 的收益需要另行验证（见 HANDOFF）。
public enum TranscriptionGlossary {

    /// 默认术语（可改）：常见职场缩写与餐饮/业务词。用户可在设置页增删。
    public static let defaultTerms: [String] = [
        "CD", "MAU", "SLA", "H5", "OKR", "KPI", "PMS",
        "AB测试", "堂食", "外卖", "宫保鸡丁", "小馄饨"
    ]

    /// 单次最多生效的术语数：避免把超长列表塞给识别器导致行为不可预期。
    public static let maxTerms = 100

    /// 单条术语最大长度（去掉首尾空白后）。
    public static let maxTermCharacters = 24

    /// 设置页默认文本（一行一个）。
    public static let defaultText = defaultTerms.joined(separator: "\n")

    /// 把设置文本解析成去重后的术语列表：
    /// - 允许用换行、中英文逗号、顿号、分号分隔（方便手机输入法直接输入）；
    /// - 去掉首尾空白与常见引号；
    /// - 丢弃空项与超过 `maxTermCharacters` 的项（正常词条不应该那么长，长句多半是误粘贴）；
    /// - 忽略大小写去重（保留第一次出现的写法）；
    /// - 最多返回 `maxTerms` 条。
    public static func parse(_ raw: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let separators = CharacterSet(charactersIn: "\n\r,，、;；")
        let quotes = CharacterSet(charactersIn: "\"'“”‘’")
        for piece in raw.components(separatedBy: separators) {
            var term = piece.trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
            term = term.trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= maxTermCharacters else { continue }
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(term)
            if result.count >= maxTerms { break }
        }
        return result
    }
}
