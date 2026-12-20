import Foundation
import Observation
import StoreKit

/// 双区云端语音引擎路由器
/// - 中国大陆区（Storefront == "CHN"，冷启动未解析时回退 Locale.region == "CN"）-> 阿里云百炼 qwen-audio-3.1-asr-flash
/// - 海外及港澳台地区（非 CHN）-> Microsoft MAI-Transcribe-2.5（经 padap.cn → OpenRouter → Microsoft MAI）
/// - 注：macOS 版在全部地区（含国区 CHN）均完整保留 BYOK 模式及 BYOK「生成 AI 纪要」能力，不做额外限制。
@Observable
final class AuraNoteRegionRouter: @unchecked Sendable {
    static let shared = AuraNoteRegionRouter()

    static let regionDidChangeNotification = Notification.Name("AuraNoteRegionDidChange")

    /// 当前解析出的 App Store Storefront 3 字母国家码（如 "CHN", "USA"）
    private(set) var resolvedStorefrontCountryCode: String?

    /// 供单元测试或本地联调强制覆盖区域码（例如 "CHN" 或 "USA"；生产环境为 nil）
    var debugOverrideCountryCode: String? {
        didSet {
            NotificationCenter.default.post(name: Self.regionDidChangeNotification, object: nil)
        }
    }

    enum DebugRegionPreviewMode: String, CaseIterable, Identifiable, Sendable {
        case system
        case chinaMainland
        case global

        var id: String { rawValue }
    }

    /// 当前 AppTransaction 是否运行于 Sandbox / Xcode 环境（用于精准识别 macOS TestFlight）
    private(set) var isSandboxAppTransaction: Bool = false

    /// 仅在 Debug 构建中开放区域预览切换（Release / TestFlight / App Store 一律关闭）
    var isRegionPreviewAvailable: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    private static let debugRegionModeDefaultsKey = "auranote_debug_region_preview_mode"

    var debugRegionPreviewMode: DebugRegionPreviewMode {
        get {
            guard let code = debugOverrideCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                  !code.isEmpty else {
                return .system
            }
            return Self.isChinaCode(code) ? .chinaMainland : .global
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.debugRegionModeDefaultsKey)
            switch newValue {
            case .system:
                debugOverrideCountryCode = nil
            case .chinaMainland:
                debugOverrideCountryCode = "CHN"
            case .global:
                debugOverrideCountryCode = "USA"
            }
        }
    }

    /// 同步 StoreKit 2 AppTransaction 环境（macOS TestFlight 的 environment 为 .sandbox，正式 Mac App Store 为 .production）
    func updateAppStoreEnvironment(_ environment: AppStore.Environment?) {
        let isSandbox = (environment == .sandbox || environment == .xcode)
        guard isSandboxAppTransaction != isSandbox else { return }
        isSandboxAppTransaction = isSandbox
        if isSandbox {
            restorePersistedDebugRegionModeIfNeeded()
        }
    }

    private func restorePersistedDebugRegionModeIfNeeded() {
        guard isRegionPreviewAvailable,
              debugOverrideCountryCode == nil,
              let raw = UserDefaults.standard.string(forKey: Self.debugRegionModeDefaultsKey),
              let saved = DebugRegionPreviewMode(rawValue: raw) else {
            return
        }
        switch saved {
        case .system: debugOverrideCountryCode = nil
        case .chinaMainland: debugOverrideCountryCode = "CHN"
        case .global: debugOverrideCountryCode = "USA"
        }
    }

    /// 供单元测试覆盖系统 Locale（默认跟随 Locale.current）
    var localeProvider: () -> Locale = { Locale.current }

    private var storefrontListenerTask: Task<Void, Never>?

    init(startListeningStorefront: Bool = true) {
        if startListeningStorefront {
            restorePersistedDebugRegionModeIfNeeded()
            startStorefrontObservation()
        }
    }

    deinit {
        storefrontListenerTask?.cancel()
    }

    /// 当前是否判定为中国大陆区
    var isChinaMainland: Bool {
        if let override = debugOverrideCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !override.isEmpty {
            return Self.isChinaCode(override)
        }

        if let sf = resolvedStorefrontCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !sf.isEmpty {
            return Self.isChinaCode(sf)
        }

        let regionId = (localeProvider().region?.identifier ?? "").uppercased()
        return Self.isChinaCode(regionId)
    }

    /// 当前官方云端模式自动匹配的转写引擎（国内 Qwen / 海外 Microsoft MAI）
    var activeOfficialProvider: OfficialCloudProvider {
        isChinaMainland ? .aliyunQwen : .microsoftMAI
    }

    /// 供向 padap.cn 网关透传的标准化区域标识（"CN" 或 "GLOBAL"）
    var gatewayRegionTag: String {
        isChinaMainland ? "CN" : "GLOBAL"
    }

    /// Mac 版在所有区域均保留 BYOK 用户的「生成 AI 纪要」功能
    var isBYOKSummaryEnabled: Bool {
        true
    }

    /// 异步刷新最新 Storefront 并返回权威的官方云端引擎
    func resolveOfficialProvider() async -> OfficialCloudProvider {
        if debugOverrideCountryCode == nil && resolvedStorefrontCountryCode == nil {
            if let current = await Storefront.current {
                resolvedStorefrontCountryCode = current.countryCode
            }
        }
        return activeOfficialProvider
    }

    /// 纯函数辅助判定国家/地区代码是否属于中国大陆
    static func isChinaCode(_ code: String) -> Bool {
        let upper = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper == "CHN" || upper == "CN"
    }

    private func startStorefrontObservation() {
        storefrontListenerTask = Task.detached(priority: .utility) { [weak self] in
            if let current = await Storefront.current {
                self?.applyStorefrontCode(current.countryCode)
            }
            for await updated in Storefront.updates {
                self?.applyStorefrontCode(updated.countryCode)
            }
        }
    }

    private func applyStorefrontCode(_ code: String) {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty, normalized != resolvedStorefrontCountryCode else { return }
        resolvedStorefrontCountryCode = normalized
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.regionDidChangeNotification, object: nil)
        }
    }
}
