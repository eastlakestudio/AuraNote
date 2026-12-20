# AuraNote 海外统一接入 `microsoft/mai-transcribe-2.5` 与首页余额横幅修复实施方案

## 1. 目标

1. 将 AuraNote 海外及港澳台用户的官方云端转写模型从 Google Gemini Live 统一切换为 **`microsoft/mai-transcribe-2.5`**（经 `padap.cn → OpenRouter → Microsoft MAI`），与 VoxNotes 保持一致（国内仍为阿里云百炼 `qwen-audio-3.1-asr-flash` 直连；BYOK 模式不受影响）。
2. 修复首页 `quotaExhaustedBanner` 依赖 `welcomeGranted` 导致 1.x 升级老用户（未获赠、余额为 0）看不到充值引导横幅的问题，并按 macOS 原生规范优化横幅视觉与交互。

## 2. 网关侧改造（`scanMan/cloud/worker`）

- 新增对称端点 **`POST /api/auranote/account/transcribe`**（100% 复用 `mai-transcribe.js` 与 `voxnotes-mai-route.js` 协议、OpenRouter 密钥、幂等重放与预扣/退回语义，但严格校验 AuraNote Bundle ID `com.eastlakestudio.auranote` 并扣减 `auranote-accounts-v1` 账本）。
- `speech-gateway.js` 的 `handleMAILedgerRequest` 扩展支持 `appId: "auranote"`，在 `reserve` 时自动兼容旧余额迁移与 2 小时首装赠礼判定，并为 AuraNote Sandbox 设置独立每日预算上限（1,800 秒/日）。
- `buildQuotaResponse` 对 AuraNote 海外请求返回 `recommendedProvider: "mai"`。
- 补齐 `selftest-speech-gateway.mjs` 的 AuraNote MAI 单元测试。

## 3. AuraNote 客户端改造（`AuraNote/AuraNote`）

- `Models/CloudQuotaModels.swift`：`OfficialCloudProvider` 将 `.googleGemini` 替换为 `.microsoftMAI = "mai"`，区分国内直连与海外托管隐私披露文案；新增 `OfficialCloudQuotaBannerState` 纯状态解析模型。
- `Services/AuraNoteRegionRouter.swift`：海外及港澳台默认映射 `.microsoftMAI`。
- 新增 `Services/HostedMAITranscriptionClient.swift`：封装 16kHz 16-bit PCM WAV 编码、热词与语言参数、带原 `X-Idempotency-Key` 重放的 `/api/auranote/account/transcribe` 调用、以及 MAI `segments`/`words`/`speaker` 到 `[CloudDiarizedSentence]` 的解析。
- `Services/OfficialCloudTranscriptionService.swift` & `ViewModels/RecordingViewModel.swift`：海外实时与离线转写改走 `HostedMAITranscriptionClient` 原子计费并同步刷新本地余额，移除 `GeminiLiveDirectASRService.swift` 死代码及按声纹边界切分特判。
- `Views/OfficialCloudPrivacyConsentSheet.swift`：海外准确披露 `padap.cn → OpenRouter → Microsoft MAI` 传输路径。
- `Views/MeetingListView.swift` & `Views/SettingsView.swift`：接入 `OfficialCloudQuotaBannerState`，拆出符合 macOS HIG 的 `OfficialCloudQuotaBanner` 子视图并补齐中英文文案。

## 4. 验证与交付

1. `scanMan/cloud/worker` 运行 `node selftest-speech-gateway.mjs` 验证网关改造；
2. `AuraNote` 执行 `xcodegen generate` 与全量 `xcodebuild test` 验证单元测试通过；
3. 对照实际 macOS 窗口核查隐私弹窗与首页余额横幅效果；
4. 持久化中文 `task_20261215_overseas_mai_and_banner.md` 与 `walkthrough_20261215_overseas_mai_and_banner.md`。
