import SwiftUI
#if os(macOS)
import AppKit
#endif
import UniformTypeIdentifiers

private enum RecordExportFormat: String, CaseIterable {
    case word = "docx"
    case markdown = "md"

    var title: String {
        let name = self == .word ? loc("word_document") : "Markdown"
        return "\(name) (.\(rawValue))…"
    }

    var contentType: UTType {
        switch self {
        case .word: UTType(filenameExtension: "docx", conformingTo: .data)
            ?? UTType(importedAs: "org.openxmlformats.wordprocessingml.document", conformingTo: .data)
        case .markdown: UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
        }
    }
}

/// 录音结束后的回顾页面
struct ReviewingView: View {
    @Bindable var viewModel: RecordingViewModel
    #if os(macOS)
    var chooseDocumentExportDestination: (NSSavePanel) -> URL? = { panel in
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
    #endif
    @Environment(DatabaseManager.self) private var databaseManager
    @State private var activeSegmentId: String? = nil
    @State private var showInspector = true
    @State private var filterSpeaker: MeetingSpeakerIdentity?
    @State private var speakerSelection: MeetingSpeakerSelection?
    @State private var attendeesString: String = ""
    @State private var showDebugLog = false
    @State private var showRetryConfirm = false
    @State private var confirmedRetry: (meetingID: String, engine: TranscriptionEngineType)?
    @State private var hasRecording = false
    @State private var queuedSegments: [TranscriptSegment] = []
    @State private var queueIndex = 0
    @State private var activeSegmentDebounceTask: Task<Void, Never>?
    @State private var pendingActiveSegmentId: String?
    @State private var playingSegmentId: String?
    @State private var scrollToId: String?
    @State private var flashSegmentId: String?

    // 搜索
    @State private var showSearch = false
    @State private var searchText = ""
    @State private var searchResults: [TranscriptSegment] = []
    @State private var searchIndex = 0
    @FocusState private var isSearchFocused: Bool

    // 语言切换
    @State private var langRefresh = 0

    // 本地桥接 ViewModel 的 showSaveNewContactsAlert，确保 sheet 可靠弹出
    @State private var showSaveSheet = false

    @State private var showsSummary = false
    @State private var showsSummarySettings = false
    @State private var configureAfterSummary = false
    @State private var exportError: String?

    private var analysisStatsText: String? {
        guard !viewModel.transcriptSegments.isEmpty else { return nil }
        let finals = viewModel.transcriptSegments.filter { $0.isFinal && !$0.isPlaceholder }
        let names = viewModel.speakerDisplayNames
        let sentences = finals.count
        let speakers = Set(finals.map { names.identity(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit) }
            .filter { $0.contactID != nil || $0.label != "?" }).count
        let lines = String(format: loc(sentences == 1 ? "review_line_one" : "review_line_many"), sentences)
        let people = String(format: loc(speakers == 1 ? "review_speaker_one" : "review_speaker_many"), speakers)
        return "\(lines) · \(people)"
    }
    
    private var diarizationProgressDone: Bool {
        guard !viewModel.transcriptSegments.isEmpty else { return false }
        if viewModel.isTranscribingOffline { return false }
        let finals = viewModel.transcriptSegments.filter { $0.isFinal }
        return finals.allSatisfy { !$0.speakerLabel.isEmpty }
    }
    
    private func formatTimeMMSS(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private var transcriptionPercent: Int? {
        if viewModel.isTranscribingOffline {
            let pct = Int(viewModel.offlineProgressFraction * 100)
            return max(0, min(99, pct))
        }
        if viewModel.offlineTotalSegments > 0 { return 100 }
        return nil
    }
    
    private var transcriptionProgressText: String {
        let total = viewModel.offlineTotalSegments
        if total > 0 && !viewModel.isTranscribingOffline {
            return String(format: loc("transcribing_segments_done"), viewModel.segmentCount, total, 100)
        }
        let procStr = formatTimeMMSS(viewModel.processedDiarizationDuration)
        let totalStr = formatTimeMMSS(viewModel.totalAudioDuration)
        
        if let pct = transcriptionPercent {
            if viewModel.totalAudioDuration > 0 {
                return String(format: loc("transcribing_segments_with_time"), viewModel.segmentCount, procStr, totalStr, pct)
            } else {
                return String(format: loc("transcribing_segments"), viewModel.segmentCount, pct)
            }
        }
        return loc("transcribing_progress")
    }
    
    @ViewBuilder
    private var reviewToolbar: some View {
        VStack(spacing: 10) {
            if let text = analysisStatsText {
                HStack(spacing: 12) {
                    if hasRecording, !diarizationProgressDone, let meeting = viewModel.currentMeeting {
                        Button {
                            viewModel.continueOfflineDiarization(for: meeting.id, audioURL: meeting.localAudioURL)
                        } label: {
                            Label(loc("continue_analysis"), systemImage: "waveform.badge.magnifyingglass")
                        }
                        .disabled(viewModel.isTranscribingOffline)
                        .buttonStyle(.bordered)
                        .tint(.purple)
                    }
                    Spacer()
                    Text(text)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(diarizationProgressDone ? Color.secondary : Color.orange)
                }
            }

            reviewActions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var reviewActions: some View {
        let actions = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2)) {
            Button {
                showsSummary = true
            } label: {
                Label(loc("ai_summary_short"), systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .help(loc("ai_summary_title"))
            .accessibilityLabel(loc("ai_summary_title"))
            .accessibilityIdentifier("review-ai-summary")

            Menu {
                let includesSummary = viewModel.currentMeeting?.savedSummary != nil
                Menu {
                    ForEach(RecordExportFormat.allCases, id: \.self) { format in
                        Button(format.title) { exportReport(as: format) }
                    }
                } label: {
                    Label(loc(includesSummary ? "export_summary" : "export_document"),
                          systemImage: includesSummary ? "sparkles" : "doc.text")
                }
                .disabled(!MeetingMinutesReport.canExport(meeting: viewModel.currentMeeting,
                                                          segments: viewModel.transcriptSegments))
                Button(action: exportMeetingRecord) {
                    Label(loc("export_meeting_record") + "…", systemImage: "doc.text")
                }
                Button(action: exportAudioFile) {
                    Label(loc("export_audio") + "…", systemImage: "waveform")
                }
                .disabled(!hasRecording)
                Divider()
                Button(action: copyToClipboard) {
                    Label(loc("copy_meeting_record"), systemImage: "doc.on.doc")
                }
            } label: {
                Label(loc("export"), systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .menuStyle(.button)
            .menuIndicator(.visible)
            .accessibilityIdentifier("review-export")
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .controlSize(.regular)
        if #available(macOS 26.0, *) {
            actions.buttonSizing(.flexible)
        } else {
            actions
        }
    }

    private var displayedAttendees: String {
        let stored = MeetingAttendees.names(in: viewModel.currentMeeting?.attendees)
        let visible: [String]
        if stored.contains(where: { $0 == "?" || MeetingSpeakerNames.isGeneratedLabel($0) }) {
            let aliases = Set(viewModel.transcriptSegments.lazy.filter(\.isManualEdit).map(\.speakerLabel))
            visible = MeetingRosterSelection.visible(stored, contactNames: Set(viewModel.speakerContacts().map(\.name)), manualAliases: aliases)
        } else {
            visible = stored
        }
        return visible.isEmpty ? loc("not_specified") : visible.joined(separator: ", ")
    }

    private var filterHasMatches: Bool {
        guard let filterSpeaker else { return true }
        let names = viewModel.speakerDisplayNames
        return viewModel.transcriptSegments.contains { segment in
            segment.isFinal && !segment.isPlaceholder &&
                names.identity(label: segment.speakerLabel, contactID: segment.contactId, manual: segment.isManualEdit) == filterSpeaker
        }
    }

    var body: some View {
        let _ = langRefresh // Refresh loc() titles without resetting transcript editing state.
        NavigationStack {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !showInspector {
                        meetingHeader
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    playbackControlPanel

                    if viewModel.isTranscribingOffline && viewModel.transcriptSegments.isEmpty {
                        transcriptionLoadingView
                    } else if !viewModel.isTranscribingOffline && viewModel.transcriptSegments.isEmpty, let meeting = viewModel.currentMeeting {
                        emptyTranscriptView(meeting: meeting)
                    } else {
                        if viewModel.isTranscribingOffline {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.7)
                                Text(transcriptionProgressText)
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(.blue.opacity(0.06))
                        }
                        transcriptList
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showInspector {
                    Divider()
                    VStack(spacing: 0) {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation { showInspector = false }
                            } label: {
                                Image(systemName: "sidebar.left")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("关闭属性面板")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        MeetingInfoSidebar(viewModel: viewModel, filterSpeaker: $filterSpeaker, attendeesString: $attendeesString, showSpeakerSections: true)
                            .frame(maxHeight: .infinity)

                        Divider()

                        reviewToolbar
                    }
                    .frame(width: 260)
                    .transition(.move(edge: .trailing))
                }
            }
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor))
            #else
            .background(Color(uiColor: .systemGroupedBackground))
            #endif
            .navigationTitle(loc("review_title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        viewModel.finishReview()
                    } label: {
                        MeetingToolbarIcon(title: loc("back"), systemImage: "chevron.left")
                    }
                    .help(loc("back"))
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if SettingsManager.shared.showDebug {
                        Button {
                            showDebugLog = true
                        } label: {
                            MeetingToolbarIcon(title: loc("debug_log"), systemImage: "ladybug")
                        }
                        .help(loc("debug_log"))
                    }
                    Button {
                        withAnimation { showSearch.toggle() }
                        if showSearch {
                            isSearchFocused = true
                        } else {
                            searchText = ""
                            searchResults = []
                        }
                    } label: {
                        MeetingToolbarIcon(title: loc("search"), systemImage: "magnifyingglass")
                            .foregroundStyle(showSearch ? Color.accentColor : Color.secondary)
                    }
                    .help(loc("search"))

                    Button {} label: {
                        MeetingToolbarIcon(title: loc("wizard_help"), systemImage: "questionmark.circle")
                    }
                    .help(loc("wizard_help"))
                    .disabled(true)

                    NavigationLink(destination: SettingsView()) {
                        MeetingToolbarIcon(title: loc("settings"), systemImage: "gearshape")
                    }
                    .help(loc("settings"))

                    NavigationLink(destination: HotwordsManagementView()) {
                        MeetingToolbarIcon(title: loc("wizard_hotwords_title"), systemImage: "text.book.closed")
                    }
                    .help(loc("wizard_hotwords_title"))

                    NavigationLink(destination: PersonnelManagementView()) {
                        MeetingToolbarIcon(title: loc("contact_directory"), systemImage: "person.2")
                    }
                    .help(loc("personnel_voiceprint_help"))

                    Button {} label: {
                        MeetingToolbarIcon(title: loc("batch_manage"), systemImage: "checklist")
                    }
                    .help(loc("batch_manage"))
                    .disabled(true)

                    MeetingToolbarLanguageButton(onChange: { langRefresh += 1 })
                }
            }
            .navigationDestination(isPresented: $showsSummarySettings) {
                SettingsView(opensSummarySettings: true)
            }
            .onChange(of: showsSummarySettings) { wasPresented, isPresented in
                if wasPresented && !isPresented && viewModel.currentMeeting != nil { showsSummary = true }
            }
            .onChange(of: viewModel.currentMeeting?.attendees, initial: true) { _, value in
                attendeesString = value ?? ""
            }
            .onChange(of: viewModel.currentMeeting?.id, initial: true) { _, _ in
                hasRecording = viewModel.currentMeeting?.audioFileExists == true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                hasRecording = viewModel.currentMeeting?.audioFileExists == true
            }
            .onChange(of: filterHasMatches) { _, matches in
                if !matches { filterSpeaker = nil }
            }
            .onChange(of: viewModel.audioPlayer.currentTime) { _, time in
                // 多段时间重叠时，选当前时间离段中点最近的（避开边界歧义）
                let matching = viewModel.transcriptSegments.filter { $0.startTime <= time && $0.endTime >= time }
                let best: TranscriptSegment?
                if matching.count == 1 {
                    best = matching[0]
                } else {
                    best = matching.min(by: { a, b in
                        let midA = (a.startTime + a.endTime) / 2
                        let midB = (b.startTime + b.endTime) / 2
                        return abs(time - midA) < abs(time - midB)
                    })
                }
                guard let targetId = best?.id else { return }
                // 已激活或已在等待中，跳过
                guard targetId != activeSegmentId, targetId != pendingActiveSegmentId else { return }
                // 防抖：延迟 0.15s 再切换底色，吞掉瞬时跳变
                activeSegmentDebounceTask?.cancel()
                pendingActiveSegmentId = targetId
                activeSegmentDebounceTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled else { return }
                    activeSegmentId = targetId
                    pendingActiveSegmentId = nil
                }
            }
            .onChange(of: viewModel.audioPlayer.isPlaying) { _, playing in
                if !playing && viewModel.audioPlayer.playbackEndTime == nil && !queuedSegments.isEmpty {
                    // 当前段播完，自动播放下一个
                    playNextQueued()
                }
            }
            .onChange(of: filterSpeaker) { _, _ in
                // 切换/清除说话人过滤时，清空播放队列
                queuedSegments = []
                viewModel.audioPlayer.playbackEndTime = nil
            }
        }
        .sheet(item: $speakerSelection) { selection in
            MeetingSpeakerAssignmentSheet(viewModel: viewModel, segmentID: selection.id)
        }
        .sheet(isPresented: $showDebugLog) {
            DebugLogView()
        }
        .sheet(isPresented: $showsSummary, onDismiss: {
            if configureAfterSummary {
                configureAfterSummary = false
                showsSummarySettings = true
            }
        }) {
            MeetingSummarySheet(viewModel: viewModel) {
                configureAfterSummary = true
                showsSummary = false
            }
            .id(viewModel.currentMeeting?.id)
        }
        .alert(loc("export_failed"), isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {
            Button(loc("confirm"), role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .sheet(isPresented: $showRetryConfirm, onDismiss: {
            guard let retry = confirmedRetry else { return }
            confirmedRetry = nil
            guard viewModel.currentMeeting?.id == retry.meetingID else { return }
            retranscribe(using: retry.engine)
        }) {
            if let meeting = viewModel.currentMeeting {
                RetranscriptionSheet(audioURL: meeting.localAudioURL,
                                     segmentCount: viewModel.transcriptSegments.filter { !$0.isPlaceholder }.count,
                                     quota: viewModel.cloudQuota) { engine in
                    confirmedRetry = (meeting.id, engine)
                    showRetryConfirm = false
                }
                .id(meeting.id)
            }
        }
        .onChange(of: viewModel.showSaveNewContactsAlert) { _, newValue in
            AppLog.info("[Exit] showSaveNewContactsAlert changed to \(newValue), syncing showSaveSheet")
            showSaveSheet = newValue
        }
        .onChange(of: showSaveSheet) { _, newValue in
            if !newValue && viewModel.showSaveNewContactsAlert {
                AppLog.info("[Exit] Sheet dismissed externally, syncing back to ViewModel")
                viewModel.showSaveNewContactsAlert = false
            }
        }
        .sheet(isPresented: $showSaveSheet) {
            SaveNewContactsSheet(viewModel: viewModel)
        }
        .alert(
            "分析完成",
            isPresented: Binding(
                get: { viewModel.analysisCompletionMessage != nil },
                set: { if !$0 { viewModel.analysisCompletionMessage = nil } }
            )
        ) {
            Button(loc("confirm"), role: .cancel) { viewModel.analysisCompletionMessage = nil }
        } message: {
            Text(viewModel.analysisCompletionMessage ?? "")
        }
    }



    // MARK: - 空白文本加载视图
    private var transcriptionLoadingView: some View {
        VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text(loc("transcribing_hint"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func retranscribe(using engine: TranscriptionEngineType) {
        guard let meeting = viewModel.currentMeeting, !viewModel.isTranscribingOffline else { return }
        hasRecording = meeting.audioFileExists
        guard hasRecording else { return }
        viewModel.retryOfflineTranscription(for: meeting.id, audioURL: meeting.localAudioURL, engine: engine)
    }

    private func emptyTranscriptView(meeting: Meeting) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "text.bubble")
                .font(.largeTitle)
                .foregroundStyle(.quaternary)
            Text(loc("no_transcript"))
                .font(.headline)
                .foregroundStyle(.secondary)
            if hasRecording {
                Text(loc("transcript_missing_hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button(loc("load_from_db")) {
                viewModel.loadSegmentsFromDatabase(meetingId: meeting.id)
            }
            .buttonStyle(.bordered)
            .tint(.purple)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            viewModel.loadSegmentsFromDatabase(meetingId: meeting.id)
        }
    }

    private var transcriptList: some View {
        ZStack(alignment: .topTrailing) {
            UnifiedTranscriptEditor(
                segments: $viewModel.transcriptSegments,
                filterSpeaker: $filterSpeaker,
                activeSegmentId: $activeSegmentId,
                scrollToId: $scrollToId,
                speakerNames: viewModel.speakerDisplayNames,
                searchQuery: searchText,
                flashSegmentId: flashSegmentId,
                onFlashDone: { flashSegmentId = nil },
                onPlaySegment: hasRecording ? playSegment : nil,
                onAssignSpeaker: { speakerSelection = MeetingSpeakerSelection(id: $0) },
                onTextChanged: { segId, newText in
                    try? databaseManager.updateSpeechClipText(clipId: segId, text: newText)
                },
                onReplaceSegments: { oldIDs, replacements in
                    guard let meetingId = viewModel.currentMeeting?.id else { return false }
                    let clips = replacements.map { segment in
                        SpeechClip(
                            id: segment.id, meetingId: meetingId, speakerLabel: segment.speakerLabel,
                            contactId: segment.contactId, startTime: segment.startTime, endTime: segment.endTime,
                            originalText: segment.text, cleanedText: nil, audioClipPath: nil, isKeyClip: false,
                            isManualEdit: segment.isManualEdit
                        )
                    }
                    do {
                        try databaseManager.replaceSpeechClips(ids: oldIDs, with: clips)
                        return true
                    } catch {
                        viewModel.errorAlert = error.localizedDescription
                        return false
                    }
                }
            )

            // 浮动搜索栏
            if showSearch {
                searchBar
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding()
        .overlay {
            Button("") {
                if let seg = viewModel.transcriptSegments.first(where: { $0.id == activeSegmentId }) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(seg.text, forType: .string)
                }
            }
            .keyboardShortcut("c", modifiers: [.command])
            .opacity(0.001)
            .frame(width: 1, height: 1)
        }
    }

    // MARK: - 搜索

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索文本…", text: $searchText)
                .textFieldStyle(.plain)
                .frame(width: 160)
                .focused($isSearchFocused)
                .onChange(of: searchText) { _, q in
                    performSearch(q)
                }
                .onSubmit { navigateSearch(1) }

            if !searchResults.isEmpty {
                Text("\(searchIndex + 1)/\(searchResults.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button {
                    navigateSearch(-1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plain)
                .disabled(searchResults.count <= 1)

                Button {
                    navigateSearch(1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plain)
                .disabled(searchResults.count <= 1)
            }

            Button {
                showSearch = false
                searchText = ""
                searchResults = []
                isSearchFocused = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
        .shadow(color: .black.opacity(0.1), radius: 4, y: 2)
    }

    private func performSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else {
            searchResults = []
            searchIndex = 0
            return
        }
        searchResults = viewModel.transcriptSegments
            .filter { $0.isFinal && $0.text.lowercased().contains(q) }
        searchIndex = 0
        if let first = searchResults.first {
            scrollToId = first.id
        }
    }

    private func navigateSearch(_ delta: Int) {
        guard !searchResults.isEmpty else { return }
        searchIndex = (searchIndex + delta + searchResults.count) % searchResults.count
        let seg = searchResults[searchIndex]
        scrollToId = seg.id
        flashSegmentId = seg.id
    }

    // MARK: - 会议信息卡片

    private var meetingHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let meeting = viewModel.currentMeeting {
                HStack {
                    Text(meeting.title)
                        .font(.title3)
                        .fontWeight(.bold)
                    Spacer()
                    Button {
                        withAnimation { showInspector = true }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(loc("meeting_inspector"))
                }
                HStack(spacing: 16) {
                    Label(formatCreatedAt(meeting.createdAt), systemImage: "calendar")
                    if let location = meeting.location {
                        Label(location, systemImage: "mappin")
                    }
                    Label(String(format: loc("segments_count"), viewModel.transcriptSegments.filter { $0.isFinal }.count), systemImage: "text.bubble")

                    Spacer()

                    reviewActions.frame(maxWidth: 236)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.ultraThinMaterial)
    }

    // MARK: - 音频播放

    private var playbackControlPanel: some View {
        HStack(spacing: 12) {
            if hasRecording {
                playbackControls
            } else {
                Label(loc("review_audio_missing"), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Button {
                showRetryConfirm = true
            } label: {
                Label(loc("rerun_transcription"), systemImage: "arrow.clockwise")
                    .fixedSize()
            }
            .buttonStyle(.bordered)
            .disabled(!hasRecording || viewModel.isTranscribingOffline)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.gray.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.top, 6)
    }

    @ViewBuilder
    private var playbackControls: some View {
        Button {
            if viewModel.audioPlayer.isPlaying {
                viewModel.audioPlayer.pause()
            } else {
                if let meeting = viewModel.currentMeeting {
                    let url = meeting.localAudioURL
                    if viewModel.audioPlayer.currentTime >= viewModel.audioPlayer.duration - 0.1 || !viewModel.audioPlayer.hasPlayer {
                        viewModel.audioPlayer.startPlaying(url: url)
                    } else {
                        viewModel.audioPlayer.resume()
                    }
                }
            }
        } label: {
            Image(systemName: viewModel.audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .foregroundStyle(.purple)
        }
        .buttonStyle(.plain)

        Text(formatTime(viewModel.audioPlayer.currentTime))
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .leading)

        Slider(value: Binding(
            get: { viewModel.audioPlayer.currentTime },
            set: { viewModel.audioPlayer.seek(to: $0) }
        ), in: 0...max(viewModel.audioPlayer.duration, 1.0))
        .tint(.purple)

        Text(formatTime(viewModel.audioPlayer.duration))
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)

        HStack(spacing: 4) {
            Image(systemName: viewModel.audioPlayer.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .font(.caption)
            Slider(value: Binding(
                get: { viewModel.audioPlayer.volume },
                set: { viewModel.audioPlayer.volume = $0 }
            ), in: 0...1.0)
            .frame(width: 80)
            .tint(.secondary)
        }
    }

    // MARK: - 辅助

    private func exportAudioFile() {
        guard let meeting = viewModel.currentMeeting else { return }
        let sourceURL = meeting.localAudioURL
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return }
        
        #if os(macOS)
        let savePanel = NSSavePanel()
        savePanel.title = loc("export_audio")
        let ext = sourceURL.pathExtension
        savePanel.nameFieldStringValue = "\(meeting.title).\(ext)"
        if !ext.isEmpty {
            savePanel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .audio]
        }
        savePanel.canCreateDirectories = true
        if savePanel.runModal() == .OK, let destURL = savePanel.url {
            do {
                try RecordingAudioReader.exportOriginal(from: sourceURL, to: destURL)
            } catch {
                exportError = error.localizedDescription
            }
        }
        #endif
    }

    private func copyToClipboard() {
        guard let meeting = viewModel.currentMeeting else { return }
        let text = MeetingRecordText.clipboard.render(meeting: meeting, attendees: displayedAttendees,
                                                     segments: viewModel.transcriptSegments, speakers: viewModel.speakerDisplayNames)
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let mins = Int(time) / 60
        let secs = Int(time) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func formatCreatedAt(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private func exportMeetingRecord() {
        guard let meeting = viewModel.currentMeeting else { return }
        let text = MeetingRecordText.file.render(meeting: meeting, attendees: displayedAttendees,
                                                segments: viewModel.transcriptSegments, speakers: viewModel.speakerDisplayNames)
        saveDocument(title: loc("export_meeting_record"), name: meeting.title, fileExtension: "txt", type: .plainText) {
            Data(text.utf8)
        }
    }

    private func exportReport(as format: RecordExportFormat) {
        guard let meeting = viewModel.currentMeeting else { return }
        let report = MeetingMinutesReport(meeting: meeting, segments: viewModel.transcriptSegments, speakers: viewModel.speakerDisplayNames)
        let title = loc(report.summary == nil ? "export_meeting_record" : "export_summary")
        let suffix = loc(report.summary == nil ? "record_file_label" : "ai_summary_short")
        saveDocument(title: title, name: "\(meeting.title) - \(suffix)",
                     fileExtension: format.rawValue, type: format.contentType) {
            switch format {
            case .word: try MeetingMinutesWordDocument.data(for: report)
            case .markdown: Data(report.document(markdown: true).utf8)
            }
        }
    }

    private func saveDocument(title: String, name: String, fileExtension: String, type: UTType, contents: () throws -> Data) {
        #if os(macOS)
        let separators = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let stem = name.components(separatedBy: separators).joined(separator: "-")
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = "\(stem).\(fileExtension)"
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        guard let url = chooseDocumentExportDestination(panel) else { return }
        do {
            try contents().write(to: url, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
        #endif
    }

    private func playSegment(_ segment: TranscriptSegment) {
        // 同一段再次点击 → 暂停
        if playingSegmentId == segment.id && viewModel.audioPlayer.isPlaying {
            viewModel.audioPlayer.pause()
            return
        }
        playingSegmentId = segment.id
        
        if let meeting = viewModel.currentMeeting {
            let url = meeting.localAudioURL
            if !viewModel.audioPlayer.hasPlayer {
                viewModel.audioPlayer.startPlaying(url: url)
            }
        }
        
        // 如果当前按说话人过滤，构建该说话人的连续播放队列
        if let speaker = filterSpeaker {
            let names = viewModel.speakerDisplayNames
            let sameSpeaker = viewModel.transcriptSegments
                .filter { $0.isFinal && !$0.isPlaceholder && names.identity(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit) == speaker }
                .sorted { $0.startTime < $1.startTime }
            if let idx = sameSpeaker.firstIndex(where: { $0.id == segment.id }) {
                queuedSegments = Array(sameSpeaker.dropFirst(idx + 1))
                queueIndex = 0
            } else {
                queuedSegments = []
            }
        } else {
            queuedSegments = []
        }
        
        viewModel.audioPlayer.playbackEndTime = segment.endTime
        viewModel.audioPlayer.seek(to: segment.startTime)
        if !viewModel.audioPlayer.isPlaying {
            viewModel.audioPlayer.resume()
        }
    }
    
    private func playNextQueued() {
        guard let speaker = filterSpeaker else { return }
        let names = viewModel.speakerDisplayNames
        let matching = viewModel.transcriptSegments.filter {
            $0.isFinal && !$0.isPlaceholder &&
                names.identity(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit) == speaker
        }
        let byID = Dictionary(matching.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let index = queuedSegments.indices.dropFirst(queueIndex).first(where: { byID[queuedSegments[$0].id] != nil }),
              let segment = byID[queuedSegments[index].id] else {
            queuedSegments = []
            playingSegmentId = nil
            return
        }
        queueIndex = index + 1
        playingSegmentId = segment.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak viewModel] in
            guard let viewModel, filterSpeaker == speaker, playingSegmentId == segment.id else { return }
            viewModel.audioPlayer.playbackEndTime = segment.endTime
            viewModel.audioPlayer.seek(to: segment.startTime)
            if !viewModel.audioPlayer.isPlaying { viewModel.audioPlayer.resume() }
        }
    }

}

// MARK: - 退出会议保存新联系人弹窗

struct SaveNewContactsSheet: View {
    @Bindable var viewModel: RecordingViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var names: [String: String] = [:]
    @State private var saveError: String?

    init(viewModel: RecordingViewModel) {
        self.viewModel = viewModel
        _selected = State(initialValue: viewModel.selectedPendingContactIds)
    }


    private struct Candidate: Identifiable {
        let id: String
        let displayName: String
        let suggestedName: String
    }

    private var candidates: [Candidate] {
        let displayNames = viewModel.speakerDisplayNames
        let rawLabels = Dictionary(viewModel.pendingNewContacts.map { ($0.value.id, $0.key) },
                                   uniquingKeysWith: { first, _ in first })
        return viewModel.pendingNewContactsToPrompt.map { contact in
            let rawLabel = rawLabels[contact.id] ?? contact.name
            let display = displayNames.name(label: rawLabel, contactID: contact.id)
            let needsName = contact.name == rawLabel && MeetingSpeakerNames.isGeneratedLabel(rawLabel)
            return Candidate(id: contact.id, displayName: display, suggestedName: needsName ? "" : contact.name)
        }.sorted { lhs, rhs in
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    var body: some View {
        let rows = candidates
        let selectedNames = Dictionary(uniqueKeysWithValues: rows.filter { selected.contains($0.id) }.map { row in
            (row.id, (names[row.id] ?? row.suggestedName).trimmingCharacters(in: .whitespacesAndNewlines))
        })
        let invalidNames = selectedNames.values.contains { $0.isEmpty || $0 == "?" }
        VStack(alignment: .leading, spacing: 12) {
            Text(loc("save_new_speakers_title")).font(.title3.weight(.semibold))
            Text(speakerText("勾选要添加到通讯录的发言人，并填写联系人姓名。",
                             "Select the speakers to add to Contacts and enter their names."))
                .foregroundStyle(.secondary)
            HStack {
                Toggle(loc("select_all"), isOn: Binding(
                    get: { !selected.isEmpty && selected.count == rows.count },
                    set: { selected = $0 ? Set(rows.map(\.id)) : []; saveError = nil }
                )).toggleStyle(.checkbox)
                Spacer()
                Text(String(format: loc("selected_count_fmt"), selected.count))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { contact in
                        let originalLabel = contact.displayName
                        HStack(spacing: 12) {
                            Toggle(isOn: Binding(
                                get: { selected.contains(contact.id) },
                                set: { include in
                                    if include { selected.insert(contact.id) } else { selected.remove(contact.id) }
                                    saveError = nil
                                }
                            )) {
                                Text(originalLabel)
                                    .lineLimit(2)
                            }
                            .toggleStyle(.checkbox)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            TextField(speakerText("联系人姓名", "Contact name"), text: Binding(
                                get: { names[contact.id] ?? contact.suggestedName },
                                set: { names[contact.id] = $0; saveError = nil }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(speakerText("\(originalLabel) 的姓名", "Name for \(originalLabel)"))
                            .disabled(!selected.contains(contact.id))
                        }
                    }
                }
                .padding(.vertical, 3)
                .padding(.trailing, 4)
            }
            .frame(height: min(280, CGFloat(max(rows.count, 1)) * 42))

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).textSelection(.enabled)
            } else if invalidNames {
                Text(speakerText("请为每位勾选的发言人填写姓名。「?」用于未指派的发言。",
                                 "Each selected speaker needs a name. “?” is reserved for an unassigned speaker."))
                    .font(.callout).foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Button(speakerText("不保存并退出", "Exit Without Saving")) {
                    viewModel.discardNewContacts()
                }
                Spacer()
                Button(loc("cancel")) {
                    viewModel.showSaveNewContactsAlert = false
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(loc("save_new_speakers_save_selected")) {
                    let resolvedNames = selectedNames
                    guard !resolvedNames.isEmpty, !invalidNames else { return }
                    let previousSelection = viewModel.selectedPendingContactIds
                    viewModel.selectedPendingContactIds = Set(resolvedNames.keys)
                    do {
                        try viewModel.confirmSaveNewContacts(namesByContactID: resolvedNames)
                    } catch {
                        viewModel.selectedPendingContactIds = previousSelection
                        saveError = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedNames.isEmpty || invalidNames)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
