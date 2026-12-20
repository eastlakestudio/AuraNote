import XCTest
@testable import AuraNote

@MainActor
final class SettingsManagerTests: XCTestCase {
    
    private var testDefaults: UserDefaults!
    
    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "AuruNoteTests")
        testDefaults.removePersistentDomain(forName: "AuruNoteTests")
        SettingsManager.shared.defaults = testDefaults
    }
    
    override func tearDown() {
        SettingsManager.shared.defaults = .standard
        KeychainHelper.delete(forKey: "llm_token")
        super.tearDown()
    }
    
    func testFirstSessionIsOfflineAndExplicitChoicesArePreserved() {
        let cloud = CloudModelManager.shared
        let previousModels = cloud.models
        cloud.models = CloudModelManager.fallbackModels
        defer { cloud.models = previousModels }

        let manager = SettingsManager.shared
        XCTAssertEqual(manager.transcriptionEngine, .localFunASR)
        XCTAssertEqual(manager.sessionTranscriptionEngine, .localFunASR)
        manager.transcriptionEngine = .cloudModel
        XCTAssertEqual(manager.sessionTranscriptionEngine, .cloudModel)
        manager.sessionTranscriptionEngine = .officialCloud
        XCTAssertEqual(manager.sessionTranscriptionEngine, .officialCloud)
        XCTAssertEqual(manager.transcriptionEngine, .cloudModel)
    }

    func testSettingsLoadDefaultValues() {
        let manager = SettingsManager.shared
        manager.load()
        
        // 验证加载的默认属性是否符合预期
        XCTAssertEqual(manager.llmURL, "")
        XCTAssertEqual(manager.llmToken, "")
        XCTAssertEqual(manager.llmModel, "gpt-4o")
        XCTAssertEqual(manager.selectedVoice, "openai/whisper-large-v3")
    }
    
    func testSpeakerPresetTracksSavedValuesAndManualAdjustments() {
        let manager = SettingsManager.shared
        manager.load()
        XCTAssertEqual(SpeakerPreset.current(in: manager), .standard)

        SpeakerPreset.balanced.apply(to: manager)
        XCTAssertEqual(manager.matchingThreshold, 0.63)
        XCTAssertEqual(manager.highConfidenceThreshold, 0.655)
        XCTAssertEqual(SpeakerPreset.current(in: manager), .balanced)

        manager.pauseWindow = 1.2
        XCTAssertNil(SpeakerPreset.current(in: manager))
        XCTAssertEqual(manager.pauseWindow, 1.2)
        SpeakerPreset.aggressive.apply(to: manager)
        XCTAssertEqual(manager.incrementalClusteringDistance, 0.55)
        XCTAssertEqual(manager.pauseWindow, 1.0)

        for preset in SpeakerPreset.allCases {
            preset.apply(to: manager)
            manager.load()
            XCTAssertEqual(SpeakerPreset.current(in: manager), preset)
        }

        SpeakerPreset.standard.apply(to: manager)
        XCTAssertEqual(manager.matchingThreshold, 0.55)
        XCTAssertEqual(manager.highConfidenceThreshold, 0.60)
    }

    func testExplicitSeparationDistancesSurviveReload() {
        let manager = SettingsManager.shared
        manager.incrementalClusteringDistance = 0.36
        manager.clusterMergeDistance = 0.30
        manager.load()
        XCTAssertEqual(manager.incrementalClusteringDistance, 0.36)
        XCTAssertEqual(manager.clusterMergeDistance, 0.30)
    }

    func testSettingsSaveAndLoad() {
        let manager = SettingsManager.shared
        
        // 修改配置数据
        manager.llmURL = "https://api.deepseek.com/v1"
        manager.llmToken = "sk-test-token-123456"
        manager.llmModel = "deepseek-chat"
        manager.selectedVoice = "openai/whisper-large-v3"
        manager.langSetting = "en"
        manager.summaryPrompt = "这是一个测试自定义提示词_test_suite_val"
        manager.summaryPrompt = "这是一个测试自定义提示词_test_suite_val"
        
        // 保存配置
        manager.save()
        
        // 验证 UserDefaults 直接存储的值（llmToken 已迁移到 Keychain，不再存于 UserDefaults）
        let defaults = testDefaults!
        XCTAssertEqual(defaults.string(forKey: "llm_url"), "https://api.deepseek.com/v1")
        XCTAssertNil(defaults.string(forKey: "llm_token")) // token 不在 UserDefaults 中
        XCTAssertEqual(KeychainHelper.read(forKey: "llm_token"), "sk-test-token-123456") // token 在 Keychain 中
        XCTAssertEqual(defaults.string(forKey: "llm_model"), "deepseek-chat")
        XCTAssertEqual(defaults.string(forKey: "voice_model"), "openai/whisper-large-v3")
        XCTAssertEqual(defaults.string(forKey: "summary_prompt"), "这是一个测试自定义提示词_test_suite_val")
        XCTAssertEqual(defaults.string(forKey: "ui_language"), "en")
        
        // 重新 load 并验证 manager 内的数据是否正确同步更新
        manager.load()
        XCTAssertEqual(manager.llmURL, "https://api.deepseek.com/v1")
        XCTAssertEqual(manager.llmToken, "sk-test-token-123456")
        XCTAssertEqual(manager.llmModel, "deepseek-chat")
        XCTAssertEqual(manager.selectedVoice, "openai/whisper-large-v3")
        XCTAssertEqual(manager.summaryPrompt, "这是一个测试自定义提示词_test_suite_val")
        XCTAssertEqual(manager.langSetting, "en")
        
        XCTAssertTrue(manager.isLLMConfigured)
    }

    // MARK: - 多引擎就绪与自适应切换测试

    func testEngineReadinessWithCloudModelAndKey() {
        let manager = SettingsManager.shared
        let cloudManager = CloudModelManager.shared
        let previousModels = cloudManager.models
        let model = CloudModel(id: "test-audio-\(UUID().uuidString)", name: "Audio", provider: "Test",
                               apiURL: "https://audio.example.test/v1/chat/completions", modelName: "audio",
                               isCustom: true, supportsAudio: true)
        cloudManager.models = [model]
        defer {
            cloudManager.deleteApiKey(for: model.id)
            cloudManager.models = previousModels
        }
        XCTAssertEqual(manager.sessionTranscriptionEngine, .localFunASR)
        XCTAssertTrue(cloudManager.saveApiKey("test-audio-key", for: model.id))
        // 旧用户已配置可用的语音模型，但还没有独立的引擎偏好。
        XCTAssertEqual(manager.sessionTranscriptionEngine, .cloudModel)
        XCTAssertTrue(TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady)
        XCTAssertTrue(manager.isCurrentEngineReady)
        XCTAssertTrue(manager.isModelAvailable)

        manager.transcriptionEngine = .localFunASR
        XCTAssertEqual(manager.sessionTranscriptionEngine, .localFunASR)
    }

    func testEngineReadinessWithoutKey() {
        let manager = SettingsManager.shared
        manager.transcriptionEngine = .cloudModel

        let cloudManager = CloudModelManager.shared
        cloudManager.load()
        // 清理所有音频模型的 Key
        for model in cloudManager.models where model.isAudioTranscribeCapable {
            cloudManager.deleteApiKey(for: model.id)
        }

        // 验证在没有任何 Key 情况下，云端转写未就绪，isModelAvailable 返回 false
        XCTAssertFalse(TranscriptionEngineCoordinator.shared.isCloudTranscriptionReady)
        XCTAssertFalse(manager.isCurrentEngineReady)
        XCTAssertFalse(manager.isModelAvailable)
    }

    func testAutoSwitchToCloudOnLocalModelDeletion() {
        let manager = SettingsManager.shared
        manager.transcriptionEngine = .localFunASR
        manager.removeAllLocalASRModels()

        // 2.0.0 起本地离线引擎为 Apple 原生端侧语音（0 MB 免下载），清理旧版 FunASR 缓存后依然保持就绪
        XCTAssertEqual(manager.transcriptionEngine, .localFunASR)
        XCTAssertTrue(manager.isCurrentEngineReady)
        XCTAssertTrue(manager.isModelAvailable)
    }

    func testLegacyModelCacheSizeCountsOnlyRemovableFiles() throws {
        let models = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: models) }

        let funASR = models.appendingPathComponent("funasr")
        let whisperKit = models.appendingPathComponent("argmaxinc")
        let other = models.appendingPathComponent("other")
        for directory in [funASR, whisperKit, other] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(repeating: 0, count: 32).write(to: other.appendingPathComponent("unrelated.onnx"))
        XCTAssertEqual(SettingsManager.legacyModelCacheBytes(in: models), 0)

        try Data(repeating: 0, count: 4).write(to: funASR.appendingPathComponent("model.onnx"))
        try Data(repeating: 0, count: 8).write(to: whisperKit.appendingPathComponent("model.bin"))
        XCTAssertEqual(SettingsManager.legacyModelCacheBytes(in: models), 12)
    }

    func testEngineDidChangeNotification() {
        let manager = SettingsManager.shared
        let expectation = expectation(description: "Wait for engineDidChangeNotification")

        let observer = NotificationCenter.default.addObserver(
            forName: SettingsManager.engineDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            expectation.fulfill()
        }

        manager.transcriptionEngine = .cloudModel
        wait(for: [expectation], timeout: 1.0)
        NotificationCenter.default.removeObserver(observer)
    }

    func testObservableTrackingFiresOnEngineLocaleAndPrivacyConsentChanges() {
        let manager = SettingsManager.shared
        manager.transcriptionEngine = .localFunASR

        var engineChangedCount = 0
        withObservationTracking {
            _ = manager.transcriptionEngine
        } onChange: {
            engineChangedCount += 1
        }
        manager.transcriptionEngine = .officialCloud
        XCTAssertEqual(engineChangedCount, 1, "切换转写引擎必须触发 SwiftUI @Observable 视图刷新")

        var localeChangedCount = 0
        withObservationTracking {
            _ = manager.appleSpeechLocale
        } onChange: {
            localeChangedCount += 1
        }
        manager.appleSpeechLocale = "en-US"
        XCTAssertEqual(localeChangedCount, 1, "切换 Apple 原生识别语言必须触发 SwiftUI @Observable 视图刷新")

        // 按云服务商隔离的隐私同意读写与 @Observable 追踪
        XCTAssertFalse(manager.hasOfficialCloudPrivacyConsent(for: .aliyunQwen))
        XCTAssertFalse(manager.hasOfficialCloudPrivacyConsent(for: .microsoftMAI))

        var consentChangedCount = 0
        withObservationTracking {
            _ = manager.hasOfficialCloudPrivacyConsent(for: .aliyunQwen)
        } onChange: {
            consentChangedCount += 1
        }
        manager.setOfficialCloudPrivacyConsent(true, for: .aliyunQwen)
        XCTAssertEqual(consentChangedCount, 1)
        XCTAssertTrue(manager.hasOfficialCloudPrivacyConsent(for: .aliyunQwen))
        XCTAssertFalse(manager.hasOfficialCloudPrivacyConsent(for: .microsoftMAI), "阿里云百炼授权不得串通替代 Microsoft MAI 授权")

        // 验证 BYOK 显示名不再含有误导性的“免费 / Free”字样
        XCTAssertFalse(TranscriptionEngineType.cloudModel.displayName.contains("免费"))
        XCTAssertFalse(TranscriptionEngineType.cloudModel.displayName.lowercased().contains("free"))

        // 验证调试开关仅在 Debug 构建开放，Release 正式版彻底禁用
        XCTAssertTrue(SettingsManager.isDebugOptionAvailable(isDebugBuild: true))
        XCTAssertFalse(SettingsManager.isDebugOptionAvailable(isDebugBuild: false))
    }
}
