import Foundation
import Observation

/// 云端大模型配置管理单例，负责管理模型预置列表、当前选中的模型以及安全凭据绑定
@Observable
final class CloudModelManager {
    static let shared = CloudModelManager()

    static let modelSelectionDidChangeNotification = Notification.Name("CloudModelSelectionDidChange")

    private static let summaryModelDefaultsKey = "cloud_summary_model_id"
    private static let summaryTierDefaultsKey = "cloud_summary_engine_tier"
    private static let legacyKeyExclusionDefaultsKey = "cloud_legacy_key_excluded_models"

    var defaults: UserDefaults = .standard

    /// 所有可用云端模型列表（从 JSON 文件加载）
    var models: [CloudModel] = []

    private var summarySelectionRevision: UInt64 = 0
    private(set) var credentialRevision: UInt64 = 0

    /// 旧版共用模型选择，仅用于迁移默认项。
    var selectedModelId: String = "" {
        didSet {
            defaults.set(selectedModelId, forKey: "cloud_selected_model_id")
            defaults.synchronize()
            NotificationCenter.default.post(name: Self.modelSelectionDidChangeNotification, object: nil)
        }
    }

    /// 沙盒存储的 JSON 路径
    private var sandboxJSONURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return dir.appendingPathComponent("cloud_models.json")
    }

    /// 默认内置纯手工自定义槽位（无任何预设厂商，用户完全手工填写 URL、Model Name 和 API Key）
    static let fallbackModels: [CloudModel] = [
        CloudModel(
            id: "custom",
            name: "自定义语音转写模型",
            provider: "Custom",
            apiURL: "",
            modelName: "",
            isCustom: true,
            supportsAudio: true,
            audioEndpointType: .chatAudio
        ),
        CloudModel(
            id: "custom-summary",
            name: "自定义纪要模型",
            provider: "Custom",
            apiURL: "",
            modelName: "",
            isCustom: true,
            supportsAudio: false
        ),
    ]

    private init() {
        load()
    }

    /// 从 JSON 文件加载云端模型列表
    func load() {
        var bundleModels: [CloudModel] = []
        if let bundleURL = Bundle.main.url(forResource: "cloud_models", withExtension: "json"),
           let data = try? Data(contentsOf: bundleURL),
           let decoded = try? JSONDecoder().decode([CloudModel].self, from: data),
           !decoded.isEmpty {
            bundleModels = decoded
        } else {
            bundleModels = Self.fallbackModels
        }

        self.models = Self.mergePresets(bundleModels, savedModels: readSavedModels())

        // 加载选中的模型 ID
        let savedId = defaults.string(forKey: "cloud_selected_model_id") ?? ""
        // 保留旧 ID，以免已下架的转写选项被悄悄替换为另一个服务商。
        self.selectedModelId = savedId.isEmpty ? (models.first?.id ?? "") : savedId
    }

    private func readSavedModels() -> [CloudModel] {
        guard let data = try? Data(contentsOf: sandboxJSONURL),
              let saved = try? JSONDecoder().decode([CloudModel].self, from: data) else { return [] }
        return saved
    }

    /// 预置能力、模型名和服务商由应用更新，只沿用用户能在设置页编辑的内容。
    static func mergePresets(_ presets: [CloudModel], savedModels: [CloudModel]) -> [CloudModel] {
        presets.map { preset in
            guard let saved = savedModels.first(where: { $0.id == preset.id }) else { return preset }
            var merged = preset
            if preset.isCustomConfigurable {
                merged.apiURL = saved.apiURL
                merged.modelName = saved.modelName
                if saved.modelName == "custom-model" && saved.apiURL == "https://api.openai.com/v1/chat/completions" {
                    merged.modelName = ""
                }
            } else if preset.audioEndpointType == .azureSpeech, saved.audioEndpointType == .azureSpeech {
                merged.apiURL = saved.apiURL
            }
            return merged
        }
    }

    /// 保存设置页可编辑的配置。保留旧文件里的其他记录，密钥单独存储于钥匙串。
    func save() {
        let editable = models.filter { $0.isCustomConfigurable || $0.audioEndpointType == .azureSpeech }
        let editableIDs = Set(editable.map(\.id))
        let saved = readSavedModels().filter { !editableIDs.contains($0.id) } + editable
        do {
            let data = try JSONEncoder().encode(saved)
            try data.write(to: sandboxJSONURL, options: .atomic)
        } catch {
            AppLog.error("[CloudModelManager] 保存云端模型 JSON 失败: \(error)")
        }
    }

    /// 当前选中的模型对象
    var selectedModel: CloudModel {
        if let found = models.first(where: { $0.id == selectedModelId }) {
            return found
        }
        return models.first ?? Self.fallbackModels[0]
    }

    /// 会议 AI 纪要整理引擎档位（官方内置托管 / 自带密钥 BYOK）
    /// 兼容老用户：若尚未显式选过档位且已配置好可用 BYOK 文本模型，则自动保持 `.byok`；其余默认 `.officialBuiltin`
    var summaryEngineTier: SummaryEngineTier {
        get {
            _ = summarySelectionRevision
            if let raw = defaults.string(forKey: Self.summaryTierDefaultsKey),
               let saved = SummaryEngineTier(rawValue: raw) {
                return saved
            }
            return activeSummaryConfiguration != nil ? .byok : .officialBuiltin
        }
        set {
            guard defaults.string(forKey: Self.summaryTierDefaultsKey) != newValue.rawValue else { return }
            defaults.set(newValue.rawValue, forKey: Self.summaryTierDefaultsKey)
            summarySelectionRevision &+= 1
            NotificationCenter.default.post(name: Self.modelSelectionDidChangeNotification, object: nil)
        }
    }

    /// 独立保存文字纪要模型。升级时沿用兼容的旧选项。
    var summaryModelId: String {
        get {
            _ = summarySelectionRevision
            if let saved = defaults.string(forKey: Self.summaryModelDefaultsKey) {
                return saved
            }
            return models.first { $0.id == selectedModelId && $0.isTextSummaryCapable }?.id ?? ""
        }
        set {
            guard defaults.string(forKey: Self.summaryModelDefaultsKey) != newValue else { return }
            defaults.set(newValue, forKey: Self.summaryModelDefaultsKey)
            summarySelectionRevision &+= 1
            NotificationCenter.default.post(name: Self.modelSelectionDidChangeNotification, object: nil)
        }
    }

    var summaryModel: CloudModel? {
        let modelId = summaryModelId
        if let matched = models.first(where: { $0.id == modelId && $0.isTextSummaryCapable }) {
            return matched
        }
        return models.first(where: { $0.id == "custom-summary" })
            ?? models.first(where: \.isTextSummaryCapable)
    }

    var activeSummaryConfiguration: (model: CloudModel, apiKey: String)? {
        guard let model = summaryModel, model.hasConfiguredEndpoint else { return nil }
        let key = apiKey(for: model.id)
        return key.isEmpty ? nil : (model, key)
    }

    /// 获取指定模型的 API Key（从系统 Keychain 读取）
    func apiKey(for modelId: String) -> String {
        _ = credentialRevision
        if let key = KeychainHelper.readAPIKey(forModelId: modelId) { return key }
        return legacyAPIKey(for: modelId)
    }

    private func legacyAPIKey(for modelId: String) -> String {
        // A legacy token is usable only at the configured provider's origin.
        let excluded = defaults.stringArray(forKey: Self.legacyKeyExclusionDefaultsKey) ?? []
        guard !excluded.contains(modelId),
              let model = models.first(where: { $0.id == modelId }),
              let legacyURL = defaults.string(forKey: "llm_url"),
              let legacy = URLComponents(string: legacyURL),
              let endpoint = URLComponents(string: model.apiURL),
              legacy.scheme?.lowercased() == "https",
              endpoint.scheme?.lowercased() == "https",
              let host = legacy.host?.lowercased(),
              host == endpoint.host?.lowercased(),
              (legacy.port ?? 443) == (endpoint.port ?? 443) else {
            return ""
        }
        return KeychainHelper.read(forKey: KeychainHelper.defaultTokenKey) ?? ""
    }

    /// 当前选中模型的 API Key
    var currentApiKey: String {
        apiKey(for: selectedModel.id)
    }

    /// 安全保存指定模型的 API Key 到 Keychain
    @discardableResult
    func saveApiKey(_ key: String, for modelId: String) -> Bool {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return deleteApiKey(for: modelId)
        }
        let success = KeychainHelper.saveAPIKey(key, forModelId: modelId)
        if success {
            credentialRevision &+= 1
            NotificationCenter.default.post(name: Self.modelSelectionDidChangeNotification, object: nil)
        }
        return success
    }

    /// 安全删除指定模型的 API Key
    @discardableResult
    func deleteApiKey(for modelId: String) -> Bool {
        let success = KeychainHelper.deleteAPIKey(forModelId: modelId)
        if success {
            if !legacyAPIKey(for: modelId).isEmpty {
                let excluded = defaults.stringArray(forKey: Self.legacyKeyExclusionDefaultsKey) ?? []
                defaults.set(excluded + [modelId], forKey: Self.legacyKeyExclusionDefaultsKey)
            }
            credentialRevision &+= 1
            NotificationCenter.default.post(name: Self.modelSelectionDidChangeNotification, object: nil)
        }
        return success
    }

    /// 当前模型是否已配置有效 API Key
    var isCurrentModelConfigured: Bool {
        !currentApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 更新模型配置（例如修改自定义模型的 URL 或名称）
    func updateModel(_ updated: CloudModel) {
        if let idx = models.firstIndex(where: { $0.id == updated.id }) {
            models[idx] = updated
            save()
        }
    }
}
