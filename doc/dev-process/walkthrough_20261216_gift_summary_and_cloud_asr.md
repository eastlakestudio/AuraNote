# Walkthrough：去掉下载赠送、升级全球直连云端转写与新增官方 AI 纪要

## 1. 变更总览

### 1.1 去掉 AuraNote 下载赠送（保留存量余额与 VoxNotes 零改动）
- **云端网关（`../scanMan/cloud/worker/speech-jws.js`）**：将 `SPEECH_APPS.auranote.defaultWelcomeSeconds` 从 `2 * 3600` 调整为 `0`。新下载账户默认返回 `remainingSeconds: 0`、`welcomeStatus: "WELCOME_DISABLED"`；已获赠历史老用户的 `remainingSeconds` 与旧账户迁移不受影响；`SPEECH_APPS.voxnotes` 保持零改动。
- **macOS 客户端**：
  - `AuraNote/AuraNote/Views/CloudQuotaStoreSheet.swift`：保留首次启动介绍弹窗（`isLaunchIntroduction`），统一标题为 `官方云端高精转写时长包` / `Official Cloud High-Accuracy Time Packs`，移除 `welcomeMessage` 与 `gift` 提示行，按 `macos-native-ui-design` 审阅意见收敛描边至 `0.5pt`、补齐 `.contentShape(...)` 与 `0.15s` 悬停动画、收紧面板高度至 `540pt`，并在计费说明中补充官方 AI 纪要折算规则。
  - `AuraNote/AuraNote/Views/SettingsCloudEngineCard.swift`：移除“已获赠”副标题展示行。
- **官网与文档同步**：同步更新 `index.html`、`PRIVACY.md`、`PRIVACY.html`、`AppStore/2.0.0/listing.md`、`review-notes.md`、`release-review.md`、`README.md`、`prd.md`，全面移除“首次下载赠送 2 小时”表述并补充官方 AI 纪要与全球直连说明。

### 1.2 云端转写检查与全球统一临时凭证直连升级
- **云端网关（`../scanMan/cloud/worker/voxnotes-lease-route.js`、`speech-gateway.js`）**：
  - 开放 `POST /api/auranote/account/ephemeral/lease` 与 `POST /api/auranote/account/ephemeral/settle`，严格复用 `auranote-accounts-v1` Durable Object 强一致账本，支持 `purpose: "transcribe" | "summary"`，并保持 AuraNote 独立 Sandbox 每日预算与统计归属。
- **客户端直连基础设施**：
  - 新增 `AuraNote/AuraNote/Models/SummaryEngineModels.swift`、`AuraNote/AuraNote/Services/DirectEphemeralProviderClient.swift`（强制 `dashscope.aliyuncs.com` / `openrouter.ai` HTTPS 白名单校验、禁止跨站重定向防令牌泄漏、错误响应凭据脱敏）。
  - 扩展 `CloudQuotaGatewayClient.swift` 新增 `leaseEphemeralToken` / `settleEphemeralLease`。
  - 升级 `HostedMAITranscriptionClient.swift` 默认经临时子 Key 直连 `openrouter.ai`（0 音频过 `padap.cn`），失败自动上报 `actualUsedSeconds: 0` 退回并销毁临时子 Key。
  - 修复检查出的两处云端转写隐患：`OfficialCloudTranscriptionService.swift` 的 `directSession` 补齐 `NetworkProxyManager` 自定义代理透传；`DashScopeQwenASRService.swift` 补齐 `X-DashScope-SSE: disable` 请求头。
  - 更新 `CloudQuotaModels.swift` 中 `OfficialCloudProvider.isGatewayRelayed = false` 与直连隐私披露文案。

### 1.3 新增官方内置 AI 纪要整理（两档引擎）
- **新增 `AuraNote/AuraNote/Services/OfficialHostedSummaryService.swift`**：按每 2,000 非空白字符折算 1 分钟（60 秒，最低 60 秒，上限 900 秒）云端时长，通过 `/api/auranote/account/ephemeral/lease`（`purpose: "summary"`）直连阿里云百炼千问（国内）或 OpenRouter（海外）生成纪要，成功落账，失败上报 `0` 秒全额退回。
- **更新 `AuraNote/AuraNote/Services/CloudModelManager.swift`**：新增持久化档位 `summaryEngineTier`（`.officialBuiltin` / `.byok`），老用户若已配置可用 BYOK 模型则自动兼容保持 `.byok`，新用户默认 `.officialBuiltin`。
- **新增 `AuraNote/AuraNote/Views/SettingsSummaryEngineSection.swift` 并接入 `SettingsView.swift`**：提供与 `SettingsCloudEngineCard` 一致的两档 macOS 原生引擎卡片、等宽余额展示、计价与直连说明。
- **更新 `AuraNote/AuraNote/Views/MeetingSummarySheet.swift`**：官方内置模式自动展示本次预计消耗分钟数与当前余额；余额不足时提示并支持一键打开 `CloudQuotaStoreSheet` 充值；BYOK 模式保留原体验。

---

## 2. 验证结果

| 验证项 | 命令 / 方式 | 结果 |
| --- | --- | --- |
| 云端网关全量自测 | `node selftest-voxnotes-ephemeral-lease.mjs`、`selftest-voxnotes-summary.mjs`、`selftest-voxnotes-summary-admin.mjs`、`selftest-speech-gateway.mjs` | 全部通过（覆盖 AuraNote 0 赠礼、历史存量保留、AuraNote 国内/海外 ephemeral lease & settle、VoxNotes 零回归） |
| macOS 客户端单元测试 | `xcodebuild test -only-testing:AuraNoteTests/CloudQuotaAndRouterTests -only-testing:AuraNoteTests/DashScopeQwenASRTests` | **33/33 通过，0 失败** |
| Xcode 工程语法校验 | `plutil -lint AuraNote/AuraNote.xcodeproj/project.pbxproj` | `OK` |
| 实机窗口视觉核验 | 启动 Debug 版 `AuraNote.app --args -showCloudTimeIntroduction` 并截取 `CloudQuotaStoreSheet` 窗口 | 标题无“首装赠礼”字样，`0.5pt` 描边、三档时长包及语义留白显示正常 |

---

## 3. 线上部署记录

- 已于 `../scanMan/cloud/worker` 执行 `./sync-auranote.sh && npx --yes wrangler deploy` 完成网关与官网静态资源全量发布（Worker: `scanman-proxy`，Version ID: `97137af4-08e5-4d5f-bd52-db5047338e0a`，已上传更新后的 `/auranote/index.html`、`/auranote/PRIVACY.html`、`/auranote/PRIVACY.md`）。
- 线上探针验证 `/api/auranote/account/ephemeral/lease` 与 `/api/auranote/account/ephemeral/settle` 均正常响应（无凭证返回 `401 APPLE_ACCOUNT_REQUIRED`）。
- 已将版本号递增至 `2.0.0 (13)`，完成 Release Archive（`build/releases/AuraNote-2.0.0-build13/AuraNote.xcarchive`）并成功上传至 App Store Connect / TestFlight（`Upload succeeded` / `EXPORT SUCCEEDED`）。
- 补充 Debug / TestFlight 沙盒区域预览切换器（`AuraNoteRegionRouter.isRegionPreviewAvailable` + `debugRegionPreviewMode` + `Views/DebugRegionPreviewSection.swift`，支持「跟随系统 / 国内 (CHN) / 海外 (Global)」一键切换与持久化，正式 App Store 自动隐藏），`CloudQuotaAndRouterTests` 27/27 全部通过。
- 已将版本号递增至 `2.0.0 (14)`，完成 Release Archive（`build/releases/AuraNote-2.0.0-build14/AuraNote.xcarchive`）并成功上传至 App Store Connect / TestFlight（`Upload succeeded` / `EXPORT SUCCEEDED`）。
- 修复 macOS TestFlight 沙盒检测（改用 StoreKit 2 `AppTransaction.shared` 的 `environment == .sandbox`，并与 `StoreKitQuotaManager.selectAccount` 联动刷新），递增至 `2.0.0 (15)` 并完成 Release Archive（`build/releases/AuraNote-2.0.0-build15/AuraNote.xcarchive`）及 TestFlight 上传（`Upload succeeded` / `EXPORT SUCCEEDED`）。
- 修复海外直连 OpenRouter MAI 请求体 Schema（从 `audio` / `contextual_phrases` 修正为 OpenRouter 原生 `input_audio` + `provider.options.azure.{diarization, enhancedMode, phraseList}`，并补齐单元测试契约断言），递增至 `2.0.0 (16)` 并完成 Release Archive（`build/releases/AuraNote-2.0.0-build16/AuraNote.xcarchive`）及 TestFlight 上传（`Upload succeeded` / `EXPORT SUCCEEDED`）。
- 移除全部 BYOK 预设厂商模型（[cloud_models.json](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Resources/cloud_models.json) 与 `CloudModelManager.fallbackModels` 仅保留独立手工槽位 `custom` / `custom-summary`，设置页去掉下拉选择器直接手工填写 `API URL` / `Model Name` / `API Key`）；关闭 Release / TestFlight 调试区域切换选项（仅 `#if DEBUG` 保留）；首页功能向导新增中英文「切换界面语言」引导步骤（绑定工具栏最右侧语言切换按钮）。全部 46 项单元测试通过，递增至 `2.0.0 (17)` 完成 Release Archive（`build/releases/AuraNote-2.0.0-build17/AuraNote.xcarchive`）并成功上传至 App Store Connect / TestFlight（`Upload succeeded` / `EXPORT SUCCEEDED`）。
