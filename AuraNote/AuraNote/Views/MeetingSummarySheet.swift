import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct MeetingSummarySheet: View {
    let viewModel: RecordingViewModel
    let openSettings: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var quotaManager = StoreKitQuotaManager.shared
    @State private var showQuotaStore = false

    private var isEN: Bool {
        usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
    }

    var body: some View {
        if let meeting = viewModel.currentMeeting {
            let report = MeetingMinutesReport(meeting: meeting, segments: viewModel.transcriptSegments, speakers: viewModel.speakerDisplayNames)
            ScrollViewReader { scroll in
                VStack(spacing: 0) {
                    header(report: report, scroll: scroll)
                    Divider()
                    if report.summary != nil || !report.utterances.isEmpty {
                        reportBody(report, isGenerating: viewModel.summaryGeneration.isGenerating(for: meeting.id))
                    } else {
                        ContentUnavailableView(loc("summary_empty"), systemImage: "doc.text",
                                               description: Text(loc("summary_needs_transcript")))
                    }
                    if report.summary != nil || !report.utterances.isEmpty {
                        Divider()
                        footer(meeting, report: report)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 640, idealWidth: 680, minHeight: 320, idealHeight: 480)
            #endif
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { copied = false }
            }
            .task {
                if CloudModelManager.shared.summaryEngineTier == .officialBuiltin && !quotaManager.hasQuotaSnapshot {
                    await quotaManager.refreshQuota()
                }
            }
            .sheet(isPresented: $showQuotaStore) {
                CloudQuotaStoreSheet(quota: quotaManager)
            }
        }
    }

    private func header(report: MeetingMinutesReport, scroll: ScrollViewProxy) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(loc("ai_summary_title")).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(report.title).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if report.summary != nil || !report.utterances.isEmpty {
                Menu(loc("report_contents")) {
                    ForEach(MeetingMinutesReport.Section.allCases, id: \.self) { section in
                        Button(section.heading) { scroll.scrollTo(section, anchor: .top) }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("meeting-summary-contents")
            }
            if report.summary != nil {
                Button {
                    let text = report.document(markdown: true)
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                    #elseif canImport(UIKit)
                    UIPasteboard.general.string = text
                    copied = true
                    #endif
                } label: {
                    Label(loc(copied ? "copied" : "copy_summary"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .fixedSize()
            }
            Button(loc("done")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private func reportBody(_ report: MeetingMinutesReport, isGenerating: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(.summary)
                if let summary = report.summary {
                    paragraph(summary)
                } else if isGenerating {
                    ProgressView(loc("ai_generating_summary")).controlSize(.small)
                } else {
                    Text(loc("summary_empty")).foregroundStyle(.secondary)
                }
                sectionTitle(.minutes)
                entries(report.turns, heading: { $0.speaker }, content: { $0.text })
                sectionTitle(.transcript)
                entries(report.utterances, heading: { "[\($0.timeRange)]   \($0.speaker)" }, content: { $0.original })
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("meeting-summary-body")
    }

    private func sectionTitle(_ section: MeetingMinutesReport.Section) -> some View {
        Text(section.heading).font(.headline)
            .padding(.top, 20)
            .accessibilityAddTraits(.isHeader)
            .id(section)
    }

    private func entries<Row>(_ rows: [Row], heading: (Row) -> String, content: (Row) -> String) -> some View {
        var text = AttributedString()
        for row in rows {
            if !text.characters.isEmpty { text.append(AttributedString("\n\n")) }
            var label = AttributedString(heading(row))
            label.font = .callout.monospacedDigit().weight(.semibold)
            label.foregroundColor = .secondary
            text.append(label)
            text.append(AttributedString("\n" + content(row)))
        }
        if rows.isEmpty { text = AttributedString(loc("no_transcript")) }
        return Text(text).font(.body).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text).font(.body).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func footer(_ meeting: Meeting, report: MeetingMinutesReport) -> some View {
        let modelManager = CloudModelManager.shared
        let tier = modelManager.summaryEngineTier
        let model = modelManager.summaryModel
        let generation = viewModel.summaryGeneration
        let transcript = report.utterances.map { "[\($0.speaker)]: \($0.original)" }.joined(separator: "\n")
        let requiredSeconds = SummaryCreditPricing.billableSeconds(forTranscript: transcript)
        let requiredMinutes = max(1, (requiredSeconds + 59) / 60)
        let hasKnownInsufficientBalance = tier == .officialBuiltin
            && quotaManager.hasQuotaSnapshot
            && !quotaManager.isLocalStoreKitTest
            && quotaManager.snapshot.remainingSeconds < requiredSeconds

        return VStack(alignment: .leading, spacing: 8) {
            if let error = generation.errors[meeting.id] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack(spacing: 12) {
                if generation.isGenerating(for: meeting.id) {
                    if meeting.savedSummary != nil {
                        ProgressView().controlSize(.small)
                        Text(loc("ai_generating_summary")).font(.callout)
                    }
                    Spacer()
                    Button(loc("cancel_generation")) { generation.cancel(for: meeting.id) }
                } else if report.utterances.isEmpty {
                    Text(loc("summary_needs_transcript")).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                } else if tier == .officialBuiltin {
                    if hasKnownInsufficientBalance {
                        Label(
                            isEN
                                ? "Needs ~\(requiredMinutes) min · Remaining \(quotaManager.snapshot.formattedHMS)"
                                : "本次约需 \(requiredMinutes) 分钟，当前云端余额不足（剩余 \(quotaManager.snapshot.formattedHMS)）",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(isEN ? "Settings" : "切换设置", action: openSettings)
                            .buttonStyle(.bordered)
                        Button(isEN ? "Buy Time" : "购买时长") {
                            showQuotaStore = true
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        let balanceNote = quotaManager.hasQuotaSnapshot
                            ? (isEN ? " (Remaining \(quotaManager.snapshot.formattedHMS))" : "（当前剩余 \(quotaManager.snapshot.formattedHMS)）")
                            : ""
                        Text(isEN
                             ? "Official Built-in Direct · ~\(requiredMinutes) min cloud time\(balanceNote)"
                             : "官方内置直连 · 约消耗 \(requiredMinutes) 分钟云端时长\(balanceNote)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(loc(meeting.savedSummary == nil ? "generate_ai_summary" : "regenerate_summary")) {
                            generateSummary(for: meeting, report: report)
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                    }
                } else if let model, model.hasConfiguredEndpoint {
                    Text(String(format: loc("summary_sends_to"), model.provider))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(loc(meeting.savedSummary == nil ? "generate_ai_summary" : "regenerate_summary")) {
                        generateSummary(for: meeting, report: report)
                    }
                    .fixedSize()
                } else {
                    Text(loc("summary_setup_hint")).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(loc("configure_summary_model"), action: openSettings)
                }
            }
        }
    }

    private func generateSummary(for meeting: Meeting, report: MeetingMinutesReport) {
        guard !report.utterances.isEmpty else { return }
        let transcript = report.utterances.map { "[\($0.speaker)]: \($0.original)" }.joined(separator: "\n")
        let prompt = SettingsManager.shared.summaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let meetingID = meeting.id
        let isEnglish = isEN

        if CloudModelManager.shared.summaryEngineTier == .officialBuiltin {
            let meetingTitle = report.title
            viewModel.summaryGeneration.start(for: meetingID, database: viewModel.databaseManager, refinements: report.refinements) {
                try await OfficialHostedSummaryService.shared.generateSummary(
                    transcript: transcript,
                    meetingTitle: meetingTitle,
                    systemPrompt: prompt.isEmpty ? nil : prompt,
                    isEnglish: isEnglish
                )
            } didSave: { [weak viewModel] text in
                if viewModel?.currentMeeting?.id == meetingID {
                    viewModel?.currentMeeting?.summary = text
                }
            }
            return
        }

        guard let configuration = CloudModelManager.shared.activeSummaryConfiguration else {
            openSettings()
            return
        }
        viewModel.summaryGeneration.start(for: meetingID, database: viewModel.databaseManager, refinements: report.refinements) {
            try await CloudLLMService.shared.generateSummary(transcript: transcript, model: configuration.model,
                                                            apiKey: configuration.apiKey, systemPrompt: prompt.isEmpty ? nil : prompt)
        } didSave: { [weak viewModel] text in
            if viewModel?.currentMeeting?.id == meetingID {
                viewModel?.currentMeeting?.summary = text
            }
        }
    }
}
