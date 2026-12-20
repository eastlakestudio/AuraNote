import SwiftUI

/// 默认转写引擎及其专属选项。
struct SettingsCloudEngineCard: View {
    @Bindable var settings: SettingsManager
    @State private var quotaManager = StoreKitQuotaManager.shared
    @State private var regionRouter = AuraNoteRegionRouter.shared

    @State private var showsEngineDetails = false

    private var isEN: Bool { usesEnglishInterface(settings.langSetting) }
    private var activeProvider: OfficialCloudProvider { regionRouter.activeOfficialProvider }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SettingsSectionLabel(title: isEN ? "Default Transcription Engine" : "默认转写引擎", systemImage: "waveform")
                Spacer()
                Text(isEN ? "You can switch before each recording." : "每次录音前都可以切换")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                engineOption(.officialCloud, icon: "icloud",
                             title: isEN ? "Official Cloud" : "官方云端",
                             detail: isEN ? "Pay by transcription time" : "按转写时长计费")
                engineOption(.cloudModel, icon: "key",
                             title: isEN ? "Bring Your Own Key" : "自带密钥 BYOK",
                             detail: isEN ? "Billed by your provider" : "由所选服务商计费")
                engineOption(.localFunASR, icon: "apple.logo",
                             title: isEN ? "Apple Offline" : "Apple 离线",
                             detail: isEN ? "Transcribe on this Mac" : "在这台 Mac 上识别")
            }
            .accessibilityElement(children: .contain)

            if settings.transcriptionEngine == .officialCloud {
                officialCloudDetailPanel
            } else if settings.transcriptionEngine == .localFunASR {
                languageSettings
            }

            if !quotaManager.isLocalStoreKitTest {
                Divider()
                PurchaseRecoveryControls(quota: quotaManager, isEN: isEN)
                if let message = recoveryStatus {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task(id: settings.transcriptionEngine) {
            if settings.transcriptionEngine == .officialCloud {
                await quotaManager.refreshQuota()
            }
        }
    }

    private var recoveryStatus: String? {
        if settings.transcriptionEngine == .officialCloud {
            return quotaManager.lastErrorMessage ?? quotaManager.lastPurchaseBanner
        }
        // Background StoreKit errors shouldn't interrupt local transcription or BYOK.
        return quotaManager.recoveryFeedback
    }

    private func engineOption(_ engine: TranscriptionEngineType, icon: String, title: String, detail: String) -> some View {
        EngineOption(icon: icon, title: title, detail: detail, selected: settings.transcriptionEngine == engine) {
            settings.transcriptionEngine = engine
        }
    }

    private var languageSettings: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isEN ? "Recognition language" : "识别语言")
                    .fontWeight(.medium)
                Text(isEN
                     ? "macOS may download speech resources the first time you use a language."
                     : "首次使用某种语言时，macOS 可能需要下载语音资源。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Picker(isEN ? "Recognition language" : "识别语言", selection: $settings.appleSpeechLocale) {
                ForEach(AppleSpeechService.supportedLocales, id: \.id) { item in
                    Text(isEN ? item.englishName : item.name).tag(item.id)
                }
            }
            .labelsHidden()
            .fixedSize()

            Button {
                showsEngineDetails.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .help(loc("funasr_engine_title"))
            .accessibilityLabel(loc("funasr_engine_title"))
            .popover(isPresented: $showsEngineDetails) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(loc("funasr_engine_title")).font(.headline)
                    Label(isEN ? "On-device speech recognition" : "本机语音识别", systemImage: "waveform")
                    Text("SpeechAnalyzer / SFSpeechRecognizer")
                        .foregroundStyle(.secondary)
                    Text(isEN ? "Far-field audio enhancement and custom hotwords" : "支持远场语音增强和自定义热词")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Divider()
                    Label(isEN ? "512-dimensional voiceprints" : "512 维声纹分离", systemImage: "person.2")
                    Text("Pyannote 3.0 · ERes2Net · vDSP AHC")
                        .foregroundStyle(.secondary)
                    Text(isEN ? "Room reverberation compensation and speaker changes within sentences" : "支持会议混响补偿和句内说话人切分")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(width: 340, alignment: .leading)
            }
        }
    }

    private var officialCloudDetailPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(isEN ? "Cloud time remaining" : "剩余云端时长")
                            .foregroundStyle(.secondary)
                        if quotaManager.hasQuotaSnapshot {
                            Text(quotaManager.snapshot.formattedHMS)
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                        } else {
                            Text(balanceStatus)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                Button {
                    Task { await quotaManager.refreshQuota(refreshAppTransaction: true) }
                } label: {
                    if quotaManager.isRefreshingQuota, quotaManager.recoveryAction == nil {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(isEN ? "Refreshing balance" : "正在刷新余额")
                    } else {
                        Label(isEN ? "Refresh" : "刷新余额", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(quotaManager.isRefreshingQuota)
                .buttonStyle(.bordered)

                Button(isEN ? "Buy Time" : "购买时长") {
                    quotaManager.showQuotaStoreSheet = true
                }
                .buttonStyle(.borderedProminent)
            }

            Divider()

            Text(isEN
                 ? "Transcription via \(activeProvider.vendorLegalName(isEnglish: true)). Ready without API key setup."
                 : "由\(activeProvider.vendorLegalName())提供转写服务，无需填写 API Key。")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Toggle(activeProvider.isGatewayRelayed
                       ? (isEN
                          ? "I agree to send speech clips and any enabled hotwords via padap.cn to this provider."
                          : "我同意将语音片段和已启用的热词经 padap.cn 转发给该服务商。")
                       : (isEN
                          ? "I agree to send speech clips and any enabled hotwords directly to this provider."
                          : "我同意将语音片段和已启用的热词直接发送给该服务商。"),
                       isOn: Binding(
                           get: { settings.hasOfficialCloudPrivacyConsent(for: activeProvider) },
                           set: { settings.setOfficialCloudPrivacyConsent($0, for: activeProvider) }
                       ))
                    .toggleStyle(.checkbox)

                Spacer(minLength: 12)

                Button(isEN ? "Privacy Details…" : "隐私详情…") {
                    settings.pendingOfficialCloudConsentAction = nil
                    settings.pendingOfficialCloudFallbackLocalAction = nil
                    settings.showOfficialCloudConsentSheet = true
                }
                .buttonStyle(.link)
            }
        }
    }

    private var balanceStatus: String {
        if quotaManager.isRefreshingQuota {
            return isEN ? "Checking…" : "正在查询…"
        }
        return isEN ? "Unavailable" : "暂未获取"
    }
}

private struct EngineOption: View {
    let icon: String
    let title: String
    let detail: String
    let selected: Bool
    let select: () -> Void

    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let tint = Color.accentColor
        Button(action: select) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: icon)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(selected ? tint : .secondary)
                        .frame(height: 24)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? tint : Color.secondary.opacity(0.4))
                }
                Text(title)
                    .font(.headline)
                    .padding(.top, 12)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? tint.opacity(hovering ? 0.14 : 0.09) : Color.primary.opacity(hovering ? 0.08 : 0.035), in: shape)
            .overlay {
                if selected { shape.strokeBorder(tint, lineWidth: 1.5) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
