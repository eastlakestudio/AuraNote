import Foundation

/// AuraNote 官方内置云端 AI 纪要整理服务
/// - 按有效非空白字符数折算云端时长（每 2,000 字符 = 1 分钟 / 60 秒，最低 1 分钟）；
/// - 向 `padap.cn/api/auranote/account/ephemeral/lease` 申请短期临时凭证（国内百炼 `st-lt-v1` / 海外 OpenRouter 用完即焚子 Key）；
/// - 本机直连云端模型生成纪要（0 文本过 `padap.cn`）；成功按预扣秒数落账，失败上报 `0` 秒全额退回（0 扣费）。
final class OfficialHostedSummaryService: @unchecked Sendable {
    typealias DirectSummaryExecutor = @Sendable (
        _ ticket: EphemeralLeaseTicket,
        _ systemPrompt: String,
        _ userPrompt: String,
        _ session: URLSession
    ) async throws -> String

    static let shared = OfficialHostedSummaryService()

    static let defaultSystemPromptZH = "你是一个专业的会议纪要整理助手。请将以下会议发言记录整理成结构化的会议纪要，包括：\n1. 会议概要\n2. 主要议题\n3. 决策事项\n4. 待办事项"
    static let defaultSystemPromptEN = "You are a professional meeting minutes assistant. Organize the following meeting transcript into structured meeting minutes including:\n1. Overview\n2. Key Topics\n3. Decisions\n4. Action Items"

    private let gatewayClient: CloudQuotaGatewayClient
    private let regionRouter: AuraNoteRegionRouter
    private let directExecutor: DirectSummaryExecutor
    private let balanceUpdater: @MainActor (Int, String) -> Void

    init(
        gatewayClient: CloudQuotaGatewayClient = .shared,
        regionRouter: AuraNoteRegionRouter = .shared,
        directExecutor: DirectSummaryExecutor? = nil,
        balanceUpdater: (@MainActor (Int, String) -> Void)? = nil
    ) {
        self.gatewayClient = gatewayClient
        self.regionRouter = regionRouter
        self.directExecutor = directExecutor ?? { ticket, systemPrompt, userPrompt, session in
            try await DirectEphemeralProviderClient.generateSummary(
                ticket: ticket,
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                session: session
            )
        }
        self.balanceUpdater = balanceUpdater ?? { remaining, scope in
            StoreKitQuotaManager.shared.updateRemainingSeconds(remaining, accountScope: scope)
        }
    }

    /// 预估本次转写文本需折算的云端时长（秒）
    func quoteSeconds(forTranscript transcript: String) -> Int {
        SummaryCreditPricing.billableSeconds(forTranscript: transcript)
    }

    /// 执行官方内置云端 AI 纪要生成（失败绝不扣时长）
    func generateSummary(
        transcript: String,
        meetingTitle: String = "",
        systemPrompt: String? = nil,
        isEnglish: Bool = false
    ) async throws -> String {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let requiredSeconds = quoteSeconds(forTranscript: trimmedTranscript)
        guard requiredSeconds > 0 else {
            throw CloudLLMError.emptyResponse
        }

        let officialProvider = await regionRouter.resolveOfficialProvider()
        let leaseProvider = EphemeralLeaseProvider.from(officialProvider: officialProvider)
        let ticket = try await gatewayClient.leaseEphemeralToken(
            provider: leaseProvider,
            purpose: .summary,
            durationSeconds: requiredSeconds
        )

        let effectiveSystemPrompt: String
        if let custom = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            effectiveSystemPrompt = custom
        } else {
            effectiveSystemPrompt = isEnglish ? Self.defaultSystemPromptEN : Self.defaultSystemPromptZH
        }

        let titleHeader = meetingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let userPrompt: String
        if isEnglish {
            userPrompt = titleHeader.isEmpty
                ? "Here is the meeting transcript:\n\n\(trimmedTranscript)"
                : "Meeting title: \(titleHeader)\n\nHere is the meeting transcript:\n\n\(trimmedTranscript)"
        } else {
            userPrompt = titleHeader.isEmpty
                ? "以下是本次会议的发言记录：\n\n\(trimmedTranscript)"
                : "会议标题：\(titleHeader)\n\n以下是本次会议的发言记录：\n\n\(trimmedTranscript)"
        }

        let session = gatewayClient.makeRequestSession(requestTimeout: 90, resourceTimeout: 150)
        do {
            let summary = try await directExecutor(ticket, effectiveSystemPrompt, userPrompt, session)
            let cleaned = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                throw CloudLLMError.emptyResponse
            }
            let settled = try? await gatewayClient.settleEphemeralLease(
                leaseId: ticket.leaseId,
                actualUsedSeconds: requiredSeconds,
                clipCount: 1,
                expectedAccountScope: ticket.accountScope
            )
            let updatedRemaining = settled?.remainingSeconds ?? ticket.remainingSeconds
            await MainActor.run {
                balanceUpdater(updatedRemaining, ticket.accountScope)
            }
            return cleaned
        } catch {
            // 任何失败均在独立任务中上报 0 秒消耗，全额退回预扣云端时长并销毁临时凭证
            let refundTask = Task { () -> Int? in
                let refunded = try? await gatewayClient.settleEphemeralLease(
                    leaseId: ticket.leaseId,
                    actualUsedSeconds: 0,
                    clipCount: 0,
                    expectedAccountScope: ticket.accountScope
                )
                return refunded?.remainingSeconds
            }
            if let restoredRemaining = await refundTask.value {
                await MainActor.run {
                    balanceUpdater(restoredRemaining, ticket.accountScope)
                }
            }
            throw error
        }
    }
}
