import Foundation

/// Holds the operation across asynchronous calls. Actor isolation alone allows another operation at each await.
actor SpeechOperationGate {
    private var isRunning = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async rethrows -> T {
        if isRunning {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            isRunning = true
        }
        defer {
            if waiters.isEmpty {
                isRunning = false
            } else {
                waiters.removeFirst().resume()
            }
        }
        return try await operation()
    }
}

/// 会话块租约单 Token 多切片复用与本地崩溃水表恢复管理器
/// - 实时录音模式：每次向网关预租一块（默认 300 秒语音额度），在有效期内供几十个说话切片直接复用同一张临时 Token（0 握手等待）；
/// - 离线批处理模式：按整段或 600 秒大块预租 1 张临时 Token，多窗口连续/并发直发；
/// - 本地持久化水表：每成功转写 1 个切片即时将 `{ leaseId, leasedSeconds, usedSeconds, clipCount }` 刷入本地 `UserDefaults`，
///   即使进程断电强退，下次启动也会由 `recoverUnsettledLeases()` 自动向网关补发 `settle` 退回未用余量并冲正后台统计。
actor SpeechLeaseSessionManager {

    struct LeaseMeterRecord: Codable, Equatable, Sendable {
        let ticket: CloudLeaseTicket
        var usedSeconds: Int
        var clipCount: Int
        let isLiveSession: Bool
    }

    static let defaultLiveBlockSeconds = 300 // 实时录音单块默认预租 5 分钟有效语音额度

    private let gatewayClient: CloudQuotaGatewayClient
    private let defaults: UserDefaults
    private let journalKey: String
    private let liveLeaseOperations = SpeechOperationGate()

    /// 当前活跃的实时录音预租块
    private var activeLiveLeaseId: String?
    /// 本地未结清的所有租约水表（键：leaseId）
    private var pendingLeases: [String: LeaseMeterRecord] = [:]
    private var leasesAwaitingRecovery: Set<String> = []
    private var settlementsInFlight: Set<String> = []

    init(
        gatewayClient: CloudQuotaGatewayClient = .shared,
        defaults: UserDefaults = .standard,
        journalKey: String = "auranote_pending_speech_leases_v1"
    ) {
        self.gatewayClient = gatewayClient
        self.defaults = defaults
        self.journalKey = journalKey
        if let raw = defaults.data(forKey: journalKey),
           let decoded = try? JSONDecoder().decode([String: LeaseMeterRecord].self, from: raw) {
            self.pendingLeases = decoded
            self.leasesAwaitingRecovery = Set(decoded.keys)
        }
    }

    // MARK: - 1. 实时录音：获取/复用当前会话块临时 Token

    /// 为实时切片获取可用临时凭证（命中当前块时 0 网络开销直接返回；额度不足或临近过期时自动结清旧块并续租新块）
    func acquireLiveTicket(
        provider: OfficialCloudProvider,
        neededSeconds: Int,
        preferredBlockSeconds: Int = SpeechLeaseSessionManager.defaultLiveBlockSeconds,
        knownBalanceHint: Int? = nil
    ) async throws -> CloudLeaseTicket {
        try await liveLeaseOperations.run {
            try await self.acquireOrRenewLiveTicket(
                provider: provider,
                neededSeconds: neededSeconds,
                preferredBlockSeconds: preferredBlockSeconds,
                knownBalanceHint: knownBalanceHint
            )
        }
    }

    private func acquireOrRenewLiveTicket(
        provider: OfficialCloudProvider,
        neededSeconds: Int,
        preferredBlockSeconds: Int,
        knownBalanceHint: Int?
    ) async throws -> CloudLeaseTicket {
        try Task.checkCancellation()
        let reqSec = max(1, neededSeconds)

        if let currentId = activeLiveLeaseId,
           let record = pendingLeases[currentId],
           record.ticket.provider == provider.rawValue,
           record.ticket.isValid(),
           (record.ticket.leasedSeconds - record.usedSeconds) >= reqSec,
           let accountScope = record.ticket.accountScope,
           try await gatewayClient.currentAccountScope() == accountScope {
            return record.ticket
        }

        // 先把上一块未结清的实时租约结清退余
        _ = await settleActiveLiveLease()

        // 根据已知余额智能决定预租块大小（若用户只剩 80 秒，不强求 300 秒以免 402）
        var targetLease = max(reqSec, preferredBlockSeconds)
        if let hint = knownBalanceHint, hint > 0, hint < targetLease {
            targetLease = max(reqSec, hint)
        }

        let ticket: CloudLeaseTicket
        do {
            ticket = try await gatewayClient.leaseToken(provider: provider, durationSeconds: targetLease)
        } catch let CloudQuotaError.quotaExceeded(rem, _) where rem >= reqSec && rem < targetLease {
            // 服务端实际余额少于 300s 但仍够当前片段 -> 按实际剩余秒数精确租出最后余量
            ticket = try await gatewayClient.leaseToken(provider: provider, durationSeconds: rem)
        }

        let meter = LeaseMeterRecord(
            ticket: ticket,
            usedSeconds: 0,
            clipCount: 0,
            isLiveSession: true
        )
        pendingLeases[ticket.leaseId] = meter
        activeLiveLeaseId = ticket.leaseId
        persistJournal()
        return ticket
    }

    /// 实时切片直发完成后累加本地水表（返回折算后的本地预估剩余总秒数）
    func recordSliceUsage(leaseId: String, succeededSeconds: Int) -> Int? {
        guard succeededSeconds >= 0, var record = pendingLeases[leaseId] else { return nil }
        record.usedSeconds = min(record.ticket.leasedSeconds, record.usedSeconds + succeededSeconds)
        record.clipCount += 1
        pendingLeases[leaseId] = record
        persistJournal()
        let unusedInBlock = max(0, record.ticket.leasedSeconds - record.usedSeconds)
        return record.ticket.remainingSeconds + unusedInBlock
    }

    /// 停止实时录音时立即向网关结清当前块，退回未消耗完的秒数
    @discardableResult
    func flushActiveLiveLease() async -> Int? {
        await liveLeaseOperations.run {
            await self.settleActiveLiveLease()
        }
    }

    func activeLiveTicket() -> CloudLeaseTicket? {
        activeLiveLeaseId.flatMap { pendingLeases[$0]?.ticket }
    }

    private func settleActiveLiveLease() async -> Int? {
        guard let currentId = activeLiveLeaseId else { return nil }
        activeLiveLeaseId = nil
        return await settleAndRemoveLease(leaseId: currentId)
    }

    // MARK: - 2. 离线整场音频：按大块申请 1 张临时 Token 供多窗口复用

    func beginBatchLease(
        provider: OfficialCloudProvider,
        durationSeconds: Int
    ) async throws -> CloudLeaseTicket {
        let clamped = max(1, min(900, durationSeconds))
        let ticket = try await gatewayClient.leaseToken(provider: provider, durationSeconds: clamped)
        pendingLeases[ticket.leaseId] = LeaseMeterRecord(
            ticket: ticket,
            usedSeconds: 0,
            clipCount: 0,
            isLiveSession: false
        )
        persistJournal()
        return ticket
    }

    @discardableResult
    func settleBatchLease(leaseId: String) async -> Int? {
        await settleAndRemoveLease(leaseId: leaseId)
    }

    // MARK: - 3. 启动崩溃恢复（自动补刷上次异常退出未结清的出站水表）

    func recoverUnsettledLeases() async -> Int? {
        var latestBalance: Int? = nil
        for id in leasesAwaitingRecovery {
            if let bal = await settleAndRemoveLease(leaseId: id) {
                latestBalance = bal
            }
        }
        return latestBalance
    }

    /// 当前待结算租约快照（供单元测试核验）
    func pendingLeaseCount() -> Int {
        pendingLeases.count
    }

    // MARK: - 内部持久化与结算

    private func settleAndRemoveLease(leaseId: String) async -> Int? {
        guard let record = pendingLeases[leaseId], settlementsInFlight.insert(leaseId).inserted else { return nil }
        defer { settlementsInFlight.remove(leaseId) }
        do {
            let settledRemaining: Int?
            if let accountScope = record.ticket.accountScope {
                settledRemaining = try await gatewayClient.settleLease(
                    leaseId: leaseId,
                    actualUsedSeconds: record.usedSeconds,
                    clipCount: record.clipCount,
                    expectedAccountScope: accountScope
                )
            } else {
                try await gatewayClient.settleLegacyLease(
                    leaseId: leaseId,
                    actualUsedSeconds: record.usedSeconds,
                    clipCount: record.clipCount
                )
                settledRemaining = nil
            }
            pendingLeases.removeValue(forKey: leaseId)
            leasesAwaitingRecovery.remove(leaseId)
            persistJournal()
            return settledRemaining
        } catch {
            leasesAwaitingRecovery.insert(leaseId)
            // 网络暂不可达时保留本地水表记录，待下次启动或下次录音自动重试结算
            AppLog.warn("[SpeechLease] Settle deferred for lease=\(leaseId): \(error.localizedDescription)")
            return nil
        }
    }

    private func persistJournal() {
        if pendingLeases.isEmpty {
            defaults.removeObject(forKey: journalKey)
        } else if let encoded = try? JSONEncoder().encode(pendingLeases) {
            defaults.set(encoded, forKey: journalKey)
        }
    }
}
