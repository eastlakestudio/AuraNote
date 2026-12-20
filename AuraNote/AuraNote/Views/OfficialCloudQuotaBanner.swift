import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 首页官方云端余额不足 / 无可用时长引导卡片（遵循 macOS 原生 HIG 语义表面与微交互）
struct OfficialCloudQuotaBanner: View {
    let state: OfficialCloudQuotaBannerState
    let onOpenStore: () -> Void

    @State private var isHovered = false

    private var titleKey: String {
        switch state {
        case .exhausted:
            return "quota_exhausted_banner_title"
        case .unavailable:
            return "quota_unavailable_banner_title"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.orange)
                .frame(width: 28, height: 28)
                .background(
                    Color.orange.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(loc(titleKey))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(loc("quota_exhausted_banner_desc"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button(loc("quota_banner_action_buy"), action: onOpenStore)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(surfaceColor, in: shape)
        .overlay(
            shape.fill(Color.accentColor.opacity(isHovered ? 0.05 : 0))
                .allowsHitTesting(false)
        )
        .overlay(
            shape.strokeBorder(
                separatorColor.opacity(isHovered ? 0.7 : 0.45),
                lineWidth: 0.5
            )
        )
        .shadow(color: .black.opacity(0.04), radius: 6, x: 0, y: 2)
        .contentShape(shape)
        .onTapGesture(perform: onOpenStore)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("official-cloud-quota-banner")
    }

    private var surfaceColor: Color {
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor)
        #else
        return Color(.secondarySystemGroupedBackground)
        #endif
    }

    private var separatorColor: Color {
        #if os(macOS)
        return Color(nsColor: .separatorColor)
        #else
        return Color.primary.opacity(0.16)
        #endif
    }
}
