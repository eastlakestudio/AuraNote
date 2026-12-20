#if DEBUG
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// 仅限 Debug 构建可见的「国内 / 海外」区域预览切换卡片（Release / TestFlight / App Store 编译期彻底剥离）
struct DebugRegionPreviewSection: View {
    let isEnglish: Bool
    @Bindable private var regionRouter = AuraNoteRegionRouter.shared

    private var activeRegionLabel: String {
        if regionRouter.isChinaMainland {
            return isEnglish ? "China Mainland (CHN)" : "中国大陆 (CHN)"
        }
        return isEnglish ? "Overseas / Global (USA)" : "海外及港澳台 (Global)"
    }

    private var activeRouteSummary: String {
        if regionRouter.isChinaMainland {
            return isEnglish
                ? "Alibaba Bailian Qwen 3.1 (ASR) · Bailian Qwen (Summary)"
                : "阿里云百炼 Qwen 3.1（转写）· 阿里云百炼（纪要）"
        }
        return isEnglish
            ? "OpenRouter MAI-2.5 (ASR) · OpenRouter (Summary)"
            : "OpenRouter MAI-2.5（转写）· OpenRouter（纪要）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .foregroundStyle(Color.accentColor)
                Text(isEnglish ? "Region Preview (Debug / TestFlight)" : "区域预览切换（Debug / TestFlight）")
                    .font(.headline)
                Spacer()
                Text(activeRegionLabel)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Picker(isEnglish ? "Region Mode" : "区域模式", selection: $regionRouter.debugRegionPreviewMode) {
                Text(isEnglish ? "System Auto" : "跟随系统").tag(AuraNoteRegionRouter.DebugRegionPreviewMode.system)
                Text(isEnglish ? "China (CHN)" : "国内 (CHN)").tag(AuraNoteRegionRouter.DebugRegionPreviewMode.chinaMainland)
                Text(isEnglish ? "Global (Overseas)" : "海外 (Global)").tag(AuraNoteRegionRouter.DebugRegionPreviewMode.global)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.regular)
            .accessibilityIdentifier("debug-region-preview-picker")

            HStack(alignment: .firstTextBaseline) {
                Text(isEnglish ? "Active Cloud Route" : "当前云端直连通道")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(activeRouteSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Text(isEnglish
                 ? "Visible in Debug & TestFlight sandbox builds only (hidden on App Store). Switching updates cloud transcription and built-in AI summary routing immediately. Use a non-CN network exit when testing Overseas OpenRouter endpoints."
                 : "仅在 Debug 与 TestFlight 沙盒构建中可见（正式 App Store 隐藏），切换后云端转写与官方内置 AI 纪要路由即刻生效。测试海外 OpenRouter 真实接口时，请确保网络出口为非中国大陆 IP。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
        )
    }
}
#endif
