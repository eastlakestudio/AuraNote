import SwiftUI
#if os(macOS)
import AppKit
#endif
import AVFoundation

enum HomeGuideStep: CaseIterable {
    case settings, hotwords, contacts, batch, language, transcription

    static func steps(hasMeetings: Bool) -> [Self] {
        allCases.filter { hasMeetings || $0 != .batch }
    }

    var content: (icon: String, title: String, description: String) {
        switch self {
        case .settings: ("gearshape", "settings", "wizard_settings_desc")
        case .hotwords: ("text.book.closed", "wizard_hotwords_title", "wizard_hotwords_desc")
        case .contacts: ("person.2", "contact_directory", "wizard_personnel_desc")
        case .batch: ("checklist", "batch_manage", "wizard_batch_desc")
        case .language: ("globe", "wizard_language_title", "wizard_language_desc")
        case .transcription: ("waveform", "start_transcription", "wizard_meeting_desc")
        }
    }
}

struct MeetingToolbarIcon: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .accessibilityLabel(title)
    }
}

struct MeetingToolbarLanguageButton: View {
    let onChange: () -> Void

    var body: some View {
        let settings = SettingsManager.shared
        let language = settings.langSetting
        let name = language == "zh-Hans" ? "简体中文" : language == "en" ? "English" : loc("follow_system")
        Button {
            switch settings.langSetting {
            case "": settings.langSetting = "zh-Hans"
            case "zh-Hans": settings.langSetting = "en"
            default: settings.langSetting = ""
            }
            settings.save()
            onChange()
        } label: {
            MeetingToolbarIcon(title: loc("ui_language_setting"), systemImage: "globe")
        }
        .accessibilityValue(name)
        .help("\(loc("ui_language_setting")) · \(name)")
    }
}

/// 会议列表页（首页）
struct MeetingListView: View {
    @Bindable var recordingVM: RecordingViewModel
    @Environment(DatabaseManager.self) private var databaseManager
    @State private var listVM: MeetingListViewModel?
    @State private var showPermissionAlert = false
    @State private var permissionAlertMessage = ""
    @State private var showDeleteSheet = false
    @State private var deleteGroupMeetings: [Meeting] = []
    @State private var deleteGroupClipCounts: [String: Int] = [:]
    @State private var downloadStateVersion = 0
    private var recordingEngine: TranscriptionEngineType {
        SettingsManager.shared.sessionTranscriptionEngine
    }

    // 批量管理
    @State private var batchSelectMode = false
    @State private var selectedMeetingIds: Set<String> = []
    @State private var showBatchDeleteConfirm = false

    @State private var wizardStep: HomeGuideStep?
    private var guideSteps: [HomeGuideStep] {
        HomeGuideStep.steps(hasMeetings: listVM?.meetings.isEmpty == false)
    }
    // 语言刷新触发器（@Observable 单例静态属性变化不自动触发视图重绘）
    @State private var langRefresh = 0

    private var listIsBusy: Bool {
        wizardStep != nil || showDeleteSheet || showPermissionAlert || showBatchDeleteConfirm || batchSelectMode
            || recordingVM.isStartingRecording || recordingVM.showNewMeetingSheet
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusHeader
                    .id(downloadStateVersion)

                if batchSelectMode, let vm = listVM {
                    batchToolbar(allMeetings: vm.meetings)
                }

                engineAlertBanner
                    .id(downloadStateVersion)

                if let vm = listVM {
                    if vm.meetings.isEmpty {
                        emptyState
                    } else {
                        meetingList(vm.groupedMeetings)
                    }
                } else {
                    ProgressView()
                        .frame(maxHeight: .infinity)
                }

                recordingBar
            }
            .disabled(recordingVM.isStartingRecording)
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor))
            #else
            .background(Color(uiColor: .systemGroupedBackground))
            #endif
            .modifier(MeetingReviewPrompt(recordingVM: recordingVM, listIsBusy: listIsBusy))
            .navigationTitle(loc("app_title"))
            .id(langRefresh)   // 语言切换时强制整棵视图树重建
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: startHomeGuide) {
                        MeetingToolbarIcon(title: loc("wizard_help"), systemImage: "questionmark.circle")
                    }
                    .help(loc("wizard_help"))
                    .accessibilityIdentifier("home-guide-help")

                    NavigationLink(destination: SettingsView()) {
                        MeetingToolbarIcon(title: loc("settings"), systemImage: "gearshape")
                    }
                    .help(loc("settings"))
                    .popover(isPresented: guideBinding(for: .settings), arrowEdge: .bottom) { guideBubble(.settings) }

                    NavigationLink(destination: HotwordsManagementView()) {
                        MeetingToolbarIcon(title: loc("wizard_hotwords_title"), systemImage: "text.book.closed")
                    }
                    .help(loc("wizard_hotwords_title"))
                    .popover(isPresented: guideBinding(for: .hotwords), arrowEdge: .bottom) { guideBubble(.hotwords) }

                    NavigationLink(destination: PersonnelManagementView()) {
                        MeetingToolbarIcon(title: loc("contact_directory"), systemImage: "person.2")
                    }
                    .help(loc("contact_directory"))
                    .popover(isPresented: guideBinding(for: .contacts), arrowEdge: .bottom) { guideBubble(.contacts) }

                    let batchTitle = batchSelectMode ? loc("done") : loc("batch_manage")
                    Button {
                        batchSelectMode.toggle()
                        if !batchSelectMode { selectedMeetingIds = [] }
                    } label: {
                        MeetingToolbarIcon(title: batchTitle, systemImage: batchSelectMode ? "checkmark.circle.fill" : "checklist")
                    }
                    .help(batchTitle)
                    .disabled(listVM?.meetings.isEmpty ?? true)
                    .popover(isPresented: guideBinding(for: .batch), arrowEdge: .bottom) { guideBubble(.batch) }

                    MeetingToolbarLanguageButton { langRefresh += 1 }
                        .popover(isPresented: guideBinding(for: .language), arrowEdge: .bottom) { guideBubble(.language) }
                }
            }
            .sheet(isPresented: $recordingVM.showNewMeetingSheet) {
                NewMeetingSheet(viewModel: recordingVM)
            }
            .sheet(isPresented: $showDeleteSheet) {
                DeleteMeetingSheet(
                    meetings: deleteGroupMeetings,
                    speechClipCounts: deleteGroupClipCounts,
                    onDelete: {
                        for m in deleteGroupMeetings {
                            try? databaseManager.deleteMeeting(id: m.id)
                        }
                        listVM?.loadMeetings()
                    },
                    onExportFile: { filePath in
                        exportAudioFile(filePath)
                    }
                )
            }
            .alert(loc("permission_insufficient"), isPresented: $showPermissionAlert) {
                Button(loc("confirm"), role: .cancel) { }
            } message: {
                Text("\(permissionAlertMessage)\n\n\(loc("permission_hint"))")
            }
            .alert(loc("batch_delete_meetings"), isPresented: $showBatchDeleteConfirm) {
                Button(loc("cancel"), role: .cancel) { }
                Button(loc("delete"), role: .destructive) {
                    for id in selectedMeetingIds {
                        try? databaseManager.deleteMeeting(id: id)
                    }
                    selectedMeetingIds = []
                    batchSelectMode = false
                    listVM?.loadMeetings()
                }
            } message: {
                Text(String(format: loc("batch_delete_meetings_msg"), selectedMeetingIds.count))
            }
            .onAppear {
                // 检测已下载的 FunASR 模型版本
                let s = SettingsManager.shared
                if s.modelVersion.isEmpty, s.isModelAvailable {
                    s.modelVersion = "funasr-v1"
                }
                if listVM == nil {
                    listVM = MeetingListViewModel(databaseManager: databaseManager)
                }
                listVM?.loadMeetings()
            }
            .onChange(of: recordingVM.meetingStatus) { _, newStatus in
                if newStatus == .idle {
                    listVM?.loadMeetings()
                }
            }
            .onChange(of: databaseManager.meetingSummaryRevision) { _, _ in
                listVM?.loadMeetings()
            }
            .onReceive(NotificationCenter.default.publisher(for: SettingsManager.downloadStateDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SettingsManager.engineDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SettingsManager.localModelStatusDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudModelManager.modelSelectionDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: SettingsManager.settingsDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: StoreKitQuotaManager.quotaDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: AuraNoteRegionRouter.regionDidChangeNotification)) { _ in
                downloadStateVersion += 1
            }
        }
    }

    // MARK: - 子视图

    private var recordingBar: some View {
        Button {
            recordingVM.onTapStartRecording()
        } label: {
            Label(loc("start_transcription"), systemImage: "waveform")
                .font(.body.weight(.semibold))
                .padding(.horizontal, 12)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .controlSize(.large)
        .accessibilityIdentifier("start-transcription")
        .popover(isPresented: guideBinding(for: .transcription), arrowEdge: .top) { guideBubble(.transcription) }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .disabled(batchSelectMode)
    }

    /// 根据当前所选转写引擎自适应展示异常与配置引导横幅
    @ViewBuilder
    private var engineAlertBanner: some View {
        switch recordingEngine {
        case .officialCloud:
            let quota = StoreKitQuotaManager.shared
            if let bannerState = OfficialCloudQuotaBannerState.resolve(
                availability: quota.recordingAvailability,
                isRefreshingQuota: quota.isRefreshingQuota,
                snapshot: quota.snapshot
            ) {
                OfficialCloudQuotaBanner(state: bannerState) {
                    StoreKitQuotaManager.shared.showQuotaStoreSheet = true
                }
            }
        case .cloudModel:
            if !TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady {
                cloudKeyMissingBanner
            }
        case .localFunASR:
            EmptyView()
        }
    }

    /// 云端大模型未配置 API Key 时的引导横幅（引导前往设置输入 Key）
    private var cloudKeyMissingBanner: some View {
        NavigationLink(destination: SettingsView()) {
            HStack(spacing: 14) {
                Image(systemName: "cloud.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("cloud_key_missing_banner_title"))
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                    Text(loc("cloud_key_missing_banner_desc"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(
                LinearGradient(
                    colors: [Color.purple, Color.purple.opacity(0.85)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        .buttonStyle(.plain)
    }

    /// 模型未下载时的引导横幅（非阻塞，引导用户前往设置下载）
    private var modelDownloadBanner: some View {
        NavigationLink(destination: SettingsView()) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("model_not_downloaded_banner_title"))
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundStyle(.white)
                    Text(loc("model_not_downloaded_banner_desc"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(
                LinearGradient(
                    colors: [Color.orange, Color.orange.opacity(0.85)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        .buttonStyle(.plain)
    }

    private var statusHeader: some View {
        HStack {
            Image(systemName: "bolt.fill").foregroundStyle(.green)
            Text(loc("status_ready")).font(.subheadline).foregroundStyle(.secondary)
            Spacer()

            switch recordingEngine {
            case .officialCloud:
                let isEN = usesEnglishInterface(UserDefaults.standard.string(forKey: "ui_language") ?? "")
                let provider = AuraNoteRegionRouter.shared.activeOfficialProvider
                let quota = StoreKitQuotaManager.shared
                Button {
                    StoreKitQuotaManager.shared.showQuotaStoreSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(provider.displayName(isEnglish: isEN))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        if quota.hasQuotaSnapshot {
                            Text(quota.snapshot.formattedHMS)
                                .font(.system(.caption, design: .rounded))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .foregroundStyle(quota.snapshot.remainingSeconds > 0 ? Color.primary : Color.orange)
                        } else {
                            Text(isEN ? "Check balance" : "查看余额")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: "plus.circle.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.1))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            case .cloudModel:
                if let active = TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel() {
                    Image(systemName: "cloud.fill").font(.caption).foregroundStyle(.purple)
                    Text("\(active.model.name) \(loc("model_ready_suffix"))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    Text(loc("cloud_model_not_ready")).font(.caption).foregroundStyle(.orange)
                }
            case .localFunASR:
                Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                Text("Apple Speech \(loc("model_ready_suffix"))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "waveform.circle")
                .font(.system(size: 64))
                .foregroundStyle(.quaternary)
            Text(loc("no_meetings"))
                .font(.title3)
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    // MARK: - 批量管理

    private func batchToolbar(allMeetings: [Meeting]) -> some View {
        HStack(spacing: 12) {
            Button(loc("select_all")) {
                selectedMeetingIds = Set(allMeetings.map { $0.id })
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.small)

            if !selectedMeetingIds.isEmpty {
                Button(role: .destructive) {
                    showBatchDeleteConfirm = true
                } label: {
                    Label(
                        String(format: loc("batch_delete_count"), selectedMeetingIds.count),
                        systemImage: "trash"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Spacer()

            Text(String(format: loc("selected_count"), selectedMeetingIds.count))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private func meetingList(_ groups: [MeetingGroup]) -> some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.meetings) { meeting in
                        HStack(spacing: 8) {
                            if batchSelectMode {
                                let isSelected = selectedMeetingIds.contains(meeting.id)
                                Button {
                                    if isSelected {
                                        selectedMeetingIds.remove(meeting.id)
                                    } else {
                                        selectedMeetingIds.insert(meeting.id)
                                    }
                                } label: {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isSelected ? .purple : .secondary)
                                        .font(.title3)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                guard !batchSelectMode else { return }
                                recordingVM.currentMeeting = meeting
                                let finalPath = meeting.localAudioURL.path
                                recordingVM.currentMeeting?.audioPath = finalPath

                                var duration = TimeInterval(meeting.duration)
                                if let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: finalPath)) {
                                    if player.duration > 0 {
                                        duration = player.duration
                                    }
                                }
                                recordingVM.audioPlayer.duration = duration
                                recordingVM.audioPlayer.currentTime = 0

                                recordingVM.loadSegmentsFromDatabase(meetingId: meeting.id)
                                recordingVM.meetingStatus = .reviewing
                            } label: {
                                MeetingRow(meeting: meeting)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                deleteGroupMeetings = databaseManager.fetchMeetingGroup(id: meeting.id)
                                var counts: [String: Int] = [:]
                                for m in deleteGroupMeetings {
                                    counts[m.id] = databaseManager.fetchSpeechClipsCount(meetingId: m.id)
                                }
                                deleteGroupClipCounts = counts
                                showDeleteSheet = true
                            } label: {
                                Label(loc("delete_meeting"), systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    Text(loc(group.group.localeKey))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - 向导辅助

    private func startHomeGuide() {
        batchSelectMode = false
        selectedMeetingIds.removeAll()
        wizardStep = .settings
    }

    private func guideBinding(for step: HomeGuideStep) -> Binding<Bool> {
        Binding(get: { wizardStep == step }, set: { isPresented in
            if !isPresented, wizardStep == step { finishOnboarding() }
        })
    }

    @ViewBuilder
    private func guideBubble(_ step: HomeGuideStep) -> some View {
        let steps = guideSteps
        if let index = steps.firstIndex(of: step) {
            let content = step.content
            let isLast = step == .transcription
            WizardPopoverContent(
                step: index, totalSteps: steps.count, icon: content.icon,
                title: loc(content.title), desc: loc(content.description),
                actionTitle: loc(isLast ? "start_transcription" : "wizard_next"),
                dismissTitle: loc(isLast ? "guide_finish" : "skip"),
                onNext: {
                    if isLast {
                        finishOnboarding()
                        recordingVM.onTapStartRecording()
                    } else {
                        wizardStep = steps[index + 1]
                    }
                },
                onSkip: finishOnboarding
            )
        }
    }

    private func finishOnboarding() {
        wizardStep = nil
    }

    private func exportAudioFile(_ sourcePath: String) {
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard FileManager.default.fileExists(atPath: sourcePath) else { return }
        #if os(macOS)
        let savePanel = NSSavePanel()
        savePanel.title = loc("save_recording")
        savePanel.nameFieldStringValue = sourceURL.lastPathComponent
        savePanel.allowedContentTypes = [.audio]
        savePanel.canCreateDirectories = true
        if savePanel.runModal() == .OK, let destURL = savePanel.url {
            do {
                try RecordingAudioReader.exportOriginal(from: sourceURL, to: destURL)
            } catch {
                recordingVM.errorAlert = error.localizedDescription
            }
        }
        #endif
    }
}

// MARK: - 会议列表行

struct MeetingRow: View {
    let meeting: Meeting

    var body: some View {
        HStack(spacing: 12) {
            statusIcon
                .frame(width: 40, height: 40)
                .background(statusColor.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(meeting.title)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Label(formattedTimeRange, systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let location = meeting.location {
                        Label(location, systemImage: "mappin")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Label(formattedDuration, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            statusBadge
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.secondary.opacity(0.12))
                .frame(height: 1)
                .padding(.leading, 64)
        }
    }

    private var statusIcon: some View {
        Image(systemName: iconName)
            .foregroundStyle(statusColor)
    }

    private var statusBadge: some View {
        Text(statusText)
            .font(.caption2)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(statusColor.opacity(0.15))
            .foregroundStyle(statusColor)
            .clipShape(Capsule())
    }

    private var iconName: String {
        switch meeting.status {
        case .recording: return "mic.fill"
        case .pendingDiarization: return "person.wave.2"
        case .processingLlm: return "brain"
        case .completed: return "checkmark.circle.fill"
        }
    }

    private var statusColor: Color {
        switch meeting.status {
        case .recording: return .red
        case .pendingDiarization: return .orange
        case .processingLlm: return .blue
        case .completed: return .green
        }
    }

    private var statusText: String {
        switch meeting.status {
        case .recording: return loc("status_recording")
        case .pendingDiarization: return loc("status_pending_diarization")
        case .processingLlm: return loc("status_processing_llm")
        case .completed: return loc("status_completed")
        }
    }

    private var formattedTimeRange: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let start = formatter.string(from: meeting.createdAt)
        let end = formatter.string(from: meeting.createdAt.addingTimeInterval(Double(meeting.duration)))
        
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let dateStr = dayFormatter.string(from: meeting.createdAt)
        
        if meeting.duration > 0 {
            return "\(dateStr) \(start)-\(end)"
        } else {
            return "\(dateStr) \(start) - ..."
        }
    }

    private var formattedDuration: String {
        let mins = meeting.duration / 60
        let secs = meeting.duration % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - 删除会议确认弹窗

struct DeleteMeetingSheet: View {
    let meetings: [Meeting]
    let speechClipCounts: [String: Int]
    let onDelete: () -> Void
    let onExportFile: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loc("delete_meeting"))
                    .font(.headline)
                Spacer()
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(loc("delete_confirm_detail"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    ForEach(meetings, id: \.id) { meeting in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "waveform")
                                    .foregroundStyle(.purple)
                                Text(meeting.title)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                Spacer()
                                statusBadge(meeting)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: "doc.text")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    let fileName = URL(fileURLWithPath: meeting.audioPath).lastPathComponent
                                    Text("\(loc("audio_file_label")): \(fileName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        onExportFile(meeting.audioPath)
                                    } label: {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .help(loc("save_recording"))
                                }

                                let clipCount = speechClipCounts[meeting.id] ?? 0
                                HStack {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("\(loc("voice_clips_label")): \(clipCount)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Text("\(loc("created_label")): \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.leading, 24)
                        }
                        .padding(12)
                        .background(.quaternary.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        if meeting.id != meetings.last?.id {
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(.purple.opacity(0.2))
                                    .frame(width: 2, height: 16)
                                    .padding(.leading, 30)
                                Text(loc("extend_label"))
                                    .font(.caption2)
                                    .foregroundStyle(.purple.opacity(0.6))
                                    .padding(.leading, 8)
                            }
                        }
                    }
                }
                .padding()
            }

            Divider()

            HStack(spacing: 12) {
                Button(loc("cancel")) { dismiss() }
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button(role: .destructive) {
                    onDelete()
                    dismiss()
                } label: {
                    Label(loc("confirm_delete"), systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.red)
            }
            .padding()
        }
        .frame(minWidth: 420, minHeight: 300)
    }

    private func statusBadge(_ meeting: Meeting) -> some View {
        Text(statusText(meeting))
            .font(.caption2)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(statusColor(meeting).opacity(0.12))
            .foregroundStyle(statusColor(meeting))
            .clipShape(Capsule())
    }

    private func statusText(_ meeting: Meeting) -> String {
        switch meeting.status {
        case .recording: return loc("status_recording")
        case .pendingDiarization: return loc("status_pending")
        case .processingLlm: return loc("status_ai_processing")
        case .completed: return loc("status_done")
        }
    }

    private func statusColor(_ meeting: Meeting) -> Color {
        switch meeting.status {
        case .recording: return .red
        case .pendingDiarization: return .orange
        case .processingLlm: return .blue
        case .completed: return .green
        }
    }
}

// MARK: - 向导气泡内容

/// 单个步骤的 popover 内容：步骤指示、图标、标题、描述、操作按钮
struct WizardPopoverContent: View {
    let step: Int
    let totalSteps: Int
    let icon: String
    let title: String
    let desc: String
    let actionTitle: String
    let dismissTitle: String
    let onNext: () -> Void
    let onSkip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 步骤指示 + 跳过
            HStack {
                Text("\(step + 1) / \(totalSteps)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.quaternary)
                    .clipShape(Capsule())
                Spacer()
                Button(dismissTitle, action: onSkip)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 图标 + 标题
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(.purple)
                    .frame(width: 28)
                Text(title)
                    .font(.headline)
            }

            // 描述文字
            Text(desc)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 操作按钮
            HStack {
                Spacer()
                Button(actionTitle, action: onNext)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.purple)
            }
        }
        .padding()
        .frame(width: 260)
    }
}
