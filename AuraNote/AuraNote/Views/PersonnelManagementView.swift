import SwiftUI

private struct PersonMeetingGroup: Identifiable {
    var id: String { meeting.id }
    let meeting: Meeting
    let clips: [SpeechClip]
}

private enum ContactEditor: Identifiable {
    case add
    case edit(Contact)
    case assignNew(SpeechClip)

    var id: String {
        switch self {
        case .add: "add"
        case .edit(let contact): "edit:" + contact.id
        case .assignNew(let clip): "assign:" + clip.id
        }
    }

    var existing: Contact? {
        if case .edit(let contact) = self { return contact }
        return nil
    }
}

private enum DirectoryRemoval {
    case contacts(Set<String>, String)
    case clips(Contact, Set<String>)
    case meeting(Contact, PersonMeetingGroup)
    case personHistory(Contact)
    case voiceprint(Contact)
    case allVoiceprints
}

struct PersonnelManagementView: View {
    @Environment(DatabaseManager.self) private var db
    @State private var contacts: [Contact] = []
    @State private var activity: [String: ContactActivity] = [:]
    @State private var search = ""
    @State private var mostActiveFirst = false
    @State private var selection: String?
    @State private var contactBatch = false
    @State private var checkedContacts: Set<String> = []
    @State private var clipBatch = false
    @State private var checkedClips: Set<String> = []
    @State private var groups: [PersonMeetingGroup] = []
    @State private var expanded: Set<String> = []
    @State private var editor: ContactEditor?
    @State private var removal: DirectoryRemoval?
    @State private var failure: String?
    @State private var player = AudioPlayer()
    @State private var playingClipID: String?
    @State private var audioURL: URL?

    private var isEnglish: Bool { usesEnglishInterface(SettingsManager.shared.langSetting) }
    private func englishCount(_ count: Int, _ singular: String, plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : (plural ?? singular + "s"))"
    }

    private var selected: Contact? { contacts.first { $0.id == selection } }
    private var visibleContacts: [Contact] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return contacts.filter { contact in
            query.isEmpty || [contact.name, contact.role, contact.company]
                .compactMap { $0 }.contains { $0.localizedStandardContains(query) }
        }.sorted { lhs, rhs in
            if mostActiveFirst {
                let left = activity[lhs.id]?.meetings ?? 0
                let right = activity[rhs.id]?.meetings ?? 0
                if left != right { return left > right }
            }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    var body: some View {
        HSplitView {
            directory
                .frame(minWidth: 220, idealWidth: 280, maxWidth: 360, maxHeight: .infinity, alignment: .topLeading)
            Group {
                if contacts.isEmpty {
                    ContentUnavailableView {
                        Label(isEnglish ? "No Contacts" : "暂无联系人", systemImage: "person.2")
                    } actions: {
                        Button(isEnglish ? "Add Contact" : "添加联系人") { editor = .add }
                    }
                } else if let selected {
                    profile(selected)
                } else {
                    overview
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(isEnglish ? "Contacts" : "通讯录")
        .onAppear { reload() }
        .onDisappear { stopPlayback() }
        .onChange(of: selection) { _, _ in
            clipBatch = false
            checkedClips.removeAll()
            expanded.removeAll()
            stopPlayback()
            reloadGroups()
        }
        .onChange(of: search) { _, _ in
            let visibleIDs = Set(visibleContacts.map(\.id))
            checkedContacts.formIntersection(visibleIDs)
            if let selection, !visibleIDs.contains(selection) { self.selection = nil }
        }
        .sheet(item: $editor) { action in
            ContactEditView(existing: action.existing, onSave: { contact in
                do {
                    if case .assignNew(let clip) = action {
                        try db.assignDirectoryClip(clip, to: contact, creatingContact: true)
                    } else {
                        try db.saveContactProfile(contact, previousName: action.existing?.name)
                        search = ""
                        selection = contact.id
                    }
                    editor = nil
                    didChange()
                    return nil
                } catch {
                    reload()
                    return error.localizedDescription
                }
            }, onCancel: { editor = nil })
        }
        .alert(loc("delete"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { action in
            Button(loc("delete"), role: .destructive) { performRemoval(action) }
            Button(loc("cancel"), role: .cancel) {}
        } message: { action in Text(removalMessage(action)) }
        .alert(loc("error"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(isEnglish ? "Contacts" : "通讯录").font(.headline)
                Spacer()
                Button { editor = .add } label: { Label(loc("add_person"), systemImage: "person.badge.plus") }
                    .labelStyle(.iconOnly).help(loc("add_person"))
                Menu {
                    Picker(isEnglish ? "Sort by" : "排序", selection: $mostActiveFirst) {
                        Text(loc("name")).tag(false)
                        Text(isEnglish ? "Meetings spoken in" : "发言会议数").tag(true)
                    }
                    Divider()
                    Button(loc("personnel_overview")) { selection = nil }
                    Button(loc("batch_select")) { contactBatch = true }
                        .disabled(visibleContacts.isEmpty || contactBatch)
                } label: { Label(isEnglish ? "Contact options" : "通讯录选项", systemImage: "ellipsis.circle") }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
            }
            .buttonStyle(.borderless)
            .padding([.horizontal, .top], 12)
            TextField(isEnglish ? "Name, role, or organization" : "搜索姓名、职位或机构", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(12)
            if contactBatch {
                batchBar(selected: $checkedContacts, all: visibleContacts.map(\.id),
                         cancel: { contactBatch = false }, delete: { removal = .contacts(checkedContacts, "") })
            }
            List(selection: Binding(get: { contactBatch ? nil : selection },
                                    set: { if !contactBatch { selection = $0 } })) {
                ForEach(visibleContacts) { contact in
                    HStack(spacing: 8) {
                        if contactBatch {
                            checkButton(contact.id, checked: $checkedContacts)
                        }
                        let stats = activity[contact.id] ?? ContactActivity()
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(contact.name).font(.body.weight(.medium)).lineLimit(1)
                                if stats.hasVoiceprint {
                                    Image(systemName: "waveform").imageScale(.small)
                                        .foregroundStyle(.secondary).accessibilityLabel(loc("voiceprint_registered"))
                                        .help(loc("voiceprint_registered"))
                                }
                            }
                            if !descriptor(contact).isEmpty {
                                Text(descriptor(contact)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        if stats.meetings > 0 {
                            Text(isEnglish ? englishCount(stats.meetings, "meeting") : "\(stats.meetings) 场")
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .tag(contact.id)
                    .contextMenu {
                        Button(loc("edit")) { editor = .edit(contact) }
                        Button(loc("delete"), role: .destructive) { removal = .contacts([contact.id], contact.name) }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if !contacts.isEmpty && visibleContacts.isEmpty {
                    ContentUnavailableView(loc("no_match"), systemImage: "magnifyingglass")
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func descriptor(_ contact: Contact) -> String {
        [contact.role, contact.company].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var overview: some View {
        let companies = Dictionary(grouping: contacts, by: { ($0.company?.isEmpty == false ? $0.company : nil) ?? loc("no_company") })
            .sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(loc("personnel_overview")).font(.title2.weight(.semibold))
                Spacer()
                Menu {
                    Button(loc("clear_all_voiceprints"), role: .destructive) { removal = .allVoiceprints }
                        .disabled(!activity.values.contains { $0.hasVoiceprint })
                } label: { Label(isEnglish ? "Manage records" : "管理记录", systemImage: "ellipsis.circle") }
                    .fixedSize()
            }
            let registered = activity.values.filter(\.hasVoiceprint).count
            Text(isEnglish ? "\(englishCount(contacts.count, "contact")) · \(registered) with voiceprints" : "\(contacts.count) 位联系人 · \(registered) 位已登记声纹")
                .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            if !companies.isEmpty {
                Divider()
                ForEach(companies.prefix(8), id: \.key) { company, members in
                    LabeledContent(company, value: isEnglish ? englishCount(members.count, "person", plural: "people") : String(format: loc("people_count_fmt"), members.count))
                }
            }
            Spacer()
        }
        .padding(20)
    }

    private func profile(_ contact: Contact) -> some View {
        let stats = activity[contact.id] ?? ContactActivity()
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(contact.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                        if !descriptor(contact).isEmpty {
                            Text(descriptor(contact)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(loc("edit")) { editor = .edit(contact) }
                    Menu {
                        if stats.hasVoiceprint {
                            Button(loc("clear_voiceprint"), role: .destructive) { removal = .voiceprint(contact) }
                        }
                        if !groups.isEmpty {
                            Button(isEnglish ? "Delete this contact’s speech records…" : "清空此人的发言记录…", role: .destructive) {
                                removal = .personHistory(contact)
                            }
                        }
                        Button(loc("delete"), role: .destructive) { removal = .contacts([contact.id], contact.name) }
                    } label: { Label(isEnglish ? "Contact actions" : "联系人操作", systemImage: "ellipsis.circle") }
                        .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                }
                Label(loc(stats.hasVoiceprint ? "voiceprint_registered" : "voiceprint_not_registered"),
                      systemImage: stats.hasVoiceprint ? "waveform" : "waveform.slash")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            HStack {
                Text(isEnglish ? "Speaking history" : "发言记录").font(.headline)
                Spacer()
                if !groups.isEmpty && !clipBatch {
                    Button(loc("batch_select")) { clipBatch = true }
                        .controlSize(.small)
                }
            }.padding([.horizontal, .top], 16)
            Text(isEnglish
                 ? "\(englishCount(stats.meetings, "meeting")) · \(englishCount(stats.clips, "clip")) · \(formatTime(stats.seconds)) total"
                 : "\(stats.meetings) 场会议 · \(stats.clips) 条发言 · 共 \(formatTime(stats.seconds))")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit().padding(.horizontal, 16).padding(.vertical, 6)
            if clipBatch {
                batchBar(selected: $checkedClips, all: groups.flatMap { $0.clips.map(\.id) },
                         cancel: { clipBatch = false }, delete: { removal = .clips(contact, checkedClips) })
            }
            if groups.isEmpty {
                Spacer()
                ContentUnavailableView(loc("no_speech_records"), systemImage: "waveform")
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(groups) { group in
                            DisclosureGroup(isExpanded: Binding(get: { expanded.contains(group.id) }, set: { show in
                                if show { expanded.insert(group.id) } else { expanded.remove(group.id) }
                            })) {
                                ForEach(group.clips) { clip in
                                    clipRow(clip, meeting: group.meeting, contact: contact)
                                    if clip.id != group.clips.last?.id { Divider() }
                                }
                            } label: {
                                HStack {
                                    Text(group.meeting.title).font(.headline).lineLimit(2)
                                    Spacer()
                                    Text(isEnglish ? englishCount(group.clips.count, "clip") : String(format: loc("speech_count_fmt_short"), group.clips.count)).monospacedDigit()
                                    Text(group.meeting.createdAt.formatted(date: .numeric, time: .shortened))
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(.vertical, 6)
                                .contextMenu {
                                    Button(loc("delete_meeting_clips"), role: .destructive) { removal = .meeting(contact, group) }
                                }
                            }
                            Divider()
                        }
                    }.padding(.horizontal, 16)
                }
            }
        }
    }

    private func clipRow(_ clip: SpeechClip, meeting: Meeting, contact: Contact) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if clipBatch { checkButton(clip.id, checked: $checkedClips) }
            let playing = playingClipID == clip.id && player.isPlaying
            Button { play(clip, in: meeting) } label: {
                Label(playing ? (isEnglish ? "Pause" : "暂停") : (isEnglish ? "Play clip" : "回听发言"),
                      systemImage: playing ? "pause.circle.fill" : "play.circle")
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
            VStack(alignment: .leading, spacing: 3) {
                Text(clip.cleanedText ?? clip.originalText).textSelection(.enabled)
                Text("\(formatTime(clip.startTime)) – \(formatTime(clip.endTime))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Menu {
                Menu(isEnglish ? "Assign to" : "更改发言人") {
                    ForEach(contacts) { target in
                        Button(target.displayName) {
                            do { try db.assignDirectoryClip(clip, to: target); didChange() } catch { failure = error.localizedDescription }
                        }.disabled(target.id == contact.id)
                    }
                    Divider()
                    Button(loc("add_person")) { editor = .assignNew(clip) }
                }
                Button(loc("delete_speech_clip"), role: .destructive) { removal = .clips(contact, [clip.id]) }
            } label: { Label(isEnglish ? "Speech record actions" : "发言记录操作", systemImage: "ellipsis") }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
        }
        .padding(.vertical, 6)
    }

    private func checkButton(_ id: String, checked: Binding<Set<String>>) -> some View {
        Toggle(isOn: Binding(get: { checked.wrappedValue.contains(id) }, set: { on in
            if on { checked.wrappedValue.insert(id) } else { checked.wrappedValue.remove(id) }
        })) { Text(loc("batch_select")) }
        .toggleStyle(.checkbox).labelsHidden()
    }

    private func batchBar(selected: Binding<Set<String>>, all: [String], cancel: @escaping () -> Void,
                          delete: @escaping () -> Void) -> some View {
        HStack {
            Button(loc("select_all")) { selected.wrappedValue = Set(all) }
            if !selected.wrappedValue.isEmpty {
                Button(String(format: loc("batch_delete_count"), selected.wrappedValue.count), role: .destructive, action: delete)
            }
            Spacer()
            Button(loc("done")) { selected.wrappedValue.removeAll(); cancel() }
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func removalMessage(_ action: DirectoryRemoval) -> String {
        switch action {
        case let .contacts(ids, name):
            return name.isEmpty ? String(format: loc("batch_delete_contacts_msg"), ids.count)
                : String(format: loc("confirm_delete_person_msg"), name)
        case let .clips(_, ids): return String(format: loc("batch_delete_clips_msg"), ids.count)
        case let .meeting(contact, group):
            return isEnglish ? "Delete \(contact.name)’s \(group.clips.count) speech records from “\(group.meeting.title)”?"
                : "删除「\(contact.name)」在「\(group.meeting.title)」中的 \(group.clips.count) 条发言记录？"
        case .personHistory(let contact):
            return isEnglish ? "Delete all speech records assigned to \(contact.name)?" : "删除「\(contact.name)」在所有会议中的发言记录？"
        case .voiceprint(let contact): return String(format: loc("clear_voiceprint_msg"), contact.name)
        case .allVoiceprints: return loc("clear_all_voiceprints_msg")
        }
    }

    private func performRemoval(_ action: DirectoryRemoval) {
        var deleted: [String] = []
        do {
            switch action {
            case let .contacts(ids, _):
                try db.deleteContacts(ids: ids)
                checkedContacts.subtract(ids)
                contactBatch = false
            case let .clips(contact, ids): deleted = try db.deleteContactClips(contactId: contact.id, clipIds: ids)
            case let .meeting(contact, group): deleted = try db.deleteContactClips(contactId: contact.id, meetingId: group.id)
            case .personHistory(let contact): deleted = try db.deleteContactClips(contactId: contact.id)
            case .voiceprint(let contact): try db.clearContactEmbedding(contactId: contact.id)
            case .allVoiceprints: try db.clearAllContactEmbeddings()
            }
            didChange(deletedClipIDs: deleted)
        } catch { failure = error.localizedDescription }
    }

    private func didChange(deletedClipIDs: [String] = []) {
        reload()
        NotificationCenter.default.post(name: .contactDirectoryDidChange, object: db, userInfo: ["deletedClipIDs": deletedClipIDs])
    }

    private func reload() {
        contacts = db.fetchAllContacts()
        if contacts.isEmpty { search = "" }
        activity = db.fetchContactActivity()
        if selected == nil { selection = nil }
        reloadGroups()
    }

    private func reloadGroups() {
        groups = selection.map { id in
            db.fetchSpeechClipsGroupedByMeeting(forContact: id).map { PersonMeetingGroup(meeting: $0.meeting, clips: $0.clips) }
        } ?? []
        expanded.formIntersection(groups.map(\.id))
        let visibleIDs = Set(groups.flatMap { $0.clips.map(\.id) })
        checkedClips.formIntersection(visibleIDs)
        if let playingClipID, !visibleIDs.contains(playingClipID) { stopPlayback() }
        if visibleIDs.isEmpty { clipBatch = false }
    }

    private func stopPlayback() {
        player.stop()
        playingClipID = nil
        audioURL = nil
    }

    private func play(_ clip: SpeechClip, in meeting: Meeting) {
        let url = meeting.localAudioURL
        if player.isPlaying && playingClipID == clip.id { player.pause(); return }
        if audioURL != url || !player.hasPlayer {
            player.startPlaying(url: url)
            guard player.hasPlayer, player.errorMessage == nil else {
                failure = player.errorMessage
                stopPlayback()
                return
            }
            audioURL = url
        }
        let resume = playingClipID == clip.id && player.currentTime >= clip.startTime && player.currentTime < clip.endTime
        if !resume { player.seek(to: clip.startTime) }
        player.playbackEndTime = clip.endTime
        playingClipID = clip.id
        if !player.isPlaying { player.resume() }
    }

    private func formatTime(_ time: Double) -> String {
        let seconds = max(0, Int(time.rounded()))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct ContactEditView: View {
    var existing: Contact?
    var onSave: (Contact) -> String?
    var onCancel: () -> Void
    @State private var name = ""
    @State private var role = ""
    @State private var company = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? loc("add_person") : loc("edit")).font(.title3.weight(.semibold))
            Form {
                TextField(loc("name"), text: $name)
                TextField(loc("role"), text: $role)
                TextField(loc("org"), text: $company)
            }
            if let failure { Text(failure).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(loc("cancel"), action: onCancel).keyboardShortcut(.cancelAction)
                Button(loc("save")) {
                    var contact = existing ?? .create(name: trimmedName)
                    contact.name = trimmedName
                    contact.role = trimmed(role)
                    contact.company = trimmed(company)
                    contact.updatedAt = Date()
                    failure = onSave(contact)
                }
                .keyboardShortcut(.defaultAction).disabled(trimmedName.isEmpty)
            }
        }
        .padding(20).frame(minWidth: 340)
        .onAppear {
            name = existing?.name ?? ""
            role = existing?.role ?? ""
            company = existing?.company ?? ""
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func trimmed(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
