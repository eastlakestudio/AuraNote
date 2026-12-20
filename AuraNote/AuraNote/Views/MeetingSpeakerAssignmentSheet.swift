import SwiftUI

struct MeetingSpeakerSelection: Identifiable {
    let id: String
}

@MainActor
func speakerText(_ chinese: String, _ english: String) -> String {
    let preference = SettingsManager.shared.langSetting
    return usesEnglishInterface(preference) ? english : chinese
}

/// The same visible control opens the same assignment workflow in a live recording and in review.
struct MeetingSpeakerButton: View {
    let label: String?
    let tint: Color
    let action: () -> Void

    var body: some View {
        let assigned = label.flatMap { $0.isEmpty || $0 == "?" ? nil : $0 }
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "person.crop.circle").foregroundStyle(tint)
                Text(assigned ?? speakerText("指定发言人", "Assign speaker"))
                    .lineLimit(1)
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(speakerText("指定或更改这段发言的发言人", "Assign or change the speaker for this segment"))
        .accessibilityLabel(assigned.map {
            speakerText("更改发言人，\($0)", "Change speaker, \($0)")
        } ?? speakerText("指定发言人", "Assign speaker"))
    }
}

struct MeetingSpeakerAssignmentSheet: View {
    let viewModel: RecordingViewModel
    let segmentID: String
    @Environment(\.dismiss) private var dismiss

    private enum Mode { case choose, createContact, label }
    private enum Choice: Hashable { case contact(String), label(String) }

    @State private var allMatching: Bool
    @State private var namingDetectedSpeaker: Bool
    @State private var linkingDetectedSpeaker = false
    @State private var mode: Mode = .choose
    @State private var contacts: [Contact] = []
    @State private var selection: Choice?
    @State private var query = ""
    @State private var name = ""
    @State private var role = ""
    @State private var company = ""
    @State private var removing = false
    @State private var failure: String?

    init(viewModel: RecordingViewModel, segmentID: String, initiallyAllMatching: Bool = false,
         initiallyNamingDetectedSpeaker: Bool = false) {
        self.viewModel = viewModel
        self.segmentID = segmentID
        _allMatching = State(initialValue: initiallyAllMatching)
        _namingDetectedSpeaker = State(initialValue: initiallyNamingDetectedSpeaker)
    }

    private struct Source {
        var label: String
        var contactID: String?
        var manual: Bool
        var time: String
        var text: String
    }

    private var source: Source? {
        if viewModel.meetingStatus == .recording {
            guard let c = viewModel.audioChunks.first(where: { $0.id == segmentID }) else { return nil }
            return Source(label: c.speakerLabel ?? "?", contactID: c.contactId, manual: c.isManualEdit,
                          time: c.formattedTime, text: c.text ?? "")
        }
        guard let s = viewModel.transcriptSegments.first(where: { $0.id == segmentID && $0.isFinal && !$0.isPlaceholder }) else { return nil }
        return Source(label: s.speakerLabel, contactID: s.contactId, manual: s.isManualEdit, time: s.formattedTime, text: s.text)
    }

    private var labels: [String] {
        let names = viewModel.speakerDisplayNames
        var userLabels = Set<String>()
        func collect(_ label: String?, contactID: String?, manual: Bool) {
            guard let label, !label.isEmpty, label != "?" else { return }
            let identity = names.identity(label: label, contactID: contactID, manual: manual)
            guard identity.contactID == nil,
                  manual || !MeetingSpeakerNames.isGeneratedLabel(label) else { return }
            userLabels.insert(label)
        }
        if viewModel.meetingStatus == .recording {
            for row in viewModel.audioChunks {
                collect(row.speakerLabel, contactID: row.contactId, manual: row.isManualEdit)
            }
        } else {
            for row in viewModel.transcriptSegments where row.isFinal && !row.isPlaceholder {
                collect(row.speakerLabel, contactID: row.contactId, manual: row.isManualEdit)
            }
        }
        let knownNames = Set(contacts.map(\.name))
        let roster = MeetingAttendees.names(in: viewModel.currentMeeting?.attendees).filter {
            !MeetingSpeakerNames.isGeneratedLabel($0) && !knownNames.contains($0)
        }
        return userLabels.union(roster)
            .filter { !$0.isEmpty && $0 != "?" && matchesSearch($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func matchesSearch(_ value: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || value.localizedStandardContains(term)
    }

    private var visibleContacts: [Contact] {
        contacts.filter { matchesSearch([$0.name, $0.role ?? "", $0.company ?? ""].joined(separator: " ")) }
    }

    private var target: MeetingSpeakerTarget? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .choose:
            switch selection {
            case .contact(let id) where visibleContacts.contains(where: { $0.id == id }):
                return .contact(id: id)
            case .label(let label) where labels.contains(label):
                return .label(label)
            default: return nil
            }
        case .createContact:
            guard !trimmed.isEmpty && trimmed != "?" else { return nil }
            return .newContact(name: trimmed, role: role.isEmpty ? nil : role, company: company.isEmpty ? nil : company)
        case .label:
            return trimmed.isEmpty || trimmed == "?" ? nil : .label(trimmed)
        }
    }

    var body: some View {
        Group {
            if namingDetectedSpeaker {
                DetectedSpeakerNameForm(viewModel: viewModel, segmentID: segmentID,
                                        currentSpeaker: source.map { viewModel.speakerDisplayNames.identity(label: $0.label, contactID: $0.contactID, manual: $0.manual) },
                                        contacts: contacts) {
                    linkingDetectedSpeaker = true
                    allMatching = viewModel.matchingSpeakerCount(segmentID: segmentID) > 1
                    mode = .choose
                    namingDetectedSpeaker = false
                }
            } else {
                assignmentForm
            }
        }
        .onAppear { contacts = viewModel.speakerContacts() }
    }

    private var assignmentForm: some View {
        let current = source
        let count = viewModel.matchingSpeakerCount(segmentID: segmentID)
        return VStack(alignment: .leading, spacing: 16) {
            Text(speakerText("指定发言人", "Assign speaker")).font(.title2.weight(.semibold))
            if let current {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(current.time).monospacedDigit()
                        Text(current.label == "?" || current.label.isEmpty
                             ? speakerText("尚未指定", "Unassigned") : viewModel.speakerDisplayName(label: current.label, contactID: current.contactID, manual: current.manual))
                    }
                    .font(.callout.weight(.medium))
                    if !current.text.isEmpty {
                        Text(current.text).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if viewModel.canSaveDetectedSpeaker(segmentID: segmentID) {
                        Button(speakerText("命名并存入通讯录…", "Name and save to contacts…")) {
                            namingDetectedSpeaker = true
                        }
                        .buttonStyle(.link)
                    }
                }
                Picker(speakerText("应用范围", "Apply to"), selection: $allMatching) {
                    Text(speakerText("仅这句", "This segment")).tag(false)
                    Text(speakerText("此人在本场的 \(count) 句", "This speaker’s \(count) segments"))
                        .tag(true).disabled(count <= 1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(speakerText("应用范围", "Apply to"))

                Divider()
                Picker(speakerText("发言人", "Speaker"), selection: $mode) {
                    Text(speakerText("选择人员", "Choose person")).tag(Mode.choose)
                    Text(speakerText("新建联系人", "New contact")).tag(Mode.createContact)
                    Text(speakerText("本场称呼", "Meeting label")).tag(Mode.label)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if mode == .choose {
                    choiceList
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                        GridRow {
                            Text(mode == .createContact ? speakerText("姓名", "Name") : speakerText("本场称呼", "Meeting label"))
                            TextField("", text: $name)
                                .accessibilityLabel(mode == .createContact ? speakerText("姓名", "Name") : speakerText("本场称呼", "Meeting label"))
                        }
                        if mode == .createContact {
                            GridRow { Text(speakerText("职位", "Role")); TextField(speakerText("选填", "Optional"), text: $role) }
                            GridRow { Text(speakerText("组织", "Organization")); TextField(speakerText("选填", "Optional"), text: $company) }
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    Text(mode == .createContact
                         ? speakerText("新联系人将保存到人员库。", "The new contact will be saved to your contacts.")
                         : speakerText("此称呼仅用于本次会议。", "This label is used only in this meeting."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            } else {
                Text(speakerText("这段发言已发生变化，请重新选择。", "This segment has changed. Select it again."))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            }
            Divider()
            HStack {
                if let current, current.contactID != nil || (!current.label.isEmpty && current.label != "?") {
                    Button(speakerText("移除指派…", "Remove assignment…")) { removing = true }
                }
                Spacer()
                Button(speakerText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .createContact ? speakerText("创建并指派", "Create and assign") : speakerText("应用", "Apply")) {
                    if let target { apply(target, all: count > 1 ? allMatching : linkingDetectedSpeaker) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(current == nil || target == nil)
            }
        }
        .padding(20)
        .frame(width: 470, height: 480, alignment: .topLeading)
        .onAppear {
            if let id = current?.contactID { selection = .contact(id) }
            if count <= 1 { allMatching = false }
        }
        .onChange(of: count) { _, newCount in if newCount <= 1 { allMatching = false } }
        .alert(speakerText("移除发言人指派？", "Remove speaker assignment?"), isPresented: $removing) {
            Button(speakerText("取消", "Cancel"), role: .cancel) {}
            Button(speakerText("移除指派", "Remove assignment"), role: .destructive) {
                apply(.unassigned, all: allMatching && count > 1)
            }
        } message: {
            Text(allMatching && count > 1
                 ? speakerText("本场的这 \(count) 句将标为未指定。", "These \(count) segments will be marked unassigned.")
                 : speakerText("这句发言将标为未指定。", "This segment will be marked unassigned."))
        }
    }

    private var choiceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(speakerText("搜索姓名、职位或组织", "Search by name, role, or organization"), text: $query)
                .textFieldStyle(.roundedBorder)
            let candidates = visibleContacts
            let meetingLabels = labels
            let byName = Dictionary(grouping: candidates, by: \.name)
            List(selection: $selection) {
                if !candidates.isEmpty {
                    Section(speakerText("联系人", "Contacts")) {
                        ForEach(candidates) { contact in
                            HStack {
                                Label(contact.name, systemImage: "person.crop.circle")
                                Spacer()
                                let details = [contact.role, contact.company].compactMap { $0 }.filter { !$0.isEmpty }
                                let identical = (byName[contact.name] ?? []).filter {
                                    $0.role == contact.role && $0.company == contact.company
                                }
                                let suffix = identical.count > 1 ? ["ID " + contact.id.suffix(6)] : []
                                Text((details + suffix).joined(separator: " · "))
                                    .foregroundStyle(.secondary).font(.caption)
                            }
                            .tag(Choice.contact(contact.id))
                        }
                    }
                }
                if !meetingLabels.isEmpty {
                    Section(speakerText("本场称呼", "Meeting labels")) {
                        ForEach(meetingLabels, id: \.self) { label in
                            Label(label, systemImage: "person.wave.2").tag(Choice.label(label))
                        }
                    }
                }
            }
            .listStyle(.inset)
            .overlay {
                if candidates.isEmpty && meetingLabels.isEmpty {
                    Text(speakerText("未找到人员", "No matching people")).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func apply(_ target: MeetingSpeakerTarget, all: Bool) {
        do {
            _ = try viewModel.assignSpeaker(segmentID: segmentID, to: target, allMatching: all)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

private struct DetectedSpeakerNameForm: View {
    let viewModel: RecordingViewModel
    let segmentID: String
    let currentSpeaker: MeetingSpeakerIdentity?
    let contacts: [Contact]
    let chooseExisting: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingName: Bool
    @State private var name = ""
    @State private var company = ""
    @State private var role = ""
    @State private var showsWorkDetails = false
    @State private var failure: String?
    @State private var originalSpeaker: MeetingSpeakerIdentity?

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = originalSpeaker != nil && originalSpeaker == currentSpeaker && viewModel.canSaveDetectedSpeaker(segmentID: segmentID)
        let count = viewModel.detectedSpeakerCount(segmentID: segmentID)
        VStack(alignment: .leading, spacing: 14) {
            Text(speakerText("命名并存入通讯录", "Name and save to contacts")).font(.title2.weight(.semibold))
            if available, let originalSpeaker {
                let originalLabel = viewModel.speakerDisplayName(label: originalSpeaker.label, contactID: originalSpeaker.contactID)
                Text(speakerText("本场归为 \(originalLabel) 的 \(count) 句发言将显示这个姓名。",
                                 "This name will appear on all \(count) segments attributed to \(originalLabel) in this meeting."))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField(speakerText("联系人姓名", "Contact name"), text: $name)
                    .textFieldStyle(.roundedBorder).focused($editingName)
                    .onAppear { editingName = true }
                if contacts.contains(where: { $0.name == trimmed }) {
                    Text(speakerText("通讯录已有同名联系人。继续保存会新建一位同名联系人。",
                                     "A contact already has this name. Saving will create a separate contact."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup(speakerText("公司和岗位（选填）", "Company and role (optional)"), isExpanded: $showsWorkDetails) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            Text(speakerText("公司", "Company"))
                            TextField(speakerText("公司名称", "Company name"), text: $company)
                                .accessibilityLabel(speakerText("公司", "Company"))
                        }
                        GridRow {
                            Text(speakerText("岗位", "Role"))
                            TextField(speakerText("岗位名称", "Job title"), text: $role)
                                .accessibilityLabel(speakerText("岗位", "Role"))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 8)
                }
            } else {
                Text(speakerText("发言归属已变化，请重新选择。", "The speaker has changed. Select the speaker again."))
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            }
            Divider()
            HStack {
                if available && !contacts.isEmpty {
                    Button(speakerText("选择已有联系人…", "Choose existing contact…"), action: chooseExisting)
                        .buttonStyle(.link)
                }
                Spacer()
                Button(speakerText("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(speakerText("保存", "Save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!available || trimmed.isEmpty || trimmed == "?")
            }
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onSubmit(save)
        .onAppear { originalSpeaker = currentSpeaker }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "?", originalSpeaker != nil, originalSpeaker == currentSpeaker,
              viewModel.canSaveDetectedSpeaker(segmentID: segmentID) else { return }
        let company = self.company.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = self.role.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try viewModel.saveDetectedSpeaker(segmentID: segmentID, name: trimmed,
                                              role: role.isEmpty ? nil : role,
                                              company: company.isEmpty ? nil : company)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
