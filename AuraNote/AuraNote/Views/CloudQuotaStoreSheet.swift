import SwiftUI
import StoreKit
#if os(macOS)
import AppKit
#endif

/// macOS 原生云端时长加油包充值面板（消耗型内购 Consumable IAP）
/// 严格遵循 macOS 原生 HIG：语义背景材质、连续圆角、1pt 分隔描边、`.monospacedDigit()` 等宽计时器与悬停反馈
struct CloudQuotaStoreSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var quotaManager: StoreKitQuotaManager
    @State private var regionRouter = AuraNoteRegionRouter.shared
    @State private var hoveredTier: AuraNoteQuotaProduct? = nil

    init(quota: StoreKitQuotaManager? = nil) {
        _quotaManager = State(initialValue: quota ?? .shared)
    }

    private var isEN: Bool {
        usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    balanceSummaryCard
                    statusMessageBanner
                    productCardsGrid
                    freeModesNoticeCard
                }
                .padding(20)
            }

            Divider()
            footerBar
        }
        .frame(width: 640, height: 540)
        #if os(macOS)
        .background(Color(nsColor: .windowBackgroundColor))
        #endif
        .task {
            async let p: Void = quotaManager.loadProducts()
            async let q: Void = quotaManager.refreshQuota()
            _ = await (p, q)
        }
    }

    // MARK: - 顶栏

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headerTitle(isEnglish: isEN))
                    .font(.title3.weight(.semibold))
                Text(regionRouter.activeOfficialProvider.regionBadgeText(isEnglish: isEN))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await quotaManager.refreshQuota(refreshAppTransaction: true) }
            } label: {
                if quotaManager.isRefreshingQuota, quotaManager.recoveryAction == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Label(isEN ? "Refresh" : "刷新余额", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(quotaManager.isRefreshingQuota)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isEN ? "Close" : "关闭")
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - 当前剩余时长概览

    private var balanceSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if quotaManager.isLocalStoreKitTest {
                Label(isEN ? "StoreKit purchase test" : "StoreKit 本机购买测试", systemImage: "testtube.2")
                    .font(.headline)
                Text(isEN
                     ? "Purchases here are simulated. No payment is taken or cloud time credited. To test cloud transcription, configure your own API key (BYOK)."
                     : "此处购买仅在本机模拟，不收费，也不会增加云端时长。要测试真实云端转写，请配置自带密钥（BYOK）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                accountBalance
            }

            if !quotaManager.isLocalStoreKitTest {
                PurchaseRecoveryControls(quota: quotaManager, isEN: isEN)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    private var accountBalance: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isEN ? "Remaining Transcription Time" : "当前可用云端转写时长")
                    .font(.body)
                    .foregroundStyle(.secondary)

                if quotaManager.hasQuotaSnapshot {
                    Text(quotaManager.snapshot.formattedHMS)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                } else {
                    Text(quotaManager.isRefreshingQuota
                         ? (isEN ? "Checking…" : "正在查询…")
                         : (isEN ? "Balance unavailable" : "暂未取得余额"))
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                Text(regionRouter.activeOfficialProvider.displayName(isEnglish: isEN))
                    .font(.callout.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.12))
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private var statusMessageBanner: some View {
        if let success = quotaManager.lastPurchaseBanner, quotaManager.lastErrorMessage == nil {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(success)
                    .font(.callout)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.green.opacity(0.1)))
        } else if let err = quotaManager.lastErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.1)))
        }
    }

    // MARK: - 三档时长包卡片

    static func headerTitle(isEnglish: Bool) -> String {
        isEnglish ? "Official Cloud High-Accuracy Time Packs" : "官方云端高精转写时长包"
    }

    private var productCardsGrid: some View {
        VStack(spacing: 10) {
            ForEach(AuraNoteQuotaProduct.allCases) { tier in
                tierRow(for: tier)
            }
        }
    }

    private func tierRow(for tier: AuraNoteQuotaProduct) -> some View {
        let isHovered = hoveredTier == tier
        let isBuyingThis = quotaManager.purchasingProductId == tier.rawValue

        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(tier.title(isEnglish: isEN))
                        .font(.body.weight(.semibold))

                    if tier.isRecommended {
                        Text(isEN ? "Recommended" : "高性价比推荐")
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                    }
                }

                Text(tier.subtitle(isEnglish: isEN))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Text(quotaManager.storeProducts[tier.rawValue]?.displayPrice ?? (isEN ? "Price pending" : "价格待确认"))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()

            Button {
                Task { await quotaManager.purchase(tier) }
            } label: {
                if isBuyingThis {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 64)
                } else {
                    Text(quotaManager.isLocalStoreKitTest
                         ? (isEN ? "Test purchase" : "模拟购买")
                         : (isEN ? "Top Up" : "购买充值"))
                        .frame(minWidth: 64)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(tier.isRecommended ? .accentColor : .teal)
            .controlSize(.regular)
            .disabled(quotaManager.purchasingProductId != nil || quotaManager.recoveryAction != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(controlSurfaceColor.opacity(isHovered ? 0.95 : 0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    tier.isRecommended
                        ? Color.accentColor.opacity(isHovered ? 0.7 : 0.45)
                        : separatorStrokeColor.opacity(isHovered ? 0.85 : 0.5),
                    lineWidth: tier.isRecommended ? 1.5 : 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            hoveredTier = hovering ? tier : (hoveredTier == tier ? nil : hoveredTier)
        }
        .animation(.easeInOut(duration: 0.15), value: isHovered)
    }

    // MARK: - 免费替代模式透明说明

    private var freeModesNoticeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .font(.body)
                .foregroundStyle(.teal)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(isEN
                     ? "How cloud time is counted"
                     : "云端时长如何计费")
                    .font(.body.weight(.semibold))
                Text(isEN
                     ? "Speech transcription bills only active spoken clips successfully transcribed (rounded to whole seconds). Official AI summaries convert every 2,000 non-whitespace characters into 1 minute (minimum 1 minute), with zero charge on failure. You can also switch to BYOK or Apple Offline anytime."
                     : "语音转写仅按本机检测且成功转写的片段整秒计费；官方 AI 纪要按每 2,000 个有效字符折算 1 分钟云端时长（最低 1 分钟），失败不扣时长。您也可以随时切换至自带密钥或离线引擎。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    private var footerBar: some View {
        HStack {
            Button(isEN ? "Switch to BYOK" : "切换至自带密钥 BYOK") {
                SettingsManager.shared.transcriptionEngine = .cloudModel
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button(isEN ? "Switch to Apple Offline Speech" : "切换至 Apple 原生离线语音") {
                SettingsManager.shared.transcriptionEngine = .localFunASR
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Spacer()

            Button(isEN ? "Done" : "完成") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(controlSurfaceColor.opacity(0.6))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(separatorStrokeColor.opacity(0.5), lineWidth: 0.5)
            )
    }

    private var controlSurfaceColor: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(.secondarySystemGroupedBackground)
        #endif
    }

    private var separatorStrokeColor: Color {
        #if os(macOS)
        return Color(nsColor: .separatorColor)
        #else
        return Color.primary.opacity(0.12)
        #endif
    }
}

/// Shared by the time store and Settings so a fresh install can restore without starting a recording.
struct PurchaseRecoveryControls: View {
    let quota: StoreKitQuotaManager
    let isEN: Bool
    @State private var showRegistration = false
    @State private var accountToDelete: UUID?
    @State private var showDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(isEN ? "Restore Purchases" : "恢复购买") {
                    Task { await quota.performRecovery(.restore) }
                }
                .buttonStyle(.bordered)

                if quota.recoveryAction != nil {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(isEN ? "Verifying account" : "正在核对账户")
                }
                Spacer(minLength: 4)
                if let account = quota.snapshot.recoveryAccount {
                    let label = String(account.id.uuidString.prefix(8))
                    Text(isEN ? "Recovery account · \(label)" : "恢复账户 · \(label)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Menu(isEN ? "Manage" : "管理") {
                        if let time = account.lastRestoredAt {
                            let date = Date(timeIntervalSince1970: Double(time) / 1000)
                            Text((isEN ? "Last restored " : "上次恢复 ") + date.formatted(date: .abbreviated, time: .shortened))
                        }
                        Button(isEN ? "Delete Account…" : "删除账户…", role: .destructive) {
                            accountToDelete = account.id
                            showDeletion = true
                        }
                    }
                    .fixedSize()
                } else {
                    Button(isEN ? "Register Recovery Account…" : "注册恢复账户…") {
                        showRegistration = true
                    }
                    .buttonStyle(.link)
                }
            }
            .disabled(quota.isRefreshingQuota || quota.purchasingProductId != nil)
            Text(guidance)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .alert(isEN ? "Register a recovery account?" : "注册恢复账户？", isPresented: $showRegistration) {
            Button(isEN ? "Register" : "注册") {
                Task { await quota.performRecovery(.register) }
            }
            Button(isEN ? "Not Now" : "以后再说", role: .cancel) {}
        } message: {
            Text(isEN
                ? "AuraNote links a recovery ID to your verified App Store account and saves the registration and last restore dates. You can recognize this account on your other Macs. No email or password is needed."
                : "听纪会为经验证的 App Store 账户生成恢复编号，并保存注册时间和上次恢复时间。你可以在其他 Mac 上核对这个编号，无需提供邮箱或密码。")
        }
        .alert(isEN ? "Delete recovery account?" : "删除恢复账户？", isPresented: $showDeletion) {
            Button(isEN ? "Delete Account" : "删除账户", role: .destructive) {
                guard let id = accountToDelete else { return }
                Task { await quota.performRecovery(.delete(id)) }
            }
            Button(isEN ? "Cancel" : "取消", role: .cancel) {}
        } message: {
            Text(isEN
                ? "This permanently removes your recovery ID and dates on all Macs. Your purchase records and unused time remain linked to your App Store account."
                : "所有 Mac 上的恢复编号、注册和恢复时间将永久删除。购买记录和未用时长会继续保留在原 App Store 账户下。")
        }
    }

    private var guidance: String {
        let instructions = isEN
            ? "Use the same App Store account on each Mac to restore unused time."
            : "换 Mac 或重新安装后，用原 App Store 账户下载听纪，即可恢复未用时长。"
        if quota.snapshot.recoveryAccount != nil { return instructions }
        return isEN
            ? "Restore unused time with the same App Store account. Register now or after purchase."
            : instructions + "可在购买前或购买后自愿注册。"
    }
}
