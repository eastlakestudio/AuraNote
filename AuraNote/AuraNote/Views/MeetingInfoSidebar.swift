import SwiftUI

/// 共享的会议信息编辑侧边栏（RecordingView / ReviewingView 共用）
struct MeetingInfoSidebar: View {
    @Bindable var viewModel: RecordingViewModel
    @Environment(DatabaseManager.self) private var databaseManager

    @State private var editedTitle = ""
    @State private var editedLocation = ""
    @State private var editedCreatedAt = Date()
    @State private var editedEndedAt = Date()
    private enum TextFieldFocus { case title, location }
    @FocusState private var textFocus: TextFieldFocus?
    @State private var displayedMeetingID: String?
    @Binding var filterSpeaker: MeetingSpeakerIdentity?
    @Binding var attendeesString: String
    @State private var assignment: SpeakerStat?
    @State private var contactError: String?
    @State private var settings = SettingsManager.shared
    @State private var attendeeSearchText = ""
    @State private var directoryContacts: [Contact] = []
    @State private var showNewContactSheet = false
    @State private var showMultiSelectPopover = false
    @State private var editedHotwordCategories: Set<String> = []
    @State private var showPresetPicker = false   // 热词词库选择弹窗

    private var selectedVocabularySummary: String? {
        let groups = HotwordPresetsManager.shared.categories.filter { editedHotwordCategories.contains($0.id) }
        let includesCustom = editedHotwordCategories.contains("__custom__")
        let count = groups.count + (includesCustom ? 1 : 0)
        guard count > 0 else { return nil }
        let customWords = includesCustom ? settings.hotwords.split(whereSeparator: \.isWhitespace).count : 0
        let words = groups.reduce(customWords) { $0 + $1.words.count }
        let groupText = String(format: loc(count == 1 ? "vocabulary_group_one" : "vocabulary_group_many"), count)
        let wordText = String(format: loc(words == 1 ? "vocabulary_term_one" : "vocabulary_term_many"), words)
        return "\(groupText) · \(wordText)"
    }

    var showSpeakerSections: Bool = true

    private var storedAttendees: [String] { MeetingAttendees.names(in: attendeesString) }

    private var visibleAttendees: [String] {
        let names = storedAttendees
        guard names.contains(where: { $0 == "?" || MeetingSpeakerNames.isGeneratedLabel($0) }) else { return names }
        var manualAliases = Set(viewModel.transcriptSegments.lazy.filter(\.isManualEdit).map(\.speakerLabel))
        if viewModel.meetingStatus == .recording {
            manualAliases.formUnion(viewModel.audioChunks.lazy.filter(\.isManualEdit).compactMap(\.speakerLabel))
        }
        return MeetingRosterSelection.visible(names, contactNames: Set(directoryContacts.map(\.name)), manualAliases: manualAliases)
    }

    private struct SpeakerStat: Identifiable {
        let id: MeetingSpeakerIdentity
        let segmentID: String
        let displayName: String
        let isDetected: Bool
        let firstTime: Double
        var count = 0
        var duration = 0.0
    }

    private var speakerStats: [SpeakerStat] {
        let names = viewModel.speakerDisplayNames
        var stats: [MeetingSpeakerIdentity: SpeakerStat] = [:]
        func count(_ row: String, _ name: String?, _ contact: String?, _ manual: Bool, _ start: Double, _ end: Double) {
            let key = names.identity(label: name, contactID: contact, manual: manual)
            var stat = stats[key] ?? SpeakerStat(id: key, segmentID: row,
                displayName: names.name(label: name, contactID: contact, manual: manual),
                isDetected: names.isDetected(label: name, contactID: contact, manual: manual), firstTime: start)
            stat.count += 1
            stat.duration += max(0, end - start)
            stats[key] = stat
        }
        if viewModel.meetingStatus == .recording {
            for chunk in viewModel.audioChunks {
                count(chunk.id, chunk.speakerLabel, chunk.contactId, chunk.isManualEdit, chunk.startTime, chunk.endTime)
            }
        } else {
            for segment in viewModel.transcriptSegments where segment.isFinal && !segment.isPlaceholder {
                count(segment.id, segment.speakerLabel, segment.contactId, segment.isManualEdit, segment.startTime, segment.endTime)
            }
        }
        return stats.values.sorted {
            ($0.firstTime, $0.segmentID) < ($1.firstTime, $1.segmentID)
        }
    }

    var body: some View {
        let _ = settings.langSetting // Refresh the sidebar's localized labels when the toolbar language changes.
        VStack(alignment: .leading, spacing: 16) {
            Text(loc("meeting_properties")).font(.headline).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titleField
                    startTimeField
                    endTimeField
                    locationField
                    pickupSensitivityField
                    hotwordsField
                    attendeeField
                    if showSpeakerSections {
                        speakerStatsSection
                    }
                }.padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
        .onAppear {
            directoryContacts = databaseManager.fetchAllContacts()
            loadMetadata()
        }
        .onReceive(NotificationCenter.default.publisher(for: .contactDirectoryDidChange)) { notification in
            guard let source = notification.object as? DatabaseManager, source === databaseManager else { return }
            directoryContacts = databaseManager.fetchAllContacts()
        }
        .onChange(of: showMultiSelectPopover) { _, open in
            if !open { directoryContacts = databaseManager.fetchAllContacts() }
        }
        .onChange(of: viewModel.currentMeeting) { previous, _ in loadMetadata(previous: previous) }
        .onChange(of: textFocus) { previous, _ in
            if previous != nil { saveTextEdits() }
        }
        .onDisappear { saveTextEdits() }
        .sheet(item: $assignment) { entry in
            MeetingSpeakerAssignmentSheet(viewModel: viewModel, segmentID: entry.segmentID, initiallyAllMatching: true,
                                         initiallyNamingDetectedSpeaker: entry.isDetected)
        }
        .alert(loc("error"), isPresented: Binding(get: { contactError != nil }, set: { if !$0 { contactError = nil } })) {
            Button(loc("confirm")) { contactError = nil }
        } message: { Text(contactError ?? "") }
    }

    // MARK: - Fields

    private var titleField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("topic")).font(.caption).foregroundStyle(.secondary)
            TextField(loc("enter_topic"), text: $editedTitle)
                .textFieldStyle(.roundedBorder)
                .focused($textFocus, equals: .title)
                .onSubmit { saveTextEdits() }
        }
    }

    private var startTimeField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("start_time")).font(.caption).foregroundStyle(.secondary)
            DatePicker("", selection: Binding(get: { editedCreatedAt }, set: { editedCreatedAt = $0; saveMetadata() }), displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }

    private var endTimeField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("end_time")).font(.caption).foregroundStyle(.secondary)
            DatePicker("", selection: Binding(get: { editedEndedAt }, set: { editedEndedAt = $0; saveMetadata() }), displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }

    private var locationField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("location_label")).font(.caption).foregroundStyle(.secondary)
            TextField(loc("meeting_place"), text: $editedLocation)
                .textFieldStyle(.roundedBorder)
                .focused($textFocus, equals: .location)
                .onSubmit { saveTextEdits() }
        }
    }
    
    private var pickupSensitivityField: some View {
        let title = loc("pickup_sensitivity")
        let percentage = Int((0.5 - settings.vadThreshold) / 0.45 * 100)
        let level = switch percentage {
        case ..<25: loc("pickup_level_low")
        case 25..<50: loc("pickup_level_medium_low")
        case 50..<75: loc("pickup_level_medium_high")
        default: loc("pickup_level_high")
        }
        let valueLabel = "\(percentage)%  \(level)"
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(valueLabel)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(0.5 - settings.vadThreshold) / 0.45 },
                    set: { settings.vadThreshold = Float(0.5 - ($0 * 0.45)) }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(valueLabel)
            .help(loc("pickup_sensitivity_help"))
            HStack {
                Label(loc("pickup_reduce_noise"), systemImage: "speaker.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.7))
                Spacer()
                Label(loc("pickup_quiet_speech"), systemImage: "ear")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.7))
            }
        }
    }

    private var hotwordsField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("hotwords_settings")).font(.caption).foregroundStyle(.secondary)

            // 行业词库选择——摘要行 + 弹窗
            Button {
                showPresetPicker = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "text.book.closed")
                        .font(.caption)
                        .foregroundStyle(.purple)
                    if let summary = selectedVocabularySummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.purple)
                    } else {
                        Text(loc("meeting_vocabulary_none"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(editedHotwordCategories.isEmpty
                              ? Color.primary.opacity(0.05)
                              : Color.purple.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(editedHotwordCategories.isEmpty
                                ? Color.primary.opacity(0.1)
                                : Color.purple.opacity(0.25),
                                lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showPresetPicker) {
                HotwordPresetPickerSheet(
                    selectedIds: $editedHotwordCategories,
                    onDismiss: { saveMetadata() }
                )
            }
        }
    }

    private var attendeeField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(loc("attendees")).font(.caption).foregroundStyle(.secondary)
            let list = visibleAttendees
            if !list.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(list, id: \.self) { person in
                        HStack(spacing: 4) {
                            Text(person).font(.subheadline)
                            Button { removeAttendee(person) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.purple.opacity(0.1)).clipShape(Capsule())
                    }
                }.padding(.bottom, 4)
            }

            // 搜索输入 → 筛选结果
            HStack {
                TextField(loc("search_person"), text: $attendeeSearchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let trimmed = attendeeSearchText.trimmingCharacters(in: .whitespaces)
                        if !trimmed.isEmpty {
                            let matches = filteredContacts
                            if let exact = matches.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
                                addAttendeeByName(exact.name)
                            } else if matches.count == 1, let only = matches.first {
                                addAttendeeByName(only.name)
                            }
                        }
                    }
                Button { showNewContactSheet = true } label: {
                    Image(systemName: "person.badge.plus").foregroundStyle(.purple)
                }.buttonStyle(.plain).help(loc("new_personnel"))

                Button { showMultiSelectPopover = true } label: {
                    Image(systemName: "list.bullet.rectangle").foregroundStyle(.purple)
                }.buttonStyle(.plain).help(loc("select_from_db"))
                .popover(isPresented: $showMultiSelectPopover) {
                    MultiSelectContactPicker(
                        selectedNames: visibleAttendees,
                        onConfirm: { initial, names in
                            let updated = MeetingRosterSelection.applying(initial: initial, selection: names, to: storedAttendees)
                            saveMetadata(updatedAttendees: MeetingAttendees.store(updated))
                            showMultiSelectPopover = false
                        },
                        onCancel: { showMultiSelectPopover = false }
                    )
                }
            }

            // 搜索结果下拉
            if !attendeeSearchText.isEmpty {
                let matches = filteredContacts
                if !matches.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(matches.prefix(6), id: \.id) { contact in
                            Button {
                                addAttendeeByName(contact.name)
                                attendeeSearchText = ""
                            } label: {
                                HStack {
                                    Text(contact.name).font(.subheadline)
                                    if let c = contact.company { Text("· \(c)").font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    if let r = contact.role { Text(r).font(.caption2).foregroundStyle(.purple) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if contact.id != matches.prefix(6).last?.id { Divider() }
                        }
                    }
                    .background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .sheet(isPresented: $showNewContactSheet) {
            NewContactSheet { contact in
                do {
                    try databaseManager.saveContact(contact)
                    directoryContacts = databaseManager.fetchAllContacts()
                    addAttendeeByName(contact.name)
                    showNewContactSheet = false
                } catch {
                    showNewContactSheet = false
                    contactError = error.localizedDescription
                }
            } onCancel: { showNewContactSheet = false }
        }
    }

    private var filteredContacts: [Contact] {
        let text = attendeeSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty { return [] }
        return directoryContacts.filter {
            $0.name.lowercased().contains(text)
            || ($0.company?.lowercased().contains(text) ?? false)
            || ($0.role?.lowercased().contains(text) ?? false)
        }
    }

    private func addAttendeeByName(_ name: String) {
        guard !name.isEmpty, name != "?" else { return }
        var list = storedAttendees
        guard !list.contains(name) else { return }
        list.append(name)
        attendeeSearchText = ""
        saveMetadata(updatedAttendees: MeetingAttendees.store(list))
    }

    // MARK: - 发言统计

    private var speakerStatsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 4)
            Text(loc("speech_stats")).font(.caption).foregroundStyle(.secondary)
            let stats = speakerStats
            if stats.isEmpty {
                Text(loc("no_data")).font(.subheadline).foregroundStyle(.tertiary)
            } else {
                ForEach(stats) { item in
                    let label = item.displayName == "?" ? loc("unassigned_speaker") : item.displayName
                    HStack(spacing: 6) {
                        Button {
                            filterSpeaker = filterSpeaker == item.id ? nil : item.id
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(label).lineLimit(1).truncationMode(.middle)
                                Text("\(String(format: loc("sentences_count_fmt"), item.count)) · \(formatDuration(item.duration))")
                                    .foregroundStyle(.secondary)
                                    .font(.caption.monospacedDigit())
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(filterSpeaker == item.id ? Color.accentColor : .primary)
                        .help(loc("filter_speaker_action"))
                        if item.id.label != "?" || item.count == 1 {
                            let canSave = item.isDetected
                            Button {
                                assignment = item
                            } label: {
                                if canSave {
                                    Text(speakerText("命名并保存…", "Name and save…")).font(.callout)
                                } else {
                                    Image(systemName: "person.crop.circle.badge.checkmark")
                                }
                            }
                            .buttonStyle(.borderless)
                            .fixedSize()
                            .help(canSave ? speakerText("为新发言人命名并存入通讯录", "Name this speaker and add them to contacts") : loc("assign_speaker_action"))
                            .accessibilityLabel((canSave ? speakerText("命名并保存", "Name and save") : loc("assign_speaker_action")) + " · " + label)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 辅助

    private func loadMetadata(previous: Meeting? = nil) {
        if let meeting = viewModel.currentMeeting {
            let changedMeeting = displayedMeetingID != meeting.id
            if changedMeeting || previous?.title == editedTitle {
                editedTitle = meeting.title
            }
            if changedMeeting || (previous?.location ?? "") == editedLocation {
                editedLocation = meeting.location ?? ""
            }
            displayedMeetingID = meeting.id
            editedCreatedAt = meeting.createdAt
            editedEndedAt = meeting.createdAt.addingTimeInterval(TimeInterval(meeting.duration))
            if let cats = meeting.hotwordCategories, !cats.isEmpty {
                editedHotwordCategories = Set(cats.split(separator: ",").map(String.init))
            } else {
                editedHotwordCategories = []
            }
        }
    }

    private func saveTextEdits() {
        guard let meeting = viewModel.currentMeeting, meeting.id == displayedMeetingID else { return }
        let title = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let locationText = editedLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let location = locationText.isEmpty ? nil : locationText
        let savedTitle = title.isEmpty ? meeting.title : title
        guard savedTitle != meeting.title || location != meeting.location else { return }
        viewModel.updateMeetingMetadata(title: savedTitle, location: location, createdAt: meeting.createdAt,
                                        attendees: meeting.attendees ?? "", hotwordCategories: meeting.hotwordCategories)
    }

    private func saveMetadata(updatedAttendees: String? = nil) {
        let title = editedTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        let locationText = editedLocation.trimmingCharacters(in: .whitespaces)
        let location = locationText.isEmpty ? nil : locationText
        let attendeesStr = updatedAttendees ?? attendeesString
        let duration = max(0, Int(editedEndedAt.timeIntervalSince(editedCreatedAt)))
        let catStr = editedHotwordCategories.isEmpty ? nil : Array(editedHotwordCategories).sorted().joined(separator: ",")
        viewModel.updateMeetingMetadata(
            title: title, location: location, createdAt: editedCreatedAt,
            attendees: attendeesStr, hotwordCategories: catStr, duration: duration
        )
        attendeesString = viewModel.currentMeeting?.attendees ?? ""
    }

    private func removeAttendee(_ name: String) {
        var list = storedAttendees
        list.removeAll { $0 == name }
        saveMetadata(updatedAttendees: MeetingAttendees.store(list))
    }

    /// 将秒数格式化为 H:MM:SS 或 MM:SS
    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

struct NewContactSheet: View {
    var onSave: (Contact) -> Void
    var onCancel: () -> Void
    @State private var name = ""
    @State private var role = ""
    @State private var company = ""

    var body: some View {
        VStack(spacing: 16) {
            Text(loc("new_personnel")).font(.headline)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("person_name")).font(.caption).foregroundStyle(.secondary)
                    TextField(loc("name_required"), text: $name).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("role")).font(.caption).foregroundStyle(.secondary)
                    TextField(loc("role_hint"), text: $role).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(loc("org")).font(.caption).foregroundStyle(.secondary)
                    TextField(loc("org_hint"), text: $company).textFieldStyle(.roundedBorder)
                }
            }
            HStack(spacing: 12) {
                Button(loc("cancel")) { onCancel() }.controlSize(.large)
                Spacer()
                Button(loc("create")) {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { return }
                    let contact = Contact(
                        id: UUID().uuidString,
                        name: n,
                        role: role.trimmingCharacters(in: .whitespaces).isEmpty ? nil : role.trimmingCharacters(in: .whitespaces),
                        company: company.trimmingCharacters(in: .whitespaces).isEmpty ? nil : company.trimmingCharacters(in: .whitespaces),
                        avatarUrl: nil, createdAt: Date(), updatedAt: Date()
                    )
                    onSave(contact)
                }
                .buttonStyle(.borderedProminent).tint(.purple).controlSize(.large)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding().frame(width: 360)
    }
}

struct MultiSelectContactPicker: View {
    @Environment(DatabaseManager.self) private var db
    @State private var contacts: [Contact] = []
    @State private var selectedNames: [String]
    @State private var initialNames: Set<String>
    @State private var searchText = ""
    @State private var showNewContactInPicker = false
    let onConfirm: (Set<String>, [String]) -> Void
    let onCancel: () -> Void
    @State private var contactError: String?

    init(selectedNames: [String], onConfirm: @escaping (Set<String>, [String]) -> Void, onCancel: @escaping () -> Void) {
        self._selectedNames = State(initialValue: selectedNames)
        self._initialNames = State(initialValue: Set(selectedNames))
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    private var filteredContacts: [Contact] {
        let text = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        if text.isEmpty { return contacts }
        return contacts.filter {
            $0.name.lowercased().contains(text)
            || ($0.company?.lowercased().contains(text) ?? false)
            || ($0.role?.lowercased().contains(text) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loc("select_attendees")).font(.headline)
                Spacer()
            }.padding()

            TextField(loc("search"), text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal)

            Divider().padding(.vertical, 4)

            if filteredContacts.isEmpty {
                Text(loc("no_match")).font(.subheadline).foregroundStyle(.secondary).padding()
            } else {
                List(filteredContacts, id: \.id) { contact in
                    Button {
                        if selectedNames.contains(contact.name) {
                            selectedNames.removeAll { $0 == contact.name }
                        } else {
                            selectedNames.append(contact.name)
                        }
                    } label: {
                        HStack {
                            Image(systemName: selectedNames.contains(contact.name) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedNames.contains(contact.name) ? .purple : .secondary)
                            Text(contact.name).font(.subheadline)
                            if let company = contact.company {
                                Text(company).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let role = contact.role {
                                Text(role).font(.caption2).foregroundStyle(.purple)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }

            Divider()

            HStack(spacing: 12) {
                Button { showNewContactInPicker = true } label: {
                    Label(loc("new"), systemImage: "person.badge.plus").font(.caption)
                }.buttonStyle(.borderless)
                Text(String(format: loc("selected_count"), selectedNames.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(loc("cancel"), action: onCancel).buttonStyle(.borderless)
                Button(loc("confirm_btn")) { onConfirm(initialNames, selectedNames) }
                    .buttonStyle(.borderedProminent).tint(.purple).controlSize(.small)
            }.padding()
        }
        .frame(width: 300, height: 400)
        .onAppear { contacts = db.fetchAllContacts() }
        .sheet(isPresented: $showNewContactInPicker) {
            NewContactSheet(
                onSave: { contact in
                    do {
                        try db.saveContact(contact)
                        if !selectedNames.contains(contact.name) { selectedNames.append(contact.name) }
                        contacts = db.fetchAllContacts()
                    } catch {
                        contactError = error.localizedDescription
                    }
                    showNewContactInPicker = false
                },
                onCancel: { showNewContactInPicker = false }
            )
        }
        .alert(loc("error"), isPresented: Binding(get: { contactError != nil }, set: { if !$0 { contactError = nil } })) {
            Button(loc("confirm")) { contactError = nil }
        } message: { Text(contactError ?? "") }
    }
}
