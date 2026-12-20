import StoreKit
import XCTest
@testable import AuraNote

/// 多应用共用纯鉴权网关客户端、单 Token 多切片复用、崩溃水表恢复及双区零音频过网关契约测试
final class CloudQuotaAndRouterTests: XCTestCase {

    func testHomeGuideWithoutMeetingsSkipsBatchAndEndsAtTranscription() {
        XCTAssertEqual(HomeGuideStep.steps(hasMeetings: false), [.settings, .hotwords, .contacts, .language, .transcription])
    }

    func testHomeGuideWithMeetingsShowsBatchBeforeTranscription() {
        XCTAssertEqual(HomeGuideStep.steps(hasMeetings: true), [.settings, .hotwords, .contacts, .batch, .language, .transcription])
    }

    @MainActor
    func testStoreSheetHeaderOmitsWelcomeCreditCopy() {
        let zhTitle = CloudQuotaStoreSheet.headerTitle(isEnglish: false)
        let enTitle = CloudQuotaStoreSheet.headerTitle(isEnglish: true)
        XCTAssertFalse(zhTitle.contains("赠"))
        XCTAssertFalse(enTitle.lowercased().contains("welcome"))
        XCTAssertTrue(zhTitle.contains("时长包"))
        XCTAssertTrue(enTitle.contains("Time Packs"))
    }

    // MARK: - Mock URLProtocol & Mock Gemini Live WebSocket Transport

    private final class MockGatewayURLProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            do {
                let (resp, data) = try handler(request)
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private actor MockHostedMAITransport: HostedMAITranscriptionTransport {
        private(set) var callCount = 0
        private(set) var lastHotwords = ""
        private(set) var lastSpeakers: [String] = []
        private(set) var submittedSampleCounts: [Int] = []
        var remainingSeconds = 7198
        var cannedReply: String = "Welcome to AuraNote Microsoft MAI transcription."
        private var queuedReplies: [String] = []

        func setReplies(_ replies: [String]) {
            queuedReplies = replies
        }

        func transcribeSamples(
            samples: [Float],
            sampleRate: Int,
            languageCode: String?,
            hotwords: String,
            contextSpeakers: [String],
            clean: Bool
        ) async throws -> HostedMAITranscriptionResult {
            XCTAssertFalse(samples.isEmpty)
            callCount += 1
            lastHotwords = hotwords
            lastSpeakers = contextSpeakers
            submittedSampleCounts.append(samples.count)
            let reply = queuedReplies.isEmpty ? cannedReply : queuedReplies.removeFirst()
            let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            let seconds = (samples.count + sampleRate - 1) / sampleRate
            remainingSeconds = max(0, remainingSeconds - seconds)
            let dur = Double(samples.count) / Double(sampleRate)
            let sentences: [CloudDiarizedSentence] = trimmed.isEmpty ? [] : [
                CloudDiarizedSentence(speaker: "?", text: trimmed, startTime: 0, endTime: dur),
            ]
            return HostedMAITranscriptionResult(
                sentences: sentences,
                chargedSeconds: seconds,
                remainingSeconds: remainingSeconds,
                accountScope: CloudQuotaAndRouterTests.proof.scope
            )
        }
    }

    private static func readBodyJSON(from req: URLRequest) -> [String: Any]? {
        if let data = req.httpBody {
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        if let stream = req.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var all = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n > 0 { all.append(buf, count: n) } else { break }
            }
            return try? JSONSerialization.jsonObject(with: all) as? [String: Any]
        }
        return nil
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockGatewayURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suite = "AuraNoteLeaseTests_\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suite)!
        ud.removePersistentDomain(forName: suite)
        return (ud, suite)
    }

    override func tearDown() {
        MockGatewayURLProtocol.handler = nil
        super.tearDown()
    }

    // MARK: - 1. 双区路由与国区 BYOK 摘要保留测试

    func testRegionRouterRoutesChinaToQwenAndOverseasToMicrosoftMAI() {
        let router = AuraNoteRegionRouter(startListeningStorefront: false)

        router.debugOverrideCountryCode = "CHN"
        XCTAssertTrue(router.isChinaMainland)
        XCTAssertEqual(router.activeOfficialProvider, .aliyunQwen)
        XCTAssertEqual(router.gatewayRegionTag, "CN")
        XCTAssertTrue(router.isBYOKSummaryEnabled, "Mac 版国区须保留 BYOK 用户的 AI 纪要生成能力")

        for overseas in ["USA", "HKG", "TWN"] {
            router.debugOverrideCountryCode = overseas
            XCTAssertFalse(router.isChinaMainland)
            XCTAssertEqual(router.activeOfficialProvider, .microsoftMAI)
            XCTAssertEqual(router.gatewayRegionTag, "GLOBAL")
            XCTAssertTrue(router.isBYOKSummaryEnabled)
        }
    }

    private static let proof = AuraNoteAccountProof(appTransactionID: "10000001", environment: .sandbox,
                                                   signedTransaction: "signed-app-transaction")

    private func makeGateway(session: URLSession) -> CloudQuotaGatewayClient {
        CloudQuotaGatewayClient(session: session, baseURL: "https://padap.cn", proofProvider: { _ in Self.proof })
    }

    func testAccountScopeSurvivesReceiptRefreshAndSeparatesAccountsAndEnvironments() {
        let refreshed = AuraNoteAccountProof(appTransactionID: "10000001", environment: .sandbox,
                                             signedTransaction: "renewed-signature")
        let other = AuraNoteAccountProof(appTransactionID: "10000002", environment: .sandbox,
                                         signedTransaction: "different-account")
        let production = AuraNoteAccountProof(appTransactionID: "10000001", environment: .production,
                                              signedTransaction: "other-environment")
        XCTAssertEqual(Self.proof.scope, refreshed.scope)
        XCTAssertNotEqual(Self.proof.scope, other.scope)
        XCTAssertNotEqual(Self.proof.scope, production.scope)
    }

    func testAccountSwitchDefersSettlementWithoutSendingRequest() async throws {
        let gateway = makeGateway(session: makeMockSession())
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("Mismatched account must keep its lease pending")
            throw URLError(.badURL)
        }
        do {
            _ = try await gateway.settleLease(leaseId: "pending", actualUsedSeconds: 2, clipCount: 1,
                                              expectedAccountScope: "previous-account")
            XCTFail("Expected original lease owner")
        } catch let error as CloudQuotaError {
            XCTAssertEqual(error, .invalidAccount)
        }
    }

    func testLiveLeaseSwitchesAccountsAndSettlesWhenOriginalAccountReturns() async throws {
        let current = LockBox(Self.proof)
        let other = AuraNoteAccountProof(appTransactionID: "10000002", environment: .sandbox,
                                        signedTransaction: "other-app-transaction")
        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { _ in current.value })
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: defaults)
        let settled = LockBox<[String]>([])
        MockGatewayURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let body = try XCTUnwrap(Self.readBodyJSON(from: request))
            let owner = try XCTUnwrap(body["appTransactionJWS"] as? String)
            let json: [String: Any]
            switch url.lastPathComponent {
            case "lease":
                json = ["success": true, "leaseId": owner, "ephemeralToken": "test-token",
                        "leasedSeconds": 30, "remainingSeconds": 100]
            case "settle":
                XCTAssertEqual(body["leaseId"] as? String, owner)
                settled.value.append(owner)
                json = ["success": true, "remainingSeconds": 129]
            default:
                throw URLError(.unsupportedURL)
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: json))
        }

        let first = try await manager.acquireLiveTicket(provider: .aliyunQwen, neededSeconds: 1)
        current.value = other
        let second = try await manager.acquireLiveTicket(provider: .aliyunQwen, neededSeconds: 1)
        XCTAssertNotEqual(first.leaseId, second.leaseId)
        _ = await manager.flushActiveLiveLease()
        XCTAssertEqual(settled.value, [other.signedTransaction])

        current.value = Self.proof
        _ = await manager.recoverUnsettledLeases()
        let pending = await manager.pendingLeaseCount()
        XCTAssertEqual(pending, 0)
        XCTAssertEqual(settled.value, [other.signedTransaction, Self.proof.signedTransaction])
    }

    func testMissingAppStoreIdentityDoesNotIssueAnonymousLease() async throws {
        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { _ in
            throw CloudQuotaError.invalidAccount
        })
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("A verified App Store transaction is required before leasing")
            throw URLError(.badURL)
        }
        do {
            _ = try await gateway.leaseToken(provider: .aliyunQwen, durationSeconds: 1)
            XCTFail("Expected App Store identity error")
        } catch let error as CloudQuotaError {
            XCTAssertEqual(error, .invalidAccount)
        }
    }

    @MainActor
    func testRecoveryRegistrationRestoreAndDeletionPreserveServerBalance() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let syncs = LockBox(0)
        let actions = LockBox<[String]>([])
        let registered = LockBox(false)
        let id = UUID()
        let manager = StoreKitQuotaManager(gatewayClient: makeGateway(session: makeMockSession()), defaults: defaults) {
            syncs.value += 1
        }
        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            let body = try XCTUnwrap(Self.readBodyJSON(from: req))
            XCTAssertEqual(body["appTransactionJWS"] as? String, Self.proof.signedTransaction)
            XCTAssertNil(req.value(forHTTPHeaderField: "X-User-Id"))
            let path = url.path
            actions.value.append(path)
            var result: [String: Any] = ["success": true]
            switch path {
            case "/api/auranote/account/quota":
                XCTAssertEqual(body["restorePurchases"] as? Bool, syncs.value > 0 ? true : nil)
                result["remainingSeconds"] = 17_998
                result["totalPurchasedSeconds"] = 18_000
                result["totalConsumedSeconds"] = 2
            case "/api/auranote/account/recovery/register":
                registered.value = true
            case "/api/auranote/account/recovery/delete":
                XCTAssertEqual(body["recoveryAccountID"] as? String, id.uuidString.lowercased())
                registered.value = false
            default:
                XCTFail("Unexpected credit or other request")
            }
            if registered.value {
                var details: [String: Any] = ["id": id.uuidString, "registeredAt": 1_700_000_000_000]
                if syncs.value > 0 { details["lastRestoredAt"] = 1_700_000_010_000 }
                result["recoveryAccount"] = details
            } else {
                result["recoveryAccount"] = NSNull()
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: result))
        }

        await manager.refreshQuota()
        XCTAssertEqual(syncs.value, 0)
        XCTAssertNil(manager.snapshot.recoveryAccount)
        await manager.performRecovery(.register)
        XCTAssertEqual(manager.snapshot.recoveryAccount?.id, id)
        XCTAssertNil(manager.snapshot.recoveryAccount?.lastRestoredAt)
        XCTAssertEqual(syncs.value, 0)
        for _ in 0..<2 {
            await manager.performRecovery(.restore)
            XCTAssertEqual(manager.snapshot.remainingSeconds, 17_998)
            XCTAssertEqual(manager.snapshot.totalPurchasedSeconds, 18_000)
            XCTAssertEqual(manager.snapshot.recoveryAccount?.lastRestoredAt, 1_700_000_010_000)
            XCTAssertNil(manager.lastErrorMessage)
            XCTAssertTrue(manager.lastPurchaseBanner?.contains("04:59:58") == true)
        }
        XCTAssertEqual(syncs.value, 2)
        await manager.performRecovery(.delete(UUID()))
        XCTAssertNotNil(manager.lastErrorMessage)
        XCTAssertEqual(manager.snapshot.recoveryAccount?.id, id)
        await manager.performRecovery(.delete(id))
        XCTAssertNil(manager.snapshot.recoveryAccount)
        XCTAssertNil(manager.lastErrorMessage)
        XCTAssertEqual(manager.snapshot.remainingSeconds, 17_998)
        XCTAssertEqual(actions.value.count, 5)
        let fresh = StoreKitQuotaManager(gatewayClient: makeGateway(session: makeMockSession()), defaults: defaults)
        _ = await fresh.verifyRecordingAccount()
        XCTAssertNil(fresh.snapshot.recoveryAccount)
        XCTAssertEqual(fresh.snapshot.remainingSeconds, 17_998)
    }

    @MainActor
    func testRestoreDoesNotReportSuccessForCancellationFailureOrUnverifiedBalance() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = LockBox(0)
        let calls = LockBox(0)
        let manager = StoreKitQuotaManager(gatewayClient: makeGateway(session: makeMockSession()), defaults: defaults) {
            if state.value == 0 { throw StoreKitError.userCancelled }
            if state.value == 1 { throw URLError(.notConnectedToInternet) }
        }
        MockGatewayURLProtocol.handler = { req in
            calls.value += 1
            let url = try XCTUnwrap(req.url)
            let result: [String: Any] = ["remainingSeconds": 0, "totalPurchasedSeconds": state.value == 4 ? 18_000 : 0,
                                         "legacyBalancePending": state.value == 2]
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: result))
        }
        await manager.performRecovery(.restore)
        XCTAssertNil(manager.lastPurchaseBanner)
        XCTAssertNil(manager.lastErrorMessage)
        XCTAssertFalse(manager.isRefreshingQuota)
        XCTAssertNil(manager.recoveryAction)
        state.value = 1
        await manager.performRecovery(.restore)
        XCTAssertNil(manager.lastPurchaseBanner)
        XCTAssertNotNil(manager.lastErrorMessage)
        XCTAssertFalse(manager.hasQuotaSnapshot)
        XCTAssertEqual(calls.value, 0)
        state.value = 2
        await manager.performRecovery(.restore)
        XCTAssertNil(manager.lastPurchaseBanner)
        XCTAssertNotNil(manager.lastErrorMessage)
        state.value = 3
        await manager.performRecovery(.restore)
        let none = try XCTUnwrap(manager.lastPurchaseBanner)
        XCTAssertNil(manager.lastErrorMessage)
        state.value = 4
        await manager.performRecovery(.restore)
        let spent = try XCTUnwrap(manager.lastPurchaseBanner)
        XCTAssertNotEqual(spent, none)
        XCTAssertEqual(manager.snapshot.remainingSeconds, 0)
        await manager.performRecovery(.register)
        XCTAssertNil(manager.snapshot.recoveryAccount, "A legacy server must not appear to register an account")
        XCTAssertNil(manager.lastPurchaseBanner)
        XCTAssertNotNil(manager.lastErrorMessage)
    }

    @MainActor
    func testRecoveryDoesNotApplyResponsesToAnotherAppStoreAccount() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let current = LockBox(Self.proof)
        let other = AuraNoteAccountProof(appTransactionID: "2", environment: .sandbox, signedTransaction: "other")
        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { _ in current.value })
        let manager = StoreKitQuotaManager(gatewayClient: gateway, defaults: defaults, synchronizeStore: {})
        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            current.value = other
            let result: [String: Any] = ["success": true, "remainingSeconds": 7200,
                                         "recoveryAccount": ["id": UUID().uuidString, "registeredAt": 1_700_000_000_000] as [String: Any]]
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONSerialization.data(withJSONObject: result))
        }
        for action in [StoreKitQuotaManager.RecoveryAction.restore, .register] {
            current.value = Self.proof
            _ = await manager.verifyRecordingAccount()
            await manager.performRecovery(action)
            XCTAssertFalse(manager.hasQuotaSnapshot)
            XCTAssertNil(manager.snapshot.recoveryAccount)
            XCTAssertNil(manager.lastPurchaseBanner)
            XCTAssertNotNil(manager.lastErrorMessage)
        }
    }

    @MainActor
    func testManualRestoreIgnoresReentrantSyncAndBackgroundRefresh() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let began = expectation(description: "User opened App Store authentication")
        let waiting = LockBox<CheckedContinuation<Void, Never>?>(nil)
        let manager = StoreKitQuotaManager(gatewayClient: makeGateway(session: makeMockSession()), defaults: defaults) {
            guard waiting.value == nil else { return XCTFail("A second StoreKit sync was started") }
            await withCheckedContinuation { continuation in
                waiting.value = continuation
                began.fulfill()
            }
            throw StoreKitError.userCancelled
        }
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("Do not mutate or refresh the account during StoreKit authentication")
            throw URLError(.badURL)
        }
        let restore = Task { await manager.performRecovery(.restore) }
        await fulfillment(of: [began], timeout: 3)
        XCTAssertEqual(manager.recoveryAction, .restore)
        await manager.performRecovery(.restore)
        await manager.performRecovery(.register)
        await manager.refreshQuota()
        XCTAssertTrue(manager.isRefreshingQuota)
        waiting.value?.resume()
        await restore.value
        XCTAssertFalse(manager.isRefreshingQuota)
        XCTAssertNil(manager.recoveryFeedback)
    }

    @MainActor
    func testRecordingQuotaUsesVerifiedBalanceDuringRefreshAndRejectsPreviousAccount() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var cached = CloudQuotaSnapshot.empty
        cached.remainingSeconds = 17_898 // 04:58:18
        defaults.set(try JSONEncoder().encode(cached), forKey: "auranote_apple_quota_v1." + Self.proof.scope)

        let next = AuraNoteAccountProof(appTransactionID: "10000002", environment: .sandbox, signedTransaction: "next")
        let current = LockBox(Self.proof)
        let suspended = expectation(description: "Background refresh is checking the account")
        let pending = LockBox<CheckedContinuation<AuraNoteAccountProof, Never>?>(nil)
        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { force in
            if force {
                return await withCheckedContinuation { continuation in
                    pending.value = continuation
                    suspended.fulfill()
                }
            }
            return current.value
        })
        let quota = StoreKitQuotaManager(gatewayClient: gateway, defaults: defaults)
        let recorder = AudioRecorder()
        var start = RecordingViewModel.RecordingStartServices(recorder: recorder, quota: quota)
        var permissionRequests = 0
        start.requestPermission = { permissionRequests += 1; return false }
        start.startCapture = { _, _, _, _, _, _ in XCTFail("The fixture microphone is unavailable") }
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory()),
                                    recordingStart: start)
        let settings = SettingsManager.shared
        let priorDefaults = settings.defaults
        settings.defaults = defaults
        let router = AuraNoteRegionRouter.shared
        let priorRegion = router.debugOverrideCountryCode
        router.debugOverrideCountryCode = "CHN"
        defer {
            router.debugOverrideCountryCode = priorRegion
            settings.defaults = priorDefaults
        }

        XCTAssertTrue(vm.cloudQuota === quota)
        XCTAssertEqual(quota.recordingAvailability, .unknown(nil)) // unverified cache is invisible
        let initial = await quota.verifyRecordingAccount()
        XCTAssertEqual(initial, .available)
        XCTAssertEqual(quota.snapshot.formattedHMS, "04:58:18")
        let refresh = Task { await quota.refreshQuota(refreshAppTransaction: true) }
        await fulfillment(of: [suspended], timeout: 3)
        XCTAssertTrue(quota.isRefreshingQuota)
        XCTAssertNil(vm.recordingEngineUnavailableReason(.officialCloud, localAvailability: nil))
        let consent = await vm.startRecording(engine: .officialCloud, speechLocale: "zh-Hans")
        XCTAssertEqual(consent, .aliyunQwen, "Starting with this balance still requires provider consent")
        XCTAssertEqual(permissionRequests, 0)
        settings.setOfficialCloudPrivacyConsent(true, for: .aliyunQwen)
        _ = await vm.startRecording(engine: .officialCloud, speechLocale: "zh-Hans")
        XCTAssertEqual(permissionRequests, 1, "A consented account with a balance reaches the mic while refreshing")

        quota.updateRemainingSeconds(0, accountScope: Self.proof.scope)
        XCTAssertEqual(quota.recordingAvailability, .depleted)
        XCTAssertNotNil(vm.recordingEngineUnavailableReason(.officialCloud, localAvailability: nil))
        _ = await vm.startRecording(engine: .officialCloud, speechLocale: "zh-Hans")
        XCTAssertEqual(permissionRequests, 1)
        quota.updateRemainingSeconds(17_898, accountScope: Self.proof.scope)
        current.value = next
        let blocked = await vm.startRecording(engine: .officialCloud, speechLocale: "zh-Hans")
        XCTAssertNil(blocked)
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertNotNil(vm.errorAlert)
        XCTAssertFalse(quota.hasQuotaSnapshot)
        XCTAssertEqual(quota.recordingAvailability, .checking)
        quota.updateRemainingSeconds(12_345, accountScope: Self.proof.scope)
        XCTAssertFalse(quota.hasQuotaSnapshot)
        pending.value?.resume(returning: Self.proof)
        await refresh.value
        XCTAssertFalse(quota.isRefreshingQuota)
        XCTAssertEqual(quota.recordingAvailability, .unknown(nil))
        XCTAssertEqual(quota.snapshot.remainingSeconds, 0)
        current.value = Self.proof
        let restored = await quota.verifyRecordingAccount()
        XCTAssertEqual(restored, .available)
        XCTAssertEqual(quota.snapshot.formattedHMS, "04:58:18")
    }

    @MainActor
    func testUnverifiedAccountDoesNotDisplayCachedBalances() async throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var cached = CloudQuotaSnapshot.empty
        cached.remainingSeconds = 7200
        let data = try JSONEncoder().encode(cached)
        defaults.set(data, forKey: "auranote_cached_quota_snapshot_v1")
        defaults.set(data, forKey: "auranote_apple_quota_v1." + Self.proof.scope)

        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { _ in
            throw CloudQuotaError.invalidAccount
        })
        let manager = StoreKitQuotaManager(gatewayClient: gateway, defaults: defaults)
        XCTAssertFalse(manager.hasQuotaSnapshot)
        await manager.refreshQuota()
        XCTAssertFalse(manager.hasQuotaSnapshot)
        XCTAssertEqual(manager.snapshot, .empty)
        XCTAssertEqual(manager.lastErrorMessage, CloudQuotaError.invalidAccount.localizedDescription)
        XCTAssertEqual(manager.recordingAvailability, .unknown(manager.lastErrorMessage))
    }

    #if DEBUG
    @MainActor
    func testLocalStoreKitHasNoSpendableBalanceOrGatewayAccessAndClearsOnSignOut() async throws {
        let local = AuraNoteAccountProof(appTransactionID: Self.proof.appTransactionID,
                                        environment: .xcode, signedTransaction: "local-test")
        let active = LockBox<AuraNoteAccountProof?>(local)
        let gateway = CloudQuotaGatewayClient(session: makeMockSession(), proofProvider: { _ in
            guard let proof = active.value else { throw CloudQuotaError.invalidAccount }
            return proof
        })
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("Local StoreKit must never send a gateway request")
            throw URLError(.badURL)
        }
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var cached = CloudQuotaSnapshot.empty
        cached.remainingSeconds = 7200
        let data = try JSONEncoder().encode(cached)
        defaults.set(data, forKey: "auranote_apple_quota_v1." + local.scope)
        let manager = StoreKitQuotaManager(gatewayClient: gateway, defaults: defaults)
        await manager.refreshQuota()
        XCTAssertTrue(manager.isLocalStoreKitTest)
        await manager.performRecovery(.register)
        await manager.performRecovery(.restore)
        XCTAssertNil(manager.recoveryFeedback)
        XCTAssertNil(manager.snapshot.recoveryAccount)
        manager.updateRemainingSeconds(18000, accountScope: local.scope)
        XCTAssertFalse(manager.hasQuotaSnapshot)
        XCTAssertEqual(manager.snapshot, .empty)
        do {
            _ = try await gateway.leaseToken(provider: .aliyunQwen, durationSeconds: 1)
            XCTFail("Local StoreKit cannot issue an official cloud lease")
        } catch CloudQuotaError.serviceUnconfigured { }
        active.value = nil
        await manager.refreshQuota()
        XCTAssertFalse(manager.isLocalStoreKitTest)
        XCTAssertEqual(manager.snapshot, .empty)
        XCTAssertEqual(manager.lastErrorMessage, CloudQuotaError.invalidAccount.localizedDescription)
    }
    #endif

    // MARK: - 3. 商品 ID 精确大小写与 Hosted MAI 编解码 / 幂等重放测试

    func testQuotaProductIDsAndHostedMAICodecHelpers() {
        XCTAssertEqual(AuraNoteQuotaProduct.hours5.rawValue, "AuraNote.5H")
        XCTAssertEqual(AuraNoteQuotaProduct.hours20.rawValue, "AuraNote.20H")
        XCTAssertEqual(AuraNoteQuotaProduct.hours60.rawValue, "AuraNote.60H")
        XCTAssertEqual(AuraNoteQuotaProduct.hours5.seconds, 18_000)
        XCTAssertEqual(AuraNoteQuotaProduct.hours20.seconds, 72_000)
        XCTAssertEqual(AuraNoteQuotaProduct.hours60.seconds, 216_000)
        XCTAssertEqual(AuraNoteQuotaProduct.hours5.fallbackPriceDisplay(isChinaRegion: false), "$3.99")
        XCTAssertEqual(AuraNoteQuotaProduct.hours20.fallbackPriceDisplay(isChinaRegion: false), "$12.99")
        XCTAssertEqual(AuraNoteQuotaProduct.hours60.fallbackPriceDisplay(isChinaRegion: false), "$34.99")
        XCTAssertEqual(AuraNoteQuotaProduct.hours5.fallbackPriceDisplay(isChinaRegion: true), "¥8.00")
        XCTAssertEqual(AuraNoteQuotaProduct.hours20.fallbackPriceDisplay(isChinaRegion: true), "¥28.00")
        XCTAssertEqual(AuraNoteQuotaProduct.hours60.fallbackPriceDisplay(isChinaRegion: true), "¥68.00")

        let wav = HostedMAITranscriptionClient.encodeMono16kPCM16WAV(
            samples: [0.0, 0.5, -0.5, 1.0],
            sampleRate: 16_000
        )
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        let phrases = HostedMAITranscriptionClient.buildContextualPhrases(
            hotwords: "StoreKit, AuraNote，StoreKit",
            contextSpeakers: ["Alice", "Alice"]
        )
        XCTAssertEqual(phrases, ["Alice", "StoreKit", "AuraNote"])
        XCTAssertEqual(HostedMAITranscriptionClient.normalizeLanguageCode("en-US"), "en")
        XCTAssertEqual(HostedMAITranscriptionClient.normalizeLanguageCode("zh-Hans"), "zh")
        XCTAssertNil(HostedMAITranscriptionClient.normalizeLanguageCode("123"))
    }

    func testHostedMAIClientReplaysSameIdempotencyKeyAndParsesTimedSpeakers() async throws {
        let session = makeMockSession()
        let gateway = makeGateway(session: session)
        let client = HostedMAITranscriptionClient(gatewayClient: gateway, retryDelays: [.zero, .zero], useEphemeralDirect: false)

        let capturedKeys = LockBox<[String]>([])
        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            XCTAssertEqual(url.host, "padap.cn")
            XCTAssertEqual(url.path, "/api/auranote/account/transcribe")
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-App-Transaction-JWS"), Self.proof.signedTransaction)
            let key = try XCTUnwrap(req.value(forHTTPHeaderField: "X-Idempotency-Key"))
            capturedKeys.value.append(key)

            let body = try XCTUnwrap(Self.readBodyJSON(from: req))
            let audio = try XCTUnwrap(body["audio"] as? [String: Any])
            XCTAssertEqual(audio["format"] as? String, "wav")
            let wavB64 = try XCTUnwrap(audio["data"] as? String)
            XCTAssertFalse(wavB64.isEmpty)
            XCTAssertEqual(body["language"] as? String, "en")
            XCTAssertEqual(body["contextualPhrases"] as? [String], ["Alice", "StoreKit"])

            if capturedKeys.value.count == 1 {
                let err = try JSONSerialization.data(withJSONObject: [
                    "success": false,
                    "code": "TRANSCRIPTION_SETTLEMENT_PENDING",
                    "error": "pending",
                ])
                return (HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!, err)
            }

            let ok = try JSONSerialization.data(withJSONObject: [
                "success": true,
                "model": "microsoft/mai-transcribe-2.5",
                "text": "Hello AuraNote.",
                "segments": [
                    [
                        "start": 0.1,
                        "end": 1.2,
                        "text": "Hello AuraNote.",
                        "speaker": 0,
                        "words": [
                            ["start": 0.1, "end": 0.5, "word": "Hello"],
                            ["start": 0.6, "end": 1.2, "word": "AuraNote."],
                        ],
                    ],
                ],
                "words": [],
                "chargedSeconds": 2,
                "remainingSeconds": 7198,
            ])
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, ok)
        }

        let result = try await client.transcribeSamples(
            samples: [Float](repeating: 0.1, count: 24_000),
            sampleRate: 16_000,
            languageCode: "en-US",
            hotwords: "StoreKit",
            contextSpeakers: ["Alice"]
        )
        XCTAssertEqual(capturedKeys.value.count, 2, "503 TRANSCRIPTION_SETTLEMENT_PENDING 应自动重放")
        XCTAssertEqual(capturedKeys.value[0], capturedKeys.value[1], "重放必须复用同一个 X-Idempotency-Key")
        XCTAssertEqual(result.chargedSeconds, 2)
        XCTAssertEqual(result.remainingSeconds, 7198)
        XCTAssertEqual(result.sentences.count, 1)
        XCTAssertEqual(result.sentences.first?.text, "Hello AuraNote.")
        XCTAssertEqual(result.sentences.first?.words.count, 2)
        XCTAssertEqual(result.sentences.first?.startTime, 0.1)
        XCTAssertEqual(result.sentences.first?.endTime, 1.2)
    }

    func testGeminiPreservesUnannotatedTurnsAlongsideWordSpeakers() async {
        let data = Data("""
            {"steps":[{"content":[{"annotations":[{"type":"word_info","text":"one","speaker":"spk:0"},
            {"type":"word_info","text":"two"},{"type":"word_info","text":"three","speaker":"spk:1"}]},
            {"text":"plain output"}]}]}
            """.utf8)
        let sentences = await GeminiInteractionsService.shared.parseInteractionsResponse(data: data, contextSpeakers: ["Alex"])
        XCTAssertEqual(sentences.map(\.speaker), ["Speaker_1", "?", "Speaker_2", "?"])
        XCTAssertEqual(sentences.map(\.text), ["one", "two", "three", "plain output"])
    }

    func testGeminiInteractionsRequestsTimedSpeakerLabelsWithoutVocabulary() async throws {
        let session = makeMockSession()
        MockGatewayURLProtocol.handler = { request in
            let body = try XCTUnwrap(Self.readBodyJSON(from: request))
            XCTAssertEqual(body["store"] as? Bool, false)
            let generation = try XCTUnwrap(body["generation_config"] as? [String: Any])
            let config = try XCTUnwrap(generation["transcription_config"] as? [String: Any])
            let mode = try XCTUnwrap(config["mode"] as? [String: Any])
            XCTAssertNil(config["custom_vocabulary"])
            XCTAssertEqual(mode["diarization_mode"] as? String, "speaker")
            XCTAssertEqual(mode["timestamp_granularities"] as? [String], ["word"])
            let bytes = Data("""
                {"steps":[{"content":[{"text":"Hello.","annotations":[
                {"type":"word_info","text":"Hello.","speaker":"spk:0","start_offset":"0.2s","end_offset":"0.8s"}]}]}]}
                """.utf8)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, bytes)
        }
        let sentences = try await GeminiInteractionsService.shared.createInteraction(
            fileUri: "https://generativelanguage.googleapis.com/v1beta/files/mock-audio",
            mimeType: "audio/wav",
            contextSpeakers: ["Alice"],
            apiKey: "mock-api-key",
            session: session
        )
        XCTAssertEqual(sentences.first?.speaker, "Speaker_1")
        XCTAssertEqual(sentences.first?.startTime, 0.2)
        XCTAssertEqual(sentences.first?.endTime, 0.8)
    }

    // MARK: - 4. 单张临时 Token 多切片复用 + 停录汇总冲正 + 0 音频过网关测试

    func testSingleLeaseTokenReusedAcrossMultipleLiveSlicesAndSettledOnce() async throws {
        let session = makeMockSession()
        let (ud, suite) = makeIsolatedDefaults()
        defer { ud.removePersistentDomain(forName: suite) }

        let gateway = makeGateway(session: session)
        let leaseMgr = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: ud, journalKey: "test_journal_1")
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.debugOverrideCountryCode = "CHN"

        let leaseCallCount = LockBox(0)
        let dashscopeCallCount = LockBox(0)
        let settledPayloadBox = LockBox<[String: Any]?>(nil)

        MockGatewayURLProtocol.handler = { req in
            let url = req.url!
            if url.host == "padap.cn" {
                // Every account request carries a signed App Store identity, with no audio or client-chosen user ID.
                XCTAssertEqual(req.value(forHTTPHeaderField: "X-App-Id"), "auranote")
                XCTAssertNil(req.value(forHTTPHeaderField: "X-User-Id"))
                let bodyJSON = Self.readBodyJSON(from: req)
                XCTAssertEqual(bodyJSON?["appTransactionJWS"] as? String, Self.proof.signedTransaction)
                XCTAssertNil(bodyJSON?["userId"])
                XCTAssertNil(bodyJSON?["audioBase64"], "padap.cn 纯鉴权网关绝不能接收任何音频数据")

                if url.path == "/api/auranote/account/lease" {
                    leaseCallCount.value += 1
                    let leased = (bodyJSON?["durationSeconds"] as? Int) ?? 300
                    let resp = try JSONSerialization.data(withJSONObject: [
                        "success": true,
                        "appId": "auranote",
                        "leaseId": "aaaa1111bbbb2222cccc3333dddd4444",
                        "provider": "qwen",
                        "model": "qwen-audio-3.1-asr-flash",
                        "endpoint": "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation",
                        "ephemeralToken": "st-lt-v1-reusable-session-token",
                        "expiresAtMs": Int64(Date().timeIntervalSince1970 * 1000) + 600_000,
                        "leasedSeconds": leased,
                        "remainingSeconds": 7200 - leased,
                    ])
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
                }

                if url.path == "/api/auranote/account/settle" {
                    settledPayloadBox.value = bodyJSON
                    let used = (bodyJSON?["actualUsedSeconds"] as? Int) ?? 0
                    let resp = try JSONSerialization.data(withJSONObject: [
                        "success": true,
                        "chargedSeconds": used,
                        "refundedSeconds": 300 - used,
                        "remainingSeconds": 7200 - used,
                    ])
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
                }
            }

            if url.host == "dashscope.aliyuncs.com" {
                dashscopeCallCount.value += 1
                XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer st-lt-v1-reusable-session-token")
                let resp = try JSONSerialization.data(withJSONObject: [
                    "output": [
                        "output": [
                            "sentence": [
                                "begin_time": 0,
                                "end_time": 1000,
                                "text": "直连百炼切片转写成功。",
                            ],
                        ],
                    ],
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
            }

            throw URLError(.unsupportedURL)
        }

        let service = OfficialCloudTranscriptionService(
            gatewayClient: gateway,
            leaseManager: leaseMgr,
            qwenService: DashScopeQwenASRService(),
            regionRouter: router,
            session: session
        )

        // 连续发送 3 个实时说话切片（2s + 3s + 1s = 6s）
        async let first = service.transcribeLiveChunk(samples: [Float](repeating: 0.1, count: 32000), preferredLiveBlockSeconds: 300)
        async let second = service.transcribeLiveChunk(samples: [Float](repeating: 0.1, count: 48000), preferredLiveBlockSeconds: 300)
        _ = try await (first, second)
        _ = try await service.transcribeLiveChunk(samples: [Float](repeating: 0.1, count: 16000), preferredLiveBlockSeconds: 300)

        XCTAssertEqual(leaseCallCount.value, 1, "3 个实时切片必须复用同一张 300s 预租块临时 Token，仅握手 1 次")
        XCTAssertEqual(dashscopeCallCount.value, 3, "3 个切片均由客户端直发阿里云百炼")
        XCTAssertNil(settledPayloadBox.value, "录音进行中不频繁调用 settle")

        // 停止录音：仅发送 1 次汇总 settle(actualUsedSeconds: 6, clipCount: 3)
        await service.flushLiveSession()
        XCTAssertEqual(settledPayloadBox.value?["actualUsedSeconds"] as? Int, 6)
        XCTAssertEqual(settledPayloadBox.value?["clipCount"] as? Int, 3)
        let pendingLeft = await leaseMgr.pendingLeaseCount()
        XCTAssertEqual(pendingLeft, 0)
    }

    // MARK: - 5. 崩溃水表恢复 + 海外 Microsoft MAI 托管转写测试

    func testCrashJournalRecoveryForChinaLeaseAndOverseasMAIHostedFlow() async throws {
        let session = makeMockSession()
        let (ud, suite) = makeIsolatedDefaults()
        defer { ud.removePersistentDomain(forName: suite) }

        let gateway = makeGateway(session: session)
        let cnRouter = AuraNoteRegionRouter(startListeningStorefront: false)
        cnRouter.debugOverrideCountryCode = "CHN"
        let settledHistory = LockBox<[[String: Any]]>([])

        MockGatewayURLProtocol.handler = { req in
            let url = req.url!
            if url.host == "padap.cn" {
                let bodyJSON = Self.readBodyJSON(from: req)
                if url.path == "/api/auranote/account/lease" {
                    let resp = try JSONSerialization.data(withJSONObject: [
                        "success": true,
                        "appId": "auranote",
                        "leaseId": "ffff9999eeee8888dddd7777cccc6666",
                        "provider": "qwen",
                        "model": "qwen-audio-3.1-asr-flash",
                        "endpoint": DashScopeQwenASRService.defaultEndpoint,
                        "ephemeralToken": "st-lt-v1-crash-recovery-token",
                        "expiresAtMs": Int64(Date().timeIntervalSince1970 * 1000) + 600_000,
                        "leasedSeconds": 300,
                        "remainingSeconds": 6900,
                    ])
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
                }
                if url.path == "/api/auranote/account/settle" {
                    if let bodyJSON { settledHistory.value.append(bodyJSON) }
                    let used = (bodyJSON?["actualUsedSeconds"] as? Int) ?? 0
                    let resp = try JSONSerialization.data(withJSONObject: [
                        "success": true,
                        "chargedSeconds": used,
                        "refundedSeconds": 300 - used,
                        "remainingSeconds": 7200 - used,
                    ])
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
                }
            }
            if url.host == "dashscope.aliyuncs.com" {
                let resp = try JSONSerialization.data(withJSONObject: [
                    "output": ["output": ["sentence": ["begin_time": 0, "end_time": 1000, "text": "崩溃恢复测试。"]]],
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
            }
            throw URLError(.unsupportedURL)
        }

        // 第一阶段：模拟国内进程 1 录了 2 个切片 (共 4s) 后强退（未调用 flushLiveSession）
        do {
            let mgr1 = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: ud, journalKey: "crash_journal")
            let svc1 = OfficialCloudTranscriptionService(
                gatewayClient: gateway,
                leaseManager: mgr1,
                qwenService: DashScopeQwenASRService(),
                regionRouter: cnRouter,
                session: session
            )
            _ = try await svc1.transcribeLiveChunk(samples: [Float](repeating: 0.12, count: 32000))
            _ = try await svc1.transcribeLiveChunk(samples: [Float](repeating: 0.12, count: 32000))
        }
        XCTAssertTrue(settledHistory.value.isEmpty, "强退前尚未调用 settle")

        // 第二阶段：新进程读取持久化水表自动补发 settle(actualUsedSeconds: 4, clipCount: 2)
        let mgr2 = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: ud, journalKey: "crash_journal")
        let recoveredRemaining = await mgr2.recoverUnsettledLeases()
        XCTAssertEqual(recoveredRemaining, 7196)
        XCTAssertEqual(settledHistory.value.count, 1)
        XCTAssertEqual(settledHistory.value.first?["actualUsedSeconds"] as? Int, 4)
        XCTAssertEqual(settledHistory.value.first?["clipCount"] as? Int, 2)
        let leftAfterRecovery = await mgr2.pendingLeaseCount()
        XCTAssertEqual(leftAfterRecovery, 0)

        // 第三阶段：海外区走 Microsoft MAI 托管转写（无需 lease / settle）
        let usRouter = AuraNoteRegionRouter(startListeningStorefront: false)
        usRouter.debugOverrideCountryCode = "USA"
        let mockMAI = MockHostedMAITransport()
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("海外 MAI 模式不应再调用 /lease 或 /settle")
            throw URLError(.unsupportedURL)
        }
        let overseasSvc = OfficialCloudTranscriptionService(
            gatewayClient: gateway,
            leaseManager: mgr2,
            hostedMAITransport: mockMAI,
            regionRouter: usRouter,
            session: session
        )
        let s1 = try await overseasSvc.transcribeLiveChunk(
            samples: [Float](repeating: 0.12, count: 32000),
            hotwords: "StoreKit",
            contextSpeakers: ["Alice"]
        )
        XCTAssertEqual(s1.sentences.first?.text, "Welcome to AuraNote Microsoft MAI transcription.")
        let maiCalls = await mockMAI.callCount
        let maiHotwords = await mockMAI.lastHotwords
        let maiSpeakers = await mockMAI.lastSpeakers
        XCTAssertEqual(maiCalls, 1)
        XCTAssertEqual(maiHotwords, "StoreKit")
        XCTAssertEqual(maiSpeakers, ["Alice"])
    }

    // MARK: - 6. 未获用户隐私知情确认时严禁发起任何网关租约或外发音频测试

    func testOfficialCloudServiceBlocksAudioBeforePrivacyConsent() async {
        let session = makeMockSession()
        let (ud, suite) = makeIsolatedDefaults()
        defer { ud.removePersistentDomain(forName: suite) }

        let networkCallCount = LockBox<Int>(0)
        MockGatewayURLProtocol.handler = { _ in
            networkCallCount.value += 1
            throw URLError(.cancelled)
        }

        let gateway = makeGateway(session: session)
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.debugOverrideCountryCode = "CHN"
        let leaseMgr = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: ud, journalKey: "consent_gate_test")

        let unconsentedService = OfficialCloudTranscriptionService(
            gatewayClient: gateway,
            leaseManager: leaseMgr,
            regionRouter: router,
            session: session,
            consentChecker: { _ in false }
        )

        do {
            _ = try await unconsentedService.transcribeLiveChunk(
                samples: [Float](repeating: 0.15, count: 16000)
            )
            XCTFail("未获得用户隐私授权时必须阻断官方云端语音发送")
        } catch let err as CloudQuotaError {
            XCTAssertTrue(err.isPrivacyConsentRequired)
            XCTAssertEqual(err, .privacyConsentRequired(.aliyunQwen))
        } catch {
            XCTFail("预期抛出 CloudQuotaError.privacyConsentRequired，实际为: \(error)")
        }

        XCTAssertEqual(networkCallCount.value, 0, "未获隐私确认前不得发出任何网关或云厂商网络请求")
    }

    func testOfficialOfflineSkipsSilentAudioAndOnlyMetersSuccessfulSpeech() async throws {
        let session = makeMockSession()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = makeGateway(session: session)
        let leases = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: defaults)
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.debugOverrideCountryCode = "USA"
        let transport = MockHostedMAITransport()
        await transport.setReplies(["  ", "Later speech."])
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("海外 MAI 离线转写不应调用 /lease 或 /settle")
            throw URLError(.unsupportedURL)
        }
        let service = OfficialCloudTranscriptionService(
            gatewayClient: gateway,
            leaseManager: leases,
            hostedMAITransport: transport,
            regionRouter: router,
            session: session
        )

        let sampleRate = 16000
        let silence = [Float](repeating: 0, count: sampleRate * 4)
        let silentSegments = try await service.transcribeOfflineAudio(samples: silence, meetingId: "silent")
        XCTAssertTrue(silentSegments.isEmpty)
        let callsAfterSilence = await transport.callCount
        XCTAssertEqual(callsAfterSilence, 0)

        let speech = [Float](repeating: 0.12, count: 15_360)
        let samples = silence + speech + silence + speech
        let segments = try await service.transcribeOfflineAudio(samples: samples, meetingId: "speech")

        let submittedSampleCounts = await transport.submittedSampleCounts
        XCTAssertEqual(submittedSampleCounts.count, 2)
        XCTAssertLessThan(submittedSampleCounts.reduce(0, +), samples.count / 3)
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments.first?.text, "Later speech.")
        XCTAssertEqual(segments.first?.speakerLabel, "?")
        XCTAssertEqual(try XCTUnwrap(segments.first?.startTime), 8.96, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(segments.first?.endTime), 9.92, accuracy: 0.001)
    }

    func testOfficialLiveSkipsPreRollAndKeepsOffsetOfRecognizedSpeech() async throws {
        let session = makeMockSession()
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let gateway = makeGateway(session: session)
        let leases = SpeechLeaseSessionManager(gatewayClient: gateway, defaults: defaults)
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.debugOverrideCountryCode = "USA"
        let transport = MockHostedMAITransport()
        await transport.setReplies(["", "  ", "Still here."])
        MockGatewayURLProtocol.handler = { _ in
            XCTFail("海外 MAI 实时转写不应调用 /lease 或 /settle")
            throw URLError(.unsupportedURL)
        }
        let service = OfficialCloudTranscriptionService(
            gatewayClient: gateway,
            leaseManager: leases,
            hostedMAITransport: transport,
            regionRouter: router,
            session: session
        )
        let preRoll = [Float](repeating: 0, count: 32_000)
        let speech = [Float](repeating: 0.12, count: 15_360)
        let silentResult = try await service.transcribeLiveChunk(samples: preRoll)
        XCTAssertTrue(silentResult.sentences.isEmpty)
        XCTAssertTrue(silentResult.untranscribedSpeech.isEmpty)
        let callsAfterPreRoll = await transport.callCount
        XCTAssertEqual(callsAfterPreRoll, 0)

        do {
            _ = try await service.transcribeLiveChunk(samples: preRoll + speech, preferredLiveBlockSeconds: 10)
            XCTFail("Expected empty speech result to trigger local fallback")
        } catch let error as CloudTranscriptionError {
            XCTAssertEqual(error, .emptyResponse)
        }
        let gap = [Float](repeating: 0, count: 10_240)
        let result = try await service.transcribeLiveChunk(
            samples: preRoll + speech + gap + speech,
            preferredLiveBlockSeconds: 10
        )
        await service.flushLiveSession()

        let submitted = await transport.submittedSampleCounts
        XCTAssertEqual(submitted, [15_360, 15_360, 15_360])
        XCTAssertEqual(result.untranscribedSpeech, [32_000..<47_360])
        XCTAssertEqual(result.sentences.first?.text, "Still here.")
        XCTAssertEqual(result.sentences.first?.speaker, "?")
        XCTAssertEqual(try XCTUnwrap(result.sentences.first?.startTime), 3.6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result.sentences.first?.endTime), 4.56, accuracy: 0.001)
    }

    // MARK: - 7. 首页官方云端余额不足横幅状态判定（覆盖 1.x 老用户与已用完用户）

    func testQuotaBannerStateMatrixAndLegacyUpgradeUserVisibility() async throws {
        // 未验签 / 查询中 / 有余额 / 刷新中 -> 不显示
        XCTAssertNil(OfficialCloudQuotaBannerState.resolve(
            availability: .unknown(nil), isRefreshingQuota: false, snapshot: .empty
        ))
        XCTAssertNil(OfficialCloudQuotaBannerState.resolve(
            availability: .checking, isRefreshingQuota: true, snapshot: .empty
        ))
        XCTAssertNil(OfficialCloudQuotaBannerState.resolve(
            availability: .available, isRefreshingQuota: false,
            snapshot: CloudQuotaSnapshot(
                remainingSeconds: 7200, totalPurchasedSeconds: 0, totalConsumedSeconds: 0,
                welcomeGranted: true, welcomeSeconds: 7200, recommendedProvider: .microsoftMAI
            )
        ))
        XCTAssertNil(OfficialCloudQuotaBannerState.resolve(
            availability: .depleted, isRefreshingQuota: true, snapshot: .empty
        ))

        // 1.x 老用户升级：welcomeGranted == false 且未买过未消耗过，余额 0 -> .unavailable
        XCTAssertEqual(
            OfficialCloudQuotaBannerState.resolve(
                availability: .depleted, isRefreshingQuota: false,
                snapshot: CloudQuotaSnapshot(
                    remainingSeconds: 0, totalPurchasedSeconds: 0, totalConsumedSeconds: 0,
                    welcomeGranted: false, welcomeSeconds: 0, recommendedProvider: .microsoftMAI
                )
            ),
            .unavailable
        )

        // 首装赠礼已用完 -> .exhausted
        XCTAssertEqual(
            OfficialCloudQuotaBannerState.resolve(
                availability: .depleted, isRefreshingQuota: false,
                snapshot: CloudQuotaSnapshot(
                    remainingSeconds: 0, totalPurchasedSeconds: 0, totalConsumedSeconds: 7200,
                    welcomeGranted: true, welcomeSeconds: 7200, recommendedProvider: .aliyunQwen
                )
            ),
            .exhausted
        )

        // 老用户曾充值但用完 -> .exhausted
        XCTAssertEqual(
            OfficialCloudQuotaBannerState.resolve(
                availability: .depleted, isRefreshingQuota: false,
                snapshot: CloudQuotaSnapshot(
                    remainingSeconds: 0, totalPurchasedSeconds: 18_000, totalConsumedSeconds: 18_000,
                    welcomeGranted: false, welcomeSeconds: 0, recommendedProvider: .microsoftMAI
                )
            ),
            .exhausted
        )

        // 端到端集成：StoreKitQuotaManager 收到 1.x 老用户零余额响应后立即解析为 .unavailable
        let (defaults, suite) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = makeMockSession()
        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            let data = try JSONSerialization.data(withJSONObject: [
                "success": true,
                "remainingSeconds": 0,
                "totalPurchasedSeconds": 0,
                "totalConsumedSeconds": 0,
                "welcomeGranted": false,
                "welcomeSeconds": 0,
                "recommendedProvider": "mai",
            ])
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        let gateway = makeGateway(session: session)
        let manager = await MainActor.run { StoreKitQuotaManager(gatewayClient: gateway, defaults: defaults) }
        await manager.refreshQuota()
        let resolved = await MainActor.run {
            OfficialCloudQuotaBannerState.resolve(
                availability: manager.recordingAvailability,
                isRefreshingQuota: manager.isRefreshingQuota,
                snapshot: manager.snapshot
            )
        }
        XCTAssertEqual(resolved, .unavailable)
    }

    // MARK: - 官方内置 AI 纪要计价、直连白名单与零扣费回滚测试

    func testSummaryCreditPricingLadderAndBounds() {
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 0), 0)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forTranscript: "   \n\t  "), 0)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 1), 60)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 2_000), 60)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 2_001), 120)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 4_000), 120)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 4_001), 180)
        XCTAssertEqual(SummaryCreditPricing.billableSeconds(forCharacterCount: 100_000), 900)
        XCTAssertEqual(SummaryCreditPricing.nonWhitespaceCharacterCount(in: " 你好 \n AuraNote "), 10)
    }

    func testDirectEphemeralProviderClientValidatesHostAndRedactsSecrets() throws {
        let qwenTicket = EphemeralLeaseTicket(
            leaseId: "0123456789abcdef0123456789abcdef",
            provider: .qwen,
            purpose: .summary,
            model: "qwen3.8-flash",
            endpoint: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
            ephemeralToken: "st-lt-v1-secret-token-12345",
            expiresAtMs: nil,
            leasedSeconds: 60,
            remainingSeconds: 17940,
            accountScope: Self.proof.scope
        )
        XCTAssertEqual(try DirectEphemeralProviderClient.validatedDirectURL(for: qwenTicket).host, "dashscope.aliyuncs.com")

        let spoofedTicket = EphemeralLeaseTicket(
            leaseId: "0123456789abcdef0123456789abcdef",
            provider: .openrouter,
            purpose: .summary,
            model: "openai/gpt-5",
            endpoint: "https://evil.example.com/v1/chat/completions",
            ephemeralToken: "sk-or-v1-secret-12345",
            expiresAtMs: nil,
            leasedSeconds: 60,
            remainingSeconds: 17940,
            accountScope: Self.proof.scope
        )
        XCTAssertThrowsError(try DirectEphemeralProviderClient.validatedDirectURL(for: spoofedTicket))

        let bodyData = try DirectEphemeralProviderClient.buildSummaryRequestBody(
            provider: .qwen,
            model: "qwen3.8-flash",
            systemPrompt: "sys",
            userPrompt: "usr"
        )
        let bodyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(bodyJSON["enable_thinking"] as? Bool, false)

        let rawErr = Data(#"{"error":{"message":"Invalid Bearer sk-or-v1-supersecret999 and st-lt-abc12345678"}}"#.utf8)
        let redacted = DirectEphemeralProviderClient.redactedErrorSnippet(from: rawErr)
        XCTAssertFalse(redacted.contains("supersecret999"))
        XCTAssertFalse(redacted.contains("abc12345678"))
        XCTAssertTrue(redacted.contains("[REDACTED]"))
    }

    func testOfficialHostedSummaryServiceDirectConnectAndFailureZeroChargeRefund() async throws {
        let session = makeMockSession()
        let gateway = makeGateway(session: session)
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.debugOverrideCountryCode = "CHN"

        let settledUsages = LockBox<[Int]>([])
        let updatedBalances = LockBox<[Int]>([])

        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            if url.path == "/api/auranote/account/ephemeral/lease" {
                let body = try XCTUnwrap(Self.readBodyJSON(from: req))
                XCTAssertEqual(body["provider"] as? String, "qwen")
                XCTAssertEqual(body["purpose"] as? String, "summary")
                XCTAssertEqual(body["durationSeconds"] as? Int, 60)
                let data = try JSONSerialization.data(withJSONObject: [
                    "success": true,
                    "leaseId": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    "provider": "qwen",
                    "purpose": "summary",
                    "model": "qwen3.8-flash",
                    "endpoint": "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
                    "ephemeralToken": "st-lt-v1-test-summary",
                    "leasedSeconds": 60,
                    "remainingSeconds": 17940,
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            if url.path == "/api/auranote/account/ephemeral/settle" {
                let body = try XCTUnwrap(Self.readBodyJSON(from: req))
                let used = (body["actualUsedSeconds"] as? Int) ?? -1
                settledUsages.value.append(used)
                let rem = used == 0 ? 18000 : 17940
                let data = try JSONSerialization.data(withJSONObject: [
                    "success": true,
                    "alreadySettled": false,
                    "chargedSeconds": used,
                    "refundedSeconds": 60 - used,
                    "remainingSeconds": rem,
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            if url.host == "dashscope.aliyuncs.com" {
                let data = try JSONSerialization.data(withJSONObject: [
                    "choices": [["message": ["content": "## 会议概要\n- 确认发布计划"]]],
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            throw URLError(.badURL)
        }

        // 1. 成功路径：直连百炼生成并按 60s 落账
        let successService = OfficialHostedSummaryService(
            gatewayClient: gateway,
            regionRouter: router,
            balanceUpdater: { remaining, _ in updatedBalances.value.append(remaining) }
        )
        let summary = try await successService.generateSummary(transcript: "[Alice]: 今天确认 2.0 正式发布计划。")
        XCTAssertTrue(summary.contains("确认发布计划"))
        XCTAssertEqual(settledUsages.value, [60])
        XCTAssertEqual(updatedBalances.value, [17940])

        // 2. 失败路径：直连抛错后必须上报 actualUsedSeconds=0 全额退回
        let failingService = OfficialHostedSummaryService(
            gatewayClient: gateway,
            regionRouter: router,
            directExecutor: { _, _, _, _ in throw CloudLLMError.serverError(502, "upstream busy") },
            balanceUpdater: { remaining, _ in updatedBalances.value.append(remaining) }
        )
        do {
            _ = try await failingService.generateSummary(transcript: "[Alice]: 测试失败退回。")
            XCTFail("Expected direct summary error")
        } catch {
            // expected
        }
        XCTAssertEqual(settledUsages.value, [60, 0])
        XCTAssertEqual(updatedBalances.value, [17940, 18000])
    }

    func testHostedMAIClientUsesEphemeralDirectOpenRouterWithZeroAudioToGateway() async throws {
        let session = makeMockSession()
        let gateway = makeGateway(session: session)
        let client = HostedMAITranscriptionClient(gatewayClient: gateway)

        let hostsVisited = LockBox<[String]>([])
        MockGatewayURLProtocol.handler = { req in
            let url = try XCTUnwrap(req.url)
            hostsVisited.value.append(url.host ?? "")
            if url.host == "padap.cn", url.path == "/api/auranote/account/ephemeral/lease" {
                let body = try XCTUnwrap(Self.readBodyJSON(from: req))
                XCTAssertNil(body["audio"], "padap.cn 纯握手网关绝不能接收音频")
                XCTAssertEqual(body["provider"] as? String, "openrouter")
                XCTAssertEqual(body["purpose"] as? String, "transcribe")
                let data = try JSONSerialization.data(withJSONObject: [
                    "success": true,
                    "leaseId": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                    "provider": "openrouter",
                    "purpose": "transcribe",
                    "model": "microsoft/mai-transcribe-2.5",
                    "endpoint": "https://openrouter.ai/api/v1/audio/transcriptions",
                    "ephemeralToken": "sk-or-v1-temp-mai-key",
                    "leasedSeconds": 2,
                    "remainingSeconds": 17998,
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            if url.host == "openrouter.ai", url.path == "/api/v1/audio/transcriptions" {
                XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-v1-temp-mai-key")
                let body = try XCTUnwrap(Self.readBodyJSON(from: req))
                XCTAssertNil(body["audio"], "OpenRouter 原生接口必须使用 input_audio，不能使用旧网关的 audio 字段")
                let inputAudio = try XCTUnwrap(body["input_audio"] as? [String: Any])
                XCTAssertEqual(inputAudio["format"] as? String, "wav")
                XCTAssertFalse(((inputAudio["data"] as? String) ?? "").isEmpty)
                let provider = try XCTUnwrap(body["provider"] as? [String: Any])
                let options = try XCTUnwrap(provider["options"] as? [String: Any])
                let azure = try XCTUnwrap(options["azure"] as? [String: Any])
                let phraseList = try XCTUnwrap(azure["phraseList"] as? [String: Any])
                XCTAssertEqual(phraseList["phrases"] as? [String], ["Alice", "AuraNote"])
                let data = try JSONSerialization.data(withJSONObject: [
                    "text": "Direct OpenRouter MAI.",
                    "segments": [["start": 0.0, "end": 1.5, "text": "Direct OpenRouter MAI.", "speaker": 0]],
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            if url.host == "padap.cn", url.path == "/api/auranote/account/ephemeral/settle" {
                let body = try XCTUnwrap(Self.readBodyJSON(from: req))
                XCTAssertEqual(body["actualUsedSeconds"] as? Int, 2)
                let data = try JSONSerialization.data(withJSONObject: [
                    "success": true,
                    "alreadySettled": false,
                    "chargedSeconds": 2,
                    "refundedSeconds": 0,
                    "remainingSeconds": 17998,
                ])
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            throw URLError(.badURL)
        }

        let result = try await client.transcribeSamples(
            samples: [Float](repeating: 0.1, count: 32_000),
            sampleRate: 16_000,
            languageCode: "en-US",
            hotwords: "AuraNote",
            contextSpeakers: ["Alice"]
        )
        XCTAssertEqual(result.sentences.first?.text, "Direct OpenRouter MAI.")
        XCTAssertEqual(result.chargedSeconds, 2)
        XCTAssertEqual(result.remainingSeconds, 17998)
        XCTAssertEqual(hostsVisited.value, ["padap.cn", "openrouter.ai", "padap.cn"])
    }

    func testDebugRegionPreviewModeSwitchesChinaAndGlobalRoutes() {
        let router = AuraNoteRegionRouter(startListeningStorefront: false)
        router.localeProvider = { Locale(identifier: "zh_CN") }
        let saved = UserDefaults.standard.string(forKey: "auranote_debug_region_preview_mode")
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: "auranote_debug_region_preview_mode")
            } else {
                UserDefaults.standard.removeObject(forKey: "auranote_debug_region_preview_mode")
            }
        }

        router.debugRegionPreviewMode = .global
        XCTAssertFalse(router.isChinaMainland)
        XCTAssertEqual(router.activeOfficialProvider, .microsoftMAI)
        XCTAssertEqual(router.gatewayRegionTag, "GLOBAL")

        router.debugRegionPreviewMode = .chinaMainland
        XCTAssertTrue(router.isChinaMainland)
        XCTAssertEqual(router.activeOfficialProvider, .aliyunQwen)
        XCTAssertEqual(router.gatewayRegionTag, "CN")

        router.debugRegionPreviewMode = .system
        XCTAssertNil(router.debugOverrideCountryCode)
        XCTAssertTrue(router.isChinaMainland)

        router.updateAppStoreEnvironment(.sandbox)
        XCTAssertTrue(router.isSandboxAppTransaction)
        router.updateAppStoreEnvironment(.production)
        XCTAssertFalse(router.isSandboxAppTransaction)
    }
}

private final class LockBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ initial: T) { self._value = initial }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}
