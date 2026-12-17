import Foundation
import FoundationModels

/// 本机语义模型（Apple Foundation Models）适配层。
///
/// 它只负责「系统指令 + 原话 → 原始文本」，话题结构、证据校验、时间线全部在
/// `Shared/Domain/TopicDigest.swift` 的纯逻辑里完成。这样以后换成 Qwen3-4B/MLX
/// 或用户显式授权的云端增强，只需替换实现 `TopicLanguageModel` 的客户端。
@available(iOS 26.0, *)
final class FoundationModelsTopicClient: TopicLanguageModel {

    var modelID: String { "apple-foundation-models" }

    static var currentAvailability: Result<Void, TopicModelUnavailableError> {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .success(())
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .failure(.deviceNotEligible)
            case .appleIntelligenceNotEnabled:
                return .failure(.appleIntelligenceNotEnabled)
            case .modelNotReady:
                return .failure(.modelNotReady)
            @unknown default:
                return .failure(.other)
            }
        @unknown default:
            return .failure(.other)
        }
    }

    func complete(system: String, user: String) async throws -> String {
        if case .failure(let error) = Self.currentAvailability {
            throw error
        }
        let session = LanguageModelSession(instructions: system)
        do {
            let response = try await session.respond(to: user)
            return response.content
        } catch {
            throw TopicModelUnavailableError.generationFailed(error.localizedDescription)
        }
    }
}

enum TopicModelUnavailableError: Error, Equatable {
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case other
    case generationFailed(String)
    /// 端侧 Qwen3-4B（MLX）尚未下载
    case localModelNotDownloaded
    /// 端侧 Qwen3-4B 正在下载（已下载百分比）
    case localModelDownloading(Int)
    /// 端侧 Qwen3-4B 下载/载入/生成失败
    case localModelFailed(String)

    var message: String {
        switch self {
        case .deviceNotEligible:
            return "这台设备不支持 Apple 智能模型（Apple Intelligence）"
        case .appleIntelligenceNotEnabled:
            return "Apple 智能模型未开启：请在系统设置中打开 Apple Intelligence，或在「设置 → 语义整理」下载本机 Qwen3-4B 模型"
        case .modelNotReady:
            return "Apple 智能模型正在准备中，请稍后重试；也可以在「设置 → 语义整理」下载本机 Qwen3-4B 模型"
        case .other:
            return "本机智能整理暂时不可用"
        case .generationFailed(let reason):
            return "本机智能整理失败：\(reason)"
        case .localModelNotDownloaded:
            return "本机语义整理模型（Qwen3-4B，\(LocalTopicModelSpec.approximateSizeText)）尚未下载：请到「设置 → 语义整理」下载后使用"
        case .localModelDownloading(let percent):
            return "本机语义整理模型正在下载（\(percent)%），下载完成后会自动整理"
        case .localModelFailed(let reason):
            return "本机语义整理模型不可用：\(reason)"
        }
    }
}

/// 话题语义模型的默认选择器。
///
/// 选择顺序：
///   1. 已下载的本机 Qwen3-4B（MLX，不依赖 Apple Intelligence）——用户显式下载过就用它；
///   2. 系统 Apple Foundation Models（仅 iOS 26+ 且设备可用/已开启）——免下载；
///   3. 都没有：不可用，引导去设置页下载 Qwen3-4B。
/// 云端增强必须另行授权，不能在这里静默接管。
@MainActor
enum TopicModelProvider {

    static var isLocalModelInstalled: Bool {
        LocalTopicModelStore.shared.installed
    }

    private static var foundationModelsAvailability: Result<Void, TopicModelUnavailableError>? {
        if #available(iOS 26.0, *) {
            return FoundationModelsTopicClient.currentAvailability
        }
        return nil
    }

    private static var isFoundationModelAvailable: Bool {
        if case .success = foundationModelsAvailability { return true }
        return false
    }

    static var isAvailable: Bool {
        if isLocalModelInstalled { return true }
        return isFoundationModelAvailable
    }

    static var unavailableMessage: String? {
        if isAvailable { return nil }
        switch LocalTopicModelStore.shared.state {
        case .downloading(let progress):
            return TopicModelUnavailableError.localModelDownloading(
                Int((min(1, max(0, progress)) * 100).rounded())
            ).message
        case .loading:
            return "本机语义整理模型正在载入，请稍候"
        case .failed(let reason):
            return TopicModelUnavailableError.localModelFailed(reason).message
        case .notDownloaded, .ready:
            if let availability = foundationModelsAvailability,
               case .failure(let error) = availability,
               error != .deviceNotEligible {
                return error.message
            }
            return TopicModelUnavailableError.localModelNotDownloaded.message
        }
    }

    static func makeDefault() throws -> TopicLanguageModel {
        if isLocalModelInstalled {
            return LocalLLMTopicClient()
        }
        if #available(iOS 26.0, *) {
            if case .success = FoundationModelsTopicClient.currentAvailability {
                return FoundationModelsTopicClient()
            }
        }
        switch LocalTopicModelStore.shared.state {
        case .downloading(let progress):
            throw TopicModelUnavailableError.localModelDownloading(
                Int((min(1, max(0, progress)) * 100).rounded())
            )
        case .failed(let reason):
            throw TopicModelUnavailableError.localModelFailed(reason)
        default:
            throw TopicModelUnavailableError.localModelNotDownloaded
        }
    }
}
