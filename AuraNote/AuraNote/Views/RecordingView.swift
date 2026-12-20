import SwiftUI

/// 录音进行中的主界面
struct RecordingView: View {
    @Bindable var viewModel: RecordingViewModel
    @State private var showInspector = true
    @State private var filterSpeaker: MeetingSpeakerIdentity?
    @State private var speakerSelection: MeetingSpeakerSelection?
    @State private var attendeesString: String = ""
    @State private var langRefresh = 0

    var body: some View {
        let _ = langRefresh // Refresh loc() titles while preserving the active recording view.
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                recordingHeader
                transcriptList
                controlBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor))
            #else
            .background(Color(uiColor: .systemGroupedBackground))
            #endif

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
                        .onAppear {
                            attendeesString = viewModel.currentMeeting?.attendees ?? ""
                        }
                        .onChange(of: viewModel.currentMeeting?.attendees) { _, newValue in
                            attendeesString = newValue ?? ""
                        }
                }
                .frame(width: 260)
            }
        }
        .sheet(item: $speakerSelection) { selection in
            MeetingSpeakerAssignmentSheet(viewModel: viewModel, segmentID: selection.id)
        }
        .onChange(of: filterHasMatches) { _, matches in
            if !matches { filterSpeaker = nil }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {} label: {
                    MeetingToolbarIcon(title: loc("wizard_help"), systemImage: "questionmark.circle")
                }
                .help(loc("wizard_help"))
                .disabled(true)

                if SettingsManager.shared.showDebug {
                    NavigationLink(destination: DebugLogView()) {
                        MeetingToolbarIcon(title: loc("debug_log"), systemImage: "ladybug")
                    }
                    .help(loc("debug_log"))
                }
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
    }

    // MARK: - 录音状态栏

    private var recordingHeader: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(.red)
                    .frame(width: 12, height: 12)
                    .overlay(
                        Circle()
                            .stroke(.red.opacity(0.4), lineWidth: 3)
                            .scaleEffect(1.5)
                            .opacity(viewModel.currentAmplitude > 0.01 ? 1 : 0.3)
                            .animation(.easeInOut(duration: 0.3), value: viewModel.currentAmplitude)
                    )
                Text(loc("recording"))
                    .font(.headline)
                    .foregroundStyle(.red)

                // 引擎状态指示徽章
                engineStatusBadge

                Spacer()
                Text(viewModel.formattedDuration)
                    .font(.system(.title2, design: .monospaced))
                    .fontWeight(.medium)
            }
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 2)
                    .fill(LinearGradient(colors: [.green, .yellow, .red], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geometry.size.width * CGFloat(min(viewModel.currentAmplitude * 5, 1.0)), height: 4)
                    .animation(.easeOut(duration: 0.1), value: viewModel.currentAmplitude)
            }
            .frame(height: 4)
            if let meeting = viewModel.currentMeeting {
                HStack {
                    Text(meeting.title).font(.subheadline).foregroundStyle(.secondary)
                    if let location = meeting.location {
                        Spacer()
                        Label(location, systemImage: "mappin").font(.caption).foregroundStyle(.tertiary)
                    }
                    if !showInspector {
                        Spacer()
                        Button {
                            withAnimation { showInspector = true }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(loc("meeting_info"))
                    }
                }
            }
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    private var engineStatusBadge: some View {
        let engine = viewModel.audioRecorder.transcriptionEngine
        let modelName = engine == .cloudModel
            ? TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel()?.model.name
            : nil
        let tint: Color = engine == .localFunASR ? .teal : .purple

        return HStack(spacing: 5) {
            Image(systemName: engine.systemIcon)
                .font(.system(size: 10))
            Text(modelName ?? engine.displayName)
                .font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.15))
        .foregroundStyle(tint)
        .clipShape(Capsule())
    }

    // MARK: - 转写列表

    private func visibleChunks(using names: MeetingSpeakerNames) -> [AudioChunk] {
        viewModel.audioChunks.filter { chunk in
            if let filterSpeaker, names.identity(label: chunk.speakerLabel, contactID: chunk.contactId, manual: chunk.isManualEdit) != filterSpeaker {
                return false
            }
            return chunk.isTranscribing || !(chunk.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var filterHasMatches: Bool { filterSpeaker == nil || !visibleChunks(using: viewModel.speakerDisplayNames).isEmpty }

    private var transcriptList: some View {
        let names = viewModel.speakerDisplayNames
        let chunks = visibleChunks(using: names)
        return ScrollViewReader { proxy in
            if filterSpeaker != nil, let first = chunks.first {
                let label = names.name(label: first.speakerLabel, contactID: first.contactId, manual: first.isManualEdit)
                HStack {
                    Label(String(format: loc("filter_prefix"), label == "?" ? loc("unassigned_speaker") : label), systemImage: "line.3.horizontal.decrease.circle")
                    Spacer()
                    Button(speakerText("清除筛选", "Clear filter")) { self.filterSpeaker = nil }
                }
                .font(.callout).padding(.horizontal).padding(.vertical, 4)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(chunks) { chunk in
                        AudioChunkRow(
                            chunk: chunk,
                            speakerName: names.name(label: chunk.speakerLabel, contactID: chunk.contactId, manual: chunk.isManualEdit),
                            onTextChange: { newText in
                                viewModel.updateChunkText(chunkId: chunk.id, newText: newText)
                            },
                            onAssignSpeaker: { speakerSelection = MeetingSpeakerSelection(id: chunk.id) }
                        )
                            .id(chunk.id)
                    }
                    
                    // 底部：始终显示聆听中指示器（整个录音期间）
                    if viewModel.meetingStatus == .recording {
                        ListeningIndicator()
                            .id("listening")
                    }
                    
                    // 完全空状态（还没切割出任何片段）
                    if viewModel.audioChunks.isEmpty {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text(loc("listening")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    }
                }
                .padding()
            }
            .frame(maxHeight: .infinity)
            .onChange(of: viewModel.audioChunks.count) { _, _ in
                withAnimation { proxy.scrollTo("listening", anchor: .bottom) }
            }
        }
    }

    // MARK: - 底部控制栏

    private var controlBar: some View {
        HStack {
            Spacer()
            Button {
                viewModel.stopRecording()
            } label: {
                HStack(spacing: 8) {
                    if viewModel.isFinishingRecording {
                        ProgressView().controlSize(.small)
                        Text(loc("transcribing_progress"))
                    } else {
                        Image(systemName: "stop.fill")
                        Text(loc("stop_recording"))
                    }
                }
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 32)
                .padding(.vertical, 14)
                .background(.red, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isFinishingRecording)
            Spacer()
        }
        .padding(.bottom, 12)
    }
}

// MARK: - 转写气泡

struct TranscriptBubble: View {
    let segment: TranscriptSegment
    let speakerName: String
    var isActive: Bool = false
    var attendees: [String] = []
    var contacts: [String] = []
    var onTextChange: ((String) -> Void)? = nil
    var onSpeakerChange: ((String) -> Void)? = nil
    var onPlay: (() -> Void)? = nil
    var onSplit: ((String, String, String?) -> Void)? = nil
    var onMerge: (() -> Void)? = nil

    @State private var editedText: String
    @State private var showRenamePopover = false
    @State private var newSpeakerTempName = ""

    private var otherContacts: [String] {
        contacts.filter { !attendees.contains($0) }
    }

    init(segment: TranscriptSegment, speakerName: String, isActive: Bool = false, attendees: [String] = [], contacts: [String] = [], onTextChange: ((String) -> Void)? = nil, onSpeakerChange: ((String) -> Void)? = nil, onPlay: (() -> Void)? = nil, onSplit: ((String, String, String?) -> Void)? = nil, onMerge: (() -> Void)? = nil) {
        self.segment = segment
        self.speakerName = speakerName
        self.isActive = isActive
        self.attendees = attendees
        self.contacts = contacts
        self.onTextChange = onTextChange
        self.onSpeakerChange = onSpeakerChange
        self.onPlay = onPlay
        self.onSplit = onSplit
        self.onMerge = onMerge
        self._editedText = State(initialValue: segment.text)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            speakerBadge

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(segment.formattedTime)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    if let onPlay = onPlay {
                        Button(action: onPlay) {
                            Image(systemName: "play.circle.fill").font(.caption).foregroundStyle(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                    if let onMerge = onMerge {
                        Button(action: onMerge) {
                            Image(systemName: "arrow.up.and.person.rectangle.turn.left")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .help(loc("merge_prev"))
                    }
                    if !segment.isFinal {
                        ProgressView().scaleEffect(0.5)
                    }
                }

                if onTextChange != nil {
                    TextField("", text: $editedText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .lineSpacing(6)
                        .frame(minHeight: 24)
                        .onChange(of: editedText) { _, newValue in
                            if newValue.contains("\n") {
                                let parts = newValue.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                                if parts.count >= 2 {
                                    let t1 = parts[0], t2 = parts[1]
                                    editedText = parts[0]
                                    onSplit?(t1, t2, nil)
                                } else {
                                    editedText = newValue.replacingOccurrences(of: "\n", with: "")
                                }
                            } else {
                                onTextChange?(newValue)
                            }
                        }
                } else {
                    Text("\(speakerName): \(segment.text)")
                        .font(.body)
                        .lineSpacing(6)
                        .foregroundStyle(segment.isFinal ? .primary : .secondary)
                        .opacity(segment.isFinal ? 1 : 0.7)
                        .frame(minHeight: 20, alignment: .topLeading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isActive ? Color.purple.opacity(0.12) : Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isActive ? Color.purple.opacity(0.4) : Color.clear, lineWidth: 1.5)
        )
        .onChange(of: segment.text) { _, newText in
            editedText = newText
        }
    }

    // MARK: - 说话人标签

    private var speakerBadge: some View {
        Group {
            if onSpeakerChange != nil {
                Menu {
                    if !attendees.isEmpty {
                        Section(loc("attendees_section")) {
                            ForEach(attendees, id: \.self) { p in Button(p) { onSpeakerChange?(p) } }
                        }
                    }
                    if !otherContacts.isEmpty {
                        Section(loc("global_staff")) {
                            ForEach(otherContacts, id: \.self) { n in Button(n) { onSpeakerChange?(n) } }
                        }
                    }
                    Section { Button(loc("new_speaker_ellipsis")) { newSpeakerTempName = ""; showRenamePopover = true } }
                } label: {
                    Text(speakerName)
                        .font(.caption).fontWeight(.bold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(speakerColor, in: Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain)
                .popover(isPresented: $showRenamePopover) {
                    VStack(spacing: 8) {
                        Text(loc("new_voiceprint")).font(.caption).foregroundStyle(.secondary)
                        TextField(loc("name"), text: $newSpeakerTempName).textFieldStyle(.roundedBorder)
                            .onSubmit { confirmNewSpeaker() }
                        HStack {
                            Spacer()
                            Button(loc("cancel")) { showRenamePopover = false }
                            Button(loc("confirm")) { confirmNewSpeaker() }.buttonStyle(.borderedProminent)
                        }
                    }
                    .padding().frame(width: 200)
                }
            } else {
                Text(speakerName)
                    .font(.caption).fontWeight(.bold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(speakerColor, in: Capsule())
            }
        }
        .frame(width: 64, alignment: .leading)
        .padding(.top, 2)
    }

    private var speakerColor: Color {
        let c: [Color] = [.purple, .blue, .orange, .green, .pink, .teal, .indigo, .mint]
        return c[abs(segment.speakerLabel.hashValue) % c.count]
    }

    private func confirmNewSpeaker() {
        let name = newSpeakerTempName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { onSpeakerChange?(name); showRenamePopover = false }
    }
}

// MARK: - 聆听中指示器

/// 实时录音时底部显示的聆听状态气泡，带脉冲动画
struct ListeningIndicator: View {
    @State private var isPulsing = false

    var body: some View {
        HStack(spacing: 10) {
            // 麦克风图标
            Circle()
                .fill(.red.opacity(0.3))
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "mic.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                )
                .frame(width: 64, alignment: .leading)

            // 脉冲红点 + 文本 + 计时
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .scaleEffect(isPulsing ? 1.8 : 0.8)
                    .opacity(isPulsing ? 0.4 : 1.0)
                    .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: isPulsing)
                Text("聆听中...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.red.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.red.opacity(0.15), lineWidth: 1)
        )
        .onAppear {
            isPulsing = true
        }
    }

}

// MARK: - 音频片段行

/// 实时录音时列表中每个音频片段的展示行
struct AudioChunkRow: View {
    let chunk: AudioChunk
    let speakerName: String
    var onTextChange: ((String) -> Void)? = nil
    var onAssignSpeaker: () -> Void

    @State private var isHovered = false
    @State private var isEditing = false
    @State private var editText: String = ""
    @FocusState private var isTextFieldFocused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            // 时间标签
            VStack(spacing: 2) {
                Text(chunk.formattedTime)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("→")
                    .font(.caption2)
                    .foregroundStyle(.quaternary)
                Text(chunk.formattedEndTime)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 48, alignment: .leading)
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                // 说话人标签（可点击切换）
                MeetingSpeakerButton(label: speakerName, tint: .accentColor, action: onAssignSpeaker)
                if chunk.isTranscribing {
                    // 转写中
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.6)
                        Text("识别中...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if isEditing {
                    TextField("", text: $editText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .lineSpacing(6)
                        .focused($isTextFieldFocused)
                        .onSubmit { commitEdit() }
                } else if let text = chunk.text, !text.isEmpty {
                    // 转写完成，有实质文本
                    Text(text)
                        .font(.body)
                        .lineSpacing(6)
                        .foregroundStyle(.primary)
                } else if chunk.text != nil {
                    // 已处理但无语音内容（纯静默片段）——显示空白
                    Text("无语音内容")
                        .font(.caption)
                        .foregroundStyle(.quaternary)
                } else {
                    // 等待转写（已切割但尚未投递识别）
                    Text("等待识别...")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            // 编辑按钮（hover 时显示）
            if isHovered, !chunk.isTranscribing, chunk.text != nil, !(chunk.text?.isEmpty ?? true) {
                VStack(spacing: 4) {
                    if !isEditing {
                        Button {
                            editText = chunk.text ?? ""
                            isEditing = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                isTextFieldFocused = true
                            }
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundStyle(.blue.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .help("编辑文本")
                    } else {
                        Button(action: { commitEdit() }) {
                            Image(systemName: "checkmark")
                                .font(.caption)
                                .foregroundStyle(.green.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                        .help("完成编辑")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isHovered ? Color.blue.opacity(0.06) : (chunk.text != nil ? Color.primary.opacity(0.05) : Color.secondary.opacity(0.03)))
        )
        .overlay(alignment: .leading) {
            if isHovered {
                Rectangle().fill(Color.blue.opacity(0.3)).frame(width: 3)
            }
        }
        .onHover { h in withAnimation(.easeInOut(duration: 0.1)) { isHovered = h } }
        .animation(.easeInOut(duration: 0.3), value: chunk.isTranscribing)
        .animation(.easeInOut(duration: 0.3), value: chunk.text)
    }

    private func commitEdit() {
        let trimmed = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != chunk.text {
            onTextChange?(trimmed)
        }
        isEditing = false
        isTextFieldFocused = false
    }
}
