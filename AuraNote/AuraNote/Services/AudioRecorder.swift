import AVFoundation

/// 音频录制 + 基于 Apple 原生端侧 Speech（macOS 26+ SpeechAnalyzer / SFSpeechRecognizer）的本地实时转写服务
/// 流水线：始终录音 → Apple 原生流式转写 + VAD 静默切割（声纹） → 端侧切片校准与 512 维声纹聚类
@Observable
final class AudioRecorder {

    // MARK: - 公开状态

    var isRecording = false
    var audioChunks: [AudioChunk] = []     // 根据静默切割的音频片段列表
    var currentAmplitude: Float = 0.0       // 用于音量可视化（0.0 ~ 1.0）
    var isListening: Bool = false            // 当前是否有语音活动（用于 UI 指示器）
    var errorMessage: String?

    /// 联系人提供者：返回 [(id, name, embedding)]，用于向云端模型提示参会人姓名
    var contactsProvider: (() async -> [(id: String, name: String, embedding: [Float])])?
    /// 声纹匹配档案提供者：通讯录声纹 + 父会议说话人，用于实时声纹匹配
    var voiceprintProfilesProvider: (() async -> [VoiceprintProfile])?
    /// 声纹匹配成功回调：自动将匹配到的联系人添加为会议参会人
    var onSpeakerMatched: ((_ contactId: String, _ contactName: String) -> Void)?
    /// 增量聚类发现新匿名说话人回调（实时添加为参会人）
    var onNewSpeakerDiscovered: ((String) -> Void)?
    /// 段声纹分离完成回调
    var onVoiceprintLabelsUpdated: (() -> Void)?
    /// 语音转写引擎（本地 FunASR 或云端大模型）
    var transcriptionEngine: TranscriptionEngineType = .localFunASR
    private(set) var speechLocale = "zh-Hans"
    private var officialHotwords = ""
    private var lastOfficialChunkTask: Task<Void, Never>?
    private var hasIncompleteOfficialChunks = false

    // MARK: - 私有属性

    /// 已通过 onNewSpeakerDiscovered 通知过的匿名说话人标签，避免重复添加
    private var discoveredSpeakerLabels: Set<String> = []

    struct VoiceprintTurn {
        let start: Double
        let end: Double
        let label: String
        let contactID: String?
        let embedding: [Float]
    }

    @ObservationIgnored private var pendingCloudVoiceprints: [String: [VoiceprintTurn]] = [:]

    private let audioEngine = AVAudioEngine()
    private var audioFile: AVAudioFile?
    private var audioConverter: AVAudioConverter?
    
    private var currentMeetingId: String?

    // 音频切割流水线
    private var currentChunkBuffer: [Float] = []   // 当前片段的累积音频
    private var hasSpeechInCurrentChunk = false
    private var chunkBufferStartSample = 0
    private var recordedSampleCount = 0
    var recordedDuration: TimeInterval { Double(recordedSampleCount) / 16000.0 }
    private var chunkCounter: Int = 0               // 片段序号
    private var pauseTimer: Timer?                  // 静默计时器，触发后切割片段
    private var incrementalClustering = IncrementalSpeakerClustering()  // 增量声纹聚类（同会议未知说话人自动关联）

    // FunASR 伪流式转写
    private var funasrAccumulatedText: String = ""  // 当前段累积文本
    private var funasrDecodeTimer: Timer?            // 伪流式推理轮询定时器
    private var funasrStreamCreated = false           // 伪流式缓冲区是否已创建
    private var isInferring = false                   // 推理防重入锁
    private var silenceSampleCount: Int = 0            // VAD 连续静音采样计数
    private var lastPauseSampleIndex: Int = 0          // 最近一次语音->静音切换位置

    // 30 秒连续 VAD 攒批声纹提取队列
    private var pendingVoiceprintChunks: [AudioChunk] = []
    private var pendingVoiceprintDuration: Double = 0.0
    private let voiceprintBatchLock = NSLock()

    init() {}

    // MARK: - 权限请求

    func requestPermissions() async -> Bool {
        var micGranted: Bool
        #if os(iOS)
        if #available(iOS 17.0, *) {
            micGranted = await AVAudioApplication.requestRecordPermission()
        } else {
            micGranted = await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
        #else
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            micGranted = true
        case .notDetermined:
            micGranted = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            // .denied 或 .restricted
            micGranted = false
        }
        #endif
        
        guard micGranted else {
            errorMessage = loc("mic_permission_required")
            return false
        }
        return true
    }

    func startRecording(
        meetingId: String,
        savePath: URL,
        hotwords: String,
        officialHotwords: String,
        speechLocale: String,
        engine: TranscriptionEngineType
    ) throws {
        self.transcriptionEngine = engine
        self.officialHotwords = officialHotwords
        self.speechLocale = speechLocale
        lastOfficialChunkTask = nil
        hasIncompleteOfficialChunks = false
        AppLog.info("[AudioRecorder] Starting recording with engine=\(self.transcriptionEngine.rawValue)")
        if self.transcriptionEngine == .officialCloud {
            AppLog.info("[AudioRecorder] Active official cloud provider: \(AuraNoteRegionRouter.shared.activeOfficialProvider.rawValue)")
        } else if self.transcriptionEngine == .cloudModel {
            if let (cloudModel, _) = TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel() {
                AppLog.info("[AudioRecorder] Active cloud model: \(cloudModel.name) (\(cloudModel.modelName))")
            } else {
                throw RecorderError.cloudModelUnavailable
            }
        }
        // 重置状态
        audioChunks = []
        errorMessage = nil
        currentChunkBuffer = []
        hasSpeechInCurrentChunk = false
        chunkBufferStartSample = 0
        recordedSampleCount = 0
        chunkCounter = 0
        isListening = false
        silenceSampleCount = 0
        lastPauseSampleIndex = 0
        currentMeetingId = meetingId
        pauseTimer?.invalidate()
        pauseTimer = nil
        voiceprintBatchLock.withLock {
            pendingVoiceprintChunks = []
            pendingVoiceprintDuration = 0.0
        }
        discoveredSpeakerLabels = []
        pendingCloudVoiceprints.removeAll()
        funasrAccumulatedText = ""
        Task { await incrementalClustering.reset() }
        
        let s = SettingsManager.shared
        AppLog.info("[AudioRecorder Params] silenceThreshold=\(s.silenceThreshold) pauseWindow=\(s.pauseWindow)s liveTranscribeInterval=\(s.liveTranscribeInterval)s maxChunkDuration=\(s.maxChunkDuration)s noiseGate=\(s.noiseGate) targetPeak=\(s.targetPeak) maxGain=\(s.maxGain) baseGain=\(s.baseGain) liveMatchingThreshold=\(s.liveMatchingThreshold) matchingThreshold=\(s.matchingThreshold) highConfThreshold=\(s.highConfidenceThreshold)")

        // 配置 Audio Session (仅 iOS)
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        #endif

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.channelCount > 0, recordingFormat.sampleRate > 0 else {
            throw NSError(domain: AVFoundationErrorDomain, code: AVError.deviceNotConnected.rawValue)
        }

        let wavSavePath = savePath.deletingPathExtension().appendingPathExtension("wav")
        let saveFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        audioFile = try AVAudioFile(
            forWriting: wavSavePath,
            settings: saveFormat.settings
        )
        
        self.audioConverter = AVAudioConverter(from: recordingFormat, to: saveFormat)

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: recordingFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            
            // VAD 用原始振幅判停，避免增益抬升底噪导致误判为持续说话
            let rawAmplitude = self.computeAmplitude(buffer: buffer)
            let rawFloatArray = AudioProcessor.convertBufferToArray(buffer: buffer)  // 原始振幅，VAD 用
            
            // 统一转换为 16000 Hz（原声，不做增益）。录音文件与声纹提取均使用原声，
            // 逐帧变化的增益会改变语谱能量分布，影响声纹一致性
            let resampledBuffer: AVAudioPCMBuffer
            if let converter = self.audioConverter {
                do {
                    resampledBuffer = try AudioProcessor.resampleBuffer(buffer, with: converter)
                } catch {
                    return
                }
            } else {
                resampledBuffer = buffer
            }
            
            // 写入 16000 Hz WAV 文件
            do {
                try self.audioFile?.write(from: resampledBuffer)
            } catch {
                Task { @MainActor [weak self] in
                    self?.errorMessage = String(format: "音频写入失败: %@", error.localizedDescription)
                }
            }
            
            let floatArray = AudioProcessor.convertBufferToArray(buffer: resampledBuffer)
            
            // 喂入 Apple 原生流式语音识别器（仅识别草稿使用逐帧增强，异步不阻塞音频线程）
            if self.funasrStreamCreated {
                let samples = self.applySpeechEnhancement(to: floatArray)
                AppleSpeechService.shared.appendWaveform(samples: samples, sampleRate: 16000)
            }
            
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentMeetingId == meetingId else { return }
                // 可视化用原始振幅（EMA 平滑）
                self.currentAmplitude = self.currentAmplitude * 0.7 + rawAmplitude * 0.3
                // VAD 用原始振幅，片段缓冲保存 16kHz 原声
                self.appendAudioAndSegment(floatArray, rawAudio: rawFloatArray)
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            currentMeetingId = nil
            stopRecordingEngine()
            throw error
        }

        // 在本地离线模式下启动 Apple 原生端侧流式识别器与增量轮询
        if self.transcriptionEngine == .localFunASR {
            let localeId = speechLocale
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    try await AppleSpeechService.shared.startStreaming(
                        localeIdentifier: localeId,
                        hotwords: hotwords
                    )
                    await MainActor.run {
                        guard self.currentMeetingId == meetingId, self.isRecording else { return }
                        self.funasrStreamCreated = true
                        AppLog.info("[AudioRecorder] Apple native speech stream started (\(localeId))")
                    }
                } catch {
                    AppLog.error("[AudioRecorder] Apple native speech stream init failed: \(error)")
                }
            }

            // 增量文本轮询定时器：频率跟随 liveTranscribeInterval（默认 1.5s）
            funasrDecodeTimer?.invalidate()
            let decodeInterval = Double(SettingsManager.shared.liveTranscribeInterval)
            funasrDecodeTimer = Timer.scheduledTimer(withTimeInterval: decodeInterval, repeats: true) { [weak self] _ in
                guard let self = self, self.funasrStreamCreated, !self.isInferring else { return }
                self.isInferring = true
                Task { [weak self] in
                    guard let self = self else { return }
                    if let incremental = await AppleSpeechService.shared.decodeStreamIncremental(), !incremental.isEmpty {
                        await MainActor.run {
                            if self.hasSpeechInCurrentChunk {
                                self.funasrAccumulatedText += incremental
                            }
                        }
                    }
                    await MainActor.run { self.isInferring = false }
                }
            }
        }

        isRecording = true
    }

    // MARK: - 停止录音

    /// 仅停止音频引擎（在后台线程调用），不碰任何 @Observable 状态，避免数据竞争
    func stopRecordingEngine() {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        audioFile = nil
        audioConverter = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false)
        #endif

    }

    /// 录音引擎停止后的状态清理（主线程调用）
    func finalizeRecording() {
        // 切割最后一个未完成的片段
        if !currentChunkBuffer.isEmpty {
            if !hasSpeechInCurrentChunk {
                currentChunkBuffer = []
            } else {
                cutCurrentChunk()
            }
        }
        
        pauseTimer?.invalidate()
        pauseTimer = nil

        funasrDecodeTimer?.invalidate()
        funasrDecodeTimer = nil

        if funasrStreamCreated {
            funasrStreamCreated = false
            Task {
                _ = await AppleSpeechService.shared.stopStreamingAsync()
            }
        }

        isRecording = false
        currentAmplitude = 0

        var finalBatch: [AudioChunk]?
        var finalDuration: Double = 0.0
        voiceprintBatchLock.withLock {
            if !pendingVoiceprintChunks.isEmpty {
                finalBatch = pendingVoiceprintChunks
                finalDuration = pendingVoiceprintDuration
                pendingVoiceprintChunks = []
                pendingVoiceprintDuration = 0.0
            }
        }
        if let batch = finalBatch {
            Task { [weak self] in
                await self?.processVoiceprintBatch(batch, batchDuration: finalDuration)
                let _ = await self?.incrementalClustering.mergeSimilarClusters(threshold: SettingsManager.shared.clusterMergeDistance)
            }
        } else {
            Task { [weak self] in
                let _ = await self?.incrementalClustering.mergeSimilarClusters(threshold: SettingsManager.shared.clusterMergeDistance)
            }
        }
    }

    /// Waits for every official request enqueued by this recording, including the final chunk.
    @MainActor
    func drainOfficialTranscription() async -> Bool {
        await lastOfficialChunkTask?.value
        lastOfficialChunkTask = nil
        return hasIncompleteOfficialChunks
    }

    // MARK: - 内部方法

    // MARK: - 音频分割（VAD 纯分割器，不参与录制决策）

    /// 始终追加音频到当前片段 buffer，使用 50ms 帧 + 采样计数做 VAD 切段
    /// - Parameter audio: 16kHz 原声（写入 chunk buffer，供识别切片与声纹提取）
    /// - Parameter rawAudio: 原始振幅音频（VAD 停顿检测用，不受增益干扰）
    private func appendAudioAndSegment(_ audio: [Float], rawAudio: [Float]) {
        let settings = SettingsManager.shared
        let frameSize = 800
        let silenceThreshold = settings.silenceThreshold
        let pauseWindowSamples = Int(settings.pauseWindow * 16000)
        let maxChunkSamples = Int(settings.maxChunkDuration * 16000)
        let maxPrerollSamples = 8000

        var frameStart = 0
        while frameStart < audio.count {
            let frameEnd = min(frameStart + frameSize, audio.count)
            let capturedFrameSize = frameEnd - frameStart
            let rawStart = frameStart * rawAudio.count / audio.count
            let rawEnd = frameEnd * rawAudio.count / audio.count
            let rawSum = rawAudio[rawStart..<rawEnd].reduce(Float.zero) { $0 + abs($1) }
            let frameAmplitude = rawSum / Float(max(1, rawEnd - rawStart))

            if currentChunkBuffer.isEmpty {
                chunkBufferStartSample = recordedSampleCount
            }
            currentChunkBuffer.append(contentsOf: audio[frameStart..<frameEnd])
            recordedSampleCount += capturedFrameSize

            if frameAmplitude > silenceThreshold {
                if !hasSpeechInCurrentChunk {
                    hasSpeechInCurrentChunk = true
                    funasrAccumulatedText = ""
                    if funasrStreamCreated {
                        Task { _ = await AppleSpeechService.shared.decodeStreamIncremental() }
                    }
                }
                isListening = true
                silenceSampleCount = 0

                if currentChunkBuffer.count >= maxChunkSamples {
                    // Split at a recent pause when possible, retaining the original positions of both pieces.
                    let lookbackSamples = 5 * 16000
                    if lastPauseSampleIndex > 0, currentChunkBuffer.count - lastPauseSampleIndex < lookbackSamples {
                        let overflowStart = chunkBufferStartSample + lastPauseSampleIndex
                        let overflow = Array(currentChunkBuffer[lastPauseSampleIndex...])
                        currentChunkBuffer = Array(currentChunkBuffer.prefix(lastPauseSampleIndex))
                        cutCurrentChunk()
                        currentChunkBuffer = overflow
                        chunkBufferStartSample = overflowStart
                        hasSpeechInCurrentChunk = true
                    } else {
                        cutCurrentChunk()
                    }
                }
            } else if hasSpeechInCurrentChunk {
                if silenceSampleCount == 0 {
                    lastPauseSampleIndex = currentChunkBuffer.count - capturedFrameSize
                }
                silenceSampleCount += capturedFrameSize
                if silenceSampleCount >= pauseWindowSamples {
                    cutCurrentChunk()
                }
            } else if currentChunkBuffer.count > maxPrerollSamples {
                let droppedSamples = currentChunkBuffer.count - maxPrerollSamples
                currentChunkBuffer.removeFirst(droppedSamples)
                chunkBufferStartSample += droppedSamples
            }

            frameStart = frameEnd
        }
    }

    /// 切割当前音频片段：创建 AudioChunk 加入列表，投递异步转写
    private func cutCurrentChunk() {
        guard let meetingId = currentMeetingId else { return }
        guard !currentChunkBuffer.isEmpty else {
            // 空片段（纯静音后触发），只重置状态
            hasSpeechInCurrentChunk = false
            isListening = false
            return
        }

        // 裁剪尾部静音：从末尾向回搜索，去掉接近零的采样点，防止尾随静音拉低平均能量
        var effectiveLength = currentChunkBuffer.count
        let settings = SettingsManager.shared
        let silenceFloor = settings.noiseGate // 之前写死 0.005，会导致远距离微小声音被裁断
        while effectiveLength > 0 && abs(currentChunkBuffer[effectiveLength - 1]) < silenceFloor {
            effectiveLength -= 1
        }
        guard effectiveLength > 0 else {
            // 全部是静音，直接丢弃
            currentChunkBuffer = []
            hasSpeechInCurrentChunk = false
            isListening = false
            return
        }
        let effectiveSamples = Array(currentChunkBuffer[0..<effectiveLength])

        // 检查片段是否有足够的语音能量（过滤纯噪声片段）
        let minChunkDuration: Double = 0.3  // 短于 0.3s 的片段视为噪声碎片，不予创建
        let effectiveDuration = Double(effectiveLength) / 16000.0
        guard effectiveDuration >= minChunkDuration else {
            AppLog.info("Discarded too-short noise segment duration=\(String(format: "%.3f", effectiveDuration))s")
            currentChunkBuffer = []
            hasSpeechInCurrentChunk = false
            isListening = false
            return
        }

        let avgEnergy = effectiveSamples.reduce(0) { $0 + abs($1) } / Float(effectiveLength)
        let minSpeechEnergy = settings.noiseGate * 0.5 // 平均能量低于此值视为纯噪声，之前写死 0.005 太高
        guard avgEnergy >= minSpeechEnergy else {
            AppLog.info("Discarded low-energy noise segment avgEnergy=\(String(format: "%.5f", avgEnergy))")
            currentChunkBuffer = []
            hasSpeechInCurrentChunk = false
            isListening = false
            return
        }
        
        let chunkStartTime = Double(chunkBufferStartSample) / 16000.0
        let chunkEndTime = chunkStartTime + effectiveDuration

        let chunk = AudioChunk(
            id: "\(meetingId)_chunk_\(chunkCounter)",
            meetingId: meetingId,
            startTime: chunkStartTime,
            endTime: chunkEndTime,
            audioSamples: effectiveSamples,
            text: nil,
            isTranscribing: true,
            speakerLabel: nil
        )
        
        chunkCounter += 1

        // 使用 FunASR 流式累积文本
        let funasrText = funasrAccumulatedText.trimmingCharacters(in: .whitespaces)
        let capturedChunk = chunk
        var updatedChunk = capturedChunk
        let rawText = funasrText.isEmpty ? "" : funasrText

        if transcriptionEngine == .officialCloud {
            updatedChunk.text = rawText
            updatedChunk.isTranscribing = true
            audioChunks.append(updatedChunk)

            // 录音与声纹使用原声，送识别前整段统一放大（单一倍数，不逐帧变化）
            let samplesToTranscribe = AudioLevelNormalizer.normalizedForASRUsingSettings(effectiveSamples)
            let activeHotwords = officialHotwords
            let locale = speechLocale
            let previous = lastOfficialChunkTask
            lastOfficialChunkTask = Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.currentMeetingId == capturedChunk.meetingId else { return }
                let contextualStrings = AppleSpeechService.parseContextualStrings(from: activeHotwords)
                do {
                    let result = try await OfficialCloudTranscriptionService.shared.transcribeLiveChunk(
                        samples: samplesToTranscribe,
                        sampleRate: 16000,
                        hotwords: activeHotwords
                    )
                    var sentences = result.sentences
                    for range in result.untranscribedSpeech {
                        let text = await AppleSpeechService.shared.transcribeSlice(
                            samples: Array(samplesToTranscribe[range]), sampleRate: 16000,
                            localeIdentifier: locale, contextualStrings: contextualStrings
                        )
                        if text.isEmpty {
                            self.hasIncompleteOfficialChunks = true
                        } else {
                            sentences.append(CloudDiarizedSentence(
                                text: text, startTime: Double(range.lowerBound) / 16000,
                                endTime: Double(range.upperBound) / 16000
                            ))
                        }
                    }
                    sentences.sort { ($0.startTime ?? 0) < ($1.startTime ?? 0) }
                    self.applyCloudSentences(sentences, toChunkId: capturedChunk.id, contacts: [], fallbackRawText: rawText)
                    return
                } catch {
                    AppLog.warn("[OfficialCloudASR] Live chunk failed: \(error.localizedDescription), falling back to Apple Native Speech")
                    if let quotaErr = error as? CloudQuotaError, quotaErr.isQuotaExceeded {
                        StoreKitQuotaManager.shared.showQuotaStoreSheet = true
                    }
                }
                let localFallback = await AppleSpeechService.shared.transcribeSlice(
                    samples: samplesToTranscribe,
                    sampleRate: 16000,
                    localeIdentifier: locale,
                    contextualStrings: contextualStrings
                )
                self.pendingCloudVoiceprints.removeValue(forKey: capturedChunk.id)
                if let idx = self.audioChunks.firstIndex(where: { $0.id == capturedChunk.id }) {
                    if !self.audioChunks[idx].isTextEdited {
                        self.audioChunks[idx].text = localFallback.isEmpty ? rawText : localFallback
                    }
                    self.audioChunks[idx].isTranscribing = false
                    if self.audioChunks[idx].text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                        self.hasIncompleteOfficialChunks = true
                    }
                }
                self.onVoiceprintLabelsUpdated?()
            }
        } else if transcriptionEngine == .cloudModel,
           let (cloudModel, apiKey) = TranscriptionEngineCoordinator.shared.getActiveCloudTranscriptionModel() {
            // BYOK 云端大模型转写模式（不消耗内购时长）：先以 isTranscribing = true 加入列表
            updatedChunk.text = rawText
            updatedChunk.isTranscribing = true
            audioChunks.append(updatedChunk)

            // 录音与声纹使用原声，送识别前整段统一放大（单一倍数，不逐帧变化）
            let samplesToTranscribe = AudioLevelNormalizer.normalizedForASRUsingSettings(effectiveSamples)
            let activeHotwords = SettingsManager.shared.hotwords
            Task { [weak self, capturedChunk, samplesToTranscribe, cloudModel, apiKey, rawText, activeHotwords] in
                do {
                    let contacts = await self?.contactsProvider?() ?? []
                    let knownNames = contacts.map(\.name)
                    let diarizedSentences = try await CloudTranscriptionService.shared.transcribeAndDiarizeSamples(
                        samples: samplesToTranscribe,
                        sampleRate: 16000,
                        contextSpeakers: knownNames,
                        model: cloudModel,
                        apiKey: apiKey
                    )

                    await MainActor.run { [weak self] in
                        self?.applyCloudSentences(CloudDiarizedSentence.scopeAnonymousSpeakers(diarizedSentences), toChunkId: capturedChunk.id, contacts: contacts, fallbackRawText: rawText)
                    }
                } catch {
                    AppLog.warn("[LiveCloudASR] Cloud transcription failed: \(error.localizedDescription), falling back to Apple Native Speech")
                    let fallbackLocale = SettingsManager.shared.appleSpeechLocale
                    let contextual = AppleSpeechService.parseContextualStrings(from: activeHotwords)
                    let localFallback = await AppleSpeechService.shared.transcribeSlice(
                        samples: samplesToTranscribe,
                        sampleRate: 16000,
                        localeIdentifier: fallbackLocale,
                        contextualStrings: contextual
                    )
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if let idx = self.audioChunks.firstIndex(where: { $0.id == capturedChunk.id }) {
                            if !self.audioChunks[idx].isTextEdited {
                                self.audioChunks[idx].text = localFallback.isEmpty ? rawText : localFallback
                            }
                            self.audioChunks[idx].isTranscribing = false
                        }
                    }
                }
            }
        } else {
            if transcriptionEngine == .cloudModel {
                AppLog.warn("[LiveCloudASR] Cloud model requested, but no audio model with API-KEY is ready. Falling back to Apple Native Speech.")
            }
            // Apple 原生端侧离线模式：先立即呈现流式草稿，再对当前 VAD 切片做边界对齐与原生标点校准
            updatedChunk.text = rawText
            updatedChunk.isTranscribing = rawText.isEmpty
            audioChunks.append(updatedChunk)

            // 录音与声纹使用原声，送识别前整段统一放大（单一倍数，不逐帧变化）
            let samplesToTranscribe = AudioLevelNormalizer.normalizedForASRUsingSettings(effectiveSamples)
            let localeId = speechLocale
            let contextual = AppleSpeechService.parseContextualStrings(from: SettingsManager.shared.hotwords)
            Task { [weak self, capturedChunk, samplesToTranscribe, rawText, localeId, contextual] in
                let refined = await AppleSpeechService.shared.transcribeSlice(
                    samples: samplesToTranscribe,
                    sampleRate: 16000,
                    localeIdentifier: localeId,
                    contextualStrings: contextual
                )
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if let idx = self.audioChunks.firstIndex(where: { $0.id == capturedChunk.id }) {
                        if !self.audioChunks[idx].isTextEdited {
                            self.audioChunks[idx].text = refined.isEmpty ? rawText : refined
                        }
                        self.audioChunks[idx].isTranscribing = false
                    }
                }
            }
        }
        funasrAccumulatedText = ""  // 重置当前句流式草稿，保持底层 Apple Speech 会话连续自适应

        // 异步投递声纹提取：三种引擎均启用本地 ERes2Net 声纹聚类。
        // BYOK 云端按切片独立编号说话人，跨切片不可比，需由本地声纹统一。
        let useLocalLiveVoiceprint = (transcriptionEngine == .localFunASR)
            || (transcriptionEngine == .officialCloud)
            || (transcriptionEngine == .cloudModel)
        if useLocalLiveVoiceprint {
            enqueueChunkForVoiceprintBatch(updatedChunk)
        }

        // 重置当前片段状态
        currentChunkBuffer = []
        hasSpeechInCurrentChunk = false
        silenceSampleCount = 0
        lastPauseSampleIndex = 0
        isListening = false
    }

    @MainActor
    func applyCloudSentences(
        _ diarizedSentences: [CloudDiarizedSentence],
        toChunkId chunkId: String,
        contacts: [(id: String, name: String, embedding: [Float])],
        fallbackRawText: String
    ) {
        guard let idx = self.audioChunks.firstIndex(where: { $0.id == chunkId }) else { return }
        let baseChunk = self.audioChunks[idx]
        let voiceprints = pendingCloudVoiceprints.removeValue(forKey: chunkId) ?? []
        if baseChunk.isTextEdited {
            self.audioChunks[idx].isTranscribing = false
            return
        }

        if diarizedSentences.isEmpty {
            self.audioChunks[idx].text = fallbackRawText.trimmingCharacters(in: .whitespacesAndNewlines)
            self.audioChunks[idx].isTranscribing = false
            self.onVoiceprintLabelsUpdated?()
            return
        }

        // A provider returns display names, so only a unique contact can be linked automatically.
        let namedContacts = Dictionary(grouping: contacts, by: \.name)
        func contactID(for speaker: String) -> String? {
            guard speaker != "?", !MeetingSpeakerNames.isGeneratedLabel(speaker), let matches = namedContacts[speaker], matches.count == 1 else { return nil }
            return matches[0].id
        }
        if diarizedSentences.count == 1 {
            let sentence = diarizedSentences[0]
            let finalText = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.audioChunks[idx].text = finalText.isEmpty ? fallbackRawText : finalText
            if let range = cloudInterval(sentence, in: baseChunk) {
                self.audioChunks[idx].startTime = range.lowerBound
                self.audioChunks[idx].endTime = range.upperBound
            }
            let speaker = sentence.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            if !baseChunk.isManualEdit, !voiceprints.isEmpty {
                self.audioChunks[idx].speakerLabel = nil
                self.audioChunks[idx].contactId = nil
                self.audioChunks[idx].embedding = nil
                Self.applyOverlappingVoiceprint(voiceprints, to: &self.audioChunks[idx])
            }
            let hasLocalSpeaker = self.audioChunks[idx].embedding != nil && self.audioChunks[idx].speakerLabel != nil
            if !baseChunk.isManualEdit, speaker != "?", !hasLocalSpeaker {
                self.audioChunks[idx].speakerLabel = speaker
                self.audioChunks[idx].contactId = contactID(for: speaker)
                if let matched = self.audioChunks[idx].contactId {
                    self.onSpeakerMatched?(matched, speaker)
                } else if !self.discoveredSpeakerLabels.contains(speaker) {
                    self.discoveredSpeakerLabels.insert(speaker)
                    self.onNewSpeakerDiscovered?(speaker)
                }
            }
            self.audioChunks[idx].isTranscribing = false
        } else {
            self.audioChunks.remove(at: idx)

            let totalDur = max(0.1, baseChunk.endTime - baseChunk.startTime)
            let totalChars = max(1, diarizedSentences.reduce(0) { $0 + max(1, $1.text.count) })
            var currentStart = baseChunk.startTime

            for (i, sentence) in diarizedSentences.enumerated() {
                let subStart: Double
                let subEnd: Double
                if let range = cloudInterval(sentence, in: baseChunk) {
                    subStart = range.lowerBound
                    subEnd = range.upperBound
                } else {
                    let ratio = Double(max(1, sentence.text.count)) / Double(totalChars)
                    subStart = currentStart
                    subEnd = (i == diarizedSentences.count - 1)
                        ? baseChunk.endTime
                        : min(baseChunk.endTime, currentStart + totalDur * ratio)
                }
                currentStart = subEnd

                let speaker = sentence.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
                var subChunk = AudioChunk(
                    id: "\(baseChunk.id)_\(i)",
                    meetingId: baseChunk.meetingId,
                    startTime: subStart,
                    endTime: subEnd,
                    audioSamples: [],
                    text: sentence.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    isTranscribing: false,
                    speakerLabel: baseChunk.isManualEdit ? baseChunk.speakerLabel : speaker,
                    contactId: baseChunk.isManualEdit ? baseChunk.contactId : contactID(for: speaker),
                    isManualEdit: baseChunk.isManualEdit
                )
                Self.applyOverlappingVoiceprint(voiceprints, to: &subChunk)
                self.audioChunks.append(subChunk)

                if !baseChunk.isManualEdit, subChunk.embedding == nil, speaker != "?" {
                    if let matched = subChunk.contactId {
                        self.onSpeakerMatched?(matched, speaker)
                    } else if !self.discoveredSpeakerLabels.contains(speaker) {
                        self.discoveredSpeakerLabels.insert(speaker)
                        self.onNewSpeakerDiscovered?(speaker)
                    }
                }
            }
            self.audioChunks.sort { $0.startTime < $1.startTime }
        }
        self.mergeConsecutiveSameSpeakerChunks()
        self.onVoiceprintLabelsUpdated?()
    }

    @MainActor
    func applyVoiceprintTurns(_ turnsByChunk: [String: [VoiceprintTurn]]) {
        for index in audioChunks.indices {
            let chunk = audioChunks[index]
            // Only cloud-generated subrows have the extra "_<index>" after the VAD chunk ID.
            let sourceID = chunk.id.lastIndex(of: "_").map { String(chunk.id[..<$0]) }
            guard let turns = turnsByChunk[chunk.id] ?? sourceID.flatMap({ turnsByChunk[$0] }) else { continue }
            if chunk.isTranscribing, transcriptionEngine != .localFunASR, turnsByChunk[chunk.id] != nil {
                pendingCloudVoiceprints[chunk.id] = turns
            }
            Self.applyOverlappingVoiceprint(turns, to: &audioChunks[index])
        }
        mergeConsecutiveSameSpeakerChunks()
        onVoiceprintLabelsUpdated?()
    }

    private static func applyOverlappingVoiceprint(_ turns: [VoiceprintTurn], to chunk: inout AudioChunk) {
        guard !chunk.isManualEdit else { return }
        var durations: [String: Double] = [:]
        var voices: [String: VoiceprintTurn] = [:]
        for turn in turns {
            let overlap = min(chunk.endTime, turn.end) - max(chunk.startTime, turn.start)
            guard overlap > 0 else { continue }
            let key = turn.contactID ?? turn.label
            durations[key, default: 0] += overlap
            voices[key] = turn
        }
        let ordered = durations.sorted { $0.value > $1.value }
        guard let first = ordered.first, first.value >= min(0.15, (chunk.endTime - chunk.startTime) / 2),
              first.value > (ordered.dropFirst().first?.value ?? 0), let voice = voices[first.key] else { return }
        chunk.speakerLabel = voice.label
        chunk.contactId = voice.contactID
        chunk.embedding = voice.embedding
    }

    private func cloudInterval(_ sentence: CloudDiarizedSentence, in chunk: AudioChunk) -> ClosedRange<Double>? {
        guard let start = sentence.startTime, let end = sentence.endTime,
              start.isFinite, end.isFinite, end > start else { return nil }
        let lower = max(chunk.startTime, chunk.startTime + start)
        let upper = min(chunk.endTime, chunk.startTime + end)
        guard lower < upper else { return nil }
        return lower...upper
    }

    /// 将转写完成的片段存入 30 秒攒批池，当攒满 30 秒连续 VAD 语音时批量提取高精声纹
    private func enqueueChunkForVoiceprintBatch(_ chunk: AudioChunk) {
        var batchToProcess: [AudioChunk]?
        var totalDuration: Double = 0.0
        
        voiceprintBatchLock.withLock {
            pendingVoiceprintChunks.append(chunk)
            let dur = max(0.5, chunk.endTime - chunk.startTime)
            pendingVoiceprintDuration += dur
            
            // 攒满 8 秒连续 VAD 语音（或不少于 4 个句段）触发一次高精声纹提取，实现全覆盖与秒级响应
            if pendingVoiceprintDuration >= 8.0 || pendingVoiceprintChunks.count >= 4 {
                batchToProcess = pendingVoiceprintChunks
                totalDuration = pendingVoiceprintDuration
                pendingVoiceprintChunks = []
                pendingVoiceprintDuration = 0.0
            }
        }
        
        if let batch = batchToProcess {
            Task { [weak self] in
                await self?.processVoiceprintBatch(batch, batchDuration: totalDuration)
            }
        }
    }

    /// 批量处理连续 VAD 句段：句段之间插入静音后拼接，Pyannote 精细切分 + ERes2Net 声纹；
    /// 子段映射回录音全局时间后再做联系人匹配与增量聚类，跨批次的连续发言继承基于真实时间判断。
    private func processVoiceprintBatch(_ batch: [AudioChunk], batchDuration: Double) async {
        let timeline = VoiceprintBatchTimeline(chunks: batch.map {
            VoiceprintBatchTimeline.Chunk(id: $0.id, globalStart: $0.startTime, samples: $0.audioSamples)
        })
        guard !timeline.samples.isEmpty else { return }
        AppLog.info("[AudioRecorder] Voiceprint batch start: count=\(batch.count), dur=\(String(format: "%.1f", batchDuration))s, totalSamples=\(timeline.samples.count)")

        let hybridSegments = await DiarizationService.shared.extractHybridSegments(
            from: timeline.samples,
            allSamples: timeline.samples,
            globalOffset: 0.0
        )
        guard !hybridSegments.isEmpty else {
            AppLog.warn("[AudioRecorder] Voiceprint batch hybrid extraction returned empty")
            return
        }

        let profiles = await voiceprintProfilesProvider?() ?? []
        let threshold = SettingsManager.shared.liveMatchingThreshold
        var matchedContacts: [String: String] = [:]
        var labeled: [(localStart: Double, localEnd: Double, label: String, contactID: String?, embedding: [Float])] = []

        for sub in hybridSegments.sorted(by: { $0.start < $1.start }) {
            guard let global = timeline.globalInterval(localStart: sub.start, localEnd: sub.end) else { continue }
            let duration = global.end - global.start
            var label: String
            var contactID: String?

            // 短片段（<1.0s）声纹置信度低，跳过联系人匹配，由增量聚类按声纹或发言连续性继承
            if duration >= 1.0, let match = SpeakerMatcher.matchSingle(
                embedding: sub.embedding, against: profiles, threshold: threshold
            ) {
                label = match.contactName
                let isParent = profiles.first { $0.id == match.contactId }?.sourceType == .parentMeeting
                contactID = isParent ? nil : match.contactId
                if let contactID { matchedContacts[contactID] = label }
            } else {
                label = await incrementalClustering.addEmbedding(
                    sub.embedding,
                    duration: duration,
                    startTime: global.start,
                    endTime: global.end
                )
            }
            // 新出现的说话人（匿名簇或父会议名字）实时登记为参会人；短段返回 "?" 时不登记
            if contactID == nil, label != "?", !discoveredSpeakerLabels.contains(label) {
                discoveredSpeakerLabels.insert(label)
                onNewSpeakerDiscovered?(label)
            }
            labeled.append((sub.start, sub.end, label, contactID, sub.embedding))
        }

        var turnsByChunk: [String: [VoiceprintTurn]] = [:]
        for item in labeled where item.label != "?" {
            for piece in timeline.pieces(localStart: item.localStart, localEnd: item.localEnd) {
                turnsByChunk[piece.chunkId, default: []].append(VoiceprintTurn(
                    start: piece.start, end: piece.end, label: item.label,
                    contactID: item.contactID, embedding: item.embedding
                ))
            }
        }
        // 同说话人重叠片段合并去重，防止底层多轨分割带来的双倍计分
        let updates = turnsByChunk.mapValues(Self.mergeOverlappingTurns)
        await MainActor.run {
            self.applyVoiceprintTurns(updates)
        }

        for (contactId, contactName) in matchedContacts {
            onSpeakerMatched?(contactId, contactName)
        }
    }

    static func mergeOverlappingTurns(_ turns: [VoiceprintTurn]) -> [VoiceprintTurn] {
        let grouped = Dictionary(grouping: turns) { $0.contactID ?? $0.label }
        var merged: [VoiceprintTurn] = []
        for group in grouped.values {
            var current: [VoiceprintTurn] = []
            for turn in group.sorted(by: { $0.start < $1.start }) {
                if let last = current.last, turn.start <= last.end + 0.1 {
                    current[current.count - 1] = VoiceprintTurn(
                        start: last.start, end: max(last.end, turn.end), label: last.label,
                        contactID: last.contactID, embedding: last.embedding
                    )
                } else {
                    current.append(turn)
                }
            }
            merged.append(contentsOf: current)
        }
        return merged.sorted { $0.start < $1.start }
    }

    /// 在给已完成语音片段打上发言人标签后，自动合并相邻的同发言人片段，避免界面过于碎片化
    @MainActor
    private func mergeConsecutiveSameSpeakerChunks() {
        guard self.audioChunks.count > 1 else { return }
        var merged: [AudioChunk] = []
        
        for chunk in self.audioChunks {
            if var last = merged.last,
               last.speakerLabel == chunk.speakerLabel,
               last.speakerLabel != nil, last.speakerLabel != "?",
               !last.isTranscribing, !chunk.isTranscribing,
               last.contactId == chunk.contactId,
               !last.isManualEdit, !chunk.isManualEdit, !last.isTextEdited, !chunk.isTextEdited {
                
                // 如果是同一个说话人，且相隔不超过 0 秒，则进行合并（已禁用自动合并）
                if chunk.startTime - last.endTime < 0 {
                    last.endTime = max(last.endTime, chunk.endTime)
                    last.audioSamples.append(contentsOf: chunk.audioSamples)
                    if let t1 = last.text, let t2 = chunk.text {
                        last.text = t1 + (t2.isEmpty ? "" : " " + t2)
                    } else {
                        last.text = last.text ?? chunk.text
                    }
                    merged[merged.count - 1] = last
                    continue
                }
            }
            merged.append(chunk)
        }
        self.audioChunks = merged
    }

    /// 计算原始音频的平均幅度（用于 VAD 静音检测，不受增益干扰）
    private func computeAmplitude(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let frameLength = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<frameLength {
            sum += abs(channelData[i])
        }
        return sum / Float(frameLength)
    }
    
    /// 实时识别草稿的自适应语音增强：按当前帧组峰值计算增益（只用于喂给流式识别器，不写入录音与声纹）
    /// - 有语音时（峰值 > 噪声门限）：放大到目标峰值，受最大增益与 0.95 安全峰值限制
    /// - 静音/纯噪声时（峰值 ≤ 门限）：不放大，避免抬升底噪
    private func applySpeechEnhancement(to samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }
        var peak: Float = 0
        for sample in samples { peak = max(peak, abs(sample)) }

        let settings = SettingsManager.shared
        guard peak > settings.noiseGate else { return samples }
        let neededGain = settings.targetPeak / peak
        let rawGain = max(settings.baseGain, neededGain)
        let safeGainLimit: Float = 0.95 / max(peak, 0.001)
        let gain = min(rawGain, safeGainLimit, settings.maxGain)
        guard gain != 1 else { return samples }
        return samples.map { max(-1.0, min(1.0, $0 * gain)) }
    }

    // MARK: - 用户手动编辑

    /// 更新指定 AudioChunk 的文本（用户手动编辑）
    func updateChunkText(chunkId: String, newText: String) {
        if let idx = audioChunks.firstIndex(where: { $0.id == chunkId }) {
            audioChunks[idx].text = newText
            audioChunks[idx].isTextEdited = true
        }
    }

    /// 更新指定 AudioChunk 的发言人标签（用户手动分配）
    func updateChunkSpeaker(chunkId: String, newSpeaker: String, contactId: String? = nil) {
        if let idx = audioChunks.firstIndex(where: { $0.id == chunkId }) {
            audioChunks[idx].speakerLabel = newSpeaker
            audioChunks[idx].contactId = contactId
            audioChunks[idx].isManualEdit = true
        }
    }

    /// 批量重命名所有 AudioChunk 中匹配 oldName 的发言人标签
    func batchRenameChunkSpeaker(oldName: String, newName: String) {
        for i in 0..<audioChunks.count {
            if audioChunks[i].speakerLabel == oldName {
                audioChunks[i].speakerLabel = newName
                audioChunks[i].isManualEdit = true
            }
        }
    }
}

// MARK: - 错误类型

enum RecorderError: LocalizedError {
    case microphoneAccessDenied
    case cloudModelUnavailable
    case noSpeechTranscript
    case audioResampleFailed
    case audioResampleFailedWithError(Error)

    var errorDescription: String? {
        switch self {
        case .microphoneAccessDenied: return loc("mic_permission_denied")
        case .cloudModelUnavailable: return loc("cloud_model_not_ready")
        case .noSpeechTranscript: return loc("no_transcript")
        case .audioResampleFailed: return loc("audio_resample_failed")
        case .audioResampleFailedWithError(let err): return "\(loc("audio_resample_failed")): \(err.localizedDescription)"
        }
    }
}
