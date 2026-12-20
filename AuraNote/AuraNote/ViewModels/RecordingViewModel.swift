import SwiftUI
import AVFoundation

/// Assignment always applies to rows that already exist in the current meeting.
enum MeetingSpeakerTarget {
    case contact(id: String)
    case newContact(name: String, role: String?, company: String?)
    case label(String)
    case unassigned
}

/// 录音 ViewModel：协调 AudioRecorder、DatabaseManager 和 UI 状态
@MainActor
@Observable
final class RecordingViewModel {

    enum RecordingStartCheck {
        case ready
        case unavailable(String)
        case needsConsent(OfficialCloudProvider)
    }

    @MainActor
    struct RecordingStartServices {
        let quota: StoreKitQuotaManager
        var checkEngine: (TranscriptionEngineType, String) async -> RecordingStartCheck
        var audioDirectory: () -> URL = { SettingsManager.shared.dataDirectory }
        var transcribeImport: (RecordingViewModel, String, URL, TranscriptionEngineType, String) -> Void = { model, id, url, engine, locale in
            model.runOfflineTranscription(for: id, audioURL: url, chosenEngine: engine, speechLocale: locale)
        }
        var requestPermission: () async -> Bool
        var startCapture: (String, URL, String, String, String, TranscriptionEngineType) throws -> Void

        init(recorder: AudioRecorder, quota: StoreKitQuotaManager? = nil) {
            let quota = quota ?? .shared
            self.quota = quota
            checkEngine = { engine, locale in
                await RecordingViewModel.validateRecordingEngine(engine, speechLocale: locale, quota: quota)
            }
            requestPermission = recorder.requestPermissions
            startCapture = recorder.startRecording
        }
    }

    private let recordingStart: RecordingStartServices
    var cloudQuota: StoreKitQuotaManager { recordingStart.quota }
    private(set) var isStartingRecording = false

    // MARK: - UI 状态

    var meetingStatus: MeetingStatus = .idle {
        didSet { if meetingStatus != oldValue { speakerNameRevision &+= 1 } }
    }
    var currentMeeting: Meeting? {
        didSet {
            if oldValue?.id != currentMeeting?.id {
                cachedSpeakerNames = MeetingSpeakerNames()
                speakerNameRevision &+= 1
                deletedTranscriptIDs.removeAll()
                liveDetectedContacts.removeAll()
                pendingNewContacts.removeAll()
                pendingNewEmbeddings.removeAll()
                pendingNewContactsToPrompt.removeAll()
                selectedPendingContactIds.removeAll()
                showSaveNewContactsAlert = false
                lastDiarEmbeddings = nil
            }
        }
    }
    private var deletedTranscriptIDs = Set<String>()
    var audioChunks: [AudioChunk] = [] {
        didSet { speakerNameRevision &+= 1 }
    }
    var transcriptSegments: [TranscriptSegment] = [] {
        didSet { speakerNameRevision &+= 1 }
    }
    private var speakerNameRevision: UInt = 0
    @ObservationIgnored private var cachedSpeakerNameRevision: UInt?
    @ObservationIgnored private var cachedSpeakerNames = MeetingSpeakerNames()

    var speakerDisplayNames: MeetingSpeakerNames {
        if cachedSpeakerNameRevision != speakerNameRevision {
            let pendingIDs = pendingNewContacts.mapValues(\.id)
            if meetingStatus == .recording {
                let meetingID = currentMeeting?.id
                let rows = audioChunks.lazy.filter { $0.meetingId == meetingID }.map {
                    MeetingSpeakerNames.Row(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit, start: $0.startTime)
                }
                cachedSpeakerNames.update(rows, pendingIDs: pendingIDs)
            } else {
                let rows = transcriptSegments.lazy.filter { $0.isFinal && !$0.isPlaceholder }.map {
                    MeetingSpeakerNames.Row(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit, start: $0.startTime)
                }
                cachedSpeakerNames.update(rows, pendingIDs: pendingIDs)
            }
            cachedSpeakerNameRevision = speakerNameRevision
        }
        var result = cachedSpeakerNames
        let preference = SettingsManager.shared.langSetting
        result.usesEnglish = usesEnglishInterface(preference)
        return result
    }

    func speakerDisplayName(label: String?, contactID: String?, manual: Bool = false) -> String {
        speakerDisplayNames.name(label: label, contactID: contactID, manual: manual)
    }
    var isListening: Bool = false               // 当前是否有语音活动
    var recordingDuration: TimeInterval = 0
    private(set) var isFinishingRecording = false
    var showNewMeetingSheet = false
    var errorAlert: String?
    var analysisCompletionMessage: String?
    private var justTranscribedMeetingID: String?
    private var hasReviewOpportunity = false
    let reviewPolicy: MeetingReviewPolicy
    let summaryGeneration = MeetingSummaryGeneration()

    func takeReviewOpportunity() -> Bool {
        defer { hasReviewOpportunity = false }
        return hasReviewOpportunity
    }

    // MARK: - 新建会议表单

    var formTitle = ""
    var formLocation = ""
    var formAttendees = ""
    var shouldExtendLastMeeting = false
    var selectedParentMeetingId: String? = nil
    var formCreatedAt = Date()
    var formSpeechLocale = SettingsManager.shared.appleSpeechLocale
    var formHotwordCategories: Set<String> = []
    var formTranscriptionEngine: TranscriptionEngineType = SettingsManager.shared.sessionTranscriptionEngine

    enum RecordingMode {
        case liveRecording
        case importFile
    }

    var recordingMode: RecordingMode = .liveRecording
    var showingMeetingEditor = false

    enum MeetingStatus {
        case idle
        case recording
        case reviewing
    }

    // MARK: - 依赖

    var audioPlayer = AudioPlayer() // 回放播放器
    let audioRecorder: AudioRecorder
    let databaseManager: DatabaseManager
    
    // 离线转写状态
    var isTranscribingOffline: Bool = false
    var segmentCount: Int = 0
    /// 离线转写的最终总段数（转写完成前为 0，完成后锁定为准确值）
    var offlineTotalSegments: Int = 0
    /// 转写进度 0.0~1.0（基于已发现段数与估计总量的比值）
    var offlineProgressFraction: Double = 0
    /// 已处理音频/声纹时长（秒）与总音频时长（秒）
    var processedDiarizationDuration: Double = 0
    var totalAudioDuration: Double = 0
    private var transcriptionTask: Task<Void, Never>?
    private var currentMeetingSpeechLocale: String?
    @ObservationIgnored nonisolated(unsafe) var lastDiarEmbeddings: [String: [Float]]?

    // 定时器
    private var durationTimer: Timer?

    // MARK: - 会议整理期间临时发言人（仅内存，不立即写入数据库）
    /// 键为 speakerLabel（如 Speaker_S0），值为临时在内存中的 Contact
    var pendingNewContacts: [String: Contact] = [:] {
        didSet { speakerNameRevision &+= 1 }
    }
    private var liveDetectedContacts: [String: Contact] = [:]
    /// 临时发言人的声纹向量（用于会议内声纹比对）
    var pendingNewEmbeddings: [String: [Float]] = [:]
    /// 退出时待确认保存的新联系人列表
    var pendingNewContactsToPrompt: [Contact] = []
    /// 用户已勾选的新联系人 ID（用于 checkbox 多选保存）
    var selectedPendingContactIds: Set<String> = []
    /// 是否显示保存新联系人确认弹窗
    var showSaveNewContactsAlert = false

    init(audioRecorder: AudioRecorder, databaseManager: DatabaseManager, reviewPolicy: MeetingReviewPolicy = .init(),
         recordingStart: RecordingStartServices? = nil) {
        self.audioRecorder = audioRecorder
        self.databaseManager = databaseManager
        self.reviewPolicy = reviewPolicy
        self.recordingStart = recordingStart ?? RecordingStartServices(recorder: audioRecorder)

        // 设置声纹匹配用的联系人提供者（从全局人员库查找）
        audioRecorder.contactsProvider = { [weak databaseManager] in
            guard let db = databaseManager else { return [] }
            return await MainActor.run { db.fetchContactsWithEmbeddings() }
        }
        // 实时声纹匹配档案：通讯录声纹 + 「延续上一次会议」的父会议说话人
        audioRecorder.voiceprintProfilesProvider = { [weak self] in
            await MainActor.run { self.map { $0.voiceprintProfiles(for: $0.currentMeeting) } ?? [] }
        }
        // 匹配成功后自动添加为会议参会人
        audioRecorder.onSpeakerMatched = { [weak self] contactId, contactName in
            self?.addAttendee(contactName)
        }
        // 增量聚类发现新匿名说话人时实时添加为参会人
        audioRecorder.onNewSpeakerDiscovered = { [weak self] label in
            guard let self, self.liveDetectedContacts[label] == nil else { return }
            if MeetingSpeakerNames.isGeneratedLabel(label) {
                _ = self.getOrCreateMemoryContact(for: label)
            } else if label != "?" {
                self.addAttendee(label)
            }
        }
        // 声纹标签更新后立即同步 audioChunks，避免等 1s 定时器
        audioRecorder.onVoiceprintLabelsUpdated = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncLiveSpeakerAssignments()
            }
        }
    }

    /// Incremental cluster labels are stable only during this recording. Offline clustering can renumber them.
    private func syncLiveSpeakerAssignments() {
        guard meetingStatus == .recording, let meetingID = currentMeeting?.id else { return }
        if !liveDetectedContacts.isEmpty {
            for index in audioRecorder.audioChunks.indices {
                let chunk = audioRecorder.audioChunks[index]
                guard chunk.meetingId == meetingID, !chunk.isManualEdit, chunk.contactId == nil,
                      chunk.embedding?.isEmpty == false, let label = chunk.speakerLabel,
                      let contact = liveDetectedContacts[label] else { continue }
                audioRecorder.audioChunks[index].speakerLabel = contact.name
                audioRecorder.audioChunks[index].contactId = contact.id
                audioRecorder.audioChunks[index].isManualEdit = true
            }
        }
        audioChunks = audioRecorder.audioChunks
    }

    // MARK: - 录音控制

    private var canBeginRecording: Bool {
        meetingStatus == .idle && !isStartingRecording && !isFinishingRecording && !audioRecorder.isRecording
    }

    func onTapStartRecording() {
        guard canBeginRecording, !showNewMeetingSheet else { return }
        resetForm()
        showNewMeetingSheet = true
    }

    @discardableResult
    func startRecording(engine: TranscriptionEngineType, speechLocale: String) async -> OfficialCloudProvider? {
        guard canBeginRecording else { return nil }
        isStartingRecording = true
        defer { isStartingRecording = false }
        switch await recordingStart.checkEngine(engine, speechLocale) {
        case .unavailable(let reason): errorAlert = reason; return nil
        case .needsConsent(let provider): return provider
        case .ready: break
        }

        guard !Task.isCancelled, meetingStatus == .idle else { return nil }
        let granted = await recordingStart.requestPermission()
        guard !Task.isCancelled, meetingStatus == .idle else { return nil }
        guard granted else {
            errorAlert = audioRecorder.errorMessage ?? loc("mic_permission_required")
            return nil
        }

        // 2. 创建会议记录
        let title = formTitle.isEmpty
            ? String(format: loc("default_meeting_title"), formattedDate)
            : formTitle

        // 如果勾选了延续上一次会议，则获取选中的关联会议 ID
        var parentId: String? = nil
        if shouldExtendLastMeeting {
            parentId = selectedParentMeetingId
        }

        var meeting = Meeting.create(
            title: title,
            location: formLocation.isEmpty ? nil : formLocation,
            parentMeetingId: parentId,
            attendees: formAttendees.isEmpty ? nil : MeetingAttendees.store(MeetingAttendees.names(in: formAttendees))
        )
        meeting.createdAt = formCreatedAt
        meeting.updatedAt = formCreatedAt
        meeting.hotwordCategories = formHotwordCategories.isEmpty ? nil : formHotwordCategories.sorted().joined(separator: ",")

        let audioDir = recordingStart.audioDirectory()
        let audioPath = audioDir.appendingPathComponent("audio_\(meeting.id).wav")
        meeting.audioPath = audioPath.path
        do {
            try databaseManager.createMeeting(meeting)
        } catch {
            errorAlert = "\(loc("err_create_meeting_failed")): \(error.localizedDescription)"
            return nil
        }

        // 组装在线识别器热词：标题 + 地点 + 参会人 + 行业词库 + 自定义热词
        var contextualWords: [String] = []
        if !formTitle.isEmpty { contextualWords.append(formTitle) }
        if !formLocation.isEmpty { contextualWords.append(formLocation) }
        if !formAttendees.isEmpty { contextualWords.append(contentsOf: MeetingAttendees.names(in: formAttendees)) }
        let hotwordCats = formHotwordCategories
        let industryHws = HotwordPresetsManager.shared.getWords(for: Array(hotwordCats))
        if !industryHws.isEmpty { contextualWords.append(industryHws) }
        if hotwordCats.contains("__custom__") {
            let customHws = SettingsManager.shared.hotwords.trimmingCharacters(in: .whitespaces)
            if !customHws.isEmpty { contextualWords.append(customHws) }
        }
        let finalOnlineHotwords = contextualWords.joined(separator: "\n")
        let officialHotwords = hotwordCats.contains("__custom__") ? SettingsManager.shared.hotwords : ""

        // 4. 启动录音（音频直接写入文件）
        do {
            try recordingStart.startCapture(meeting.id, audioPath, finalOnlineHotwords, officialHotwords, speechLocale, engine)
        } catch {
            do { try databaseManager.deleteMeeting(id: meeting.id) }
            catch { AppLog.warn("Could not remove failed recording: \(error.localizedDescription)") }
            errorAlert = "\(loc("err_start_record_failed"))\n\(error.localizedDescription)"
            return nil
        }

        // 5. 更新状态
        SettingsManager.shared.sessionTranscriptionEngine = engine
        currentMeeting = meeting
        currentMeetingSpeechLocale = speechLocale
        showNewMeetingSheet = false
        meetingStatus = .recording
        recordingDuration = 0
        audioChunks = []
        transcriptSegments = []
        resetForm()

        // 6. 启动计时器
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            Task { @MainActor in
                self.recordingDuration += 1
                self.syncLiveSpeakerAssignments()
                self.isListening = self.audioRecorder.isListening
            }
        }
        self.durationTimer = timer
        return nil
    }

    /// 停止录音，进入回顾模式
    func stopRecording() {
        guard !isFinishingRecording, let meeting = currentMeeting else { return }
        isFinishingRecording = true
        durationTimer?.invalidate()
        durationTimer = nil

        let recorder = audioRecorder
        let engine = recorder.transcriptionEngine
        let speechLocale = recorder.speechLocale
        Task { @MainActor in
            defer { isFinishingRecording = false }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    recorder.stopRecordingEngine()
                    // Handle queued audio frames on main before cutting and submitting the final chunk.
                    DispatchQueue.main.async { continuation.resume() }
                }
            }
            recorder.finalizeRecording()
            let recordedDuration = recorder.recordedDuration
            let duration = Int(recordedDuration)
            let audioDir = SettingsManager.shared.dataDirectory
            let audioPath = audioDir.appendingPathComponent("audio_\(meeting.id).wav").path

            safeUpdateStatus(id: meeting.id, status: .pendingDiarization, duration: duration)
            currentMeeting?.duration = duration
            currentMeeting?.audioPath = audioPath
            audioPlayer.duration = recordedDuration
            audioPlayer.currentTime = 0

            var hasUntranscribedSpeech = false
            if engine == .officialCloud {
                hasUntranscribedSpeech = await recorder.drainOfficialTranscription()
            }

            syncLiveSpeakerAssignments()
            liveDetectedContacts.removeAll()
            transcriptSegments = recorder.audioChunks.compactMap { chunk in
                let text = (chunk.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return TranscriptSegment(
                    id: chunk.id,
                    startTime: chunk.startTime,
                    endTime: chunk.endTime,
                    text: text,
                    speakerLabel: chunk.speakerLabel ?? "?",
                    contactId: chunk.contactId,
                    isFinal: true,
                    isManualEdit: chunk.isManualEdit
                )
            }

            audioChunks = []
            recorder.audioChunks = []
            guard let stoppedMeeting = currentMeeting, stoppedMeeting.id == meeting.id else { return }
            if engine == .officialCloud {
                if !transcriptSegments.isEmpty {
                    saveSegmentsToDatabase(meetingId: meeting.id)
                }
                await OfficialCloudTranscriptionService.shared.flushLiveSession()
            }
            meetingStatus = .reviewing
            if engine != .officialCloud {
                runOfflineTranscription(for: meeting.id, audioURL: stoppedMeeting.localAudioURL, chosenEngine: engine, speechLocale: speechLocale)
                return
            }
            currentMeeting?.status = .pendingDiarization
            if hasUntranscribedSpeech {
                errorAlert = usesEnglishInterface(SettingsManager.shared.langSetting)
                    ? "Some speech could not be transcribed. The recording and any completed text were saved."
                    : "部分语音未能转写。录音和已完成的文字均已保留。"
            }
            if !transcriptSegments.isEmpty {
                continueOfflineDiarization(
                    for: meeting.id,
                    audioURL: stoppedMeeting.localAudioURL,
                    hasUntranscribedSpeech: hasUntranscribedSpeech
                )
            } else if !hasUntranscribedSpeech {
                safeUpdateStatus(id: meeting.id, status: .completed)
                currentMeeting?.status = .completed
            }
        }
    }

    func recordingEngineUnavailableReason(_ engine: TranscriptionEngineType, localAvailability: Bool?) -> String? {
        Self.engineUnavailableReason(engine, localAvailability: localAvailability, quota: cloudQuota)
    }

    private static func engineUnavailableReason(_ engine: TranscriptionEngineType, localAvailability: Bool?, quota: StoreKitQuotaManager) -> String? {
        let english = usesEnglishInterface(SettingsManager.shared.langSetting)
        switch engine {
        case .officialCloud:
            return quota.recordingAvailability.unavailableReason(isEnglish: english)
        case .cloudModel:
            return TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady ? nil : loc("cloud_model_not_ready")
        case .localFunASR:
            guard let localAvailability else { return english ? "Checking language and permissions…" : "正在检查语言与权限…" }
            return localAvailability ? nil : (english ? "On-device recognition unavailable for this language or permission" : "所选语言或权限不支持端侧识别")
        }
    }

    private static func validateRecordingEngine(_ engine: TranscriptionEngineType, speechLocale: String, quota: StoreKitQuotaManager) async -> RecordingStartCheck {
        if engine == .localFunASR {
            guard await AppleSpeechService.shared.requestAuthorizationIfNeeded() else {
                return .unavailable(SpeechAnalyzerEngine.RecognitionError.permissionDenied.localizedDescription)
            }
            let available = await AppleSpeechService.shared.canTranscribeOnDevice(localeIdentifier: speechLocale)
            if let reason = engineUnavailableReason(engine, localAvailability: available, quota: quota) { return .unavailable(reason) }
        } else if engine == .officialCloud {
            let provider = await AuraNoteRegionRouter.shared.resolveOfficialProvider()
            let availability = await quota.verifyRecordingAccount()
            if let reason = availability.unavailableReason(isEnglish: usesEnglishInterface(SettingsManager.shared.langSetting)) { return .unavailable(reason) }
            if !SettingsManager.shared.hasOfficialCloudPrivacyConsent(for: provider) { return .needsConsent(provider) }
        } else if let reason = engineUnavailableReason(engine, localAvailability: nil, quota: quota) {
            return .unavailable(reason)
        }
        return .ready
    }

    func retryOfflineTranscription(for meetingId: String, audioURL: URL, engine: TranscriptionEngineType) {
        let speechLocale = currentMeetingSpeechLocale ?? SettingsManager.shared.appleSpeechLocale
        guard engine == .officialCloud else {
            runOfflineTranscription(for: meetingId, audioURL: audioURL, chosenEngine: engine, speechLocale: speechLocale)
            return
        }
        Task { @MainActor [weak self] in
            let provider = await AuraNoteRegionRouter.shared.resolveOfficialProvider()
            guard let self, self.currentMeeting?.id == meetingId else { return }
            if !SettingsManager.shared.hasOfficialCloudPrivacyConsent(for: provider) {
                self.isTranscribingOffline = false
            }
            SettingsManager.shared.ensureOfficialCloudConsent(
                provider: provider,
                onGranted: { [weak self] in
                    guard let self, self.currentMeeting?.id == meetingId else { return }
                    self.runOfflineTranscription(for: meetingId, audioURL: audioURL, chosenEngine: .officialCloud, speechLocale: speechLocale)
                },
                onSwitchToLocalOffline: { [weak self] in
                    guard let self, self.currentMeeting?.id == meetingId else { return }
                    self.runOfflineTranscription(for: meetingId, audioURL: audioURL, chosenEngine: .localFunASR, speechLocale: speechLocale)
                }
            )
        }
    }

    /// 仅继续声纹分离（不重新转写），用于已有转写结果但分离未完成/需重做的场景
    /// 任务句柄存入 `transcriptionTask`，退出会议时可取消并等待其结束后再释放声纹模型
    func continueOfflineDiarization(for meetingId: String, audioURL: URL, hasUntranscribedSpeech: Bool = false) {
        guard currentMeeting?.id == meetingId else { return }
        transcriptionTask?.cancel()
        AppLog.info("Voiceprint diarization started: meeting=\(meetingId)")
        safeUpdateStatus(id: meetingId, status: .processingLlm)
        isTranscribingOffline = true

        transcriptionTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try? await DiarizationService.shared.diarizeForAlignment(audioURL: audioURL)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, self.currentMeeting?.id == meetingId else { return }
            self.isTranscribingOffline = false

            guard !Task.isCancelled, let diarOutput = result, !diarOutput.segments.isEmpty else {
                AppLog.warn("Voiceprint diarization failed or cancelled: meeting=\(meetingId)")
                self.safeUpdateStatus(id: meetingId, status: .pendingDiarization)
                self.currentMeeting?.status = .pendingDiarization
                return
            }

            let speakerCount = Set(diarOutput.segments.map(\.speakerId)).count
            AppLog.info("Voiceprint diarization complete: \(speakerCount) speakers, \(diarOutput.segments.count) segments")
            let aligned = self.applyVoiceprintAttribution(
                to: self.transcriptSegments, diarization: diarOutput, meetingId: meetingId
            )
            self.transcriptSegments = aligned
            self.segmentCount = aligned.count
            self.offlineTotalSegments = aligned.count
            self.offlineProgressFraction = 1.0
            self.saveSegmentsToDatabase(meetingId: meetingId)
            let finished = DiarizationCompletionPolicy.isComplete(
                diarizationSucceeded: true, hasUntranscribedSpeech: hasUntranscribedSpeech
            )
            self.safeUpdateStatus(id: meetingId, status: finished ? .completed : .pendingDiarization)
            self.currentMeeting?.status = finished ? .completed : .pendingDiarization
            if finished {
                self.analysisCompletionMessage = loc("diarization_complete_msg")
            }
        }
    }

    /// 完成云端大模型离线转写收尾工作（发言人保留、参会人登记、状态变更与入库）
    @MainActor
    func finishCloudOfflineTranscription(
        meetingId: String,
        segments: [TranscriptSegment],
        priorSegments: [TranscriptSegment] = []
    ) {
        guard currentMeeting?.id == meetingId else { return }
        var aligned = segments.filter { !deletedTranscriptIDs.contains($0.id) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        aligned.sort { $0.startTime < $1.startTime }

        // 保留可能存在的用户手动修改的发言人
        let originalSegments = self.transcriptSegments
        aligned = SpeakerAlignmentService.restoreSpeakerEdits(
            in: aligned, from: originalSegments + priorSegments, globalRenames: [:]
        )

        // 注册参会人
        for seg in aligned {
            if !seg.speakerLabel.isEmpty && seg.speakerLabel != "?" && !seg.speakerLabel.hasPrefix("Speaker_") {
                self.addAttendee(seg.speakerLabel)
            }
        }

        self.transcriptSegments = aligned.filter { !$0.isPlaceholder }
        self.segmentCount = self.transcriptSegments.count
        self.offlineTotalSegments = self.transcriptSegments.count
        self.offlineProgressFraction = 1.0
        self.processedDiarizationDuration = self.totalAudioDuration

        let meetingDuration = self.totalAudioDuration > 0 ? Int(self.totalAudioDuration) : nil
        safeUpdateStatus(id: meetingId, status: .completed, duration: meetingDuration)
        if let d = meetingDuration {
            self.currentMeeting?.duration = d
        }
        self.currentMeeting?.status = .completed

        saveSegmentsToDatabase(meetingId: meetingId, segments: aligned)

        AppLog.info("[CloudASR] Offline transcription complete: \(aligned.count) segments generated")

        self.analysisCompletionMessage = speakerSummaryMessage(for: aligned)
    }

    private func runOfflineTranscription(
        for meetingId: String,
        audioURL: URL,
        chosenEngine: TranscriptionEngineType,
        speechLocale: String
    ) {
        // 选择引擎或等待云端授权期间，原录音可能已被移走。
        guard FileManager.default.isReadableFile(atPath: audioURL.path) else {
            errorAlert = loc("review_audio_missing")
            return
        }
        transcriptionTask?.cancel()
        currentMeetingSpeechLocale = speechLocale

        AppLog.info("Offline transcription + diarization started: meeting=\(meetingId)")
        safeUpdateStatus(id: meetingId, status: .processingLlm)
        isTranscribingOffline = true

        // 记录实时段，供离线完成后按发言时间恢复人工标注。
        let savedRealtimeSegments = self.transcriptSegments.filter { $0.isFinal && !$0.text.isEmpty }

        // 使用实时段作为初始显示基础（保留已有的文本和声纹人标签），
        // 仅在实时段未覆盖的时间区域填充占位段
        //
        // 注意：来自录音流程的 transcriptSegments 标记为「realtime」，重新分析时保留
        // 以便声纹标签恢复。但如果是从数据库加载的已完成分析结果，清空重建占位段，
        // 避免 UI 显示旧结果导致「点击重新分析后立即完成」的错觉
        let realtimeSegs = savedRealtimeSegments.sorted { $0.startTime < $1.startTime }
        let totalDuration = Double(currentMeeting?.duration ?? 0)
        let isRerun = (currentMeeting?.status == .completed || currentMeeting?.status == .pendingDiarization)
        let hasRealtimeSegments = !realtimeSegs.isEmpty

        if hasRealtimeSegments && !isRerun {
            // 实时录音刚结束场景：保留实时转写段 + 间隙占位段
            let estimatedTotal = max(realtimeSegs.count, max(1, Int(ceil(totalDuration / 3.0))))
            self.offlineTotalSegments = estimatedTotal

            var displaySegments: [TranscriptSegment] = realtimeSegs
            if totalDuration > 0 {
                // 在实时段之间的间隙和末尾填充占位段
                var cursor: Double = 0
                var placeholderIdx = 0
                for seg in realtimeSegs {
                    if seg.startTime > cursor + 0.3 {
                        let gapCount = max(1, Int(ceil((seg.startTime - cursor) / 3.0)))
                        for i in 0..<gapCount {
                            let pStart = cursor + Double(i) * (seg.startTime - cursor) / Double(gapCount)
                            let pEnd = cursor + Double(i + 1) * (seg.startTime - cursor) / Double(gapCount)
                            displaySegments.append(TranscriptSegment(
                                id: "placeholder_seed_\(meetingId)_\(placeholderIdx)",
                                startTime: pStart, endTime: pEnd,
                                text: "", speakerLabel: "?",
                                isFinal: true, isPlaceholder: true
                            ))
                            placeholderIdx += 1
                        }
                    }
                    cursor = max(cursor, seg.endTime)
                }
                // 末尾填充
                if cursor < totalDuration - 0.3 {
                    let remaining = totalDuration - cursor
                    let extraCount = max(1, Int(ceil(remaining / 3.0)))
                    for i in 0..<extraCount {
                        let pStart = cursor + Double(i) * remaining / Double(extraCount)
                        let pEnd = cursor + Double(i + 1) * remaining / Double(extraCount)
                        displaySegments.append(TranscriptSegment(
                            id: "placeholder_seed_\(meetingId)_\(placeholderIdx)",
                            startTime: pStart, endTime: min(totalDuration, pEnd),
                            text: "", speakerLabel: "?",
                            isFinal: true, isPlaceholder: true
                        ))
                        placeholderIdx += 1
                    }
                }
            }
            // 若没有任何实时段，至少保证一个占位段
            if displaySegments.isEmpty {
                displaySegments.append(TranscriptSegment(
                    id: "placeholder_seed_\(meetingId)_0",
                    startTime: 0, endTime: max(1, totalDuration),
                    text: "", speakerLabel: "?",
                    isFinal: true, isPlaceholder: true
                ))
            }
            displaySegments.sort { $0.startTime < $1.startTime }
            self.transcriptSegments = displaySegments
            self.segmentCount = 0  // 重新分析时段数从 0 起步重新累加
        } else if hasRealtimeSegments && isRerun {
            // 重新分析场景：不在 UI 显示占位符，只设置进度标记
            // 后台分析完成后，consumerTask 会逐步加入段；占位段会导致用户看到 0:00 的空气泡
            self.offlineTotalSegments = 0
            self.transcriptSegments = []
            self.segmentCount = 0
        } else {
            // 导入音频场景：不预建占位段，产出逐步追加显示
            self.offlineTotalSegments = 0
            self.transcriptSegments = []
            self.segmentCount = 0
        }
        self.offlineProgressFraction = 0
        self.processedDiarizationDuration = 0
        if let m = self.currentMeeting, m.duration > 0 {
            self.totalAudioDuration = Double(m.duration)
        } else {
            self.totalAudioDuration = 0
        }

        // 消费者累积的真实段（与占位段分开管理）
        // var consumerRealSegments: [TranscriptSegment] = []

        // 消息通道：后台生产 → 前台消费
        let segmentQueue = DispatchQueue(label: "segment.q")
        var pendingChunks: [[TranscriptSegment]] = []

        // 使用 actor 安全共享声纹分离结果，替代 UnsafeMutablePointer
        let sharedState = DiarSharedState()

        // 前台消费者：每 0.3s 批量读取，如有声纹分离结果则即时对齐
        let consumerTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            var saveCounter = 0
            while !Task.isCancelled {
                var batch: [TranscriptSegment] = []
                segmentQueue.sync { batch = pendingChunks.flatMap { $0 }; pendingChunks = [] }
                batch = SpeakerAlignmentService.restoreSpeakerEdits(
                    in: batch, from: savedRealtimeSegments, globalRenames: [:]
                )
                // 无论是否有新 Whisper 段，始终检查声纹分离结果并对齐标签
                let diarSegments = await sharedState.getDiarSegments()
                let speakerMap = await sharedState.getSpeakerMap()
                guard !Task.isCancelled, self.currentMeeting?.id == meetingId else { return }
                batch.removeAll { self.deletedTranscriptIDs.contains($0.id) }
                let existingReal = self.transcriptSegments.filter { !$0.isPlaceholder }
                if let diar = diarSegments, !diar.isEmpty {
                    let diarSpeakerCount = Set(diar.map(\.speakerId)).count
                    let hasUnlabeled = existingReal.contains { $0.speakerLabel.hasPrefix("Speaker_") || $0.speakerLabel == "?" }
                    if hasUnlabeled || !batch.isEmpty {
                        if !batch.isEmpty {
                            AppLog.info("[Consumer] aligning \(existingReal.count) existing + \(batch.count) new segments with \(diar.count) diar segments (\(diarSpeakerCount) speakers)")
                        } else if hasUnlabeled {
                            AppLog.info("[Consumer] retro-aligning \(existingReal.count) unlabeled segments with \(diar.count) diar segments (\(diarSpeakerCount) speakers)")
                        }
                        var allReal = existingReal
                        // 合并新到达的段
                        for seg in batch where !allReal.contains(where: { $0.id == seg.id }) {
                            if !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                allReal.append(seg)
                            }
                        }
                        allReal.sort { $0.startTime < $1.startTime }

                        var customLabels: [String: (label: String, contactId: String?)] = [:]
                        for seg in allReal {
                            let namedCloudSpeaker = chosenEngine != .localFunASR && !seg.speakerLabel.isEmpty
                                && !seg.speakerLabel.hasPrefix("Speaker_") && seg.speakerLabel != "?"
                            if seg.isManualEdit || namedCloudSpeaker {
                                customLabels[seg.id] = (seg.speakerLabel, seg.contactId)
                            }
                        }
                        // 正确做法：使用时间轴重叠度进行对齐，而不是按索引强行映射
                        // 处理中的声纹结果尚未覆盖整场录音，使用非最终对齐，避免把暂未覆盖的句段清成 "?"
                        let aligned = SpeakerAlignmentService.align(transcripts: allReal, diarization: diar, isFinal: false)
                        var finalAligned = aligned
                        if !customLabels.isEmpty {
                            finalAligned = aligned.map { seg in
                                var s = seg
                                if let saved = customLabels[seg.id] {
                                    s.speakerLabel = saved.label
                                    s.contactId = saved.contactId
                                }
                                return s
                            }
                        }
                        if let autoMap = speakerMap, !autoMap.isEmpty {
                            finalAligned = finalAligned.map { seg in
                                var s = seg
                                if !s.isManualEdit, let match = autoMap[seg.speakerLabel] {
                                    s.speakerLabel = match.name
                                    s.contactId = match.contactId
                                }
                                return s
                            }
                            // 仅更新显示；参会人登记与声纹持久化在最终收尾时统一执行
                        }

                        // 重建显示列表
                        if self.offlineTotalSegments > 0 {
                            let needed = max(0, self.offlineTotalSegments - finalAligned.count)
                            let fillPlaceholders: [TranscriptSegment] = (0..<needed).map { i in
                                TranscriptSegment(
                                    id: "placeholder_fill_\(meetingId)_\(i)",
                                    startTime: 0, endTime: 0,
                                    text: "", speakerLabel: "?",
                                    isFinal: true, isPlaceholder: true
                                )
                            }
                            self.transcriptSegments = finalAligned + fillPlaceholders
                        } else {
                            self.transcriptSegments = finalAligned
                        }
                        self.segmentCount = max(self.segmentCount, finalAligned.count)
                    }
                } else if !batch.isEmpty {
                    // 声纹分离尚未就绪：仅更新显示（无标签）
                    var allReal = existingReal
                    for seg in batch where !allReal.contains(where: { $0.id == seg.id }) {
                        if !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            allReal.append(seg)
                        }
                    }
                    allReal.sort { $0.startTime < $1.startTime }
                    if self.offlineTotalSegments > 0 {
                        let needed = max(0, self.offlineTotalSegments - allReal.count)
                        let fillPlaceholders: [TranscriptSegment] = (0..<needed).map { i in
                            TranscriptSegment(
                                id: "placeholder_fill_\(meetingId)_\(i)",
                                startTime: 0, endTime: 0,
                                text: "", speakerLabel: "?",
                                isFinal: true, isPlaceholder: true
                            )
                        }
                        self.transcriptSegments = allReal + fillPlaceholders
                    } else {
                        self.transcriptSegments = allReal
                    }
                    self.segmentCount = max(self.segmentCount, allReal.count)
                }
                // 基于声纹分离进度实时更新百分比（processedDiarizationDuration 由 onProgress 回调持续驱动）
                if self.totalAudioDuration > 0 {
                    self.offlineProgressFraction = min(self.processedDiarizationDuration / self.totalAudioDuration, 0.99)
                }
                // 每 10 次循环（~3秒）保存中间结果到数据库
                saveCounter += 1
                let realOnly = self.transcriptSegments.filter { !$0.isPlaceholder }
                if saveCounter % 10 == 0 && !isRerun && !realOnly.isEmpty {
                    // 在当前消费者内写完，避免延迟的临时标签覆盖最终结果。
                    self.saveSegmentsToDatabase(meetingId: meetingId, segments: realOnly)
                }
                try? await Task.sleep(nanoseconds: UInt64(SettingsManager.shared.consumerPollInterval * 1_000_000_000))
                if !self.isTranscribingOffline {
                    // 分析已结束，清理所有残留占位段（停顿/静默区域无实际讲话内容）
                    self.transcriptSegments = self.transcriptSegments.filter { !$0.isPlaceholder }
                    break
                }
            }
        }

        // 提前在主线程组装热词，供离线转写后台管线使用
        let hotwordCats = self.currentMeeting?.hotwordCategories?.components(separatedBy: ",") ?? []
        let industryHws = HotwordPresetsManager.shared.getWords(for: hotwordCats)
        let customHws = hotwordCats.contains("__custom__") ? SettingsManager.shared.hotwords : ""
        let finalHotwords = [industryHws, customHws, recordingAttendees.joined(separator: "\n")].filter { !$0.isEmpty }.joined(separator: "\n")

        let contactNames = self.databaseManager.fetchAllContacts().map(\.name)

        // 后台生产者
        transcriptionTask = Task.detached { [weak self, meetingId, audioURL, finalHotwords, contactNames] in
            guard let self = self else { return }
            defer {
                consumerTask.cancel()
                Task { @MainActor [weak self] in
                    guard let self, self.currentMeeting?.id == meetingId else { return }
                    self.transcriptSegments.removeAll(where: \.isPlaceholder)
                    self.isTranscribingOffline = false
                    self.processedDiarizationDuration = self.totalAudioDuration
                    self.offlineProgressFraction = 1.0
                }
            }

            do {
                let activeEngine = chosenEngine

                // ═══ 分支 0：官方云端高精转写（消耗时长包：国内百炼 Qwen-Audio 3.1 + 本地声纹对齐 / 海外 Google Gemini） ═══
                if activeEngine == .officialCloud {
                    let provider = await AuraNoteRegionRouter.shared.resolveOfficialProvider()
                    AppLog.info("[Analysis] Running offline analysis with Official Cloud (\(provider.rawValue))")

                    let samples = try await DiarizationService.shared.loadAudioSamples(audioURL)
                    let sampleRate = 16000
                    let totalDur = Double(samples.count) / Double(sampleRate)
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        if self.totalAudioDuration <= 0 {
                            self.totalAudioDuration = totalDur
                        }
                    }

                    // 官方云端（国内百炼 Qwen 3.1 / 海外 Microsoft MAI-Transcribe-2.5）均输出字词时间戳与说话人切分，并行执行本地 Pyannote + ERes2Net 声纹提取，实现「云端旗舰识别率 + 本地 512 维声纹认人」
                    async let localDiarTask: DiarizationOutput? = try? await DiarizationService.shared.diarizeForAlignment(
                        audioURL: audioURL,
                        samples: samples
                    )

                    try Task.checkCancellation()
                    var officialSegments = try await OfficialCloudTranscriptionService.shared.transcribeOfflineAudio(
                        samples: samples,
                        sampleRate: sampleRate,
                        meetingId: meetingId,
                        hotwords: customHws,
                        onProgress: { [weak self] progress, processedSec, _ in
                            Task { @MainActor [weak self] in
                                guard let self = self else { return }
                                self.processedDiarizationDuration = processedSec
                                self.offlineProgressFraction = progress
                            }
                        },
                        onSegmentsChunk: { segments in
                            segmentQueue.sync {
                                pendingChunks.append(segments)
                            }
                        }
                    )

                    guard !officialSegments.isEmpty else { throw RecorderError.noSpeechTranscript }
                    if let diarOutput = await localDiarTask, !diarOutput.segments.isEmpty {
                        let cloudSegments = officialSegments
                        officialSegments = await MainActor.run { [weak self] in
                            self?.applyVoiceprintAttribution(to: cloudSegments, diarization: diarOutput, meetingId: meetingId) ?? cloudSegments
                        }
                    }

                    consumerTask.cancel()
                    await consumerTask.value
                    try Task.checkCancellation()
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.finishCloudOfflineTranscription(
                            meetingId: meetingId,
                            segments: officialSegments, priorSegments: savedRealtimeSegments
                        )
                    }
                    return
                }

                let cloudModelConfig = TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel()
                if activeEngine == .cloudModel && cloudModelConfig == nil {
                    throw RecorderError.cloudModelUnavailable
                }
                let isCloudActive = activeEngine == .cloudModel

                // ═══ 分支 1：云端大模型离线端到端转写与角色分离 ═══
                if isCloudActive, let (cloudModel, apiKey) = cloudModelConfig {
                    AppLog.info("[Analysis] Running offline analysis with Cloud Model: \(cloudModel.name)")

                    let samples = try await DiarizationService.shared.loadAudioSamples(audioURL)
                    let sampleRate = 16000
                    let totalDur = Double(samples.count) / Double(sampleRate)
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        if self.totalAudioDuration <= 0 {
                            self.totalAudioDuration = totalDur
                        }
                    }

                    // 与官方云端一致：云端负责文字，本地 Pyannote + ERes2Net 并行负责说话人。
                    // 云端按窗口独立编号的匿名说话人跨窗口不可比，必须由全局声纹聚类统一。
                    async let localDiarTask: DiarizationOutput? = try? await DiarizationService.shared.diarizeForAlignment(
                        audioURL: audioURL,
                        samples: samples
                    )

                    let boundaries: [SpeakerTurnBoundary]
                    if CloudTranscriptionService.requiresSpeakerPartition(for: cloudModel) {
                        boundaries = await localDiarTask?.turnBoundaries ?? []
                    } else {
                        boundaries = []
                    }
                    try Task.checkCancellation()
                    var cloudSegments = try await CloudTranscriptionService.shared.transcribeOfflineAudio(
                        samples: samples,
                        sampleRate: sampleRate,
                        meetingId: meetingId,
                        contextSpeakers: contactNames,
                        model: cloudModel,
                        apiKey: apiKey,
                        speakerBoundaries: boundaries,
                        onProgress: { [weak self] progress, processedSec, totalSec in
                            Task { @MainActor [weak self] in
                                guard let self = self else { return }
                                self.processedDiarizationDuration = processedSec
                                self.offlineProgressFraction = progress
                            }
                        },
                        onSegmentsChunk: { segments in
                            segmentQueue.sync {
                                pendingChunks.append(segments)
                            }
                        }
                    )

                    guard !cloudSegments.isEmpty else { throw RecorderError.noSpeechTranscript }
                    if let diarOutput = await localDiarTask, !diarOutput.segments.isEmpty {
                        let transcribed = cloudSegments
                        cloudSegments = await MainActor.run { [weak self] in
                            self?.applyVoiceprintAttribution(to: transcribed, diarization: diarOutput, meetingId: meetingId) ?? transcribed
                        }
                    } else {
                        AppLog.warn("[CloudASR] Local voiceprint diarization unavailable; keeping provider speaker labels")
                    }

                    consumerTask.cancel()
                    await consumerTask.value
                    try Task.checkCancellation()

                    let finalCloudSegments = cloudSegments
                    await MainActor.run { [weak self] in
                        guard let self = self else { return }
                        self.finishCloudOfflineTranscription(
                            meetingId: meetingId,
                            segments: finalCloudSegments, priorSegments: savedRealtimeSegments
                        )
                    }
                    return
                }

                // ═══ 分支 2：本地 Apple 原生语音引擎 + Pyannote/ERes2Net 优化声纹分离模式 ═══
                AppLog.info("[Analysis] Running offline analysis with Apple Native Speech + optimized diarization")
                guard await AppleSpeechService.shared.requestAuthorizationIfNeeded() else {
                    throw SpeechAnalyzerEngine.RecognitionError.permissionDenied
                }
                guard await AppleSpeechService.shared.canTranscribeOnDevice(localeIdentifier: speechLocale) else {
                    throw SpeechAnalyzerEngine.RecognitionError.unavailableLocale
                }
                let localeId = speechLocale
                try Task.checkCancellation()

                // ═══ 转写与声纹解耦：Apple 原生识别按自然停顿切句，声纹分离独立并行，结束后统一对齐 ═══
                // 保留切片内的词时间，供转写完成后与换人点对齐。
                AppLog.info("[Diar+AppleSpeech] Starting decoupled native transcription and voiceprint diarization...")

                let samples = try await DiarizationService.shared.loadAudioSamples(audioURL)
                let sampleRate = 16000
                let sentenceSlices = SpeechSliceCutter.intervals(samples: samples, sampleRate: sampleRate, options: .localSentence)
                AppLog.info("[AppleSpeech] \(sentenceSlices.count) natural speech slices prepared")

                nonisolated(unsafe) var collectedSegments: [TranscriptSegment] = []
                let transcriptionWorker = Task.detached { [samples, sampleRate, localeId, finalHotwords, sentenceSlices] in
                    _ = await AppleSpeechService.shared.transcribeDiarizedSegments(
                        allSamples: samples,
                        sampleRate: sampleRate,
                        segments: sentenceSlices.map { ("?", $0.start, $0.end) },
                        localeIdentifier: localeId,
                        hotwords: finalHotwords,
                        onSegmentComplete: { _, startTime, endTime, output, _, _ in
                            guard !output.text.isEmpty else { return }
                            let segment = TranscriptSegment(
                                id: UUID().uuidString,
                                startTime: startTime,
                                endTime: endTime,
                                text: output.text,
                                speakerLabel: "?",
                                contactId: nil,
                                isFinal: true,
                                tokenTimestamps: output.wordTiming?.starts,
                                lastTokenDuration: output.wordTiming?.lastDuration ?? 0
                            )
                            segmentQueue.sync {
                                collectedSegments.append(segment)
                                pendingChunks.append([segment])
                            }
                        }
                    )
                }

                // 增量阶段只匹配通讯录联系人用于临时显示；父会议名字在最终收尾时统一解析
                let interimProfiles = await MainActor.run { [weak self] in
                    (self.map { $0.voiceprintProfiles(for: $0.currentMeeting) } ?? []).filter { $0.sourceType == .contact }
                }
                var diarOutput: DiarizationOutput?
                do {
                    diarOutput = try await DiarizationService.shared.diarizeWithEmbeddings(
                        samples: samples,
                        audioURL: audioURL,
                        onProgress: { [weak self] progress in
                            Task { @MainActor [weak self] in
                                self?.processedDiarizationDuration = Double(progress) * (self?.totalAudioDuration ?? 0)
                            }
                        },
                        onIncrementalResult: { segments, embeddings in
                            // 只更新临时分离结果与匹配表，由消费者每轮从匿名标签重新派生显示名，不直接改写已显示句段
                            let matches = SpeakerMatcher.match(embeddings: embeddings, against: interimProfiles)
                            var autoMap: [String: (name: String, contactId: String)] = [:]
                            for (speakerId, match) in matches.highConfidence {
                                autoMap[speakerId] = (name: match.name, contactId: match.contactId)
                            }
                            await sharedState.setDiarization(segments, embeddings: embeddings)
                            await sharedState.setSpeakerMap(autoMap)
                        }
                    )
                } catch is CancellationError {
                    transcriptionWorker.cancel()
                    await transcriptionWorker.value
                    throw CancellationError()
                } catch {
                    AppLog.warn("[Diar] Diarization failed: \(error.localizedDescription); transcript is kept without speakers")
                }
                await transcriptionWorker.value

                let speakerCount = Set(diarOutput?.segments.map(\.speakerId) ?? []).count
                AppLog.info("[Diar] Hybrid diarization complete: \(diarOutput?.segments.count ?? 0) diar segments, \(speakerCount) speakers")

                let finalSegments = segmentQueue.sync { collectedSegments }
                    .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .sorted { $0.startTime < $1.startTime }
                AppLog.info("[AppleSpeech] Transcription complete: \(finalSegments.count) sentences generated")

                consumerTask.cancel()
                await consumerTask.value
                try Task.checkCancellation()
                guard !finalSegments.isEmpty else { throw RecorderError.noSpeechTranscript }

                let finalDiarOutput = diarOutput
                await MainActor.run { [weak self] in
                    guard let self, self.currentMeeting?.id == meetingId else { return }
                    // 先按时间恢复用户手动指定的说话人，再做声纹归属（归属会跳过手动句段）
                    let restored = SpeakerAlignmentService.restoreSpeakerEdits(
                        in: finalSegments.filter { !self.deletedTranscriptIDs.contains($0.id) },
                        from: self.transcriptSegments + savedRealtimeSegments,
                        globalRenames: [:]
                    )
                    let diarizationSucceeded = finalDiarOutput.map { !$0.segments.isEmpty } ?? false
                    let aligned = diarizationSucceeded
                        ? self.applyVoiceprintAttribution(to: restored, diarization: finalDiarOutput!, meetingId: meetingId)
                        : restored

                    self.transcriptSegments = aligned.filter { !$0.isPlaceholder }
                    self.segmentCount = self.transcriptSegments.count
                    self.offlineTotalSegments = self.transcriptSegments.count
                    self.offlineProgressFraction = 1.0

                    self.saveSegmentsToDatabase(meetingId: meetingId, segments: aligned)
                    let finished = DiarizationCompletionPolicy.isComplete(
                        diarizationSucceeded: diarizationSucceeded, hasUntranscribedSpeech: false
                    )
                    self.safeUpdateStatus(id: meetingId, status: finished ? .completed : .pendingDiarization)
                    self.currentMeeting?.status = finished ? .completed : .pendingDiarization
                    AppLog.info("Offline transcription + diarization complete: \(aligned.count) segments, diarization=\(diarizationSucceeded)")
                    self.analysisCompletionMessage = self.speakerSummaryMessage(for: aligned)
                }
            } catch is CancellationError {
                AppLog.warn("Offline transcription cancelled: meeting=\(meetingId)")
                await MainActor.run {
                    self.safeUpdateStatus(id: meetingId, status: .pendingDiarization)
                }
            } catch {
                consumerTask.cancel()
                await consumerTask.value
                let activeEngine = chosenEngine
                if let quotaErr = error as? CloudQuotaError, quotaErr.isQuotaExceeded {
                    await MainActor.run {
                        StoreKitQuotaManager.shared.showQuotaStoreSheet = true
                    }
                }
                let isCloudActive = (activeEngine == .officialCloud)
                    || ((activeEngine == .cloudModel) && (TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel() != nil))
                let errorTitle: String
                if activeEngine == .officialCloud {
                    errorTitle = "官方云端语音转写中断"
                } else if isCloudActive {
                    errorTitle = "BYOK 云端语音转写失败\n请检查网络连接、网络代理或 API-KEY 配置"
                } else {
                    errorTitle = loc("err_offline_transcribe_failed")
                }

                let pending = segmentQueue.sync {
                    let segments = pendingChunks.flatMap { $0 }
                    pendingChunks.removeAll()
                    return segments
                }
                await MainActor.run {
                    guard self.currentMeeting?.id == meetingId else { return }
                    let retained: [TranscriptSegment]
                    if isRerun && !savedRealtimeSegments.isEmpty {
                        retained = SpeakerAlignmentService.restoreSpeakerEdits(
                            in: savedRealtimeSegments.filter { !self.deletedTranscriptIDs.contains($0.id) }, from: self.transcriptSegments, globalRenames: [:]
                        )
                    } else {
                        var existing = Set(self.transcriptSegments.map(\.id))
                        retained = (self.transcriptSegments + pending.filter { existing.insert($0.id).inserted })
                            .filter { !$0.isPlaceholder && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            .sorted { $0.startTime < $1.startTime }
                    }
                    self.transcriptSegments = retained
                    self.segmentCount = retained.count
                    self.saveSegmentsToDatabase(meetingId: meetingId, segments: retained)
                    self.safeUpdateStatus(id: meetingId, status: .pendingDiarization)
                    self.currentMeeting?.status = .pendingDiarization
                    self.errorAlert = "\(errorTitle)\n\n\(error.localizedDescription)"
                }
            }
        }
    }

    /// 从音频文件元数据提取录制日期
    /// 支持: WAV(BWF bext) / M4A(QuickTime) / MP3(ID3v2) / FLAC(Vorbis Comment)
    nonisolated func extractAudioRecordingDate(from url: URL) async -> Date? {
        // 0) WAV: 优先尝试 BWF bext chunk 二进制解析（AVAsset 不暴露 bext）
        if url.pathExtension.lowercased() == "wav",
           let bwfDate = extractBWFOriginationDate(from: url) {
            return bwfDate
        }

        let asset = AVAsset(url: url)

        // 1) 通用元数据（commonMetadata 比 metadata 更可靠）
        if let commonMetadata = try? await asset.load(.commonMetadata) {
            for item in commonMetadata {
                if item.commonKey == .commonKeyCreationDate,
                   let date = try? await item.load(.dateValue) {
                    AppLog.info("[Import] 从 commonMetadata.creationDate 提取到录制时间: \(date)")
                    return date
                }
            }
        }

        // 2) 遍历所有可用元数据格式（不假定固定格式名）
        if let allFormats = try? await asset.load(.availableMetadataFormats) {
            for format in allFormats {
                let items = try? await asset.loadMetadata(for: format)
                for item in items ?? [] {
                    // 按 commonKey 匹配
                    if item.commonKey == .commonKeyCreationDate,
                       let date = try? await item.load(.dateValue) {
                        AppLog.info("[Import] 从格式 \(format) 的 creationDate 提取到录制时间: \(date)")
                        return date
                    }
                    // 按 key 字符串匹配录制时间键名
                    let keyStr = (item.key as? String) ?? ""
                    let lowerKey = keyStr.lowercased()
                    // QuickTime / iTunes / 通用
                    if lowerKey.hasPrefix("creationdate") || lowerKey.hasPrefix("creation_date")
                        || lowerKey.contains("recordingdate") || lowerKey.contains("recording_date")
                        || lowerKey.contains("recordeddate") || lowerKey.contains("recorded_date")
                        || keyStr == "©day" || keyStr == "date"
                        // ID3v2: TDRC(RecordingTime), TDAT(Date), TYER(Year), TDRL(ReleaseTime)
                        || lowerKey == "tdrc" || lowerKey == "tdat"
                        || lowerKey == "tyer" || lowerKey == "tdrl"
                        // Vorbis Comment (FLAC): DATE, YEAR, DATE_RECORDED, RECORDING_DATE
                        || lowerKey == "date" || lowerKey == "year"
                        || lowerKey == "date_recorded" || lowerKey == "recording_date" {
                        if let date = try? await item.load(.dateValue) {
                            AppLog.info("[Import] 从格式 \(format) key=\(keyStr) 提取到录制时间: \(date)")
                            return date
                        }
                        // 有些元数据把日期存为字符串
                        if let dateStr = try? await item.load(.stringValue) {
                            AppLog.info("[Import] 从格式 \(format) key=\(keyStr) 得到字符串: \(dateStr)")
                            if let parsed = parseDateString(dateStr) {
                                AppLog.info("[Import] 字符串解析为日期: \(parsed)")
                                return parsed
                            }
                        }
                    }
                }
            }
        }

        // 3) 元数据无录制日期，兜底用文件系统创建日期
        if let attrs = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]),
           let creationDate = attrs.creationDate {
            AppLog.info("[Import] 元数据无录制时间，使用文件系统创建日期: \(creationDate)")
            return creationDate
        }

        return nil
    }

    /// 尝试将常见日期字符串格式解析为 Date
    nonisolated private func parseDateString(_ s: String) -> Date? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // ISO 8601 全格式
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: trimmed) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        iso.formatOptions = [.withFullDate]
        if let d = iso.date(from: trimmed) { return d }
        // 常见自定义格式
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd HH:mm:ss",
                     "yyyy-MM-dd'T'HH:mm:ss", "yyyy/MM/dd HH:mm:ss",
                     "yyyy-MM-dd", "MM/dd/yyyy", "dd/MM/yyyy"] {
            df.dateFormat = fmt
            if let d = df.date(from: trimmed) { return d }
        }
        return nil
    }

    /// 从 BWF/WAV 的 bext chunk 解析录制日期 (Broadcast Wave Format)
    /// bext 是 RIFF/WAV 的可选扩展 chunk，存储 OriginationDate("yyyy-mm-dd") + OriginationTime("hh-mm-ss")
    nonisolated private func extractBWFOriginationDate(from url: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // 读取 RIFF 头: "RIFF"(4) + fileSize(4) + "WAVE"(4)
        guard let riffHeader = try? handle.read(upToCount: 12),
              riffHeader.count == 12,
              String(data: riffHeader[0..<4], encoding: .ascii) == "RIFF",
              String(data: riffHeader[8..<12], encoding: .ascii) == "WAVE" else {
            return nil
        }

        // 扫描 chunk，找到 "bext"
        while !Task.isCancelled {
            guard let chunkHeader = try? handle.read(upToCount: 8),
                  chunkHeader.count == 8 else { break }
            let chunkID = String(data: chunkHeader[0..<4], encoding: .ascii) ?? ""
            let chunkSize = chunkHeader.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }

            if chunkID == "bext" {
                // bext 固定字段起始偏移:
                // Description(256) + Originator(32) + OriginatorRef(32) = 320
                // OriginationDate: offset 320, 10 bytes ("yyyy-mm-dd")
                // OriginationTime: offset 330, 8 bytes ("hh-mm-ss")
                guard chunkSize >= 602,
                      let bextData = try? handle.read(upToCount: 338),
                      bextData.count >= 338 else { return nil }

                let dateStr = String(data: bextData[320..<330], encoding: .utf8)?.trimmingCharacters(in: .whitespaces) ?? ""
                let timeStr = String(data: bextData[330..<338], encoding: .utf8)?.trimmingCharacters(in: .whitespaces) ?? ""

                // OriginationDate: "yyyy-mm-dd", OriginationTime: "hh-mm-ss" 或 "hh:mm:ss"
                let timeNormalized = timeStr.replacingOccurrences(of: "-", with: ":")
                let combined = "\(dateStr)T\(timeNormalized)"

                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
                if let date = df.date(from: combined) {
                    AppLog.info("[Import] 从 BWF bext chunk 提取到录制时间: \(date) (日期=\(dateStr) 时间=\(timeStr))")
                    return date
                }
                // 只有日期没有时间时，用 00:00:00
                df.dateFormat = "yyyy-MM-dd"
                if let date = df.date(from: dateStr) {
                    AppLog.info("[Import] 从 BWF bext chunk 提取到录制日期(无时间): \(date)")
                    return date
                }
                return nil
            }

            // 跳过非 bext chunk (chunk 大小按偶数对齐)
            let skipSize = Int(chunkSize) + (Int(chunkSize) % 2)
            do { try handle.seek(toOffset: handle.offset() + UInt64(skipSize)) }
            catch { break }
        }

        return nil
    }

    static let importableAudioExtensions = ["wav", "mp3", "m4a", "aac", "flac", "ogg", "caf"]

    private nonisolated static func copyImportedAudio(from source: URL, to destination: URL) async throws -> Int {
        try FileManager.default.copyItem(at: source, to: destination)
        try Task.checkCancellation()
        let seconds = try? await AVURLAsset(url: destination).load(.duration).seconds
        guard let seconds, seconds.isFinite, seconds > 0 else { return 0 }
        return Int(min(seconds, Double(Int32.max)))
    }

    func importAudioFile(
        from sourceURL: URL,
        title: String?,
        location: String?,
        engine: TranscriptionEngineType,
        speechLocale: String,
        createdAt: Date? = nil,
        onConsentRequired: ((OfficialCloudProvider) -> Void)? = nil
    ) async -> Bool {
        guard canBeginRecording else { return false }
        isStartingRecording = true
        defer { isStartingRecording = false }
        switch await recordingStart.checkEngine(engine, speechLocale) {
        case .unavailable(let reason): errorAlert = reason; return false
        case .needsConsent(let provider): onConsentRequired?(provider); return false
        case .ready: break
        }
        guard !Task.isCancelled, meetingStatus == .idle else { return false }
        let meetingId = UUID().uuidString
        let ext = sourceURL.pathExtension.lowercased()
        guard Self.importableAudioExtensions.contains(ext) else {
            errorAlert = "\(loc("err_unsupported_audio_format")): .\(ext)"
            return false
        }

        let destURL = recordingStart.audioDirectory().appendingPathComponent("audio_\(meetingId).\(ext)")
        let audioDuration: Int
        var accepted = false
        defer {
            if !accepted, FileManager.default.fileExists(atPath: destURL.path) {
                do { try FileManager.default.removeItem(at: destURL) }
                catch { AppLog.warn("Could not remove incomplete import: \(error.localizedDescription)") }
            }
        }
        do {
            audioDuration = try await Self.copyImportedAudio(from: sourceURL, to: destURL)
        } catch is CancellationError {
            return false
        } catch {
            errorAlert = "\(loc("err_file_copy_failed")): \(error.localizedDescription)"
            return false
        }
        guard !Task.isCancelled, meetingStatus == .idle else { return false }

        let fileBaseName = sourceURL.deletingPathExtension().lastPathComponent
        let meetingTitle = title ?? "\(fileBaseName) \(formattedDate)"
        let meetingDate = createdAt ?? formCreatedAt

        var parentId: String? = nil
        if shouldExtendLastMeeting {
            parentId = selectedParentMeetingId
        }

        var meeting = Meeting(
            id: meetingId,
            parentMeetingId: parentId,
            title: meetingTitle,
            location: location ?? loc("external_import"),
            audioPath: destURL.path,
            duration: audioDuration,
            status: .pendingDiarization,
            summary: nil,
            createdAt: meetingDate,
            updatedAt: meetingDate,
            attendees: formAttendees.isEmpty ? nil : MeetingAttendees.store(MeetingAttendees.names(in: formAttendees))
        )
        meeting.hotwordCategories = formHotwordCategories.isEmpty ? nil : formHotwordCategories.sorted().joined(separator: ",")

        do {
            try databaseManager.createMeeting(meeting)
        } catch {
            errorAlert = "\(loc("err_create_meeting_failed")): \(error.localizedDescription)"
            return false
        }

        accepted = true
        SettingsManager.shared.sessionTranscriptionEngine = engine
        currentMeeting = meeting
        currentMeetingSpeechLocale = speechLocale
        audioPlayer.duration = TimeInterval(audioDuration)
        audioPlayer.currentTime = 0
        transcriptSegments = []
        segmentCount = 0
        offlineTotalSegments = 0
        offlineProgressFraction = 0
        meetingStatus = .reviewing

        recordingStart.transcribeImport(self, meetingId, destURL, engine, speechLocale)
        return true
    }

    /// 更新当前会议的元数据并写入数据库 (非模态修改用)
    /// 注意：对于声纹分析自动识别的新发言人（Speaker_前缀），仅创建内存 Contact，不立即写入数据库。
    /// 退出会议时根据发言记录数决定是否保存。
    func addAttendee(_ name: String) {
        guard var meeting = currentMeeting else {
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != "?" else { return }
        var list = MeetingAttendees.names(in: meeting.attendees)
        guard !list.contains(trimmed) else { return }
        list.append(trimmed)
        let newList = MeetingAttendees.store(list)
        meeting.attendees = newList
        currentMeeting = meeting

        do { try databaseManager.updateMeetingAttendees(id: meeting.id, attendees: newList) }
        catch { AppLog.warn("Add meeting attendee: \(error.localizedDescription)") }
        // 仅对声纹分析自动识别的临时发言人（Speaker_前缀）在内存中创建，不立即写库
        if databaseManager.fetchContact(byName: trimmed) != nil { return }
        if MeetingSpeakerNames.isGeneratedLabel(trimmed) {
            if pendingNewContacts[trimmed] == nil {
                pendingNewContacts[trimmed] = Contact.create(name: trimmed)
            }
            return
        }

        // 非 Speaker_ 前缀的全新联系人：暂存内存，退出时统一确认保存
        let contact = Contact.create(name: trimmed)
        pendingNewContacts[trimmed] = contact
        AppLog.info("addAttendee: new contact '\(trimmed)' deferred to exit confirmation")
    }

    /// 获取或创建内存中的临时联系人（仅 Speaker_ 前缀的声纹分析新发言人）
    /// - Returns: 内存 Contact（同时记录声纹向量用于比对）
    func getOrCreateMemoryContact(for label: String, embedding: [Float]? = nil) -> Contact {
        if let existing = pendingNewContacts[label] {
            if let emb = embedding, !emb.isEmpty {
                pendingNewEmbeddings[label] = emb
            }
            return existing
        }
        let contact = Contact.create(name: label)
        pendingNewContacts[label] = contact
        if let emb = embedding, !emb.isEmpty {
            pendingNewEmbeddings[label] = emb
        }
        return contact
    }

    func updateMeetingMetadata(title: String, location: String?, createdAt: Date, attendees: String, hotwordCategories: String? = nil, duration: Int? = nil) {
        guard var meeting = currentMeeting else { return }
        meeting.title = title
        meeting.location = location
        meeting.createdAt = createdAt
        meeting.attendees = attendees
        meeting.hotwordCategories = hotwordCategories
        // Recording duration comes from captured samples when the microphone stops.
        let savedDuration = meetingStatus == .recording ? nil : duration.map { min(Int(Int32.max), max(0, $0)) }
        if let savedDuration { meeting.duration = savedDuration }
        
        do {
            try databaseManager.updateMeetingInfo(
                id: meeting.id,
                title: title,
                location: location,
                createdAt: createdAt,
                attendees: attendees,
                hotwordCategories: hotwordCategories,
                duration: savedDuration
            )
            currentMeeting = meeting
        } catch {
            errorAlert = error.localizedDescription
            AppLog.error("updateMeetingMetadata failed meeting=\(meeting.id): \(error.localizedDescription)")
        }
    }
    
    // MARK: - 持久化与加载
    
    /// 从数据库加载历史转写记录
    func loadSegmentsFromDatabase(meetingId: String) {
        let clips = databaseManager.fetchSpeechClips(meetingId: meetingId)
        AppLog.info("[Load] loadSegmentsFromDatabase meeting=\(meetingId) clips=\(clips.count)")
        // 打印前 5 个 clip 的 speakerLabel/contactId 用于诊断
        for (i, clip) in clips.prefix(5).enumerated() {
            AppLog.info("[Load]   clip[\(i)] speakerLabel='\(clip.speakerLabel)' contactId=\(clip.contactId ?? "nil")")
        }
        transcriptSegments = clips.map { clip in
            TranscriptSegment(
                id: clip.id,
                startTime: clip.startTime,
                endTime: clip.endTime,
                text: clip.originalText,
                speakerLabel: clip.speakerLabel,
                contactId: clip.contactId,
                isFinal: true, isManualEdit: clip.isManualEdit == true, cleanedText: clip.cleanedText
            )
        }
        // 修正历史数据：已完成的会议若所有发言都没有说话人（从未完成声纹分离），回退为待分离。
        // 个别 "?" 句段属于待人工指定，不影响完成状态。
        if let meeting = currentMeeting, meeting.status == .completed,
           DiarizationCompletionPolicy.needsDiarization(transcriptSegments) {
            safeUpdateStatus(id: meetingId, status: .pendingDiarization)
        }
    }
    
    /// Atomically replaces the meeting transcript with a complete snapshot.
    func saveSegmentsToDatabase(meetingId: String, segments: [TranscriptSegment]? = nil) {
        let segmentsToSave = (segments ?? self.transcriptSegments).filter { !deletedTranscriptIDs.contains($0.id) && !$0.isPlaceholder }
        guard self.databaseManager.meetingExists(id: meetingId) else {
            AppLog.info("saveSegmentsToDatabase: meeting \(meetingId) no longer exists, skipping")
            return
        }
        let count = segmentsToSave.count
        AppLog.info("[Save] saveSegmentsToDatabase meeting=\(meetingId) segments=\(count)")

        if count == 0 {
            let existingCount = self.databaseManager.fetchSpeechClipsCount(meetingId: meetingId)
            if existingCount > 0 {
                AppLog.warn("[Save] Refusing to overwrite \(existingCount) existing DB clips with 0 in-memory segments for meeting \(meetingId)")
                return
            }
        }

        do {
            try self.databaseManager.beginTransaction()
            do {
                // Temporary diarization contacts are only created in the contacts table after confirmation.
                // Their names keep the clips usable until a real foreign key can be written.
                let pendingIDs = Set(pendingNewContacts.values.map(\.id))
                let deferredIDs = pendingIDs.isEmpty ? pendingIDs : pendingIDs.subtracting(speakerContacts().map(\.id))
                let previous = Dictionary(uniqueKeysWithValues: self.databaseManager.fetchSpeechClips(meetingId: meetingId).map { ($0.id, $0) })
                try self.databaseManager.deleteSpeechClips(meetingId: meetingId)
                var savedCount = 0
                for segment in segmentsToSave {
                    let saved = previous[segment.id]
                    let clip = SpeechClip(
                        id: segment.id,
                        meetingId: meetingId,
                        speakerLabel: segment.speakerLabel,
                        contactId: segment.contactId.flatMap { deferredIDs.contains($0) ? nil : $0 },
                        startTime: segment.startTime,
                        endTime: segment.endTime,
                        originalText: segment.text,
                        cleanedText: saved?.cleanedText ?? segment.cleanedText,
                        audioClipPath: saved?.audioClipPath,
                        isKeyClip: saved?.isKeyClip ?? false,
                        isManualEdit: segment.isManualEdit
                    )
                    try self.databaseManager.saveSpeechClip(clip)
                    savedCount += 1
                }
                try self.databaseManager.commitTransaction()
                AppLog.info("[Save] Saved \(savedCount)/\(count) segments to DB meeting=\(meetingId)")
            } catch {
                try self.databaseManager.rollbackTransaction()
                AppLog.error("[Save] Transaction rolled back for meeting \(meetingId): \(error.localizedDescription)")
            }
        } catch {
            AppLog.error("Failed to save transcript segments meeting=\(meetingId): \(error.localizedDescription)")
        }
    }

    /// 更新片段文本
    func updateSegmentText(id: String, newText: String) {
        if let index = transcriptSegments.firstIndex(where: { $0.id == id }) {
            transcriptSegments[index].text = newText
        }
    }

    func mergeWithPrevious(segmentId: String) {
        guard let index = transcriptSegments.firstIndex(where: { $0.id == segmentId }), index > 0 else { return }
        let current = transcriptSegments[index]
        let previous = transcriptSegments[index - 1]
        guard current.speakerLabel == previous.speakerLabel, current.contactId == previous.contactId else { return }

        let merged = TranscriptSegment(
            id: previous.id,
            startTime: previous.startTime,
            endTime: current.endTime,
            text: previous.text + "\n" + current.text,
            speakerLabel: previous.speakerLabel,
            contactId: previous.contactId,
            isFinal: true,
            isManualEdit: previous.isManualEdit || current.isManualEdit
        )
        transcriptSegments[index - 1] = merged
        transcriptSegments.remove(at: index)
    }

    func updateLocalSpeakerLabel(id: String, newLabel: String) {
        do { try assignSpeaker(segmentID: id, to: legacySpeakerTarget(for: newLabel), allMatching: false) }
        catch { errorAlert = error.localizedDescription }
    }

    /// 拆分气泡片段并分配说话人
    func splitSegment(id: String, text1: String, text2: String, newSpeakerForPart2: String? = nil) {
        guard let index = transcriptSegments.firstIndex(where: { $0.id == id }) else { return }
        let original = transcriptSegments[index]
        
        let totalDuration = original.endTime - original.startTime
        let totalChars = max(1, text1.count + text2.count)
        let ratio = Double(text1.count) / Double(totalChars)
        let splitTime = original.startTime + totalDuration * ratio
        
        var speaker2 = original.speakerLabel
        var contactId2 = original.contactId
        
        if let newSpeaker = newSpeakerForPart2?.trimmingCharacters(in: .whitespaces), !newSpeaker.isEmpty {
            speaker2 = newSpeaker
            var contact = databaseManager.fetchContact(byName: newSpeaker)
            if contact == nil {
                let newContact = Contact.create(name: newSpeaker)
                do {
                    try databaseManager.saveContact(newContact)
                    contact = newContact
                } catch {
                    AppLog.warn("splitSegment create contact failed name=\(newSpeaker): \(error.localizedDescription)")
                }
            }
            contactId2 = contact?.id
        }
        
        let seg1 = TranscriptSegment(
            id: UUID().uuidString,
            startTime: original.startTime,
            endTime: splitTime,
            text: text1,
            speakerLabel: original.speakerLabel,
            contactId: original.contactId,
            isFinal: original.isFinal,
            isManualEdit: original.isManualEdit
        )
        
        let seg2 = TranscriptSegment(
            id: UUID().uuidString,
            startTime: splitTime,
            endTime: original.endTime,
            text: text2,
            speakerLabel: speaker2,
            contactId: contactId2,
            isFinal: original.isFinal,
            isManualEdit: original.isManualEdit || speaker2 != original.speakerLabel
        )
        
        // 更新内存数组
        transcriptSegments.remove(at: index)
        transcriptSegments.insert(seg2, at: index)
        transcriptSegments.insert(seg1, at: index)
        
        // 同步持久化到数据库
        if let meetingId = currentMeeting?.id {
            // 转为 SpeechClip 进行更新
            let clip1 = SpeechClip(id: seg1.id, meetingId: meetingId, speakerLabel: seg1.speakerLabel, contactId: seg1.contactId, startTime: seg1.startTime, endTime: seg1.endTime, originalText: seg1.text, cleanedText: nil, audioClipPath: nil, isKeyClip: false, isManualEdit: seg1.isManualEdit)
            let clip2 = SpeechClip(id: seg2.id, meetingId: meetingId, speakerLabel: seg2.speakerLabel, contactId: seg2.contactId, startTime: seg2.startTime, endTime: seg2.endTime, originalText: seg2.text, cleanedText: nil, audioClipPath: nil, isKeyClip: false, isManualEdit: seg2.isManualEdit)
            
            do {
                try databaseManager.splitSpeechClip(oldClipId: original.id, newClip1: clip1, newClip2: clip2)
            } catch {
                AppLog.error("splitSpeechClip failed oldClip=\(original.id): \(error.localizedDescription)")
            }
        }
    }

    /// 获取当前所有片段中出现的不重复说话人列表
    var uniqueSpeakers: [String] {
        var speakers = Set<String>()
        for segment in transcriptSegments {
            if !segment.speakerLabel.isEmpty && segment.speakerLabel != "?" {
                speakers.insert(segment.speakerLabel)
            }
        }
        return Array(speakers).sorted()
    }

    /// 录制期间获取参会人列表（从 currentMeeting 解析或转录段收集）
    var recordingAttendees: [String] {
        let roster = MeetingAttendees.names(in: currentMeeting?.attendees)
        let manual = Set(transcriptSegments.filter(\.isManualEdit).map(\.speakerLabel)
            + audioChunks.filter(\.isManualEdit).compactMap(\.speakerLabel))
        return MeetingRosterSelection.visible(roster, contactNames: Set(databaseManager.fetchAllContacts().map(\.name)),
                                              manualAliases: manual)
    }

    func speakerContacts() -> [Contact] { databaseManager.fetchAllContacts() }

    /// Refresh only speaker fields changed by contact management. Keep in-progress text, timing and selection.
    func refreshMeetingContactAssignments(deletedClipIDs: Set<String> = []) {
        guard let id = currentMeeting?.id else { return }
        if !deletedClipIDs.isEmpty {
            deletedTranscriptIDs.formUnion(deletedClipIDs)
            transcriptSegments.removeAll { deletedClipIDs.contains($0.id) }
            audioChunks.removeAll { $0.meetingId == id && deletedClipIDs.contains($0.id) }
            audioRecorder.audioChunks.removeAll { $0.meetingId == id && deletedClipIDs.contains($0.id) }
        }
        do { currentMeeting?.attendees = try databaseManager.fetchMeetingAttendees(id: id) }
        catch { AppLog.warn("Refresh meeting attendees: \(error.localizedDescription)") }
        let persisted = Dictionary(uniqueKeysWithValues: databaseManager.fetchSpeechClips(meetingId: id).map { ($0.id, $0) })
        let contacts = Dictionary(uniqueKeysWithValues: speakerContacts().map { ($0.id, $0) })
        liveDetectedContacts = liveDetectedContacts.compactMapValues { contacts[$0.id] }
        let pending = Set(pendingNewContacts.values.map(\.id))
        func refreshed(_ rowID: String, _ label: String?, _ contactID: String?, _ locked: Bool)
            -> (name: String?, id: String?, locked: Bool) {
            if let row = persisted[rowID], row.isManualEdit == true {
                return (row.speakerLabel, row.contactId, row.isManualEdit == true)
            }
            guard let contactID, !pending.contains(contactID) else { return (label, contactID, locked) }
            if let contact = contacts[contactID] { return (contact.name, contactID, locked) }
            return (label, nil, locked)
        }
        for index in transcriptSegments.indices {
            let row = transcriptSegments[index]
            let updated = refreshed(row.id, row.speakerLabel, row.contactId, row.isManualEdit)
            transcriptSegments[index].speakerLabel = updated.name ?? "?"
            transcriptSegments[index].contactId = updated.id
            transcriptSegments[index].isManualEdit = updated.locked
        }
        if meetingStatus == .recording {
            for index in audioRecorder.audioChunks.indices where audioRecorder.audioChunks[index].meetingId == id {
                let row = audioRecorder.audioChunks[index]
                let updated = refreshed(row.id, row.speakerLabel, row.contactId, row.isManualEdit)
                audioRecorder.audioChunks[index].speakerLabel = updated.name
                audioRecorder.audioChunks[index].contactId = updated.id
                audioRecorder.audioChunks[index].isManualEdit = updated.locked
            }
            audioChunks = audioRecorder.audioChunks
        }
    }

    private func speakerRows() -> [TranscriptSegment] {
        if meetingStatus == .recording {
            let chunks = audioRecorder.audioChunks.isEmpty ? audioChunks : audioRecorder.audioChunks
            return chunks.filter { $0.meetingId == currentMeeting?.id }.map { chunk in
                TranscriptSegment(id: chunk.id, startTime: chunk.startTime, endTime: chunk.endTime,
                                  text: chunk.text ?? "", speakerLabel: chunk.speakerLabel ?? "?",
                                  contactId: chunk.contactId, isFinal: true, isManualEdit: chunk.isManualEdit)
            }
        }
        return transcriptSegments.filter { $0.isFinal && !$0.isPlaceholder }
    }

    private func matchingSpeakerRows(id: String, allMatching: Bool) -> [TranscriptSegment] {
        let rows = speakerRows()
        guard let source = rows.first(where: { $0.id == id }) else { return [] }
        guard allMatching else { return [source] }
        if isDetectedSpeaker(label: source.speakerLabel, contactID: source.contactId, manual: source.isManualEdit) {
            return detectedGroup(label: source.speakerLabel, in: rows)
        }
        if let contactID = source.contactId {
            return rows.filter { $0.contactId == contactID }
        }
        guard !source.speakerLabel.isEmpty, source.speakerLabel != "?" else { return [source] }
        let identity = MeetingSpeakerIdentity(label: source.speakerLabel, contactID: nil, manual: source.isManualEdit)
        return rows.filter {
            MeetingSpeakerIdentity(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit) == identity
        }
    }

    func matchingSpeakerCount(segmentID: String) -> Int {
        matchingSpeakerRows(id: segmentID, allMatching: true).count
    }

    @discardableResult
    func assignSpeaker(segmentID: String, to target: MeetingSpeakerTarget, allMatching: Bool) throws -> Int {
        guard let meeting = currentMeeting else { throw DBError.executeFailed(loc("speaker_segment_unavailable")) }
        let rows = matchingSpeakerRows(id: segmentID, allMatching: allMatching)
        guard !rows.isEmpty else { throw DBError.executeFailed(loc("speaker_segment_unavailable")) }

        if allMatching, canSaveDetectedSpeaker(segmentID: segmentID) {
            switch target {
            case let .newContact(name, role, company):
                let saved = try detectedSpeakerSave(segmentID: segmentID, name: name, role: role, company: company)
                try persistDetectedSpeakers([saved], for: meeting)
                return saved.rows.count
            case let .contact(id):
                guard let contact = speakerContacts().first(where: { $0.id == id }) else {
                    throw DBError.executeFailed(loc("speaker_contact_unavailable"))
                }
                let saved = try detectedSpeakerSave(segmentID: segmentID, name: contact.name, existing: contact)
                try persistDetectedSpeakers([saved], for: meeting)
                return saved.rows.count
            case .unassigned, .label:
                break
            }
        }

        let name: String
        var contactID: String?
        var created: Contact?
        switch target {
        case let .contact(id):
            guard let contact = speakerContacts().first(where: { $0.id == id }) else {
                throw DBError.executeFailed(loc("speaker_contact_unavailable"))
            }
            name = contact.name
            contactID = contact.id
        case let .newContact(rawName, role, company):
            name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let new = Contact.create(name: name, role: role, company: company)
            created = new
            contactID = new.id
        case let .label(rawName):
            name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        case .unassigned:
            name = "?"
        }
        guard !name.isEmpty else { throw DBError.executeFailed(loc("speaker_name_required")) }

        var attendees = MeetingAttendees.names(in: meeting.attendees)
        if name != "?", !attendees.contains(name) { attendees.append(name) }
        let roster = MeetingAttendees.store(attendees)
        try databaseManager.beginTransaction()
        do {
            if let created { try databaseManager.saveContact(created) }
            for row in rows {
                try databaseManager.persistSpeakerAssignment(row, meetingID: meeting.id, label: name, contactID: contactID)
            }
            if allMatching {
                try transferGroupVoiceprint(rows, meetingID: meeting.id, to: name, contactID: contactID)
            }
            if attendees != MeetingAttendees.names(in: meeting.attendees) {
                try databaseManager.updateMeetingAttendees(id: meeting.id, attendees: roster)
            }
            try databaseManager.commitTransaction()
        } catch {
            try? databaseManager.rollbackTransaction()
            throw error
        }

        currentMeeting?.attendees = roster
        applySpeakerAssignment(rows, name: name, contactID: contactID)
        return rows.count
    }

    private func applySpeakerAssignment(_ rows: [TranscriptSegment], name: String, contactID: String?) {
        let ids = Set(rows.map(\.id))
        for index in transcriptSegments.indices where ids.contains(transcriptSegments[index].id) {
            transcriptSegments[index].speakerLabel = name
            transcriptSegments[index].contactId = contactID
            transcriptSegments[index].isManualEdit = true
        }
        if meetingStatus == .recording {
            for row in rows { audioRecorder.updateChunkSpeaker(chunkId: row.id, newSpeaker: name, contactId: contactID) }
            for index in audioChunks.indices where ids.contains(audioChunks[index].id) {
                audioChunks[index].speakerLabel = name
                audioChunks[index].contactId = contactID
                audioChunks[index].isManualEdit = true
            }
        }
    }

    private struct DetectedSpeakerSave {
        let originalLabel: String
        let contact: Contact
        let rows: [TranscriptSegment]
    }

    private func isDetectedSpeaker(label: String?, contactID: String?, manual: Bool) -> Bool {
        MeetingSpeakerNames.isDetected(label: label, contactID: contactID, manual: manual,
                                       pendingID: label.flatMap { pendingNewContacts[$0]?.id })
    }

    func canSaveDetectedSpeaker(segmentID: String) -> Bool {
        guard let meeting = currentMeeting else { return false }
        if meetingStatus == .recording {
            let chunks = audioRecorder.audioChunks.isEmpty ? audioChunks : audioRecorder.audioChunks
            guard let row = chunks.first(where: { $0.id == segmentID && $0.meetingId == meeting.id }) else { return false }
            return isDetectedSpeaker(label: row.speakerLabel, contactID: row.contactId, manual: row.isManualEdit)
        }
        guard let row = transcriptSegments.first(where: { $0.id == segmentID }), row.isFinal, !row.isPlaceholder else { return false }
        return isDetectedSpeaker(label: row.speakerLabel, contactID: row.contactId, manual: row.isManualEdit)
    }

    private func detectedRows(segmentID: String) -> [TranscriptSegment] {
        let rows = speakerRows()
        guard let source = rows.first(where: { $0.id == segmentID }),
              isDetectedSpeaker(label: source.speakerLabel, contactID: source.contactId, manual: source.isManualEdit) else { return [] }
        return detectedGroup(label: source.speakerLabel, in: rows)
    }

    private func detectedGroup(label: String, in rows: [TranscriptSegment]) -> [TranscriptSegment] {
        rows.filter { $0.speakerLabel == label && isDetectedSpeaker(label: label, contactID: $0.contactId, manual: $0.isManualEdit) }
    }

    func detectedSpeakerCount(segmentID: String) -> Int {
        detectedRows(segmentID: segmentID).count
    }

    @discardableResult
    func saveDetectedSpeaker(segmentID: String, name: String, role: String? = nil, company: String? = nil) throws -> Contact {
        guard let meeting = currentMeeting else { throw DBError.executeFailed(loc("speaker_segment_unavailable")) }
        let saved = try detectedSpeakerSave(segmentID: segmentID, name: name, role: role, company: company)
        try persistDetectedSpeakers([saved], for: meeting)
        return saved.contact
    }

    private func detectedSpeakerSave(segmentID: String, name: String, role: String? = nil,
                                     company: String? = nil, existing: Contact? = nil) throws -> DetectedSpeakerSave {
        let group = detectedRows(segmentID: segmentID)
        guard let original = group.first else { throw DBError.executeFailed(loc("speaker_segment_unavailable")) }
        var contact = existing ?? pendingNewContacts[original.speakerLabel] ?? Contact.create(name: name)
        contact.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contact.name.isEmpty, contact.name != "?" else { throw DBError.executeFailed(loc("speaker_name_required")) }
        if let role { contact.role = role.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let company { contact.company = company.trimmingCharacters(in: .whitespacesAndNewlines) }
        contact.updatedAt = Date()
        return DetectedSpeakerSave(originalLabel: original.speakerLabel, contact: contact, rows: group)
    }

    private func detectedEmbedding(for plan: DetectedSpeakerSave, meetingID: String) -> [Float]? {
        let label = plan.originalLabel
        if meetingStatus == .recording {
            let ids = Set(plan.rows.map(\.id))
            let chunks = audioRecorder.audioChunks.isEmpty ? audioChunks : audioRecorder.audioChunks
            let samples = chunks.filter { $0.meetingId == meetingID && ids.contains($0.id) && $0.embedding?.isEmpty == false }
            if let best = samples.max(by: { $0.endTime - $0.startTime < $1.endTime - $1.startTime }) {
                return best.embedding
            }
        }
        if let vector = pendingNewEmbeddings[label], !vector.isEmpty { return vector }
        if let vector = lastDiarEmbeddings?[label], !vector.isEmpty { return vector }
        return databaseManager.fetchMeetingEmbeddings(meetingId: meetingID)[label]
    }

    /// Commit contacts, voiceprints, clip ownership and the meeting roster together. Apply UI changes after commit.
    private func persistDetectedSpeakers(_ plans: [DetectedSpeakerSave], for meeting: Meeting) throws {
        let sourceRows = speakerRows()
        let changedIDs = Set(plans.flatMap { $0.rows.map(\.id) })
        let remaining = Set(sourceRows.filter { !changedIDs.contains($0.id) }.map(\.speakerLabel))
        let oldLabels = Set(plans.map(\.originalLabel)).subtracting(remaining)
        try databaseManager.beginTransaction()
        let roster: String
        do {
            var attendees = MeetingAttendees.names(in: try databaseManager.fetchMeetingAttendees(id: meeting.id))
            attendees.removeAll { oldLabels.contains($0) }
            for plan in plans {
                try databaseManager.saveContact(plan.contact)
                for row in plan.rows {
                    try databaseManager.persistSpeakerAssignment(row, meetingID: meeting.id, label: plan.contact.name, contactID: plan.contact.id)
                }
                if let vector = detectedEmbedding(for: plan, meetingID: meeting.id), !vector.isEmpty {
                    let duration = plan.rows.reduce(0.0) { $0 + max(0, $1.endTime - $1.startTime) }
                    try databaseManager.mergeContactEmbedding(contactId: plan.contact.id, newEmbedding: vector, newDuration: Float(duration))
                }
                // 会议声纹改按姓名存储，延续会议时可按名字继承
                try databaseManager.renameMeetingEmbedding(meetingId: meeting.id, from: plan.originalLabel, to: plan.contact.name)
                if !attendees.contains(plan.contact.name) { attendees.append(plan.contact.name) }
            }
            roster = MeetingAttendees.store(attendees)
            try databaseManager.updateMeetingAttendees(id: meeting.id, attendees: roster)
            try databaseManager.commitTransaction()
        } catch {
            try? databaseManager.rollbackTransaction()
            throw error
        }

        currentMeeting?.attendees = roster
        for plan in plans {
            if meetingStatus == .recording && plan.originalLabel.hasPrefix("Speaker_") {
                liveDetectedContacts[plan.originalLabel] = plan.contact
            }
            let pendingID = pendingNewContacts.removeValue(forKey: plan.originalLabel)?.id
            pendingNewEmbeddings.removeValue(forKey: plan.originalLabel)
            if let pendingID {
                pendingNewContactsToPrompt.removeAll { $0.id == pendingID }
                selectedPendingContactIds.remove(pendingID)
            }
            applySpeakerAssignment(plan.rows, name: plan.contact.name, contactID: plan.contact.id)
        }
    }

    /// 整组发言改指派时，把这组的会议声纹改到新名字下；指派到联系人时同时让联系人学习这段声纹。
    /// 只处理标签一致且在会议声纹中有记录的组；移除指派时不动声纹。
    private func transferGroupVoiceprint(_ rows: [TranscriptSegment], meetingID: String, to name: String, contactID: String?) throws {
        guard name != "?", let label = rows.first?.speakerLabel, label != name, label != "?",
              rows.allSatisfy({ $0.speakerLabel == label }),
              let vector = databaseManager.fetchMeetingEmbeddings(meetingId: meetingID)[label], !vector.isEmpty else { return }
        if let contactID {
            let duration = rows.reduce(0.0) { $0 + max(0, $1.endTime - $1.startTime) }
            try databaseManager.mergeContactEmbedding(contactId: contactID, newEmbedding: vector, newDuration: Float(duration))
        }
        try databaseManager.renameMeetingEmbedding(meetingId: meetingID, from: label, to: name)
    }

    private func legacySpeakerTarget(for name: String) -> MeetingSpeakerTarget {
        let matches = speakerContacts().filter { $0.name == name }
        if matches.count == 1 { return .contact(id: matches[0].id) }
        return .label(name)
    }

    func globalRenameSpeaker(oldName: String, newName: String, contactId: String? = nil) {
        let rows = speakerRows().filter { $0.speakerLabel == oldName }
        guard let first = rows.first, rows.allSatisfy({ $0.contactId == first.contactId }) else { return }
        let target = contactId.map { MeetingSpeakerTarget.contact(id: $0) } ?? legacySpeakerTarget(for: newName)
        do { try assignSpeaker(segmentID: first.id, to: target, allMatching: true) }
        catch { errorAlert = error.localizedDescription }
    }

    func updateSpeakerLabel(id: String, newLabel: String) {
        do { try assignSpeaker(segmentID: id, to: legacySpeakerTarget(for: newLabel), allMatching: true) }
        catch { errorAlert = error.localizedDescription }
    }

    /// 返回首页（含新发言人保存确认逻辑）
    func finishReview() {
        AppLog.info("[Exit] finishReview called, pendingNewContacts=\(pendingNewContacts.count), transcriptSegments=\(transcriptSegments.count)")
        for (label, contact) in pendingNewContacts {
            let clipCount = transcriptSegments.filter { $0.contactId == contact.id }.count
            AppLog.info("[Exit] pendingNewContacts['\(label)'] id=\(contact.id) clips=\(clipCount)")
        }
        if let meeting = currentMeeting {
            saveSegmentsToDatabase(meetingId: meeting.id)
            // 保存实际音频时长到数据库
            let actualDuration = Int(audioPlayer.duration)
            if actualDuration > 0 && actualDuration != meeting.duration {
                do {
                    try databaseManager.updateMeetingInfo(
                        id: meeting.id,
                        title: meeting.title,
                        location: meeting.location,
                        createdAt: meeting.createdAt,
                        attendees: meeting.attendees, hotwordCategories: meeting.hotwordCategories,
                        duration: actualDuration
                    )
                } catch {
                    AppLog.warn("Failed to update audio duration meeting=\(meeting.id): \(error.localizedDescription)")
                }
            }
        }

        // 检查临时新发言人的发言记录数
        let attributed = Set(transcriptSegments.filter {
            $0.isFinal && !$0.isPlaceholder && isDetectedSpeaker(label: $0.speakerLabel, contactID: $0.contactId, manual: $0.isManualEdit)
        }.map(\.speakerLabel))
        let newContactsWithClips = pendingNewContacts.filter { attributed.contains($0.key) }
        let contactsWithNoClips = pendingNewContacts.filter { !attributed.contains($0.key) }

        // 发言记录为 0 的自动清理，不写入数据库
        for (label, _) in contactsWithNoClips {
            pendingNewContacts.removeValue(forKey: label)
            pendingNewEmbeddings.removeValue(forKey: label)
            AppLog.info("[Exit] Auto-discard new speaker '\(label)' (0 speech clips)")
        }

        // 有发言记录的新发言人 → 弹窗确认
        if !newContactsWithClips.isEmpty {
            AppLog.info("[Exit] Showing SaveNewContactsSheet with \(newContactsWithClips.count) new speakers")
            pendingNewContactsToPrompt = Array(newContactsWithClips.values)
            selectedPendingContactIds = Set(pendingNewContactsToPrompt.map(\.id))
            showSaveNewContactsAlert = true
            return // 暂停退出，等用户选择
        }

        AppLog.info("[Exit] No new contacts with clips, finalizing exit")
        // 无待确认的新发言人 → 直接退出
        finalizeExit()
    }

    func confirmSaveNewContacts(namesByContactID: [String: String]) throws {
        guard let meeting = currentMeeting, !selectedPendingContactIds.isEmpty else {
            throw DBError.executeFailed(loc("speaker_segment_unavailable"))
        }
        let rows = speakerRows()
        let selected = pendingNewContactsToPrompt.filter { selectedPendingContactIds.contains($0.id) }
        guard selected.count == selectedPendingContactIds.count else { throw DBError.executeFailed(loc("speaker_contact_unavailable")) }
        let plans = try selected.map { pending in
            guard let name = namesByContactID[pending.id] else { throw DBError.executeFailed(loc("speaker_name_required")) }
            guard let label = pendingNewContacts.first(where: { $0.value.id == pending.id })?.key,
                  let row = rows.first(where: {
                      $0.speakerLabel == label && isDetectedSpeaker(label: label, contactID: $0.contactId, manual: $0.isManualEdit)
                  }) else { throw DBError.executeFailed(loc("speaker_segment_unavailable")) }
            return try detectedSpeakerSave(segmentID: row.id, name: name)
        }
        try persistDetectedSpeakers(plans, for: meeting)
        discardNewContacts()
    }

    func confirmSaveNewContacts(_ contacts: [Contact] = []) {
        if !contacts.isEmpty { selectedPendingContactIds = Set(contacts.map(\.id)) }
        let selected = contacts.isEmpty ? pendingNewContactsToPrompt : contacts
        do { try confirmSaveNewContacts(namesByContactID: Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0.name) })) }
        catch { errorAlert = error.localizedDescription }
    }

    func discardNewContacts() {
        // Unsaved contacts have no foreign key in speech_clips, so their labels survive dismissal.
        showSaveNewContactsAlert = false
        selectedPendingContactIds = []
        pendingNewContactsToPrompt = []
        finalizeExit()
    }

    /// 最终清理并返回首页
    private func finalizeExit() {
        // 取消正在运行的后台分析任务，并等待其安全结束，再释放 ONNX 模型
        // 避免 sherpa-onnx C API 中模型创建/销毁与 ONNX Runtime 全局状态竞态导致崩溃
        let task = transcriptionTask
        transcriptionTask = nil
        task?.cancel()
        
        if let meeting = currentMeeting, isTranscribingOffline {
            safeUpdateStatus(id: meeting.id, status: .pendingDiarization)
        }
        if let meeting = currentMeeting, meeting.id == justTranscribedMeetingID,
           meeting.status == .completed, !isTranscribingOffline,
           databaseManager.fetchSpeechClipsCount(meetingId: meeting.id) > 0 {
            hasReviewOpportunity = reviewPolicy.recordCompletion(meetingID: meeting.id)
        } else {
            hasReviewOpportunity = false
        }
        justTranscribedMeetingID = nil
        pendingNewContacts = [:]
        pendingNewEmbeddings = [:]
        pendingNewContactsToPrompt = []
        audioChunks = []
        audioPlayer.stop()
        meetingStatus = .idle
        currentMeeting = nil
        currentMeetingSpeechLocale = nil
        transcriptSegments = []
        recordingDuration = 0
        lastDiarEmbeddings = [:]

        // 释放 sherpa-onnx ONNX 会话 (~500MB-1GB)，下次分析时按需重新加载
        // 先等待已取消的后台任务安全结束，避免与 ONNX Runtime 全局状态竞态
        Task {
            if let t = task {
                _ = await t.value  // 等待 detached task 自然结束（已 cancel，会在下一个 suspension 点抛出）
            }
            AppleSpeechService.shared.resetOnlineStream()
            await DiarizationService.shared.reset()
        }
    }

    // MARK: - 格式化

    var formattedDuration: String {
        let mins = Int(recordingDuration) / 60
        let secs = Int(recordingDuration) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var currentAmplitude: Float {
        audioRecorder.currentAmplitude
    }

    // MARK: - 私有方法

    /// 安全更新会议状态，失败时记录警告而非崩溃
    private func safeUpdateStatus(id: String, status: Meeting.Status, duration: Int? = nil) {
        do {
            try databaseManager.updateMeetingStatus(id: id, status: status, duration: duration)
            if currentMeeting?.id == id {
                let hasTranscript = status == .completed && transcriptSegments.contains {
                    $0.isFinal && !$0.isPlaceholder && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                justTranscribedMeetingID = hasTranscript ? id : nil
            }
        } catch {
            AppLog.warn("updateMeetingStatus failed meeting=\(id) status=\(status.rawValue): \(error.localizedDescription)")
        }
    }

    private var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    /// 实时更新 AudioChunk 的文本（用户手动编辑）
    func updateChunkText(chunkId: String, newText: String) {
        if let idx = audioChunks.firstIndex(where: { $0.id == chunkId }) {
            audioChunks[idx].text = newText
        }
        // 同步到 AudioRecorder 内部状态
        audioRecorder.updateChunkText(chunkId: chunkId, newText: newText)
    }

    /// 实时更新 AudioChunk 的发言人标签（用户手动分配）
    func updateChunkSpeaker(chunkId: String, newSpeaker: String) {
        do { try assignSpeaker(segmentID: chunkId, to: legacySpeakerTarget(for: newSpeaker), allMatching: false) }
        catch { errorAlert = error.localizedDescription }
    }

    private func resetForm() {
        formTitle = ""
        formLocation = ""
        formAttendees = ""
        shouldExtendLastMeeting = false
        selectedParentMeetingId = nil
        formCreatedAt = Date()
        recordingMode = .liveRecording
        formSpeechLocale = SettingsManager.shared.appleSpeechLocale
        formHotwordCategories = []
        formTranscriptionEngine = SettingsManager.shared.sessionTranscriptionEngine
    }
}

/// 将新区间 (start, end) 合并到已排序无重叠的区间列表中，返回新的并集
private func mergeInterval(_ intervals: [(Double, Double)], _ new: (Double, Double)) -> [(Double, Double)] {
    var result = intervals
    result.append(new)
    result.sort { $0.0 < $1.0 }
    var merged: [(Double, Double)] = []
    for interval in result {
        if let last = merged.last, last.1 >= interval.0 {
            merged[merged.count - 1].1 = max(last.1, interval.1)
        } else {
            merged.append(interval)
        }
    }
    return merged
}
