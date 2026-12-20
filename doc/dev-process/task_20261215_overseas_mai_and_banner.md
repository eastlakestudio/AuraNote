# 任务清单：AuraNote 海外统一接入 `microsoft/mai-transcribe-2.5` 与首页余额横幅修复

- **日期**：2026-12-15
- **对应方案**：[plan_20261215_overseas_mai_and_banner.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/plan_20261215_overseas_mai_and_banner.md)

## 检查项

- [x] **1. 语音网关接入 AuraNote MAI 对称路由（`scanMan/cloud/worker`）**
  - [x] `voxnotes-mai-route.js` 新增 `AURANOTE_MAI_PATH = "/api/auranote/account/transcribe"` 与 `AURANOTE_LEDGER_NAME = "auranote-accounts-v1"`，泛化 `handleVoxNotesTranscriptionRequest` 支持多应用
  - [x] `speech-gateway.js` 扩展 `handleMAILedgerRequest` 支持 `appId: "auranote"`（含旧余额迁移、2 小时首装赠礼判定、AuraNote 独立沙盒每日限额、MAI 日报统计）
  - [x] `speech-gateway.js` 挂载 `/api/auranote/account/transcribe` 并更新 AuraNote 海外 `recommendedProvider` 为 `"mai"`
- [x] **2. 网关自检测试**
  - [x] 在 `selftest-speech-gateway.mjs` 补充 AuraNote MAI 正常转写、同 `X-Idempotency-Key` 幂等重放、上游失败全额退回、CN 403 地区拦截、跨应用凭证拒绝与管理后台日报验证
  - [x] 运行 `selftest-speech-gateway.mjs`（9/9）、`selftest-mai-transcribe.mjs`（7/7）、`selftest-speech-weekly.mjs`（全部 PASS）
- [x] **3. AuraNote 客户端海外 MAI 托管转写与路由切换**
  - [x] `Models/CloudQuotaModels.swift` 将 `OfficialCloudProvider.googleGemini` 替换为 `.microsoftMAI = "mai"`，补齐海外转发路径与隐私披露文案；新增 `OfficialCloudQuotaBannerState` 纯状态模型
  - [x] `Services/AuraNoteRegionRouter.swift` 将海外及港澳台区域路由切换至 `.microsoftMAI`
  - [x] 新增 `Services/HostedMAITranscriptionClient.swift`（16kHz Mono 16-bit PCM WAV 编码、热词与语言码标准化、同 `X-Idempotency-Key` 重放、词级时间戳与说话人解析）
  - [x] 更新 `Services/OfficialCloudTranscriptionService.swift`、`Services/CloudQuotaGatewayClient.swift`、`ViewModels/RecordingViewModel.swift`，移除死代码 `GeminiLiveDirectASRService.swift`
- [x] **4. 隐私弹窗与首页余额横幅 UI 更新（按 `macos-native-ui-design` 审阅落地）**
  - [x] 更新 `Views/OfficialCloudPrivacyConsentSheet.swift` 与 `Views/SettingsCloudEngineCard.swift`，海外准确披露 `padap.cn → OpenRouter → Microsoft MAI` 传输路径
  - [x] 拆分独立组件 `Views/OfficialCloudQuotaBanner.swift` 并接入 `Views/MeetingListView.swift`、`Views/SettingsView.swift`，移除对 `welcomeGranted` 的错误依赖
- [x] **5. 单元测试与本机运行核验**
  - [x] 更新并扩展 `CloudQuotaAndRouterTests.swift`、`SettingsManagerTests.swift`、`SpeechSliceAndBatchTimelineTests.swift`
  - [x] 执行 `xcodegen generate` 与全量 `xcodebuild test`（203/203 通过，0 失败）
  - [x] 编译签名 Debug 版并启动本机 `AuraNote.app` 截屏核验实际窗口效果
- [x] **6. 方案 A：收起设置页 Release 调试开关 & 网关部署上线**
  - [x] `Views/SettingsView.swift` 用 `#if DEBUG` 隐藏 Release/TestFlight 的「启用调试」开关
  - [x] `Services/SettingsManager.swift` 新增 `isDebugOptionAvailable(isDebugBuild:)`，Release 构建下 `showDebug` 恒为 `false`，并补齐 `SettingsManagerTests` 断言（10/10 通过）
  - [x] `scanMan/cloud/worker` 执行 `npx -y wrangler deploy` 发布上线（Version ID `0bc5dbb5-ef24-4744-9c50-7825ddb3d6bb`），实测线上 `/api/voxnotes/account/transcribe` 与 `/api/auranote/account/transcribe` 响应正常
  - [x] 完成 VoxNotes 零回归影响逐项评估并运行全部 5 套 Worker 自测脚本全绿
- [x] **7. 官网、隐私政策与 ASC 英文内购审核截图同步**
  - [x] 更新 `PRIVACY.md`、`PRIVACY.html`（更新日期 `2026-12-15`）及 `index.html` 中英文官方云端说明与 FAQ，全面对齐海外 `Microsoft MAI-Transcribe-2.5`（`padap.cn → OpenRouter → Microsoft MAI`）
  - [x] 运行 `AuraNote/Tools/test_website_contracts.py`（8/8 通过）
  - [x] 运行 `scanMan/cloud/worker/sync-auranote.sh` + `npx -y wrangler deploy` 发布上线（Version ID `c3d03496-834e-417d-8a5a-0c26b9ac6941`），核验公网 `padap.cn/auranote/` 与 `PRIVACY.html` 生效
  - [x] 通过真实 SwiftUI + StoreKitTest 重新生成 3 张 `AppStore/2.0.0/IAP-Review/en-US/AuraNote.{5H,20H,60H}.png`（1440×900 不透明 sRGB PNG，展示 `$1.99/$5.99/$14.99` 与 `Microsoft MAI-Transcribe-2.5`），清理临时脚本并重建工程
- [x] **8. 归档中文任务记录与验收文档**
