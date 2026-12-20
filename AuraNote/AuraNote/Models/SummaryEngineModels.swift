import Foundation

/// 会议 AI 纪要整理引擎两档模式
enum SummaryEngineTier: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 官方内置云端纪要（复用云端时长余额，国内直连阿里云百炼千问，海外直连 OpenRouter）
    case officialBuiltin = "official_builtin"
    /// 用户自带密钥云端大模型（BYOK）
    case byok = "byok"

    var id: String { rawValue }
}

/// 官方内置 AI 纪要按有效非空白字符数折算云端时长的统一计价规则（与 VoxNotes / padap.cn 网关 1:1 对齐）
enum SummaryCreditPricing {
    /// 每 2,000 个非空白转写字符折算 1 分钟（60 秒）云端时长
    static let charactersPerUnit: Int = 2_000
    /// 单个计价阶梯对应的云端时长秒数（60 秒 = 1 分钟）
    static let secondsPerUnit: Int = 60
    /// 单次纪要最低折算时长（60 秒 = 1 分钟）
    static let minimumBillableSeconds: Int = 60
    /// 单次纪要上限折算时长（与网关 MAX_SUMMARY_BILLABLE_SECONDS = 900s 对齐）
    static let maximumBillableSeconds: Int = 900

    /// 统计有效非空白字符数
    static func nonWhitespaceCharacterCount(in text: String) -> Int {
        text.unicodeScalars.reduce(into: 0) { count, scalar in
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                count += 1
            }
        }
    }

    /// 根据非空白有效字符数计算本次纪要应折算扣减的云端秒数（空文本为 0 秒）
    static func billableSeconds(forCharacterCount characterCount: Int) -> Int {
        guard characterCount > 0 else { return 0 }
        let units = (characterCount + charactersPerUnit - 1) / charactersPerUnit
        return min(maximumBillableSeconds, max(minimumBillableSeconds, units * secondsPerUnit))
    }

    /// 直接对完整转写文本计算应折算扣减的云端秒数
    static func billableSeconds(forTranscript text: String) -> Int {
        billableSeconds(forCharacterCount: nonWhitespaceCharacterCount(in: text))
    }
}

/// 全球统一短期临时凭证直连服务商（对应 `/api/auranote/account/ephemeral/lease`）
enum EphemeralLeaseProvider: String, Codable, Equatable, Sendable {
    /// 中国大陆区：阿里云百炼短期令牌 (`st-lt-v1...`) 直连 `dashscope.aliyuncs.com`
    case qwen
    /// 海外及港澳台区：OpenRouter 限时限额用完即焚子 Key 直连 `openrouter.ai`
    case openrouter

    static func from(officialProvider: OfficialCloudProvider) -> Self {
        officialProvider == .aliyunQwen ? .qwen : .openrouter
    }
}

/// 全球统一短期临时凭证用途
enum EphemeralLeasePurpose: String, Codable, Equatable, Sendable {
    case transcribe
    case summary
}

/// `/api/auranote/account/ephemeral/lease` 返回的短期临时凭证票据
struct EphemeralLeaseTicket: Codable, Equatable, Sendable {
    let leaseId: String
    let provider: EphemeralLeaseProvider
    let purpose: EphemeralLeasePurpose
    let model: String
    let endpoint: String
    let ephemeralToken: String
    let expiresAtMs: Int64?
    let leasedSeconds: Int
    let remainingSeconds: Int
    let accountScope: String
}

/// `/api/auranote/account/ephemeral/settle` 返回的结算结果
struct EphemeralSettleResult: Codable, Equatable, Sendable {
    let alreadySettled: Bool
    let chargedSeconds: Int
    let refundedSeconds: Int
    let remainingSeconds: Int
}
