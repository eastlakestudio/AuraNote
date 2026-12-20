import AppKit
import Foundation
import Observation
import StoreKit

/// StoreKit 2 消耗型云端时长包管理器
/// - 负责拉取三档消耗型商品（5h / 20h / 60h）、发起购买、监听未完成交易（`Transaction.updates` & `Transaction.unfinished`）
/// - Official purchases finish after gateway credit. Xcode test purchases finish locally.
@MainActor
@Observable
final class StoreKitQuotaManager {
    static let shared = StoreKitQuotaManager()

    static let quotaDidChangeNotification = Notification.Name("AuraNoteCloudQuotaDidChange")
    private static let cachePrefix = "auranote_apple_quota_v1."
    private var accountScope: String?
    private var accountResolutionNumber: UInt = 0
    private let defaults: UserDefaults
    private var checkedHistoryScope: String?
    #if DEBUG
    private(set) var isLocalStoreKitTest = false
    #else
    var isLocalStoreKitTest: Bool { false }
    #endif

    private(set) var snapshot: CloudQuotaSnapshot = .empty
    private(set) var hasQuotaSnapshot = false
    private(set) var storeProducts: [String: Product] = [:]
    private(set) var isLoadingProducts: Bool = false
    private(set) var isRefreshingQuota: Bool = false
    private(set) var purchasingProductId: String? = nil

    enum RecordingAvailability: Equatable {
        case available
        case depleted
        case checking
        case unknown(String?)

        func unavailableReason(isEnglish: Bool) -> String? {
            switch self {
            case .available: return nil
            case .depleted: return isEnglish ? "No transcription time remaining" : "剩余转写时长不足"
            case .checking: return isEnglish ? "Checking balance…" : "正在查询余额…"
            case .unknown(let reason): return reason ?? (isEnglish ? "Balance unavailable" : "无法查询余额")
            }
        }
    }

    var recordingAvailability: RecordingAvailability {
        // selectAccount clears the old snapshot before restoring the verified account's own cache.
        if accountScope != nil, hasQuotaSnapshot, !isLocalStoreKitTest {
            return snapshot.hasQuota() ? .available : .depleted
        }
        return isRefreshingQuota ? .checking : .unknown(lastErrorMessage)
    }

    /// Re-check the App Store identity before using its cached balance to start a session.
    @discardableResult
    func verifyRecordingAccount() async -> RecordingAvailability {
        do {
            _ = try await resolveAccount()
        } catch {
            if !(error is CancellationError), accountScope == nil { lastErrorMessage = error.localizedDescription }
        }
        return recordingAvailability
    }

    var lastErrorMessage: String? = nil
    var lastPurchaseBanner: String? = nil
    /// 全局控制时长商店弹窗展示
    var showQuotaStoreSheet: Bool = false

    enum RecoveryAction: Equatable {
        case restore
        case register
        case delete(UUID)
    }

    private(set) var recoveryAction: RecoveryAction?
    private(set) var recoveryFeedback: String?
    private let synchronizeStore: @Sendable () async throws -> Void
    private let gatewayClient: CloudQuotaGatewayClient
    private var foregroundObserver: NSObjectProtocol?
    private var updatesListenerTask: Task<Void, Never>?
    private var hasStarted = false

    init(gatewayClient: CloudQuotaGatewayClient = .shared, defaults: UserDefaults = .standard,
         synchronizeStore: @escaping @Sendable () async throws -> Void = { try await AppStore.sync() }) {
        self.synchronizeStore = synchronizeStore
        self.gatewayClient = gatewayClient
        self.defaults = defaults
    }

    /// 应用启动时初始化：开启 StoreKit 交易监听、补齐未完成订单、刷新配额与商品价格
    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refreshQuota() }
        }

        updatesListenerTask = Task.detached(priority: .utility) { [weak self] in
            for await verificationResult in Transaction.updates {
                await self?.handleTransactionVerification(verificationResult)
            }
        }

        Task {
            async let p: Void = loadProducts()
            async let q: Void = refreshQuota()
            _ = await (p, q)
        }
    }

    /// 从 App Store 拉取消耗型商品实时本地化价格
    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let ids = AuraNoteQuotaProduct.allCases.map(\.rawValue)
            let fetched = try await Product.products(for: ids)
            var map: [String: Product] = [:]
            for prod in fetched {
                map[prod.id] = prod
            }
            self.storeProducts = map
        } catch {
            AppLog.warn("[StoreKitQuota] Failed to fetch StoreKit products: \(error.localizedDescription)")
        }
    }

    func refreshQuota(refreshAppTransaction: Bool = false) async {
        guard !isRefreshingQuota else { return }
        isRefreshingQuota = true
        defer { isRefreshingQuota = false }

        if refreshAppTransaction {
            recoveryFeedback = nil
            lastPurchaseBanner = nil
        }
        var requestedScope: String?
        do {
            let proof = try await resolveAccount(refresh: refreshAppTransaction)
            requestedScope = proof.scope
            let shouldRecover = checkedHistoryScope != proof.scope || refreshAppTransaction
            if isLocalStoreKitTest {
                if shouldRecover {
                    await recoverUnfinishedTransactions(for: proof)
                    if accountScope == proof.scope { checkedHistoryScope = proof.scope }
                }
                return
            }
            _ = await AuraNoteRegionRouter.shared.resolveOfficialProvider()
            let latest: CloudQuotaSnapshot
            if shouldRecover {
                await OfficialCloudTranscriptionService.shared.recoverPendingLeases()
                latest = try await fetchQuotaWithPurchaseHistory(proof)
            } else {
                latest = try await gatewayClient.fetchQuota(proof: proof)
            }

            // StoreKit may have switched accounts while the gateway was answering.
            guard try await resolveAccount().scope == proof.scope else { return }
            applySnapshot(latest, accountScope: proof.scope)
            checkedHistoryScope = latest.legacyBalancePending == true ? nil : proof.scope
            if latest.legacyBalancePending == true {
                let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
                lastErrorMessage = isEN
                    ? "An earlier balance is awaiting purchase verification. Use the original App Store account and refresh."
                    : "部分旧余额仍待核对。请使用原购买账户登录 App Store 后刷新。"
            } else {
                lastErrorMessage = nil
            }
            if shouldRecover {
                await recoverUnfinishedTransactions(for: proof)
            }
        } catch is CancellationError {
            return
        } catch {
            guard requestedScope == nil || accountScope == nil || accountScope == requestedScope else { return }
            if error as? CloudQuotaError == .invalidAccount { selectAccount(nil) }
            lastErrorMessage = error.localizedDescription
            AppLog.warn("[StoreKitQuota] Quota refresh failed: \(error.localizedDescription)")
        }
    }

    /// Only a user-initiated restore may prompt for App Store authentication.
    /// Finished transactions prove ownership for migration, never a new credit.
    func performRecovery(_ action: RecoveryAction) async {
        guard !isRefreshingQuota, purchasingProductId == nil, !isLocalStoreKitTest else { return }
        recoveryAction = action
        recoveryFeedback = nil
        isRefreshingQuota = true
        defer {
            isRefreshingQuota = false
            recoveryAction = nil
            recoveryFeedback = lastErrorMessage ?? lastPurchaseBanner
        }
        lastErrorMessage = nil
        lastPurchaseBanner = nil
        let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
        let expectedScope = accountScope
        do {
            if action == .restore { try await synchronizeStore() }
            try Task.checkCancellation()
            let proof = try await resolveAccount(refresh: action == .restore)
            guard !isLocalStoreKitTest, expectedScope == nil || expectedScope == proof.scope else {
                throw CloudQuotaError.invalidAccount
            }
            switch action {
            case .restore:
                await OfficialCloudTranscriptionService.shared.recoverPendingLeases()
                await recoverUnfinishedTransactions(for: proof)
                guard lastErrorMessage == nil else { return }
                try Task.checkCancellation()
                guard try await resolveAccount().scope == proof.scope else { throw CloudQuotaError.invalidAccount }
                let latest = try await fetchQuotaWithPurchaseHistory(proof, restoring: true)
                guard try await resolveAccount().scope == proof.scope else { throw CloudQuotaError.invalidAccount }
                applySnapshot(latest, accountScope: proof.scope)
                if latest.legacyBalancePending == true {
                    checkedHistoryScope = nil
                    lastErrorMessage = isEN
                        ? "Some purchases still need verification. Sign in to the App Store with the original account and try again."
                        : "部分旧订单仍待核对，请用原购买账户登录 App Store 后重试。"
                    return
                }
                checkedHistoryScope = proof.scope
                if latest.remainingSeconds > 0 {
                    lastPurchaseBanner = isEN
                        ? "Balance restored. \(latest.formattedHMS) remaining."
                        : "已恢复余额，剩余 \(latest.formattedHMS)。"
                } else if latest.totalPurchasedSeconds > 0 {
                    lastPurchaseBanner = isEN ? "Purchases verified. No unused time remains." : "已核对购买记录，没有剩余时长。"
                } else {
                    lastPurchaseBanner = isEN ? "No purchases found for this App Store account." : "此 App Store 账户下未找到购买记录。"
                }
            case .register, .delete:
                let profile: CloudQuotaSnapshot.RecoveryAccount?
                if case .delete(let id) = action {
                    guard id == snapshot.recoveryAccount?.id else { throw CloudQuotaError.invalidAccount }
                    try await gatewayClient.deleteRecoveryAccount(proof: proof, id: id)
                    profile = nil
                } else {
                    profile = try await gatewayClient.registerRecoveryAccount(proof: proof)
                }
                guard try await resolveAccount().scope == proof.scope else { throw CloudQuotaError.invalidAccount }
                snapshot.recoveryAccount = profile
                if hasQuotaSnapshot { applySnapshot(snapshot, accountScope: proof.scope) }
                lastPurchaseBanner = profile != nil
                    ? (isEN ? "Recovery account registered. Use this App Store account on your other Macs." : "恢复账户已注册。在其他 Mac 上使用同一 App Store 账户即可找回余额。")
                    : (isEN ? "Recovery account deleted. Your unused time is unchanged." : "已删除恢复账户，未用时长已保留。")
            }
        } catch StoreKitError.userCancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            if error as? CloudQuotaError == .invalidAccount {
                lastErrorMessage = isEN
                    ? "Check that you’re using the original App Store account, then try again."
                    : "请确认已登录原 App Store 账户，然后重试。"
            } else {
                lastErrorMessage = isEN
                    ? "Couldn’t confirm the result. Check your connection and refresh your balance before trying again."
                    : "暂时无法确认操作结果，请检查网络，刷新余额后再试。"
            }
        }
    }

    private func fetchQuotaWithPurchaseHistory(_ proof: AuraNoteAccountProof, restoring: Bool = false) async throws -> CloudQuotaSnapshot {
        var batch: [String] = []
        for await verification in Transaction.all {
            guard case .verified(let purchase) = verification,
                  purchase.productType == .consumable, purchase.appBundleID == Bundle.main.bundleIdentifier,
                  purchase.revocationDate == nil, proof.matches(purchase),
                  AuraNoteQuotaProduct(rawValue: purchase.productID) != nil else { continue }
            try Task.checkCancellation()
            if batch.count == 20 {
                _ = try await gatewayClient.fetchQuota(proof: proof, legacyPurchaseJWSs: batch)
                batch.removeAll(keepingCapacity: true)
            }
            batch.append(verification.jwsRepresentation)
        }
        try Task.checkCancellation()
        return try await gatewayClient.fetchQuota(proof: proof, legacyPurchaseJWSs: batch, restorePurchases: restoring)
    }

    private func resolveAccount(refresh: Bool = false) async throws -> AuraNoteAccountProof {
        accountResolutionNumber &+= 1
        let request = accountResolutionNumber
        do {
            let proof = try await gatewayClient.currentProof(refresh: refresh)
            if request == accountResolutionNumber {
                selectAccount(proof)
            } else if accountScope != proof.scope {
                // A newer verification already selected a different account.
                throw CancellationError()
            }
            return proof
        } catch {
            guard request == accountResolutionNumber else { throw CancellationError() }
            selectAccount(nil)
            throw error
        }
    }

    private func selectAccount(_ proof: AuraNoteAccountProof?) {
        if let env = proof?.environment {
            AuraNoteRegionRouter.shared.updateAppStoreEnvironment(env)
        }
        let scope = proof?.scope
        guard scope != accountScope else { return }
        accountScope = scope
        #if DEBUG
        isLocalStoreKitTest = proof?.environment == .xcode
        #endif
        checkedHistoryScope = nil
        recoveryFeedback = nil
        snapshot = .empty
        hasQuotaSnapshot = false
        lastErrorMessage = nil
        lastPurchaseBanner = nil
        if !isLocalStoreKitTest, let scope, let data = defaults.data(forKey: Self.cachePrefix + scope),
           let cached = try? JSONDecoder().decode(CloudQuotaSnapshot.self, from: data) {
            snapshot = cached
            hasQuotaSnapshot = true
        }
        NotificationCenter.default.post(name: Self.quotaDidChangeNotification, object: nil)
    }

    func updateRemainingSeconds(_ seconds: Int, accountScope: String) {
        guard self.accountScope == accountScope else { return }
        var updated = snapshot
        updated.remainingSeconds = max(0, seconds)
        applySnapshot(updated, accountScope: accountScope)
    }

    /// 获取指定档位的本地化展示价格（优先 StoreKit 实时价格，未就绪时回退预设价格）
    func displayPrice(for tier: AuraNoteQuotaProduct) -> String {
        if let product = storeProducts[tier.rawValue] {
            return product.displayPrice
        }
        return tier.fallbackPriceDisplay(isChinaRegion: AuraNoteRegionRouter.shared.isChinaMainland)
    }

    /// 发起消耗型时长包购买
    func purchase(_ tier: AuraNoteQuotaProduct) async {
        guard purchasingProductId == nil, recoveryAction == nil else { return }
        lastErrorMessage = nil
        lastPurchaseBanner = nil
        recoveryFeedback = nil
        purchasingProductId = tier.rawValue
        defer { purchasingProductId = nil }

        if storeProducts[tier.rawValue] == nil {
            await loadProducts()
        }

        guard let product = storeProducts[tier.rawValue] else {
            let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
            lastErrorMessage = isEN
                ? "Unable to connect to App Store products right now. Please check your network or use BYOK / Apple Native Offline mode."
                : "暂无法从 App Store 加载内购商品，请检查网络连接（或切换至自带密钥 BYOK / Apple 原生离线模式）。"
            return
        }

        do {
            let proof = try await resolveAccount()
            if !isLocalStoreKitTest {
                // Check that the gateway accepts Apple identity before asking the user to pay.
                let latest = try await gatewayClient.fetchQuota(proof: proof)
                guard try await resolveAccount().scope == proof.scope else {
                    lastErrorMessage = CloudQuotaError.invalidAccount.localizedDescription
                    return
                }
                applySnapshot(latest, accountScope: proof.scope)
            }
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                await handleTransactionVerification(verification, expectedScope: proof.scope, purchasedTier: tier)
            case .userCancelled:
                break
            case .pending:
                let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
                if isLocalStoreKitTest {
                    lastPurchaseBanner = isEN ? "Test purchase is pending approval." : "模拟购买正在等待批准。"
                    break
                }
                lastErrorMessage = isEN
                    ? "Purchase is pending approval. Hours will be credited automatically once approved."
                    : "购买正在等待家长/账户批准，通过后将自动到账。"
            @unknown default:
                break
            }
        } catch {
            if error as? CloudQuotaError == .invalidAccount { selectAccount(nil) }
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 补单与验签入账

    private func recoverUnfinishedTransactions(for proof: AuraNoteAccountProof) async {
        let validIds = Set(AuraNoteQuotaProduct.allCases.map(\.rawValue))
        for await verification in Transaction.unfinished {
            if case .verified(let tx) = verification, validIds.contains(tx.productID), proof.matches(tx) {
                await handleTransactionVerification(verification, expectedScope: proof.scope)
            }
        }
    }

    private func handleTransactionVerification(
        _ verification: VerificationResult<Transaction>, expectedScope: String? = nil,
        purchasedTier: AuraNoteQuotaProduct? = nil
    ) async {
        guard case .verified(let transaction) = verification else {
            lastErrorMessage = "App Store 交易本地签名校验未通过"
            return
        }

        guard let tier = AuraNoteQuotaProduct(rawValue: transaction.productID) else { return }

        do {
            let proof = try await resolveAccount()
            guard transaction.appBundleID == Bundle.main.bundleIdentifier, transaction.productType == .consumable,
                  transaction.revocationDate == nil, proof.matches(transaction), expectedScope == nil || expectedScope == proof.scope,
                  purchasedTier == nil || purchasedTier == tier else { throw CloudQuotaError.invalidAccount }
            let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
            #if DEBUG
            if proof.environment == .xcode {
                await transaction.finish()
                guard let current = try? await resolveAccount(), current.scope == proof.scope else { return }
                lastErrorMessage = nil
                lastPurchaseBanner = isEN
                    ? "Test purchase completed. Your cloud balance is unchanged."
                    : "模拟购买成功，云端余额未变动。"
                return
            }
            #endif
            let resp = try await gatewayClient.creditPurchase(proof: proof, signedTransactionJWS: verification.jwsRepresentation)
            guard resp.transactionId == String(transaction.id),
                  resp.productId == tier.rawValue, resp.creditedSeconds == tier.seconds else {
                throw CloudQuotaError.transactionFailed("网关未确认此笔订单入账")
            }
            await transaction.finish()
            guard let current = try? await resolveAccount(), current.scope == proof.scope else { return }
            updateRemainingSeconds(resp.remainingSeconds, accountScope: proof.scope)
            if purchasedTier != nil {
                lastPurchaseBanner = isEN
                    ? "Added \(tier.hours) hours of cloud transcription time!"
                    : "充值成功！已到账 \(tier.hours) 小时云端高精转写时长。"
            }
            AppLog.info("[StoreKitQuota] Credited product=\(tier.rawValue)")
        } catch {
            // 关键：入账失败绝不调用 transaction.finish()，下次启动或重试时由 Transaction.unfinished 自动补单！
            AppLog.error("[StoreKitQuota] Credit failed for tx=\(transaction.id) (kept unfinished for retry): \(error.localizedDescription)")
            lastErrorMessage = error.localizedDescription
        }
    }

    private func applySnapshot(_ newSnapshot: CloudQuotaSnapshot, accountScope: String) {
        guard !isLocalStoreKitTest, self.accountScope == accountScope else { return }
        snapshot = newSnapshot
        hasQuotaSnapshot = true
        if let encoded = try? JSONEncoder().encode(newSnapshot) {
            defaults.set(encoded, forKey: Self.cachePrefix + accountScope)
        }
        NotificationCenter.default.post(name: Self.quotaDidChangeNotification, object: nil)
    }
}
