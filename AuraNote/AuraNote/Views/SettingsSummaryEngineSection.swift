import SwiftUI

/// 设置页「AI 纪要整理」两档引擎模块（官方内置云端纪要 + 自带密钥 BYOK）
/// 视觉语言与 `SettingsCloudEngineCard` 完全统一：语义表面、10pt 连续圆角、0.5pt 细描边、等宽余额与 0.15s 悬停反馈
struct SettingsSummaryEngineSection: View {
    @Bindable var settings: SettingsManager
    @Binding var isExpanded: Bool
    @Binding var showPromptSettings: Bool
    let promptEditorContent: () -> AnyView

    @State private var cloudModelManager = CloudModelManager.shared
    @State private var quotaManager = StoreKitQuotaManager.shared
    @State private var regionRouter = AuraNoteRegionRouter.shared

    private var isEN: Bool { usesEnglishInterface(settings.langSetting) }
    private var selectedTier: SummaryEngineTier { cloudModelManager.summaryEngineTier }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 14) {
                Text(isEN
                     ? "Choose how AuraNote generates meeting minutes. Official Built-in shares your cloud time balance without API key setup."
                     : "选择生成会议纪要的引擎。官方内置直接共用您的云端时长余额，无需配置 API Key。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    SummaryTierOptionCard(
                        icon: "sparkles",
                        title: isEN ? "Official Built-in" : "官方内置云端纪要",
                        detail: isEN ? "Uses cloud time · Zero setup" : "共用云端时长，开箱即用",
                        selected: selectedTier == .officialBuiltin
                    ) {
                        cloudModelManager.summaryEngineTier = .officialBuiltin
                    }

                    SummaryTierOptionCard(
                        icon: "key",
                        title: isEN ? "Bring Your Own Key" : "自带密钥 BYOK",
                        detail: isEN ? "Billed by your provider" : "使用自有 API Key",
                        selected: selectedTier == .byok
                    ) {
                        cloudModelManager.summaryEngineTier = .byok
                    }
                }
                .accessibilityElement(children: .contain)

                if selectedTier == .officialBuiltin {
                    officialSummaryDetailPanel
                } else {
                    byokSummaryDetailPanel
                }

                promptEditorContent()
            }
            .padding(.top, 8)
        } label: {
            HStack {
                SettingsSectionLabel(title: loc("summary_settings_title"), systemImage: "doc.text")
                Spacer()
                Text(headerBadgeText)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: selectedTier) {
            if selectedTier == .officialBuiltin && !quotaManager.hasQuotaSnapshot {
                await quotaManager.refreshQuota()
            }
        }
    }

    private var headerBadgeText: String {
        switch selectedTier {
        case .officialBuiltin:
            return isEN ? "Official Built-in" : "官方内置"
        case .byok:
            if let model = cloudModelManager.summaryModel, cloudModelManager.activeSummaryConfiguration != nil {
                let display = model.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                return display.isEmpty ? model.name : display
            }
            return loc("summary_not_configured")
        }
    }

    private var officialSummaryDetailPanel: some View {
        let routeName = regionRouter.activeOfficialProvider == .aliyunQwen
            ? (isEN ? "Alibaba Cloud Bailian (Qwen)" : "阿里云百炼（通义千问）")
            : "OpenRouter"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(isEN ? "Cloud time remaining" : "剩余云端时长")
                        .foregroundStyle(.secondary)
                    if quotaManager.hasQuotaSnapshot {
                        Text(quotaManager.snapshot.formattedHMS)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        Text(quotaManager.isRefreshingQuota
                             ? (isEN ? "Checking…" : "正在查询…")
                             : (isEN ? "Unavailable" : "暂未获取"))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    Task { await quotaManager.refreshQuota(refreshAppTransaction: true) }
                } label: {
                    if quotaManager.isRefreshingQuota {
                        ProgressView().controlSize(.small)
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
                 ? "Every 2,000 non-whitespace characters converts to 1 minute of cloud time (minimum 1 minute). Zero charge if generation fails."
                 : "按有效转写字数折算：每 2,000 个非空白字符折算 1 分钟云端时长（最低 1 分钟），生成失败不扣时长。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(isEN
                 ? "Direct TLS connection to \(routeName) via short-lived token. Transcript text never passes through padap.cn."
                 : "通过短期临时凭证直连\(routeName)，转写文本 0 字节经过 padap.cn 留存。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
        )
    }

    private var byokSummaryDetailPanel: some View {
        let selectedModel = cloudModelManager.summaryModel
        return VStack(alignment: .leading, spacing: 12) {
            if let selectedModel {
                BYOKCredentialEditor(model: selectedModel, purpose: .summary)
                    .id(selectedModel.id)
                    .onAppear {
                        if cloudModelManager.summaryModelId != selectedModel.id {
                            cloudModelManager.summaryModelId = selectedModel.id
                        }
                    }
            }
        }
    }
}

private struct SummaryTierOptionCard: View {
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
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
