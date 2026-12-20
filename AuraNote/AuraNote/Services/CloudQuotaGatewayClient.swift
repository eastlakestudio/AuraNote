import Foundation

/// Exchanges Apple's signed AppTransaction for access to the user's cloud balance.
final class CloudQuotaGatewayClient: @unchecked Sendable {
    static let shared = CloudQuotaGatewayClient()

    static let defaultBaseURL = "https://padap.cn"
    static let defaultAppId = "auranote"
    static let gatewayOverrideDefaultsKey = "auranote_cloud_gateway_url"

    private let proofProvider: @Sendable (Bool) async throws -> AuraNoteAccountProof
    let appId: String
    private let customSession: URLSession?
    private let customBaseURL: String?

    init(
        appId: String = CloudQuotaGatewayClient.defaultAppId,
        session: URLSession? = nil,
        baseURL: String? = nil,
        proofProvider: @escaping @Sendable (Bool) async throws -> AuraNoteAccountProof = { refresh in
            try await AuraNoteAccountService.currentProof(refresh: refresh)
        }
    ) {
        self.proofProvider = proofProvider
        self.appId = appId
        self.customSession = session
        self.customBaseURL = baseURL
    }

    var baseURLString: String {
        if let customBaseURL, !customBaseURL.isEmpty {
            return customBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        #if DEBUG
        if let override = UserDefaults.standard.string(forKey: Self.gatewayOverrideDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        #endif
        return Self.defaultBaseURL
    }

    func makeRequestSession(requestTimeout: TimeInterval = 60, resourceTimeout: TimeInterval = 120) -> URLSession {
        if let customSession { return customSession }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        NetworkProxyManager.shared.applyProxy(
            to: config,
            proxyString: SettingsManager.shared.customProxyURL,
            isEnabled: SettingsManager.shared.isCustomProxyEnabled
        )
        return URLSession(configuration: config)
    }

    var appVersionHeader: String {
        let ver = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
        #if DEBUG
        return "\(ver)-dbg"
        #else
        return ver
        #endif
    }

    func currentProof(refresh: Bool = false) async throws -> AuraNoteAccountProof {
        try await proofProvider(refresh)
    }

    func currentAccountScope() async throws -> String {
        try await currentProof().scope
    }

    func fetchQuota(
        proof: AuraNoteAccountProof,
        regionTag: String = AuraNoteRegionRouter.shared.gatewayRegionTag,
        legacyPurchaseJWSs: [String] = [],
        restorePurchases: Bool = false
    ) async throws -> CloudQuotaSnapshot {
        var body: [String: Any] = ["region": regionTag]
        if restorePurchases { body["restorePurchases"] = true }
        if !legacyPurchaseJWSs.isEmpty { body["legacyPurchaseJWSs"] = legacyPurchaseJWSs }
        let json = try await accountRequest("quota", proof: proof, body: body)
        guard let remaining = json["remainingSeconds"] as? Int else {
            throw CloudQuotaError.networkError("网关余额响应解析失败")
        }
        let providerRaw = (json["recommendedProvider"] as? String) ?? "qwen"
        return CloudQuotaSnapshot(
            recoveryAccount: try decodeRecoveryAccount(json),
            remainingSeconds: remaining,
            totalPurchasedSeconds: (json["totalPurchasedSeconds"] as? Int) ?? 0,
            totalConsumedSeconds: (json["totalConsumedSeconds"] as? Int) ?? 0,
            welcomeGranted: (json["welcomeGranted"] as? Bool) ?? false,
            welcomeSeconds: (json["welcomeSeconds"] as? Int) ?? 0,
            recommendedProvider: OfficialCloudProvider(rawValue: providerRaw) ?? .aliyunQwen,
            legacyBalancePending: json["legacyBalancePending"] as? Bool
        )
    }

    private func decodeRecoveryAccount(_ json: [String: Any]) throws -> CloudQuotaSnapshot.RecoveryAccount? {
        guard let value = json["recoveryAccount"], !(value is NSNull) else { return nil }
        guard let record = value as? [String: Any] else { throw URLError(.cannotParseResponse) }
        let data = try JSONSerialization.data(withJSONObject: record)
        return try JSONDecoder().decode(CloudQuotaSnapshot.RecoveryAccount.self, from: data)
    }

    func registerRecoveryAccount(proof: AuraNoteAccountProof) async throws -> CloudQuotaSnapshot.RecoveryAccount {
        let json = try await accountRequest("recovery/register", proof: proof, body: [:])
        guard json["success"] as? Bool == true, let account = try decodeRecoveryAccount(json) else {
            throw URLError(.cannotParseResponse)
        }
        return account
    }

    func deleteRecoveryAccount(proof: AuraNoteAccountProof, id: UUID) async throws {
        let json = try await accountRequest("recovery/delete", proof: proof, body: [
            "recoveryAccountID": id.uuidString.lowercased(),
        ])
        guard json["success"] as? Bool == true, json["recoveryAccount"] is NSNull else {
            throw URLError(.cannotParseResponse)
        }
    }

    // MARK: - 2. StoreKit 2 消耗型内购 JWS 验签入账

    struct CreditPurchaseResponse: Equatable, Sendable {
        let transactionId: String
        let productId: String
        let creditedSeconds: Int
        let remainingSeconds: Int
        let alreadyCredited: Bool
    }

    func creditPurchase(
        proof: AuraNoteAccountProof,
        signedTransactionJWS: String
    ) async throws -> CreditPurchaseResponse {
        let json = try await accountRequest("iap/credit", proof: proof, body: [
            "signedTransactionJWS": signedTransactionJWS,
        ])
        guard let transactionId = json["transactionId"] as? String,
              let productId = json["productId"] as? String,
              let credited = json["creditedSeconds"] as? Int,
              let remaining = json["remainingSeconds"] as? Int,
              let alreadyCredited = json["alreadyCredited"] as? Bool else {
            throw CloudQuotaError.transactionFailed("服务端充值响应格式无效")
        }
        return CreditPurchaseResponse(transactionId: transactionId, productId: productId,
                                      creditedSeconds: credited, remainingSeconds: remaining,
                                      alreadyCredited: alreadyCredited)
    }

    // MARK: - 3. 纯握手申请会话块短期临时凭证（支持国内 Qwen / 海外 Gemini，0 音频过网关）

    func leaseToken(
        provider: OfficialCloudProvider,
        durationSeconds: Int
    ) async throws -> CloudLeaseTicket {
        let proof = try await currentProof()
        let json = try await accountRequest("lease", proof: proof, body: [
            "provider": provider.rawValue,
            "durationSeconds": max(1, durationSeconds),
        ])
        guard let leaseId = json["leaseId"] as? String, !leaseId.isEmpty,
              let token = json["ephemeralToken"] as? String, !token.isEmpty else {
            throw CloudQuotaError.networkError("网关未返回有效的短期临时凭证")
        }

        let expiresMs: Int64?
        if let n = json["expiresAtMs"] as? Int64 {
            expiresMs = n
        } else if let n = json["expiresAtMs"] as? Int {
            expiresMs = Int64(n)
        } else if let d = json["expiresAtMs"] as? Double {
            expiresMs = Int64(d)
        } else {
            expiresMs = nil
        }

        let defaultModel = provider == .aliyunQwen
            ? DashScopeQwenASRService.defaultModelName
            : HostedMAITranscriptionClient.defaultModelName
        let defaultEndpoint = provider == .aliyunQwen
            ? DashScopeQwenASRService.defaultEndpoint
            : baseURLString + HostedMAITranscriptionClient.transcribePath

        return CloudLeaseTicket(
            appId: (json["appId"] as? String) ?? appId,
            leaseId: leaseId,
            provider: (json["provider"] as? String) ?? provider.rawValue,
            model: (json["model"] as? String) ?? defaultModel,
            endpoint: (json["endpoint"] as? String) ?? defaultEndpoint,
            ephemeralToken: token,
            expiresAtMs: expiresMs,
            leasedSeconds: (json["leasedSeconds"] as? Int) ?? durationSeconds,
            remainingSeconds: (json["remainingSeconds"] as? Int) ?? 0,
            accountScope: proof.scope
        )
    }

    // MARK: - 4. 会话块结束汇总冲正（上报累计实耗秒数与切片段数，退回未用余量）

    func settleLease(
        leaseId: String,
        actualUsedSeconds: Int,
        clipCount: Int,
        expectedAccountScope: String
    ) async throws -> Int {
        let proof = try await currentProof()
        guard proof.scope == expectedAccountScope else { throw CloudQuotaError.invalidAccount }
        let json = try await accountRequest("settle", proof: proof, body: [
            "leaseId": leaseId, "actualUsedSeconds": max(0, actualUsedSeconds), "clipCount": max(0, clipCount),
        ])
        guard let remaining = json["remainingSeconds"] as? Int else {
            throw CloudQuotaError.networkError("网关结算响应解析失败")
        }
        return remaining
    }

    // MARK: - 5. 全球统一短期临时凭证租约与结算（国内百炼 st-lt-v1 / 海外 OpenRouter 用完即焚子 Key，0 音频/文本过网关）

    func leaseEphemeralToken(
        provider: EphemeralLeaseProvider,
        purpose: EphemeralLeasePurpose,
        durationSeconds: Int
    ) async throws -> EphemeralLeaseTicket {
        let proof = try await currentProof()
        let json = try await accountRequest("ephemeral/lease", proof: proof, body: [
            "provider": provider.rawValue,
            "purpose": purpose.rawValue,
            "durationSeconds": max(1, durationSeconds),
        ])
        guard let leaseId = json["leaseId"] as? String, !leaseId.isEmpty,
              let token = json["ephemeralToken"] as? String, !token.isEmpty,
              let model = json["model"] as? String, !model.isEmpty,
              let endpoint = json["endpoint"] as? String, !endpoint.isEmpty else {
            throw CloudQuotaError.networkError("网关未返回有效的短期临时凭证")
        }

        let expiresMs: Int64?
        if let n = json["expiresAtMs"] as? Int64 {
            expiresMs = n
        } else if let n = json["expiresAtMs"] as? Int {
            expiresMs = Int64(n)
        } else if let d = json["expiresAtMs"] as? Double {
            expiresMs = Int64(d)
        } else {
            expiresMs = nil
        }

        let resolvedProvider = (json["provider"] as? String).flatMap(EphemeralLeaseProvider.init(rawValue:)) ?? provider
        let resolvedPurpose = (json["purpose"] as? String).flatMap(EphemeralLeasePurpose.init(rawValue:)) ?? purpose
        return EphemeralLeaseTicket(
            leaseId: leaseId,
            provider: resolvedProvider,
            purpose: resolvedPurpose,
            model: model,
            endpoint: endpoint,
            ephemeralToken: token,
            expiresAtMs: expiresMs,
            leasedSeconds: (json["leasedSeconds"] as? Int) ?? durationSeconds,
            remainingSeconds: (json["remainingSeconds"] as? Int) ?? 0,
            accountScope: proof.scope
        )
    }

    func settleEphemeralLease(
        leaseId: String,
        actualUsedSeconds: Int,
        clipCount: Int,
        expectedAccountScope: String
    ) async throws -> EphemeralSettleResult {
        let proof = try await currentProof()
        guard proof.scope == expectedAccountScope else { throw CloudQuotaError.invalidAccount }
        let json = try await accountRequest("ephemeral/settle", proof: proof, body: [
            "leaseId": leaseId,
            "actualUsedSeconds": max(0, actualUsedSeconds),
            "clipCount": max(0, clipCount),
        ])
        guard let remaining = json["remainingSeconds"] as? Int else {
            throw CloudQuotaError.networkError("网关结算响应解析失败")
        }
        return EphemeralSettleResult(
            alreadySettled: (json["alreadySettled"] as? Bool) ?? false,
            chargedSeconds: (json["chargedSeconds"] as? Int) ?? max(0, actualUsedSeconds),
            refundedSeconds: (json["refundedSeconds"] as? Int) ?? 0,
            remainingSeconds: remaining
        )
    }

    func settleLegacyLease(leaseId: String, actualUsedSeconds: Int, clipCount: Int) async throws {
        guard let oldID = AuraNoteAccountService.legacyAccountID, !oldID.isEmpty else {
            throw CloudQuotaError.invalidAccount
        }
        let json = try await postJSON(path: "/api/speech/settle", body: [
            "appId": appId, "userId": oldID, "leaseId": leaseId,
            "actualUsedSeconds": max(0, actualUsedSeconds), "clipCount": max(0, clipCount),
        ], legacyAccount: oldID)
        guard json["remainingSeconds"] is Int else {
            throw CloudQuotaError.networkError("网关结算响应解析失败")
        }
    }

    private func accountRequest(
        _ action: String, proof: AuraNoteAccountProof, body: [String: Any]
    ) async throws -> [String: Any] {
        #if DEBUG
        guard proof.environment != .xcode else {
            throw CloudQuotaError.serviceUnconfigured("Xcode 本地模拟购买仅供测试收银台。真实云端转写可使用自带密钥 BYOK。")
        }
        #endif
        var payload = body
        payload["appTransactionJWS"] = proof.signedTransaction
        return try await postJSON(path: "/api/auranote/account/\(action)", body: payload)
    }

    private func postJSON(path: String, body: [String: Any], legacyAccount: String? = nil) async throws -> [String: Any] {
        guard let url = URL(string: baseURLString + path) else {
            throw CloudQuotaError.networkError("无效的网关地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(appVersionHeader, forHTTPHeaderField: "X-App-Version")
        if let legacyAccount {
            req.setValue(legacyAccount, forHTTPHeaderField: "X-User-Id")
        }
        if let optionalKey = Bundle.main.object(forInfoDictionaryKey: "AuraNoteGatewayAPIKey") as? String,
           !optionalKey.isEmpty {
            req.setValue(optionalKey, forHTTPHeaderField: "X-Api-Key")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await perform(req)
        guard (200...299).contains(http.statusCode) else {
            throw parseError(data: data, statusCode: http.statusCode)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CloudQuotaError.networkError("云端时长服务返回的响应无效")
        }
        return json
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = makeRequestSession()
        do {
            let (data, resp) = try await session.data(for: request)
            guard let http = resp as? HTTPURLResponse else {
                throw CloudQuotaError.networkError("未获得 HTTP 响应")
            }
            return (data, http)
        } catch let quotaErr as CloudQuotaError {
            throw quotaErr
        } catch {
            throw CloudQuotaError.networkError(error.localizedDescription)
        }
    }

    private func parseError(data: Data, statusCode: Int) -> CloudQuotaError {
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (json["code"] as? String) ?? "HTTP_\(statusCode)"
        let message = (json["error"] as? String) ?? (String(data: data, encoding: .utf8) ?? "未知网关错误")

        if code == "APPLE_ACCOUNT_UNAVAILABLE" || code.hasPrefix("APP_JWS_") {
            return .invalidAccount
        }
        if statusCode == 402 || code == "QUOTA_EXCEEDED" {
            let rem = (json["remainingSeconds"] as? Int) ?? 0
            let req = (json["requiredSeconds"] as? Int) ?? 1
            return .quotaExceeded(remainingSeconds: rem, requiredSeconds: req)
        }
        if statusCode == 503 || code.hasSuffix("_UNCONFIGURED") {
            return .serviceUnconfigured(message)
        }
        if code.hasPrefix("JWS_") || code == "TX_ALREADY_USED" {
            return .transactionFailed(message)
        }
        return .gatewayHTTP(statusCode: statusCode, code: code, message: message)
    }
}
