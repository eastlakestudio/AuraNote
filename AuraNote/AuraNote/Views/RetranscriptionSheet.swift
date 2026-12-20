import SwiftUI

enum RetranscriptionUsage: Equatable {
    case calculating
    case estimated(Int)
    case unreadable

    func isInsufficient(balance: Int?) -> Bool {
        guard let balance else { return false }
        if case .estimated(let seconds) = self { return seconds > balance }
        return balance == 0
    }

    func canStart(balance: Int?) -> Bool {
        guard let balance, case .estimated(let seconds) = self else { return false }
        return seconds > 0 && balance >= seconds
    }
}

struct RetranscriptionSheet: View {
    let audioURL: URL
    let segmentCount: Int
    let quota: StoreKitQuotaManager
    let onConfirm: (TranscriptionEngineType) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedEngine = SettingsManager.shared.sessionTranscriptionEngine
    @State private var usage: RetranscriptionUsage = .calculating
    @State private var showStore = false
    @State private var showConfiguration = false
    @State private var verifyingAccount = false
    @State private var hoveredEngine: TranscriptionEngineType?

    private var isEnglish: Bool { usesEnglishInterface(SettingsManager.shared.langSetting) }
    private var provider: OfficialCloudProvider { AuraNoteRegionRouter.shared.activeOfficialProvider }
    private var balance: Int? {
        switch quota.recordingAvailability {
        case .available, .depleted: return quota.snapshot.remainingSeconds
        case .checking, .unknown: return nil
        }
    }
    private var canStart: Bool {
        switch selectedEngine {
        case .localFunASR: return true
        case .officialCloud: return usage.canStart(balance: balance)
        case .cloudModel: return TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(loc("confirm_retranscribe"))
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if segmentCount > 0 {
                Text(isEnglish
                     ? "This will replace \(segmentCount) transcript segments and identify the speakers again."
                     : "将替换现有 \(segmentCount) 段文字，并重新识别发言人。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            VStack(alignment: .leading, spacing: 0) {
                row(.localFunASR, title: loc("retranscribe_with_local"),
                    detail: isEnglish ? "Transcribe on this Mac" : "在此 Mac 上转写") { EmptyView() }
                Divider().padding(.leading, 40)
                row(.officialCloud, title: isEnglish ? "Official Cloud (\(provider.shortName(isEnglish: true)))" : "官方云端（\(provider.shortName(isEnglish: false))）",
                    detail: cloudDetail, enabled: usage.canStart(balance: balance),
                    status: usage.isInsufficient(balance: balance) ? (isEnglish ? "Low balance" : "余额不足") : nil) {
                    if balance != nil {
                        Button(isEnglish ? "Buy time…" : "购买时长…") { showStore = true }
                            .accessibilityIdentifier("retranscribe-buy-time")
                    } else if !quota.isRefreshingQuota, !quota.isLocalStoreKitTest {
                        Button(isEnglish ? "Retry" : "重新查询") { Task { await quota.refreshQuota(refreshAppTransaction: true) } }
                    }
                }
                Divider().padding(.leading, 40)
                let byok = TranscriptionEngineCoordinator.shared
                let configured = byok.isCloudTranscriptionReady
                row(.cloudModel, title: loc("retranscribe_with_cloud"), detail: byokDetail(configured: configured),
                    enabled: configured) {
                    if !configured {
                        Button(isEnglish ? "Set up…" : "配置…") { showConfiguration = true }
                            .accessibilityIdentifier("retranscribe-configure-byok")
                    }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.vertical, 18)

            HStack {
                Spacer()
                Button(loc("cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(loc("confirm_retranscribe"), action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart || verifyingAccount)
                    .accessibilityIdentifier("retranscribe-confirm")
            }
        }
        .padding(22)
        .frame(width: 476)
        .disabled(verifyingAccount)
        .interactiveDismissDisabled(verifyingAccount)
        .task { await quota.refreshQuota() }
        .task(id: provider) {
            usage = .calculating
            let provider = await AuraNoteRegionRouter.shared.resolveOfficialProvider()
            do {
                let seconds = try await OfficialCloudTranscriptionService.estimatedSeconds(for: audioURL, provider: provider)
                try Task.checkCancellation()
                usage = .estimated(seconds)
            } catch {
                if !Task.isCancelled { usage = .unreadable }
            }
        }
        .task(id: verifyingAccount) {
            guard verifyingAccount else { return }
            await quota.verifyRecordingAccount()
            guard !Task.isCancelled else { return }
            verifyingAccount = false
            if canStart { onConfirm(.officialCloud) }
        }
        .sheet(isPresented: $showStore) { CloudQuotaStoreSheet(quota: quota) }
        .sheet(isPresented: $showConfiguration) {
            VStack(alignment: .leading, spacing: 16) {
                Text(loc("retranscribe_with_cloud")).font(.title2.weight(.semibold))
                BYOKTranscriptionSettings()
                HStack {
                    Spacer()
                    let configured = TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady
                    Button(configured ? (isEnglish ? "Use this model" : "使用此模型") : loc("done")) {
                        if configured { selectedEngine = .cloudModel }
                        showConfiguration = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 640)
        }
    }

    private var cloudDetail: String {
        guard let balance else {
            if quota.isLocalStoreKitTest { return isEnglish ? "Local StoreKit test balance" : "当前为 StoreKit 本地测试余额" }
            if quota.isRefreshingQuota { return isEnglish ? "Checking balance…" : "正在查询余额…" }
            return isEnglish ? "Balance unavailable" : "余额暂不可用"
        }
        let remaining = CloudQuotaSnapshot.formattedHMS(seconds: balance)
        let prefix = isEnglish ? "Available \(remaining)" : "可用 \(remaining)"
        switch usage {
        case .calculating: return prefix + (isEnglish ? " · Estimating…" : " · 正在估算用量…")
        case .unreadable: return prefix + (isEnglish ? " · Can’t read audio" : " · 无法读取录音")
        case .estimated(0): return prefix + (isEnglish ? " · No speech detected" : " · 未检测到语音")
        case .estimated(let seconds):
            let estimate = CloudQuotaSnapshot.formattedHMS(seconds: seconds)
            return prefix + (isEnglish ? " · Estimated \(estimate)" : " · 预计 \(estimate)")
        }
    }

    private func byokDetail(configured: Bool) -> String {
        guard let model = TranscriptionEngineCoordinator.shared.selectedCloudTranscriptionModel else {
            return isEnglish ? "No transcription model selected" : "尚未选择转写模型"
        }
        if configured { return model.name }
        if !model.hasConfiguredEndpoint { return isEnglish ? "Model or endpoint missing" : "请补全模型和服务地址" }
        return isEnglish ? "API key not configured" : "尚未配置 API 密钥"
    }

    private func row<Action: View>(_ engine: TranscriptionEngineType, title: String, detail: String,
                                   enabled: Bool = true, status: String? = nil,
                                   @ViewBuilder action: () -> Action) -> some View {
        let option = HStack(spacing: 10) {
            Image(systemName: selectedEngine == engine ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(enabled && selectedEngine == engine ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.body.weight(.medium))
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
                Text(detail)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
        .padding(.leading, 12)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
        return HStack(spacing: 12) {
            Group {
                if enabled {
                    Button { selectedEngine = engine } label: { option }.buttonStyle(.plain)
                } else {
                    option.accessibilityElement(children: .ignore)
                }
            }
            .accessibilityLabel(title)
            .accessibilityValue([status, detail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(selectedEngine == engine ? .isSelected : [])
            .accessibilityIdentifier("retranscribe-engine-\(engine.rawValue)")
            .onHover { inside in hoveredEngine = inside && enabled ? engine : nil }
            action().buttonStyle(.link).fixedSize()
        }
        .padding(.trailing, 12)
        .background(hoveredEngine == engine && enabled ? Color.primary.opacity(0.045) : .clear)
    }

    private func confirm() {
        guard canStart, !verifyingAccount else { return }
        if selectedEngine != .officialCloud {
            onConfirm(selectedEngine)
            return
        }
        verifyingAccount = true
    }
}
