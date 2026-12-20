import Foundation

/// 官方云端高精转写自动分流厂商
enum OfficialCloudProvider: String, Codable, Equatable, Sendable {
    /// 中国大陆区：阿里云百炼 qwen-audio-3.1-asr-flash（短期临时凭证直连）
    case aliyunQwen = "qwen"
    /// 海外及港澳台区：Microsoft MAI-Transcribe-2.5（OpenRouter 用完即焚临时子 Key 直连，与 VoxNotes 一致）
    case microsoftMAI = "mai"

    /// 是否经 padap.cn 网关中转音频（全球已升级为短期临时凭证直连，0 音频 / 0 文本过网关）
    var isGatewayRelayed: Bool {
        false
    }

    func shortName(isEnglish: Bool) -> String {
        switch self {
        case .aliyunQwen: return isEnglish ? "Alibaba Cloud Bailian" : "阿里云百炼"
        case .microsoftMAI: return "Microsoft MAI"
        }
    }

    func displayName(isEnglish: Bool = false) -> String {
        switch self {
        case .aliyunQwen:
            return isEnglish ? "Alibaba Cloud Bailian (Qwen-Audio 3.1)" : "阿里云百炼 Qwen-Audio 3.1"
        case .microsoftMAI:
            return "Microsoft MAI-Transcribe-2.5"
        }
    }

    func vendorLegalName(isEnglish: Bool = false) -> String {
        switch self {
        case .aliyunQwen:
            return isEnglish ? "Alibaba Cloud Bailian (DashScope)" : "阿里云百炼（DashScope）"
        case .microsoftMAI:
            return isEnglish ? "Microsoft via OpenRouter (MAI-Transcribe-2.5)" : "Microsoft（经 OpenRouter 调用 MAI-Transcribe-2.5）"
        }
    }

    var modelDisplayCode: String {
        switch self {
        case .aliyunQwen:
            return "qwen-audio-3.1-asr-flash"
        case .microsoftMAI:
            return "microsoft/mai-transcribe-2.5"
        }
    }

    var directEndpointHost: String {
        switch self {
        case .aliyunQwen:
            return "dashscope.aliyuncs.com"
        case .microsoftMAI:
            return "openrouter.ai"
        }
    }

    var transmissionRouteDisplay: String {
        switch self {
        case .aliyunQwen:
            return "https://dashscope.aliyuncs.com"
        case .microsoftMAI:
            return "https://openrouter.ai (OpenRouter → Microsoft MAI)"
        }
    }

    func regionBadgeText(isEnglish: Bool = false) -> String {
        switch self {
        case .aliyunQwen:
            return isEnglish ? "China Mainland · Alibaba Bailian Qwen 3.1" : "中国大陆直连 · 阿里云百炼 Qwen 3.1"
        case .microsoftMAI:
            return isEnglish ? "Global · Microsoft MAI-Transcribe-2.5" : "海外及港澳台 · Microsoft MAI-Transcribe-2.5"
        }
    }

    func privacyDisclosureSummary(isEnglish: Bool = false) -> String {
        switch self {
        case .aliyunQwen:
            if isEnglish {
                return "Active speech audio chunks and optional custom hotwords are sent over encrypted TLS directly from your Mac to \(vendorLegalName(isEnglish: true)) (\(directEndpointHost)) for speech-to-text only. Zero audio bytes pass through Eastlake Studio servers; full raw recordings (.wav) and 512-dim speaker voiceprints remain 100% on your Mac."
            } else {
                return "仅将切分后的有效语音切片与自定义热词通过 TLS 加密从您的 Mac 直连发送至「\(vendorLegalName(isEnglish: false))」（\(directEndpointHost)）完成语音转写；0 字节音频经过开发者服务器，原始录音文件（.wav）与 512 维联系人声纹 100% 保留在本机沙盒。"
            }
        case .microsoftMAI:
            if isEnglish {
                return "Active speech audio chunks and optional custom hotwords are sent over encrypted TLS directly from your Mac to OpenRouter (openrouter.ai → Microsoft MAI-Transcribe-2.5) using a short-lived ephemeral key for speech-to-text only. Zero audio bytes pass through Eastlake Studio servers; full raw recordings (.wav) and 512-dim speaker voiceprints remain 100% on your Mac."
            } else {
                return "仅将切分后的有效语音切片与自定义热词通过 TLS 加密从您的 Mac 使用短期临时凭证直连发送至 OpenRouter（openrouter.ai → Microsoft MAI-Transcribe-2.5）完成语音转写；0 字节音频经过开发者服务器，原始录音文件（.wav）与 512 维联系人声纹 100% 保留在本机沙盒。"
            }
        }
    }
}

/// 消耗型内购（Consumable IAP）时长加油包规格
enum AuraNoteQuotaProduct: String, CaseIterable, Identifiable, Codable, Sendable {
    case hours5 = "AuraNote.5H"
    case hours20 = "AuraNote.20H"
    case hours60 = "AuraNote.60H"

    var id: String { rawValue }

    /// 对应充值的有效语音秒数
    var seconds: Int {
        switch self {
        case .hours5: return 5 * 3600
        case .hours20: return 20 * 3600
        case .hours60: return 60 * 3600
        }
    }

    /// 小时数
    var hours: Int {
        seconds / 3600
    }

    /// 是否为主推高性价比档位
    var isRecommended: Bool {
        self == .hours20
    }

    func title(isEnglish: Bool) -> String {
        switch self {
        case .hours5:
            return isEnglish ? "5-Hour Cloud Transcription" : "5 小时云端高精转写包"
        case .hours20:
            return isEnglish ? "20-Hour Cloud Transcription" : "20 小时云端高精转写包"
        case .hours60:
            return isEnglish ? "60-Hour Cloud Transcription" : "60 小时云端高精转写包"
        }
    }

    func subtitle(isEnglish: Bool) -> String {
        switch self {
        case .hours5:
            return isEnglish
                ? "Light pack for occasional interviews & syncs · Metered per active second, never expires"
                : "轻量随心包 · 适合临时访谈与周会，仅按有效人声计秒，永不过期"
        case .hours20:
            return isEnglish
                ? "Most popular for regular project meetings · Metered per active second, never expires"
                : "高频主力包 · 满足日常项目例会，仅按有效人声计秒，永不过期"
        case .hours60:
            return isEnglish
                ? "Best value for intensive research & workshops · Metered per active second, never expires"
                : "专业囤货包 · 适合密集研讨与深度访谈，折合单价更优，永不过期"
        }
    }

    /// StoreKit 商品尚未拉取成功时的本地兜底展示价格（国区 ¥8/¥28/¥68，海外对齐 VoxNotes $3.99/$12.99/$34.99）
    func fallbackPriceDisplay(isChinaRegion: Bool) -> String {
        switch self {
        case .hours5:
            return isChinaRegion ? "¥8.00" : "$3.99"
        case .hours20:
            return isChinaRegion ? "¥28.00" : "$12.99"
        case .hours60:
            return isChinaRegion ? "¥68.00" : "$34.99"
        }
    }
}

/// 账户云端时长余额快照
struct CloudQuotaSnapshot: Codable, Equatable, Sendable {
    /// Optional, server-registered account. The ID is for recognition only, never authentication.
    struct RecoveryAccount: Codable, Equatable, Sendable {
        let id: UUID
        let registeredAt: Int64
        let lastRestoredAt: Int64?
    }

    var recoveryAccount: RecoveryAccount? = nil
    var remainingSeconds: Int
    var totalPurchasedSeconds: Int
    var totalConsumedSeconds: Int
    /// 历史存量字段（仅用于向后兼容网关 JSON 及已获赠老用户的余额状态判定）
    var welcomeGranted: Bool
    var welcomeSeconds: Int
    var recommendedProvider: OfficialCloudProvider
    var legacyBalancePending: Bool? = nil

    static let empty = CloudQuotaSnapshot(
        remainingSeconds: 0,
        totalPurchasedSeconds: 0,
        totalConsumedSeconds: 0,
        welcomeGranted: false,
        welcomeSeconds: 0,
        recommendedProvider: .aliyunQwen
    )

    /// 等宽电子钟格式 HH:MM:SS（用于 macOS 设置页与充值页展示）
    var formattedHMS: String {
        Self.formattedHMS(seconds: remainingSeconds)
    }

    static func formattedHMS(seconds: Int) -> String {
        let clamped = max(0, seconds)
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        let s = clamped % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    /// 紧凑人类可读时长（如 "2h 00m" / "2小时 0分"）
    func formattedCompact(isEnglish: Bool) -> String {
        let clamped = max(0, remainingSeconds)
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        if h > 0 {
            return isEnglish ? "\(h)h \(m)m" : "\(h)小时\(m)分"
        }
        let s = clamped % 60
        if m > 0 {
            return isEnglish ? "\(m)m \(s)s" : "\(m)分\(s)秒"
        }
        return isEnglish ? "\(s)s" : "\(s)秒"
    }

    func hasQuota(atLeast seconds: Int = 1) -> Bool {
        remainingSeconds >= max(1, seconds)
    }
}

/// 首页官方云端余额不足引导横幅状态
enum OfficialCloudQuotaBannerState: Equatable, Sendable {
    /// 曾获赠、曾购买或曾消耗过云端时长，当前余额为 0
    case exhausted
    /// 从未拥有过云端时长（如 1.x 升级老用户），当前余额为 0
    case unavailable

    /// 仅当账户已验证、已取得正式快照且非刷新中时展示，避免启动未拉取或本地模拟测试误报
    static func resolve(
        availability: StoreKitQuotaManager.RecordingAvailability,
        isRefreshingQuota: Bool,
        snapshot: CloudQuotaSnapshot
    ) -> Self? {
        guard availability == .depleted, !isRefreshingQuota else { return nil }
        let hadPriorQuota = snapshot.welcomeGranted
            || snapshot.totalPurchasedSeconds > 0
            || snapshot.totalConsumedSeconds > 0
        return hadPriorQuota ? .exhausted : .unavailable
    }
}

/// 双区短期临时凭证租约票据（单张票据支持会话块内多切片直连复用）
struct CloudLeaseTicket: Codable, Equatable, Sendable {
    let appId: String
    let leaseId: String
    let provider: String
    let model: String
    let endpoint: String
    let ephemeralToken: String
    let expiresAtMs: Int64?
    let leasedSeconds: Int
    let remainingSeconds: Int
    /// 旧版租约没有 Apple 账户标识，只能通过原账户的结算接口退款。
    var accountScope: String? = nil

    /// 距离过期是否仍留有安全余量（默认提前 15 秒轮换）
    func isValid(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000), safetyMarginMs: Int64 = 15_000) -> Bool {
        guard let exp = expiresAtMs, exp > 0 else { return true }
        return nowMs + safetyMarginMs < exp
    }
}

/// 官方云端配额与网关错误定义
enum CloudQuotaError: LocalizedError, Equatable {
    case quotaExceeded(remainingSeconds: Int, requiredSeconds: Int)
    case privacyConsentRequired(OfficialCloudProvider)
    case serviceUnconfigured(String)
    case invalidAccount
    case transactionFailed(String)
    case gatewayHTTP(statusCode: Int, code: String, message: String)
    case networkError(String)

    var isQuotaExceeded: Bool {
        if case .quotaExceeded = self { return true }
        return false
    }

    var isPrivacyConsentRequired: Bool {
        if case .privacyConsentRequired = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .quotaExceeded(let rem, let req):
            return "官方云端转写剩余时长不足（当前剩余 \(rem) 秒，本次需要约 \(req) 秒）。请前往充值时长加油包，或切换至「自带密钥 BYOK（不扣官方时长）」/「Apple 原生离线语音」。"
        case .privacyConsentRequired(let provider):
            return "使用官方云端转写前，需先确认同意将有效语音切片发送至「\(provider.vendorLegalName())」进行识别。"
        case .serviceUnconfigured(let msg):
            return "官方云端服务暂未就绪：\(msg)"
        case .invalidAccount:
            return loc("cloud_apple_account_unavailable")
        case .transactionFailed(let detail):
            return "内购时长入账校验未通过：\(detail)"
        case .gatewayHTTP(let status, _, let msg):
            return "云端网关请求失败 (HTTP \(status))：\(msg)"
        case .networkError(let detail):
            return "连接云端网关失败：\(detail)"
        }
    }
}
