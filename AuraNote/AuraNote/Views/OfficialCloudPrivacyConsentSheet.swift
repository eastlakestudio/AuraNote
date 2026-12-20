import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 官方云端高精转写服务商披露与用户显式隐私确认弹窗（对齐 Apple App Store 审核指南 5.1.1(i) / 5.1.2(i)）
struct OfficialCloudPrivacyConsentSheet: View {
    var requestedProvider: OfficialCloudProvider?
    var onApprove: (() -> Void)?
    var onUseLocal: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var settings = SettingsManager.shared
    @State private var regionRouter = AuraNoteRegionRouter.shared

    private var isEN: Bool {
        usesEnglishInterface(settings.langSetting)
    }

    private var provider: OfficialCloudProvider {
        requestedProvider ?? regionRouter.activeOfficialProvider
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerSection
            Divider()

            VStack(alignment: .leading, spacing: 16) {
                providerCard
                disclosureList
            }
            .padding(20)

            Divider()
            footerActions
        }
        .frame(width: 560)
        #if os(macOS)
        .background(Color(nsColor: .windowBackgroundColor))
        #endif
    }

    private var headerSection: some View {
        HStack(spacing: 12) {
            Image(systemName: "hand.raised.shield.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 3) {
                Text(isEN ? "Cloud Transcription Service & Privacy Confirmation" : "官方云端高精转写 · 云服务商与隐私确认")
                    .font(.title3.weight(.semibold))
                Text(isEN
                     ? "Please review the cloud speech provider and data boundary before sending audio."
                     : "启用云端高精识别前，请确认当前匹配的云语音服务商与数据传输范围。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var providerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(
                    isEN ? "Active Cloud Speech Provider" : "当前匹配云端语音服务商",
                    systemImage: "cloud.bolt.fill"
                )
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)

                Spacer()

                Text(provider.regionBadgeText(isEnglish: isEN))
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text(isEN ? "Provider:" : "服务提供方：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(provider.vendorLegalName(isEnglish: isEN))
                        .font(.body.weight(.medium))
                }
                GridRow {
                    Text(isEN ? "Speech Model:" : "识别模型：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(provider.modelDisplayCode)
                        .font(.system(.callout, design: .monospaced))
                }
                GridRow {
                    Text(provider.isGatewayRelayed
                         ? (isEN ? "Routing:" : "传输路径：")
                         : (isEN ? "Direct TLS Host:" : "加密直连域名："))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text(provider.transmissionRouteDisplay)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 1)
        )
    }

    private var disclosureList: some View {
        VStack(alignment: .leading, spacing: 10) {
            disclosureRow(
                icon: "waveform.badge.mic",
                tint: .blue,
                title: isEN ? "What is sent to the cloud provider" : "发送至云端的数据",
                detail: provider.isGatewayRelayed
                    ? (isEN
                        ? "Your Mac sends speech selected by local silence detection and any custom hotwords you enable over TLS to padap.cn, which forwards them through OpenRouter to Microsoft (MAI-Transcribe-2.5) for transcription without storing your audio. Each provider processes requests under its own data policy."
                        : "本机会检测静音，并将选出的语音片段与您启用的自定义热词通过 TLS 加密发送至 padap.cn，再经 OpenRouter 转发至 Microsoft（MAI-Transcribe-2.5）完成转写；网关不留存您的音频，服务商按其数据政策处理请求。")
                    : (isEN
                        ? "Your Mac sends speech selected by local silence detection and any custom hotwords you enable directly to \(provider.vendorLegalName(isEnglish: true)) over TLS for transcription. The provider processes these requests under its own data policy."
                        : "本机会检测静音，并将选出的语音片段和您启用的自定义热词通过 TLS 直连发送至「\(provider.vendorLegalName(isEnglish: false))」。服务商按其数据政策处理请求。")
            )

            disclosureRow(
                icon: "lock.laptopcomputer",
                tint: .teal,
                title: isEN ? "What stays 100% on your Mac" : "100% 保留在您本机的数据",
                detail: provider.isGatewayRelayed
                    ? (isEN
                        ? "The original recording, meeting database and contact voiceprints stay on your Mac. Our gateway uses your Apple-signed AuraNote download transaction to verify your cloud balance, credit purchases and settle usage per request."
                        : "原始录音、会议数据库和联系人声纹全部留在本机。听纪网关通过 Apple 签名的听纪下载凭证核验您的云端余额、内购入账并按次结算用量。")
                    : (isEN
                        ? "The original recording, meeting database and contact voiceprints stay on your Mac. Our gateway uses your Apple-signed AuraNote download transaction to identify your cloud balance. It also verifies purchases, issues cloud access tokens and settles your usage."
                        : "原始录音、会议数据库和联系人声纹留在本机。听纪网关通过 Apple 签名的听纪下载凭证识别您的云端余额，并核验内购、签发转写令牌和结算用量。")
            )

            disclosureRow(
                icon: "switch.2",
                tint: .secondary,
                title: isEN ? "Revocable anytime" : "随时可撤回或改用纯离线引擎",
                detail: isEN
                    ? "Revoke permission in Settings or select Apple Native Speech (Offline) for a recording. Apple may download language resources before on-device recognition."
                    : "您可随时在设置中撤回授权，或为单场录音选择「Apple 原生语音（离线）」。首次使用部分语言时，Apple 系统可能需要下载语音资源。"
            )
        }
    }

    private func disclosureRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 22, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footerActions: some View {
        HStack(spacing: 10) {
            Button {
                if let onUseLocal {
                    dismiss()
                    onUseLocal()
                    return
                }
                let fallback = settings.pendingOfficialCloudFallbackLocalAction
                settings.pendingOfficialCloudConsentAction = nil
                settings.pendingOfficialCloudFallbackLocalAction = nil
                settings.transcriptionEngine = .localFunASR
                dismiss()
                fallback?()
            } label: {
                Text(isEN ? "Use Apple Offline Speech Instead" : "改用 Apple 原生离线语音")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Spacer()

            Button(isEN ? "Cancel" : "暂不开启") {
                if requestedProvider == nil {
                    settings.pendingOfficialCloudConsentAction = nil
                    settings.pendingOfficialCloudFallbackLocalAction = nil
                }
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .keyboardShortcut(.cancelAction)

            Button {
                if let onApprove {
                    settings.setOfficialCloudPrivacyConsent(true, for: provider)
                    dismiss()
                    onApprove()
                    return
                }
                let action = settings.pendingOfficialCloudConsentAction
                settings.pendingOfficialCloudConsentAction = nil
                settings.pendingOfficialCloudFallbackLocalAction = nil
                settings.setOfficialCloudPrivacyConsent(true, for: provider)
                dismiss()
                action?()
            } label: {
                Text(isEN ? "Agree & Enable Cloud AI" : "同意并启用官方云端转写")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}
