import XCTest
@testable import AuraNote

@MainActor
final class CloudModelTests: XCTestCase {

    private var testDefaults: UserDefaults!
    private let testModelIdA = "test-model-alpha"
    private let testModelIdB = "test-model-beta"

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "AuraNoteCloudTests")
        testDefaults.removePersistentDomain(forName: "AuraNoteCloudTests")
        CloudModelManager.shared.defaults = testDefaults
    }

    override func tearDown() {
        KeychainHelper.deleteAPIKey(forModelId: testModelIdA)
        KeychainHelper.deleteAPIKey(forModelId: testModelIdB)
        CloudModelManager.shared.defaults = .standard
        super.tearDown()
    }

    // MARK: - 1. JSON 解析与安全性断言

    func testCloudModelsJSONValidityAndSecurity() throws {
        let jsonURL: URL? = {
            if let bundleURL = Bundle.main.url(forResource: "cloud_models", withExtension: "json") {
                return bundleURL
            }
            // 测试工程直接文件路径查找
            let currentPath = URL(fileURLWithPath: #file)
            let projectRoot = currentPath.deletingLastPathComponent().deletingLastPathComponent()
            let resourceURL = projectRoot.appendingPathComponent("AuraNote/Resources/cloud_models.json")
            if FileManager.default.fileExists(atPath: resourceURL.path) {
                return resourceURL
            }
            return nil
        }()

        XCTAssertNotNil(jsonURL, "cloud_models.json 文件必须存在于项目或 Bundle 中")
        guard let url = jsonURL else { return }

        let data = try Data(contentsOf: url)
        let jsonString = String(data: data, encoding: .utf8) ?? ""

        // 安全断言：JSON 文件中绝不应包含明文 key 或 token 字段赋值
        XCTAssertFalse(jsonString.contains("sk-"), "JSON 预置文件绝不可包含真实的 API Key")
        XCTAssertFalse(jsonString.lowercased().contains("\"apikey\""), "JSON 预置文件绝不可定义 apiKey 字段")
        XCTAssertFalse(jsonString.lowercased().contains("\"api_key\""), "JSON 预置文件绝不可定义 api_key 字段")

        let decodedModels = try JSONDecoder().decode([CloudModel].self, from: data)
        XCTAssertFalse(decodedModels.isEmpty, "解密后的模型列表不可为空")

        for model in decodedModels {
            XCTAssertFalse(model.id.isEmpty, "模型 ID 不可为空")
            XCTAssertFalse(model.name.isEmpty, "模型显示名称不可为空")
            if model.isCustomConfigurable || model.audioEndpointType == .azureSpeech {
                XCTAssertTrue(model.apiURL.isEmpty, "自定义和 Azure 地址由用户填写")
            } else {
                XCTAssertTrue(model.apiURL.hasPrefix("https://"))
            }
            if !model.isCustomConfigurable { XCTAssertFalse(model.modelName.isEmpty) }
            XCTAssertFalse(model.provider.isEmpty, "模型供应商标签不可为空")
        }

        for catalog in [decodedModels, CloudModelManager.fallbackModels] {
            XCTAssertEqual(catalog.map(\.id), ["custom", "custom-summary"])
            XCTAssertEqual(catalog.filter(\.isAudioTranscribeCapable).map(\.id), ["custom"])
            XCTAssertEqual(catalog.filter(\.isTextSummaryCapable).map(\.id), ["custom", "custom-summary"])
            XCTAssertTrue(catalog.allSatisfy(\.isCustomConfigurable))
        }
    }

    func testCatalogUpgradeRemovesOldPresetsAndRetainsUserCustomConfiguration() throws {
        let presets = CloudModelManager.fallbackModels
        let retired = CloudModel(
            id: "gpt-4o", name: "Old Preset", provider: "OpenAI",
            apiURL: "https://api.openai.com/v1/chat/completions", modelName: "gpt-4o"
        )
        var custom = try XCTUnwrap(presets.first { $0.id == "custom" })
        custom.apiURL = "https://byok.example/v1/chat/completions"
        custom.modelName = "my-audio-model"
        var customSummary = try XCTUnwrap(presets.first { $0.id == "custom-summary" })
        customSummary.apiURL = "https://summary.example/v1/chat/completions"
        customSummary.modelName = "my-summary-model"

        let upgraded = CloudModelManager.mergePresets(presets, savedModels: [retired, custom, customSummary])
        XCTAssertEqual(upgraded.count, 2)
        XCTAssertFalse(upgraded.contains { $0.id == retired.id })
        XCTAssertEqual(upgraded.first { $0.id == "custom" }, custom)
        XCTAssertEqual(upgraded.first { $0.id == "custom-summary" }, customSummary)
        XCTAssertTrue(custom.hasConfiguredEndpoint)
        XCTAssertTrue(customSummary.hasConfiguredEndpoint)
    }

    // MARK: - 2. KeychainHelper 安全存储与模型隔离测试

    func testKeychainAPIKeyStorageAndIsolation() {
        let testKeyA = "sk-alpha-test-secret-123456"
        let testKeyB = "sk-beta-test-secret-789012"

        // 写入 A
        let saveResultA = KeychainHelper.saveAPIKey(testKeyA, forModelId: testModelIdA)
        XCTAssertTrue(saveResultA, "保存模型 A 的 API Key 应成功")

        // 写入 B
        let saveResultB = KeychainHelper.saveAPIKey(testKeyB, forModelId: testModelIdB)
        XCTAssertTrue(saveResultB, "保存模型 B 的 API Key 应成功")

        // 验证隔离读取
        let readKeyA = KeychainHelper.readAPIKey(forModelId: testModelIdA)
        let readKeyB = KeychainHelper.readAPIKey(forModelId: testModelIdB)
        XCTAssertEqual(readKeyA, testKeyA, "模型 A 读出的 Key 必须与写入一致")
        XCTAssertEqual(readKeyB, testKeyB, "模型 B 读出的 Key 必须与写入一致")
        XCTAssertNotEqual(readKeyA, readKeyB, "不同模型的 Key 必须彼此物理隔离")

        // 删除 A，验证不影响 B
        let deleteResultA = KeychainHelper.deleteAPIKey(forModelId: testModelIdA)
        XCTAssertTrue(deleteResultA, "删除模型 A 的 Key 应成功")
        XCTAssertNil(KeychainHelper.readAPIKey(forModelId: testModelIdA), "删除后模型 A 的 Key 应为空")
        XCTAssertEqual(KeychainHelper.readAPIKey(forModelId: testModelIdB), testKeyB, "删除模型 A 绝不可影响模型 B")
    }

    func testKeychainMaskedKeyUtility() {
        XCTAssertEqual(KeychainHelper.maskedKey(""), "")
        XCTAssertEqual(KeychainHelper.maskedKey("123"), "******")
        XCTAssertEqual(KeychainHelper.maskedKey("123456"), "******")
        
        let longKey = "sk-proj-abcdef1234567890"
        let masked = KeychainHelper.maskedKey(longKey)
        XCTAssertTrue(masked.contains("***"), "脱敏 Key 必须包含掩码星号")
        XCTAssertFalse(masked.contains("abcdef123456"), "脱敏 Key 绝不可包含完整中间敏感字符")
        XCTAssertTrue(masked.hasPrefix("sk-"), "脱敏 Key 应保留简短前缀以便辨识")
    }

    // MARK: - 3. CloudModelManager 状态与模型选择测试

    func testCloudModelManagerLifecycle() {
        let manager = CloudModelManager.shared
        manager.load()

        XCTAssertFalse(manager.models.isEmpty, "管理器中加载的模型不可为空")

        // 测试模型切换
        if let firstModel = manager.models.first {
            manager.selectedModelId = firstModel.id
            XCTAssertEqual(manager.selectedModel.id, firstModel.id)
        }

        // 测试 Key 存取联动
        let dummyKey = "sk-manager-test-key"
        manager.saveApiKey(dummyKey, for: testModelIdA)
        XCTAssertEqual(manager.apiKey(for: testModelIdA), dummyKey)

        manager.deleteApiKey(for: testModelIdA)
        XCTAssertEqual(manager.apiKey(for: testModelIdA), "")
    }

    func testSummarySelectionAndExplicitTranscriptionUseIndependentModels() {
        let manager = CloudModelManager.shared
        let settings = SettingsManager.shared
        let previousModels = manager.models
        let previousSelection = manager.selectedModelId
        let previousSettingsDefaults = settings.defaults
        settings.defaults = testDefaults
        defer {
            manager.models = previousModels
            manager.selectedModelId = previousSelection
            settings.defaults = previousSettingsDefaults
        }

        let first = CloudModel(
            id: testModelIdA, name: "First", provider: "Test",
            apiURL: "https://first.example.test/v1/chat/completions", modelName: "first",
            supportsAudio: true
        )
        let second = CloudModel(
            id: testModelIdB, name: "Second", provider: "Test",
            apiURL: "https://second.example.test/v1/chat/completions", modelName: "second",
            supportsAudio: true
        )
        manager.models = [first, second]
        manager.selectedModelId = first.id
        let transcription = TranscriptionEngineCoordinator.shared

        XCTAssertTrue(manager.saveApiKey("first-test-key", for: first.id))
        XCTAssertEqual(manager.summaryModel?.id, first.id)
        XCTAssertEqual(transcription.getActiveCloudTranscriptionModel()?.model.id, first.id)
        XCTAssertFalse(settings.hasCloudTranscriptionModelSelection)

        transcription.migrateCloudTranscriptionSelectionIfNeeded()
        XCTAssertTrue(settings.hasCloudTranscriptionModelSelection)
        XCTAssertEqual(settings.cloudTranscriptionModelId, first.id)

        manager.summaryModelId = second.id
        XCTAssertEqual(manager.selectedModelId, first.id)
        XCTAssertEqual(testDefaults.string(forKey: "cloud_summary_model_id"), second.id)
        XCTAssertNil(manager.activeSummaryConfiguration)
        XCTAssertEqual(transcription.getActiveCloudTranscriptionModel()?.model.id, first.id)

        settings.cloudTranscriptionModelId = second.id
        XCTAssertEqual(transcription.selectedCloudTranscriptionModel?.id, second.id)
        XCTAssertNil(transcription.getActiveCloudTranscriptionModel())

        XCTAssertTrue(manager.saveApiKey("second-test-key", for: second.id))
        XCTAssertEqual(manager.activeSummaryConfiguration?.apiKey, "second-test-key")
        XCTAssertEqual(transcription.getActiveCloudTranscriptionModel()?.model.id, second.id)

        manager.summaryModelId = ""
        XCTAssertEqual(manager.summaryModel?.id, first.id)
        XCTAssertEqual(transcription.getActiveCloudTranscriptionModel()?.model.id, second.id)
    }

    func testNewSummaryKeyDoesNotEnableTranscriptionWhenUsingSeparateCustomSlots() {
        let manager = CloudModelManager.shared
        let settings = SettingsManager.shared
        let previousModels = manager.models
        let previousSettingsDefaults = settings.defaults
        settings.defaults = testDefaults
        defer {
            manager.models = previousModels
            settings.defaults = previousSettingsDefaults
        }

        let audioCustom = CloudModel(
            id: testModelIdA, name: "自定义语音转写模型", provider: "Custom",
            apiURL: "", modelName: "", isCustom: true, supportsAudio: true, audioEndpointType: .chatAudio
        )
        let summaryCustom = CloudModel(
            id: testModelIdB, name: "自定义纪要模型", provider: "Custom",
            apiURL: "https://summary.example.test/v1/chat/completions", modelName: "my-summary",
            isCustom: true, supportsAudio: false
        )
        manager.models = [audioCustom, summaryCustom]
        let transcription = TranscriptionEngineCoordinator.shared

        manager.summaryModelId = summaryCustom.id
        XCTAssertTrue(manager.saveApiKey("summary-test-key", for: summaryCustom.id))
        XCTAssertEqual(manager.activeSummaryConfiguration?.model.id, summaryCustom.id)
        XCTAssertNil(transcription.getActiveCloudTranscriptionModel())
        XCTAssertEqual(settings.transcriptionEngine, .localFunASR)

        var configuredAudio = audioCustom
        configuredAudio.apiURL = "https://audio.example.test/v1/chat/completions"
        configuredAudio.modelName = "my-audio"
        manager.models = [configuredAudio, summaryCustom]
        settings.cloudTranscriptionModelId = configuredAudio.id
        XCTAssertTrue(manager.saveApiKey("audio-test-key", for: configuredAudio.id))
        XCTAssertEqual(transcription.getActiveCloudTranscriptionModel()?.apiKey, "audio-test-key")
    }

    func testClearingModelKeyDoesNotRestoreTheLegacyKeyForThatModel() {
        let manager = CloudModelManager.shared
        let previousModels = manager.models
        let previousLegacyKey = KeychainHelper.read(forKey: KeychainHelper.defaultTokenKey)
        defer {
            manager.models = previousModels
            if let previousLegacyKey {
                KeychainHelper.save(previousLegacyKey, forKey: KeychainHelper.defaultTokenKey)
            } else {
                KeychainHelper.delete(forKey: KeychainHelper.defaultTokenKey)
            }
        }

        let first = CloudModel(
            id: testModelIdA, name: "First", provider: "Test",
            apiURL: "https://legacy.example.test/v1/chat/completions", modelName: "first"
        )
        var second = first
        second.id = testModelIdB
        manager.models = [first, second]
        testDefaults.set("https://legacy.example.test/v1", forKey: "llm_url")
        XCTAssertTrue(KeychainHelper.save("legacy-test-key", forKey: KeychainHelper.defaultTokenKey))
        XCTAssertEqual(manager.apiKey(for: first.id), "legacy-test-key")
        XCTAssertEqual(manager.apiKey(for: second.id), "legacy-test-key")

        XCTAssertTrue(manager.deleteApiKey(for: first.id))
        XCTAssertEqual(manager.apiKey(for: first.id), "")
        XCTAssertEqual(manager.apiKey(for: second.id), "legacy-test-key")
    }

    // MARK: - 4. CloudLLMService 错误处理与参数校验

    private final class SummaryAPIStub: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else { return }
            do {
                let object: Any
                if let body = request.httpBody {
                    object = try JSONSerialization.jsonObject(with: body)
                } else {
                    let stream = try XCTUnwrap(request.httpBodyStream)
                    stream.open()
                    defer { stream.close() }
                    object = try JSONSerialization.jsonObject(with: stream)
                }
                let payload = try XCTUnwrap(object as? [String: Any])
                XCTAssertEqual(Set(payload.keys), ["messages", "model"])
                XCTAssertEqual(payload["model"] as? String, "test-model")
                var status = 200
                let reply: String
                switch url.lastPathComponent {
                case "summary":
                    let messages = try XCTUnwrap(payload["messages"] as? [[String: String]])
                    XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
                    XCTAssertEqual(messages.first?["content"], "整理待办")
                    XCTAssertTrue(messages.last?["content"]?.contains("周五发布") == true)
                    reply = #"{"choices":[{"message":{"reasoning_content":"scratch","content":"周五发布"}}]}"#
                case "probe":
                    reply = #"{"choices":[{"message":{"content":[{"type":"reasoning","text":"scratch"},{"type":"text","text":"OK"}]}}]}"#
                case "no-final-text":
                    reply = #"{"choices":[{"message":{"reasoning_content":"scratch","content":null}}]}"#
                case "html":
                    reply = "<html>Sign In</html>"
                default:
                    status = 403
                    reply = #"{"error":{"code":403,"message":"Model unavailable for this key"}}"#
                }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(reply.utf8))
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}
    }

    private func summaryAPIModel(_ endpoint: String) -> CloudModel {
        CloudModel(id: "test", name: "Test", provider: "Test",
                   apiURL: "https://models.example/\(endpoint)", modelName: "test-model")
    }

    private func summaryAPIService() -> CloudLLMService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SummaryAPIStub.self]
        return CloudLLMService(session: URLSession(configuration: config))
    }

    func testSummaryAndConnectionUseProviderDefaultsAndOnlyReturnFinalText() async throws {
        let service = summaryAPIService()
        let summary = try await service.generateSummary(
            transcript: "周五发布", model: summaryAPIModel("summary"), apiKey: "test", systemPrompt: "整理待办"
        )
        let probe = try await service.testConnection(model: summaryAPIModel("probe"), apiKey: "test")
        XCTAssertEqual(summary, "周五发布")
        XCTAssertEqual(probe, "OK")
    }

    func testConnectionRejectsMissingFinalTextMalformedRepliesAndHTTPFailures() async {
        let service = summaryAPIService()
        for endpoint in ["no-final-text", "html", "forbidden"] {
            do {
                _ = try await service.testConnection(model: summaryAPIModel(endpoint), apiKey: "test")
                XCTFail("Unexpected success for \(endpoint)")
            } catch let error as CloudLLMError {
                switch (endpoint, error) {
                case ("no-final-text", .emptyResponse), ("html", .parseError): break
                case ("forbidden", .serverError(403, let detail)):
                    XCTAssertEqual(detail, "Model unavailable for this key")
                default: XCTFail("Unexpected error for \(endpoint): \(error)")
                }
            } catch {
                XCTFail("Unexpected error for \(endpoint): \(error)")
            }
        }
    }

    func testCloudLLMServiceParameterValidation() async {
        let service = CloudLLMService.shared
        let dummyModel = CloudModel(
            id: "test",
            name: "Test",
            provider: "Test",
            apiURL: "https://invalid.example.com/v1/chat",
            modelName: "test-model"
        )

        // 1. 空 Key 校验
        do {
            _ = try await service.testConnection(model: dummyModel, apiKey: "")
            XCTFail("API Key 为空时必须抛出异常")
        } catch let err as CloudLLMError {
            switch err {
            case .emptyAPIKey:
                break // 预期行为
            default:
                XCTFail("预期抛出 emptyAPIKey，实际得到: \(err)")
            }
        } catch {
            XCTFail("未捕获到正确的 CloudLLMError: \(error)")
        }

        // 2. 空 URL 校验
        let emptyURLModel = CloudModel(
            id: "test2",
            name: "Test2",
            provider: "Test",
            apiURL: "",
            modelName: "test-model"
        )
        do {
            _ = try await service.testConnection(model: emptyURLModel, apiKey: "sk-somekey")
            XCTFail("API URL 非法时必须抛出异常")
        } catch let err as CloudLLMError {
            switch err {
            case .invalidURL:
                break // 预期行为
            default:
                XCTFail("预期抛出 invalidURL，实际得到: \(err)")
            }
        } catch {
            XCTFail("未捕获到正确的 CloudLLMError: \(error)")
        }
    }

    // MARK: - 5. DatabaseManager 纪要持久化测试

    func testDatabaseManagerUpdateMeetingSummary() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let testMeeting = Meeting.create(title: "纪要持久化测试会议")
        try db.createMeeting(testMeeting)

        let summaryText = "### 1. 会议概况\n讨论了云端大模型集成与数据安全。\n### 2. 结论\n通过钥匙串存储 API Key。"
        try db.updateMeetingSummary(id: testMeeting.id, summary: summaryText, status: .completed)

        let allMeetings = db.fetchAllMeetings()
        let found = allMeetings.first(where: { $0.id == testMeeting.id })

        XCTAssertNotNil(found, "刚刚插入并更新的会议应可检索到")
        XCTAssertEqual(found?.summary, summaryText, "存储的会议纪要必须能无损读取")
        XCTAssertEqual(found?.status, .completed, "会议状态应更新为 completed")
    }
}
