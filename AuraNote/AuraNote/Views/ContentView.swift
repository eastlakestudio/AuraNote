import SwiftUI
import StoreKit
#if os(macOS)
import AppKit
#endif

/// App 根视图：根据录音状态切换页面
struct ContentView: View {
    @Environment(DatabaseManager.self) private var databaseManager
    @State private var audioRecorder = AudioRecorder()
    @State private var recordingVM: RecordingViewModel?
    @State private var quotaManager = StoreKitQuotaManager.shared
    @State private var settings = SettingsManager.shared

    var body: some View {
        NavigationStack {
            Group {
                if let vm = recordingVM {
                    switch vm.meetingStatus {
                    case .idle:
                        MeetingListView(recordingVM: vm)
                    case .recording:
                        RecordingView(viewModel: vm)
                    case .reviewing:
                        ReviewingView(viewModel: vm)
                    }
                } else {
                    ProgressView(loc("initializing"))
                }
            }
        }
        .onAppear {
            if recordingVM == nil {
                recordingVM = RecordingViewModel(
                    audioRecorder: audioRecorder,
                    databaseManager: databaseManager
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .contactDirectoryDidChange)) { notification in
            guard let source = notification.object as? DatabaseManager, source === databaseManager else { return }
            let deletedIDs = notification.userInfo?["deletedClipIDs"] as? [String] ?? []
            recordingVM?.refreshMeetingContactAssignments(deletedClipIDs: Set(deletedIDs))
        }
        .alert(loc("error"), isPresented: .init(
            get: { 
                (recordingVM?.showNewMeetingSheet != true && recordingVM?.errorAlert != nil)
                    || recordingVM?.audioPlayer.errorMessage != nil
            },
            set: { if !$0 { 
                recordingVM?.errorAlert = nil
                recordingVM?.audioPlayer.errorMessage = nil
            } }
        )) {
            Button(loc("confirm"), role: .cancel) {}
        } message: {
            if let msg = recordingVM?.errorAlert {
                Text(msg)
            } else if let playMsg = recordingVM?.audioPlayer.errorMessage {
                Text(playMsg)
            }
        }
        .sheet(isPresented: $quotaManager.showQuotaStoreSheet) {
            CloudQuotaStoreSheet()
        }
        .sheet(isPresented: $settings.showOfficialCloudConsentSheet) {
            OfficialCloudPrivacyConsentSheet()
        }
    }
}

struct MeetingReviewPrompt: ViewModifier {
    let recordingVM: RecordingViewModel
    let listIsBusy: Bool
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: listIsBusy) { await requestAfterMeeting() }
    }

    @MainActor
    private func requestAfterMeeting() async {
        let vm = recordingVM
        guard vm.takeReviewOpportunity(), !listIsBusy else { return }
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        guard !Task.isCancelled, scenePhase == .active, vm.meetingStatus == .idle,
              !vm.showNewMeetingSheet, !vm.showSaveNewContactsAlert, !vm.isTranscribingOffline,
              vm.errorAlert == nil, vm.audioPlayer.errorMessage == nil,
              !StoreKitQuotaManager.shared.showQuotaStoreSheet,
              !SettingsManager.shared.showOfficialCloudConsentSheet else { return }
        #if os(macOS)
        guard NSApp.isActive, let window = NSApp.keyWindow, window.isMainWindow,
              window.identifier?.rawValue != "about",
              window.sheetParent == nil, window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        #endif
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              vm.reviewPolicy.claimRequest(version: version) else { return }
        requestReview()
    }
}

struct MeetingReviewPolicy {
    private let defaults: UserDefaults
    private let completedMeetingsKey = "review.completedMeetingIDs"
    private let requestDatesKey = "review.requestDatesByVersion"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Only a newly completed, distinct meeting creates an opportunity to ask.
    func recordCompletion(meetingID: String) -> Bool {
        var ids = defaults.stringArray(forKey: completedMeetingsKey) ?? []
        guard !ids.contains(meetingID) else { return false }
        ids.append(meetingID)
        defaults.set(ids, forKey: completedMeetingsKey)
        return ids.count >= 3
    }

    /// Call immediately before invoking StoreKit. StoreKit controls whether the request is displayed.
    func claimRequest(version: String, now: Date = Date()) -> Bool {
        var dates = defaults.dictionary(forKey: requestDatesKey) as? [String: Date] ?? [:]
        guard (defaults.stringArray(forKey: completedMeetingsKey)?.count ?? 0) >= 3,
              dates[version] == nil else { return false }
        if let lastRequest = dates.values.max(),
           now.timeIntervalSince(lastRequest) < 120 * 24 * 60 * 60 { return false }
        dates[version] = now
        defaults.set(dates, forKey: requestDatesKey)
        return true
    }
}
