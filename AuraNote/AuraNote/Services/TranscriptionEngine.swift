import Foundation

/// 语音转写引擎类型（三模合一）
/// 1. `officialCloud`：官方云端高精（消耗时长内购，国内自动走阿里云百炼 Qwen-Audio 3.1，海外自动走 Google Gemini，零配置开箱即用）
/// 2. `cloudModel`（别名 `byokCloud`）：自带密钥 BYOK（用户填写自有 API-Key，直连厂商，不额外计费、不扣云端时长）
/// 3. `localFunASR`（别名 `localAppleSpeech`）：Apple 原生端侧语音引擎（0 MB 下载、完全离线、零网络传输、免费无限）
enum TranscriptionEngineType: String, CaseIterable, Codable {
    /// 官方云端高精（消耗型时长包计费，国内直连百炼 / 海外直连 OpenRouter）
    case officialCloud = "official_cloud"
    /// 自带密钥 BYOK（保持历史 rawValue "cloud_model" 以 100% 兼容老版本存档与现有单测）
    case cloudModel = "cloud_model"
    /// Apple 原生端侧语音离线引擎（保持历史 rawValue "local_funasr" 向下兼容本地存档）
    case localFunASR = "local_funasr"

    /// 语义化别名：自带密钥 BYOK 模式
    static var byokCloud: TranscriptionEngineType { .cloudModel }
    /// 语义化别名：Apple 原生端侧语音引擎
    static var localAppleSpeech: TranscriptionEngineType { .localFunASR }

    var displayName: String {
        let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
        switch self {
        case .officialCloud:
            return isEN ? "Official Cloud AI (Time Pack)" : "官方云端高精 (时长包)"
        case .cloudModel:
            return isEN ? "Bring Your Own Key (BYOK)" : "自带密钥 BYOK"
        case .localFunASR:
            return isEN ? "Apple Native Speech (Offline)" : "Apple 原生语音 (离线)"
        }
    }

    var systemIcon: String {
        switch self {
        case .officialCloud:
            return "sparkles"
        case .cloudModel:
            return "key.horizontal.fill"
        case .localFunASR:
            return "waveform.circle.fill"
        }
    }
}

/// 转写调度辅助工具类
final class TranscriptionEngineCoordinator {
    static let shared = TranscriptionEngineCoordinator()

    private init() {}

    /// 当前选择的 BYOK 转写模型（已移除预设，直接返回手工自定义模型槽位）。
    var selectedCloudTranscriptionModel: CloudModel? {
        let manager = CloudModelManager.shared
        let settings = SettingsManager.shared
        if settings.hasCloudTranscriptionModelSelection {
            let modelId = settings.cloudTranscriptionModelId
            if let matched = manager.models.first(where: { $0.id == modelId && $0.isAudioTranscribeCapable }) {
                return matched
            }
        }
        return manager.models.first(where: { $0.id == "custom" && $0.isAudioTranscribeCapable })
            ?? manager.models.first(where: \.isAudioTranscribeCapable)
    }

    /// 获取已配置密钥的 BYOK 转写模型。
    func getActiveCloudTranscriptionModel() -> (model: CloudModel, apiKey: String)? {
        let manager = CloudModelManager.shared
        guard let model = selectedCloudTranscriptionModel, model.hasConfiguredEndpoint else { return nil }
        let key = manager.apiKey(for: model.id)
        return key.isEmpty ? nil : (model, key)
    }

    /// 在独立设置写入密钥之前，保留旧版已经可用的转写选择。
    func migrateCloudTranscriptionSelectionIfNeeded() {
        let settings = SettingsManager.shared
        guard !settings.hasCloudTranscriptionModelSelection else { return }
        settings.cloudTranscriptionModelId = legacyTranscriptionConfiguration(using: .shared)?.model.id ?? ""
    }

    private func legacyTranscriptionConfiguration(using manager: CloudModelManager) -> (model: CloudModel, apiKey: String)? {
        // 未配置独立转写模型时，沿用旧版的已配置模型顺序。
        // 不再支持的旧转写项需要用户重新选择，避免把录音发往另一家服务商。
        let retiredAudioIDs = ["gpt-transcribe", "qwen-audio", "openrouter-auto", "openrouter-gemini", "gemini-2.5-flash", "gpt-4o"]
        if retiredAudioIDs.contains(manager.selectedModelId) { return nil }
        let candidates = manager.models.filter { $0.isAudioTranscribeCapable && $0.hasConfiguredEndpoint }
        let preferredIDs = [manager.selectedModelId, "qwen-audio-3.1-asr-flash", "gemini-transcribe"]
        let preferred = preferredIDs.compactMap { id in
            candidates.first { $0.id == id }
        }
        for model in preferred + candidates {
            let key = manager.apiKey(for: model.id)
            if !key.isEmpty {
                return (model, key)
            }
        }
        return nil
    }

    /// 检查 BYOK 云端转写是否已准备就绪（存在支持音频的模型且已配置 Key）
    var isCloudTranscriptionReady: Bool {
        return getActiveCloudTranscriptionModel() != nil
    }
}
