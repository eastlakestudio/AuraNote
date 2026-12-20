import Foundation

// 简易日志输出适配
enum AppLog {
    static func info(_ msg: String) { print("[AuraNote INFO] \(msg)") }
    static func error(_ msg: String) { print("[AuraNote ERROR] \(msg)") }
}

@main
struct CloudModelDebugCLI {
    static func main() async {
        let args = CommandLine.arguments

        print("==================================================")
        print("  AuraNote 云端大模型 命令行调试工具 (Debug CLI)   ")
        print("==================================================")

        let manager = CloudModelManager.shared
        manager.load()

        if args.count > 1 {
            let cmd = args[1]
            switch cmd {
            case "--list", "-l":
                listModels(manager)
                return
            case "--test", "-t":
                guard args.count > 2 else {
                    print("用法: ./auranote-cloud-debug --test <模型ID> [API_KEY]")
                    return
                }
                let modelId = args[2]
                let key = args.count > 3 ? args[3] : manager.apiKey(for: modelId)
                await runTest(modelId: modelId, apiKey: key, manager: manager)
                return
            case "--summary", "-s":
                guard args.count > 2 else {
                    print("用法: ./auranote-cloud-debug --summary <模型ID> [API_KEY]")
                    return
                }
                let modelId = args[2]
                let key = args.count > 3 ? args[3] : manager.apiKey(for: modelId)
                await runSummary(modelId: modelId, apiKey: key, manager: manager)
                return
            default:
                break
            }
        }

        // 无参数时进入菜单模式
        listModels(manager)
        print("\n💡 快速调试提示：")
        print("  1. 测试指定模型连通性：")
        print("     ./auranote-cloud-debug --test <模型ID> <你的API-KEY>")
        print("  2. 测试会议纪要生成：")
        print("     ./auranote-cloud-debug --summary <模型ID> <你的API-KEY>")
        print("  例如测试 OpenRouter：")
        print("     ./auranote-cloud-debug --test openrouter-auto sk-or-v1-xxx")
        print("  例如测试 微软 MAI-Transcribe-2：")
        print("     ./auranote-cloud-debug --test mai-transcribe-2 <Azure_Key>")
        print("  例如测试 Google Gemini 3.5：")
        print("     ./auranote-cloud-debug --test gemini-transcribe <Gemini_Key>")
        print("==================================================")
    }

    static func listModels(_ manager: CloudModelManager) {
        print("\n📋 当前已从 cloud_models.json 加载 \(manager.models.count) 个可用云端模型：")
        for (idx, m) in manager.models.enumerated() {
            let savedKey = manager.apiKey(for: m.id)
            let keyStatus = savedKey.isEmpty ? "未配置 Key" : "Keychain 已存: \(KeychainHelper.maskedKey(savedKey))"
            print(" [\(idx + 1)] ID: \(m.id)")
            print("     名称: \(m.name)")
            print("     厂商: \(m.provider)  |  Model: \(m.modelName)")
            print("     URL: \(m.apiURL)")
            print("     状态: \(keyStatus)")
            print("     ----------------------------------------------")
        }
    }

    static func runTest(modelId: String, apiKey: String, manager: CloudModelManager) async {
        guard let model = manager.models.first(where: { $0.id == modelId }) else {
            print("❌ 错误：找不到模型 ID '\(modelId)'，请使用 --list 查看有效 ID。")
            return
        }
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            print("❌ 错误：API Key 为空！请在命令行传入或通过设置保存。")
            return
        }

        print("\n🚀 正在发起连通性测试...")
        print("目标模型: \(model.name) (\(model.modelName))")
        print("API URL: \(model.apiURL)")
        print("API Key: \(KeychainHelper.maskedKey(apiKey))")

        // 写入 Keychain 便于后续直接读取
        manager.saveApiKey(apiKey, for: model.id)

        do {
            let reply = try await CloudLLMService.shared.testConnection(model: model, apiKey: apiKey)
            print("\n✅ 连接成功！云端模型回复内容：")
            print("--------------------------------------------------")
            print(reply)
            print("--------------------------------------------------")
        } catch {
            print("\n❌ 连接失败: \(error.localizedDescription)")
        }
    }

    static func runSummary(modelId: String, apiKey: String, manager: CloudModelManager) async {
        guard let model = manager.models.first(where: { $0.id == modelId }) else {
            print("❌ 错误：找不到模型 ID '\(modelId)'。")
            return
        }
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            print("❌ 错误：API Key 为空！")
            return
        }

        let mockTranscript = """
        [张总]: 各位下午好，今天主要讨论 AuraNote 1.2 版本的云端大模型接入工作。
        [李工]: 我们已经完成了 JSON 配置解耦，支持了 OpenRouter、微软 MAI-Transcribe-2、Gemini 以及 Qwen-Audio，所有 API-KEY 走系统钥匙串硬件加密。
        [王总监]: 非常好，安全性是企业用户的生命线。我们计划本周五完成灰度发布并开启小范围公测。
        [张总]: 同意，请李工抓紧完善自动化测试，王总监负责准备用户手册。散会！
        """

        print("\n🚀 正在测试生成会议纪要...")
        print("输入发言记录字数: \(mockTranscript.count)")
        print("请求模型: \(model.name)")

        do {
            let summary = try await CloudLLMService.shared.generateSummary(
                transcript: mockTranscript,
                model: model,
                apiKey: apiKey
            )
            print("\n🎉 会议纪要生成成功！内容如下：")
            print("==================================================")
            print(summary)
            print("==================================================")
        } catch {
            print("\n❌ 纪要生成失败: \(error.localizedDescription)")
        }
    }
}
