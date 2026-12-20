import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NewMeetingSheet: View {
    @Bindable var viewModel: RecordingViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(DatabaseManager.self) private var databaseManager

    @State private var locationSuggestions: [String] = []
    @State private var showLocationSuggestions = false
    @State private var attendees: [String] = []
    @State private var directoryNames: Set<String> = []
    @State private var recentMeetings: [Meeting] = []
    @State private var didLoadForm = false
    @State private var detailsExpanded = false
    @State private var showMultiSelectPopover = false
    @State private var showHotwordPicker = false
    @State private var showFilePicker = false
    @State private var selectedAudio: URL?
    @State private var suggestedFileTitle: String?
    @State private var importedDate: Date?
    @State private var isReadingDate = false
    @State private var dateEdited = false
    private var quota: StoreKitQuotaManager { viewModel.cloudQuota }
    @State private var localAvailability: Bool?
    @State private var isSubmitting = false
    @State private var showQuotaStore = false
    @State private var showCloudConsent = false
    @State private var consentProvider: OfficialCloudProvider?

    private var isEnglish: Bool { usesEnglishInterface(SettingsManager.shared.langSetting) }
    private var busy: Bool { isSubmitting || viewModel.isStartingRecording }
    private var engine: TranscriptionEngineType { viewModel.formTranscriptionEngine }
    private var engineUnavailableReason: String? {
        viewModel.recordingEngineUnavailableReason(engine, localAvailability: localAvailability)
    }
    private var effectiveDate: Date { dateEdited ? viewModel.formCreatedAt : (importedDate ?? viewModel.formCreatedAt) }
    private var effectiveTitle: String { viewModel.formTitle.isEmpty ? (suggestedFileTitle ?? "") : viewModel.formTitle }
    private var dateSummary: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: isEnglish ? "en" : "zh_CN")
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: effectiveDate)
    }
    private var visibleAttendees: [String] {
        MeetingRosterSelection.visible(attendees, contactNames: directoryNames, manualAliases: [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isEnglish ? "Transcription" : "语音转写")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button { dismiss() } label: {
                    Label(loc("cancel"), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .padding(3)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(loc("cancel"))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.bottom, 20)

            engineSection
            Divider().padding(.top, 16)
            disclosureRow
            if detailsExpanded {
                ScrollView {
                    meetingFields.padding(.bottom, 8)
                }
                .frame(height: 210)
            }
            if let selectedAudio {
                selectedFileRow(selectedAudio)
                    .padding(.top, 8)
            }
            footer.padding(.top, 12)
        }
        .padding(20)
        .frame(width: 464)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .fileImporter(isPresented: $showFilePicker,
                      allowedContentTypes: RecordingViewModel.importableAudioExtensions.compactMap { UTType(filenameExtension: $0) },
                      onCompletion: handleFileSelection)
        .task { await quota.refreshQuota() }
        .task(id: viewModel.formSpeechLocale) {
            localAvailability = nil
            let available = await AppleSpeechService.shared.canTranscribeOnDevice(localeIdentifier: viewModel.formSpeechLocale)
            guard !Task.isCancelled else { return }
            localAvailability = available
        }
        .task(id: selectedAudio) {
            guard let url = selectedAudio, !dateEdited else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let date = await viewModel.extractAudioRecordingDate(from: url)
            guard !Task.isCancelled, selectedAudio == url else { return }
            importedDate = date
            isReadingDate = false
        }
        .sheet(isPresented: $showQuotaStore) {
            CloudQuotaStoreSheet()
        }
        .sheet(isPresented: $showCloudConsent) {
            if let provider = consentProvider {
                OfficialCloudPrivacyConsentSheet(
                    requestedProvider: provider,
                    onApprove: { submit(engine: .officialCloud) },
                    onUseLocal: {
                        viewModel.formTranscriptionEngine = .localFunASR
                        submit(engine: .localFunASR)
                    }
                )
            }
        }
        .alert(loc("error"), isPresented: Binding(
            get: { viewModel.errorAlert != nil },
            set: { if !$0 { viewModel.errorAlert = nil } }
        )) {
            Button(loc("confirm"), role: .cancel) {}
        } message: {
            Text(viewModel.errorAlert ?? "")
        }
        .onAppear {
            guard !didLoadForm else { return }
            didLoadForm = true
            directoryNames = Set(databaseManager.fetchAllContacts().map(\.name))
            locationSuggestions = databaseManager.fetchDistinctLocations(excludeExternal: loc("external_import"))
            attendees = MeetingAttendees.names(in: viewModel.formAttendees)
            recentMeetings = databaseManager.fetchAllMeetings()
            if viewModel.selectedParentMeetingId == nil {
                viewModel.selectedParentMeetingId = recentMeetings.first?.id
            }
        }
    }

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(isEnglish ? "Engine" : "转写引擎") {
                TranscriptionPopUp(
                    label: loc("recording_session_engine"),
                    identifier: "transcription-sheet-engine",
                    items: TranscriptionEngineType.allCases.map {
                        .init(id: $0.rawValue, title: engineLabel($0), symbol: $0 == .officialCloud ? "cloud" : $0.systemIcon)
                    },
                    selectedID: Binding(get: { engine.rawValue }, set: {
                        if let selected = TranscriptionEngineType(rawValue: $0) { viewModel.formTranscriptionEngine = selected }
                    })
                )
            }
            if engine == .localFunASR {
                let languageLabel = isEnglish ? "Language" : "识别语言"
                field(languageLabel) {
                    TranscriptionPopUp(
                        label: languageLabel,
                        identifier: "transcription-sheet-language",
                        items: AppleSpeechService.supportedLocales.map {
                            .init(id: $0.id, title: isEnglish ? $0.englishName : $0.name, symbol: "globe")
                        },
                        selectedID: $viewModel.formSpeechLocale
                    )
                }
            }
            if engine == .officialCloud {
                quotaRow
            } else if let engineUnavailableReason {
                Text(engineUnavailableReason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 96)
            }
        }
    }

    private func engineLabel(_ option: TranscriptionEngineType) -> String {
        guard option == .officialCloud else { return option.displayName }
        let provider = AuraNoteRegionRouter.shared.activeOfficialProvider.shortName(isEnglish: isEnglish)
        return isEnglish ? "High-Accuracy Cloud (\(provider))" : "云端高精服务（\(provider)）"
    }

    private var quotaRow: some View {
        HStack(spacing: 8) {
            if !quota.isRefreshingQuota && (!quota.hasQuotaSnapshot || quota.lastErrorMessage != nil) {
                Button(isEnglish ? "Retry" : "重试") {
                    Task { await quota.refreshQuota(refreshAppTransaction: true) }
                }
                .buttonStyle(.link)
                .help(quota.lastErrorMessage ?? (isEnglish ? "Refresh balance" : "刷新余额"))
            }
            Button { showQuotaStore = true } label: {
                HStack(spacing: 6) {
                    if quota.hasQuotaSnapshot {
                        Text(isEnglish ? "Available time" : "可用时长")
                        Text(quota.snapshot.formattedHMS).monospacedDigit()
                    } else if quota.isRefreshingQuota {
                        Text(isEnglish ? "Checking balance…" : "正在查询余额…")
                    } else {
                        Text(isEnglish ? "View available time" : "查看可用时长")
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.medium))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("transcription-sheet-time-store")
            .help(isEnglish ? "Open cloud transcription time store" : "查看或购买云端转写时长")
        }
        .font(.callout)
        .padding(.leading, 96)
    }

    private var disclosureRow: some View {
        Button {
            detailsExpanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(detailsExpanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                Text(loc("meeting_info")).fontWeight(.medium)
                Spacer()
                Text(dateSummary)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(detailsExpanded ? (isEnglish ? "Expanded" : "已展开") : (isEnglish ? "Collapsed" : "已收起"))
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var meetingFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field(loc("meeting_topic")) {
                TextField(loc("enter_topic"), text: Binding(
                    get: { effectiveTitle },
                    set: { value in
                        suggestedFileTitle = nil
                        viewModel.formTitle = value
                    }
                ))
            }
            field(loc("start_time")) {
                DatePicker(loc("start_time"), selection: Binding(
                    get: { effectiveDate },
                    set: { date in
                        dateEdited = true
                        isReadingDate = false
                        viewModel.formCreatedAt = date
                    }
                ), displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
            }
            field(loc("meeting_location")) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(loc("enter_location"), text: Binding(
                        get: { viewModel.formLocation },
                        set: { value in
                            viewModel.formLocation = value
                            showLocationSuggestions = !value.isEmpty
                        }
                    ))
                    .onSubmit { showLocationSuggestions = false }
                    let matches = locationSuggestions.filter { $0.localizedCaseInsensitiveContains(viewModel.formLocation) }
                    if showLocationSuggestions && !matches.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(matches.prefix(8), id: \.self) { suggestion in
                                    Button(suggestion) {
                                        viewModel.formLocation = suggestion
                                        showLocationSuggestions = false
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
            field(loc("attendees")) {
                VStack(alignment: .leading, spacing: 6) {
                    if !visibleAttendees.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(visibleAttendees, id: \.self) { person in
                                removableTag(person) { attendees.removeAll { $0 == person } }
                            }
                        }
                    }
                    Button(loc("select_from_personnel")) { showMultiSelectPopover = true }
                        .popover(isPresented: $showMultiSelectPopover) {
                            MultiSelectContactPicker(
                                selectedNames: visibleAttendees,
                                onConfirm: { initial, names in
                                    directoryNames = Set(databaseManager.fetchAllContacts().map(\.name))
                                    attendees = MeetingRosterSelection.applying(initial: initial, selection: names, to: attendees)
                                    showMultiSelectPopover = false
                                },
                                onCancel: { showMultiSelectPopover = false }
                            )
                        }
                }
            }
            field(isEnglish ? "Vocabulary" : "行业词库") {
                VStack(alignment: .leading, spacing: 6) {
                    if !viewModel.formHotwordCategories.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(viewModel.formHotwordCategories.sorted(), id: \.self) { id in
                                removableTag(hotwordCategoryName(for: id)) { viewModel.formHotwordCategories.remove(id) }
                            }
                        }
                    }
                    Button(isEnglish ? "Choose groups…" : "选择词库…") { showHotwordPicker = true }
                        .popover(isPresented: $showHotwordPicker) {
                            HotwordPresetPickerSheet(selectedIds: $viewModel.formHotwordCategories,
                                                     onDismiss: { showHotwordPicker = false })
                        }
                }
            }
            field(isEnglish ? "Related meeting" : "关联会议") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(loc("extend_meeting"), isOn: $viewModel.shouldExtendLastMeeting)
                        .disabled(recentMeetings.isEmpty)
                    if viewModel.shouldExtendLastMeeting && !recentMeetings.isEmpty {
                        Picker(loc("extend_meeting"), selection: $viewModel.selectedParentMeetingId) {
                            ForEach(recentMeetings, id: \.id) { meeting in
                                Text("\(meeting.title) (\(meeting.createdAt.formatted(date: .numeric, time: .shortened)))")
                                    .tag(String?.some(meeting.id))
                            }
                        }
                        .labelsHidden()
                    }
                }
            }
        }
    }

    private func removableTag(_ name: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isEnglish ? "Remove \(name)" : "移除\(name)")
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
    }

    private func hotwordCategoryName(for id: String) -> String {
        if id == "__custom__" { return loc("global_custom_hotwords") }
        return HotwordPresetsManager.shared.categories.first(where: { $0.id == id })?.displayName(inEnglish: isEnglish) ?? id
    }

    private func selectedFileRow(_ url: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform").foregroundStyle(.secondary)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.lastPathComponent)
            Spacer()
            if isReadingDate {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(isEnglish ? "Reading recording date" : "正在读取录制时间")
            }
            Button {
                chooseAudio(nil)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .help(isEnglish ? "Remove file" : "移除文件")
            .accessibilityLabel(isEnglish ? "Remove file" : "移除文件")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var primaryActionTitle: String {
        if isSubmitting { return loc("recording_starting") }
        if selectedAudio == nil { return loc("start_recording_action") }
        return isEnglish ? "Start Transcription" : "开始转写"
    }

    private var importButtonTitle: String {
        if selectedAudio == nil { return isEnglish ? "Import Audio File…" : "导入音频文件…" }
        return isEnglish ? "Choose Another File…" : "更换文件…"
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                submit(engine: engine)
            } label: {
                Label(primaryActionTitle, systemImage: selectedAudio == nil ? "mic.fill" : "waveform")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .tint(selectedAudio == nil ? .red : .accentColor)
            .disabled(engineUnavailableReason != nil || isReadingDate)

            Button {
                showFilePicker = true
            } label: {
                Label(importButtonTitle, systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.regular)
    }

    private func handleFileSelection(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url): chooseAudio(url)
        case .failure(let error):
            let failure = error as NSError
            if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                viewModel.errorAlert = error.localizedDescription
            }
        }
    }

    private func chooseAudio(_ url: URL?) {
        guard url != selectedAudio else { return }
        selectedAudio = url
        suggestedFileTitle = url.map { url in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return "\(url.deletingPathExtension().lastPathComponent) \(formatter.string(from: Date()))"
        }
        importedDate = nil
        isReadingDate = url != nil && !dateEdited
        viewModel.recordingMode = url == nil ? .liveRecording : .importFile
    }

    private func submit(engine: TranscriptionEngineType) {
        guard !busy, !isReadingDate else { return }
        isSubmitting = true
        let speechLocale = viewModel.formSpeechLocale
        let source = selectedAudio
        viewModel.formAttendees = MeetingAttendees.store(visibleAttendees)
        Task {
            defer { isSubmitting = false }
            if let source {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }

                let imported = await viewModel.importAudioFile(
                    from: source,
                    title: effectiveTitle.isEmpty ? nil : effectiveTitle,
                    location: viewModel.formLocation.isEmpty ? nil : viewModel.formLocation,
                    engine: engine,
                    speechLocale: speechLocale,
                    createdAt: effectiveDate,
                    onConsentRequired: presentConsent
                )
                if imported { dismiss() }
            } else if let provider = await viewModel.startRecording(engine: engine, speechLocale: speechLocale) {
                presentConsent(for: provider)
            }
        }
    }

    private func presentConsent(for provider: OfficialCloudProvider) {
        guard viewModel.showNewMeetingSheet else { return }
        consentProvider = provider
        showCloudConsent = true
    }
}

/// Use the form column's proposed width for both native pop-up controls.
private struct TranscriptionPopUp: NSViewRepresentable {
    struct Item: Equatable {
        let id: String
        let title: String
        let symbol: String
    }

    let label: String
    let identifier: String
    let items: [Item]
    @Binding var selectedID: String
    @Environment(\.isEnabled) private var isEnabled

    init(label: String, identifier: String, items: [Item], selectedID: Binding<String>) {
        self.label = label
        self.identifier = identifier
        self.items = items
        self._selectedID = selectedID
    }

    final class Coordinator: NSObject {
        var selection: Binding<String>
        var items: [Item] = []

        init(_ selection: Binding<String>) { self.selection = selection }

        @objc func selectItem(_ sender: NSPopUpButton) {
            if let id = sender.selectedItem?.representedObject as? String { selection.wrappedValue = id }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selectedID) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .large
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectItem(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityIdentifier(identifier)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selectedID
        if items != coordinator.items {
            button.removeAllItems()
            for item in items {
                button.addItem(withTitle: item.title)
                let image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
                button.lastItem?.image = image?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                button.lastItem?.representedObject = item.id
            }
            coordinator.items = items
        }
        button.selectItem(at: button.indexOfItem(withRepresentedObject: selectedID))
        button.isEnabled = isEnabled
        button.setAccessibilityLabel(label)
        button.toolTip = button.selectedItem?.title
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let size = nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }
}

// MARK: - 流式标签布局

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var frames: [CGRect] = []

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        let totalHeight = y + lineHeight
        return (CGSize(width: maxWidth, height: totalHeight), frames)
    }
}
