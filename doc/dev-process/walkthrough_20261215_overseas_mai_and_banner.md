# 验收记录：AuraNote 海外统一接入 `microsoft/mai-transcribe-2.5` 与首页余额横幅修复

- **日期**：2026-12-15
- **实施方案**：[plan_20261215_overseas_mai_and_banner.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/plan_20261215_overseas_mai_and_banner.md)
- **任务清单**：[task_20261215_overseas_mai_and_banner.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/task_20261215_overseas_mai_and_banner.md)

---

## 一、核心变更汇总

### 1. 语音网关（`scanMan/cloud/worker`）
- **[voxnotes-mai-route.js](file:///Users/minghualiu/personal/EastlakeStudio/scanMan/cloud/worker/voxnotes-mai-route.js)**：新增 `AURANOTE_MAI_PATH = "/api/auranote/account/transcribe"` 与 `AURANOTE_LEDGER_NAME = "auranote-accounts-v1"`，泛化 `handleVoxNotesTranscriptionRequest` 以按 `appId` 和 `ledgerNameForEnvironment` 分发。
- **[speech-gateway.js](file:///Users/minghualiu/personal/EastlakeStudio/scanMan/cloud/worker/speech-gateway.js)**：
  - 挂载 `/api/auranote/account/transcribe`，强制按 `SPEECH_APPS.auranote`（Bundle ID `com.eastlakestudio.auranote`）验签，100% 复用 `mai-transcribe.js`（`microsoft/mai-transcribe-2.5`）与 Worker Secret `OPENROUTER_API_KEY`；
  - `handleMAILedgerRequest` 扩展支持 `appId: "auranote"`，在 `reserve` 时自动完成旧余额迁移、2 小时首装赠礼判定及 AuraNote 独立沙盒每日预算限制（1,800 秒/日）；
  - `buildQuotaResponse` 对 AuraNote 海外请求返回 `recommendedProvider: "mai"`。
- **[selftest-speech-gateway.mjs](file:///Users/minghualiu/personal/EastlakeStudio/scanMan/cloud/worker/selftest-speech-gateway.mjs)**：新增 AuraNote 海外 `quota` 推荐、跨应用 JWS 隔离、CN 403 拦截、MAI 正常转写、同 `X-Idempotency-Key` 幂等重放、上游失败自动退费与后台统计验证。

### 2. AuraNote macOS 客户端（`AuraNote/AuraNote`）
- **[HostedMAITranscriptionClient.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/HostedMAITranscriptionClient.swift)**（新增）：封装 16kHz 单声道 16-bit PCM WAV 编码、热词与 ISO 639-1 语言码清洗、`POST /api/auranote/account/transcribe` 调用、同 `X-Idempotency-Key` 断线重放以及 MAI `segments`/`words`/`speaker` 到 `[CloudDiarizedSentence]` 的解析。
- **[CloudQuotaModels.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Models/CloudQuotaModels.swift)**：
  - `OfficialCloudProvider` 将 `.googleGemini` 替换为 `.microsoftMAI = "mai"`（隐私授权键自动隔离），新增 `isGatewayRelayed`、`transmissionRouteDisplay` 及准确的中英文隐私披露文案；
  - 新增纯状态模型 `OfficialCloudQuotaBannerState`（`.exhausted` / `.unavailable`），基于 `recordingAvailability == .depleted && !isRefreshingQuota` 判定。
- **[AuraNoteRegionRouter.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/AuraNoteRegionRouter.swift)**：海外及港澳台统一路由至 `.microsoftMAI`；中国大陆保持 `.aliyunQwen`。
- **[OfficialCloudTranscriptionService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/OfficialCloudTranscriptionService.swift)** & **[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift)**：海外实时与离线转写改走 `HostedMAITranscriptionTransport` 原子计费并实时更新本地余额；清理 `GeminiLiveDirectASRService.swift` 死代码（BYOK 模式中的 Gemini 不受影响）。
- **[OfficialCloudPrivacyConsentSheet.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/OfficialCloudPrivacyConsentSheet.swift)** & **[SettingsCloudEngineCard.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/SettingsCloudEngineCard.swift)**：海外清晰披露 `padap.cn → OpenRouter → Microsoft MAI` 传输链路与数据边界。
- **[OfficialCloudQuotaBanner.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/OfficialCloudQuotaBanner.swift)**（新增）、**[MeetingListView.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/MeetingListView.swift)** & **[SettingsView.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/SettingsView.swift)**：修复 1.x 升级老用户零余额时首页不显示充值引导横幅的问题，并按 macOS 原生 HIG 规范升级为内嵌圆角语义卡片 + Hover 反馈 + 原生「购买时长」按钮。

---

## 二、测试与核验结果

1. **网关自测**：
   - `node selftest-speech-gateway.mjs`：**9 / 9 组全部通过**
   - `node selftest-mai-transcribe.mjs`：**7 / 7 项全部通过**
   - `node selftest-speech-weekly.mjs`：**4 / 4 组全部 PASS**
2. **AuraNote macOS 单元测试**：
   - 执行 `xcodegen generate` 重建工程；
   - 执行全量 `xcodebuild test`：**203 tests executed, 0 failures**（[CloudQuotaAndRouterTests.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNoteTests/CloudQuotaAndRouterTests.swift)、[SettingsManagerTests.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNoteTests/SettingsManagerTests.swift)、[SpeechSliceAndBatchTimelineTests.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNoteTests/SpeechSliceAndBatchTimelineTests.swift) 全部通过）。
3. **本机应用编译与实际窗口核查**：
   - `xcodebuild build`（Apple Development 签名）通过并启动本机 `AuraNote.app`（`build_derived/Build/Products/Debug/AuraNote.app`）；
   - 截屏对照主窗口验证：顶部状态栏、统一工具栏、余额胶囊（有余额时不误弹耗尽横幅）与会议列表布局正常无异常。

---

## 三、方案 A 与网关上线验收（含 VoxNotes 零影响评估）

### 1. 方案 A：设置页调试开关仅限 Debug 构建
- [SettingsView.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Views/SettingsView.swift#L1084-L1097)：将 `Toggle(loc("enable_debug"), isOn: $settings.showDebug)` 纳入 `#if DEBUG`，Release / TestFlight 正式版底部仅展示干净的版本与版权信息。
- [SettingsManager.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/SettingsManager.swift#L373-L404)：新增 `isDebugOptionAvailable(isDebugBuild:)`，确保 Release 构建即使曾写入过历史 `show_debug` 键值也会强制返回 `false`。
- [SettingsManagerTests.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNoteTests/SettingsManagerTests.swift)：补充调试开关构建隔离断言，10/10 全部通过。

### 2. 网关上线与 VoxNotes 零回归影响评估
- 已通过 `npx -y wrangler deploy` 发布 `scanman-proxy` 至 `padap.cn`（Version ID：`0bc5dbb5-ef24-4744-9c50-7825ddb3d6bb`）。
- 线上实测 `POST https://padap.cn/api/voxnotes/account/transcribe` 与 `POST https://padap.cn/api/auranote/account/transcribe` 均正常响应。
- 逐行 Diff 与 5 套 Worker 自测（`selftest-speech-gateway.mjs`、`selftest-mai-transcribe.mjs`、`selftest-voxnotes-iap-reconcile.mjs`、`selftest-speech-weekly.mjs`、`selftest-stats-rollup.mjs`）均 100% 通过：
  1. **路由与验签隔离**：VoxNotes 原路径 `/api/voxnotes/account/transcribe`、`/api/voxnotes/account/transcribe/qwen` 与 AuraNote `/api/auranote/account/transcribe` 独立匹配，分别严格校验各自的 Bundle ID 与 App Apple ID，跨应用 JWS 直接 401 拒绝；
  2. **账本与存储物理隔离**：VoxNotes 继续读写 `voxnotes-accounts-v1` / `voxnotes-sandbox-accounts-v1`，AuraNote 读写 `auranote-accounts-v1`，互不干扰；
  3. **沙盒日预算隔离**：VoxNotes 保留 `speech:mai-sandbox-budget:*`，AuraNote 使用独立键 `speech:auranote-mai-sandbox-budget:*`，AuraNote 测试不会占用 VoxNotes 沙盒配额；
  4. **配额推荐逻辑零变更**：VoxNotes 的 `recommendedProvider`、欢迎赠礼与通知逻辑 0 改动；
  5. **唯一共享点（符合预期）**：两个应用共用同一个 Worker Secret `OPENROUTER_API_KEY` 账户额度，后续仅需留意 OpenRouter 账户余量。

---

## 四、官网、隐私政策与英文 IAP 审核截图更新

1. **官网与隐私政策上线**：
   - 更新 [PRIVACY.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/PRIVACY.md)、[PRIVACY.html](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/PRIVACY.html)（更新日期 `2026-12-15`）与 [index.html](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/index.html) 中英文文案，清晰区分大陆直连阿里云百炼与海外经 `padap.cn` 和 OpenRouter 调用 `Microsoft MAI-Transcribe-2.5`，补充 OpenRouter 与 Microsoft 隐私声明链接；
   - 运行 [test_website_contracts.py](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/Tools/test_website_contracts.py)：**8/8 全部通过**；
   - 执行 `sync-auranote.sh && npx -y wrangler deploy`（Version ID：`c3d03496-834e-417d-8a5a-0c26b9ac6941`），实测线上 `https://padap.cn/auranote/` 与 `https://padap.cn/auranote/PRIVACY.html` 均已更新为 `MAI-Transcribe-2.5`（零 `Google Gemini Live` 残留）。
2. **ASC 英文内购审核截图重截（3 张）**：
   - 使用真实 SwiftUI `CloudQuotaStoreSheet` + `SKTestSession(AuraNoteQuota.storekit)` 重新渲染并导出至：
     - [AuraNote.5H.png](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AppStore/2.0.0/IAP-Review/en-US/AuraNote.5H.png)（`$1.99`）
     - [AuraNote.20H.png](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AppStore/2.0.0/IAP-Review/en-US/AuraNote.20H.png)（`$5.99`）
     - [AuraNote.60H.png](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AppStore/2.0.0/IAP-Review/en-US/AuraNote.60H.png)（`$14.99`）
   - 经 `sips` 与逐图视觉检查确认：均为 **1440 × 900、不透明（`hasAlpha: no`）、sRGB** PNG，完整展示 `Global · Microsoft MAI-Transcribe-2.5`、`● Microsoft MAI-Transcribe-2.5`、美区价格与 `Top Up` 指针指引；临时生成脚本已删除并重新执行 `xcodegen generate`。
