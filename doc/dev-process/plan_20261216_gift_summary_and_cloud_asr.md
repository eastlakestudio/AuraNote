# 实施方案：去掉下载赠送、升级全球临时凭证直连转写与新增官方 AI 纪要整理

## 1. 目标与边界

本次迭代合并完成三项关联改造：
1. **去掉 AuraNote 下载赠送**：
   - 客户端、云端网关（`speech-jws.js`）、官网 `index.html`、隐私政策、App Store 文案、`README.md` 与 `prd.md` 同步移除“首次下载赠送 2 小时”。
   - **保留首次启动弹窗**：首次进入会议列表仍弹出 `CloudQuotaStoreSheet(isLaunchIntroduction: true)`，但标题与卡片文案仅介绍官方云端时长包，不含“首装赠礼 / Welcome credit”。
   - **安全边界**：历史已获赠老用户的 `remainingSeconds` 与旧账户迁移保持兼容；VoxNotes 的赠礼与账本逻辑零改动。
2. **云端转写功能检查与升级（对齐 VoxNotes 全球统一临时凭证直连架构）**：
   - 网关层扩展 `voxnotes-lease-route.js` 与 `speech-gateway.js`，为 AuraNote 开放 `POST /api/auranote/account/ephemeral/lease` 与 `/settle`，严格复用 `auranote-accounts-v1` DO 账本（支持 `purpose: "transcribe" | "summary"`）。
   - 客户端新增 `DirectEphemeralProviderClient`（国内直连 `dashscope.aliyuncs.com` + 海外直连 `openrouter.ai`，禁止跨站重定向防临时凭证泄漏，国内补齐 `X-DashScope-SSE: disable`，并应用 `NetworkProxyManager` 代理设置）。
   - `OfficialCloudTranscriptionService` 海外分支（`.microsoftMAI`）从网关中转切换为短期临时凭证直连 `openrouter.ai`，实现全球 0 音频 / 0 文本过 `padap.cn`；同步更新 `OfficialCloudProvider` 的 `isGatewayRelayed = false`、直连端点与隐私披露文案。
3. **新增 AI 纪要整理功能（两档引擎：官方内置云端纪要 + 自带密钥 BYOK）**：
   - **官方内置云端纪要**：复用云端时长池，按有效非空白转写字符数折算（每 2,000 字符 = 60 秒 / 1 分钟，最低 60 秒）；通过 `/api/auranote/account/ephemeral/lease`（`purpose: "summary"`）换取临时凭证，国内直连百炼千问、海外直连 OpenRouter；成功落账，失败上报 `actualUsedSeconds: 0` 全额退回（0 扣费）。
   - **自带密钥 BYOK**：完整保留现有模型选择、密钥配置与连接测试流程。

---

## 2. UI 草稿与 `macos-native-ui-design` 技能审阅

### 2.1 `CloudQuotaStoreSheet`（首次启动介绍 & 常规购买页）

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ ✦  官方云端高精转写时长包                       [ ↻ 刷新余额 ]   ( × )   │
│    中国大陆直连 · 阿里云百炼 Qwen 3.1                                    │
├─────────────────────────────────────────────────────────────────────────┤
│ ┌─────────────────────────────────────────────────────────────────────┐ │
│ │ 当前可用云端转写时长                                                │ │
│ │ 00:00:00                           [ ● 阿里云百炼 Qwen-Audio 3.1 ] │ │
│ │                                                                     │ │
│ │ 在其他 Mac 上用同一 App Store 账户下载听纪，即可共用这份余额。       │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│ ┌─────────────────────────────────────────────────────────────────────┐ │
│ │ 5 小时云端高精转写包                              ¥8.00  [ 购买充值 ]│ │
│ │ 轻量随心包 · 适合临时访谈与周会，仅按有效人声计秒，永不过期          │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│ ┌═════════════════════════════════════════════════════════════════════┐ │
│ ║ 20 小时云端高精转写包  [高性价比推荐]            ¥28.00  [ 购买充值 ]║ │
│ ║ 高频主力包 · 满足日常项目例会，仅按有效人声计秒，永不过期            ║ │
│ └═════════════════════════════════════════════════════════════════════┘ │
│ ┌─────────────────────────────────────────────────────────────────────┐ │
│ │ 60 小时云端高精转写包                            ¥68.00  [ 购买充值 ]│ │
│ │ 专业囤货包 · 适合密集研讨与深度访谈，折合单价更优，永不过期          │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│ ┌─────────────────────────────────────────────────────────────────────┐ │
│ │ ✓ 云端时长如何计费                                                  │ │
│ │   语音转写按本机检测且成功转写的片段计秒；官方 AI 纪要按每 2,000 字  │ │
│ │   折算 1 分钟云端时长。也可随时切换自带密钥或离线引擎。              │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
├─────────────────────────────────────────────────────────────────────────┤
│ [ 配置自带密钥 BYOK ]  [ 切换至 Apple 原生离线语音 ]    [ 继续使用听纪 ] │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.2 设置页：AI 纪要整理引擎两档卡片（`SettingsSummaryEngineSection`）

与上方 `SettingsCloudEngineCard` 保持完全统一的 macOS 原生卡片语言：

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ ▾  📄 AI 纪要整理                                            官方内置    │
│                                                                         │
│   选择生成会议纪要时使用的引擎（共用云端时长或使用自带密钥）。           │
│                                                                         │
│   ┌═══════════════════════════════┐  ┌────────────────────────────────┐ │
│   ║ ✦                         (✓) ║  │ 🔑                         ( ) │ │
│   ║ 官方内置云端纪要               ║  │ 自带密钥 BYOK                  │ │
│   ║ 共用云端时长，开箱即用         ║  │ 使用自有 API Key               │ │
│   └═══════════════════════════════┘  └────────────────────────────────┘ │
│                                                                         │
│   [选中「官方内置」时展开详情]                                           │
│   ┌───────────────────────────────────────────────────────────────────┐ │
│   │ 剩余云端时长  05:00:00                    [ ↻ 刷新 ] [ 购买时长 ] │ │
│   │ 每 2,000 字折算 1 分钟云端时长（最低 1 分钟），失败不扣时长。       │ │
│   │ 数据直连阿里云百炼 / OpenRouter，0 文本经由 padap.cn 留存。        │ │
│   └───────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│   [选中「BYOK」时展开原有模型 Picker + BYOKCredentialEditor]             │
│                                                                         │
│   ▸ 自定义纪要提示词                                                     │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.3 `MeetingSummarySheet` 底部操作栏（支持官方内置 / BYOK）

```text
[模式 A：官方内置 · 余额充足]
┌─────────────────────────────────────────────────────────────────────────┐
│ 官方内置直连 · 约消耗 1 分钟云端时长（当前剩余 05:00:00）                │
│                                              [ 生成 AI 纪要 ] (Prominent)│
└─────────────────────────────────────────────────────────────────────────┘

[模式 B：官方内置 · 余额不足]
┌─────────────────────────────────────────────────────────────────────────┐
│ ⚠ 本次约需 2 分钟，当前云端余额不足（剩余 00:00:30）                     │
│                                  [ 切换设置 ]   [ 购买时长 ] (Prominent)│
└─────────────────────────────────────────────────────────────────────────┘

[模式 C：BYOK 已配置]
┌─────────────────────────────────────────────────────────────────────────┐
│ 将把转写文本发送至 DeepSeek                                              │
│                                                      [ 生成 AI 纪要 ]   │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.4 `macos-native-ui-design` 技能审阅结论

| 审阅项 | 审阅意见与落地措施 |
| --- | --- |
| 卡片语义材质与描边（Rule 2 & 3） | 禁止硬编码纯白/纯黑或 1px 粗硬边：`CloudQuotaStoreSheet` 卡片描边收敛至 `0.5pt` `separatorColor`，圆角统一 `RoundedRectangle(cornerRadius: 10, style: .continuous)`；设置页两档纪要卡片复用 `EngineOption` 同款样式（未选中 `Color.primary.opacity(0.035)`，选中 `Color.accentColor.opacity(0.09)` + `1.5pt` accent 描边）。 |
| 数字排版（Rule 4） | 所有时长、预计消耗分钟数、余额 `HH:MM:SS` 均强制加 `.monospacedDigit()` 防止刷新跳动；主副文本严格区分 `.primary` / `.secondary` 与 `.body` / `.callout` / `.caption`。 |
| 桌面微交互（Rule 5） | `CloudQuotaStoreSheet` 的 `tierRow` 与设置页纪要引擎卡片均补齐 `.contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))` 与 `.animation(.easeInOut(duration: 0.15), value: isHovered)`，确保整卡热区可悬停可点击。 |
| 简洁度与留白（Rule 4） | `CloudQuotaStoreSheet` 去掉赠礼提示行后高度收敛至 `540pt`；`SettingsCloudEngineCard` 移除“已获赠”副标题行，保持单行水平基线对齐。 |

---

## 3. 分阶段实施计划（模块化拆分）

### 阶段 1：云端网关改造（`../scanMan/cloud/worker/`）
1. **`speech-jws.js`**：
   - `SPEECH_APPS.auranote.defaultWelcomeSeconds` 设为 `0`（仅停止 AuraNote 新下载赠礼，保留历史存量与 VoxNotes 零改动）。
2. **`voxnotes-lease-route.js`**：
   - 增加 `AURANOTE_EPHEMERAL_LEASE_PATH = "/api/auranote/account/ephemeral/lease"` 与 `AURANOTE_EPHEMERAL_SETTLE_PATH = "/api/auranote/account/ephemeral/settle"`。
   - `handleVoxNotesEphemeralLedgerRequest` 与 `handleVoxNotesEphemeralRequest` 参数化 `appId`（默认 `"voxnotes"`，支持 `"auranote"`），按 `appId` 选择对应 `appConfig`、Sandbox 每日预算键（`speech:auranote-mai-sandbox-budget:`）与日志统计归属；保持 `voxnotes` 行为 100% 不变。
3. **`speech-gateway.js`**：
   - 接入 `AURANOTE_EPHEMERAL_LEASE_PATH` 与 `AURANOTE_EPHEMERAL_SETTLE_PATH`，绑定 `SPEECH_APPS.auranote` 与 `AURANOTE_LEDGER_NAME = "auranote-accounts-v1"`，验签后签发国内百炼 `st-lt-v1` 或海外 OpenRouter 用完即焚子 Key（支持 `transcribe` 与 `summary`）。
4. **`selftest-speech-gateway.mjs` & `selftest-voxnotes-ephemeral-lease.mjs`**：
   - 更新 AuraNote 新下载默认 `0` 秒（`WELCOME_DISABLED`）断言，补充历史已获赠余额保留测试；
   - 补充 AuraNote `ephemeral/lease` + `ephemeral/settle`（国内 `qwen` 与海外 `openrouter`，覆盖 `transcribe` 与 `summary`、0 秒退费防骗退与失败 0 扣费）自测并全部跑通。

### 阶段 2：客户端去掉下载赠送与底层直连基础设施（`AuraNote/AuraNote/`）
1. **去掉下载赠送 UI**：
   - `Views/CloudQuotaStoreSheet.swift`：移除 `welcomeMessage` 与 `gift` 标签，统一标题为 `官方云端高精转写时长包` / `Official Cloud High-Accuracy Time Packs`，保留 `isLaunchIntroduction` 弹窗流程，落实 `0.5pt` 描边、悬停动画与高度 `540pt`，更新计费说明提及 AI 纪要折算规则。
   - `Views/SettingsCloudEngineCard.swift`：移除“已获赠”副标题行。
   - `Models/CloudQuotaModels.swift` & `Services/TranscriptionEngine.swift`：更新 `OfficialCloudProvider` 为全球直连（`isGatewayRelayed = false`，海外 `directEndpointHost = "openrouter.ai"`，`transmissionRouteDisplay = "https://openrouter.ai (OpenRouter → Microsoft MAI)"`，更新中英文隐私披露），更新历史字段注释。
2. **全球统一临时凭证直连客户端（模块化新增）**：
   - 新增 `Models/SummaryEngineModels.swift`：`SummaryEngineTier`（`.officialBuiltin` / `.byok`）、`SummaryCreditPricing`（每 2,000 非空白字符 = 60 秒，最低 60 秒）、`EphemeralLeaseTicket` / `EphemeralSettleResult`。
   - 扩展 `Services/CloudQuotaGatewayClient.swift`：新增 `leaseEphemeralToken(provider:purpose:durationSeconds:)` 与 `settleEphemeralLease(leaseId:actualUsedSeconds:clipCount:expectedAccountScope:)`，对接 `/api/auranote/account/ephemeral/lease` 与 `/settle`。
   - 新增 `Services/DirectEphemeralProviderClient.swift`：
     - 严格域名白名单校验（`dashscope.aliyuncs.com` / `openrouter.ai`）与禁止跨站重定向代理；
     - `transcribeAudioChunk`（支持国内百炼 Qwen 3.1 + `X-DashScope-SSE: disable` 与海外 OpenRouter Microsoft MAI 2.5）；
     - `generateSummary`（支持国内百炼千问与海外 OpenRouter Chat Completions，兼容思考模式关闭与响应解析）。
   - 升级 `Services/OfficialCloudTranscriptionService.swift`：
     - 海外 `.microsoftMAI` 切换为通过 `ephemeral/lease` + `DirectEphemeralProviderClient` 直连 `openrouter.ai`（0 音频过网关），成功后结算实耗秒数，失败按 `0` 秒结算退回；
     - `directSession` 改为经 `NetworkProxyManager` 应用用户代理设置。

### 阶段 3：官方内置 AI 纪要服务与界面集成（`AuraNote/AuraNote/`）
1. **新增 `Services/OfficialHostedSummaryService.swift`**：
   - 计算有效非空白字符数与预计扣减云端秒数（`SummaryCreditPricing.billableSeconds`）；
   - 校验余额并申请 `purpose: "summary"` 临时凭证 → `DirectEphemeralProviderClient.generateSummary` 直连生成 → 成功按预扣秒数结算并刷新 `StoreKitQuotaManager` 余额，失败按 `0` 秒结算退回（0 扣费）。
2. **`Services/CloudModelManager.swift`**：
   - 增加 `summaryEngineTier: SummaryEngineTier` 持久化属性（兼容老用户：若之前已配置好可用 BYOK 文本模型且未显式选过档位，则自动保持 `.byok`；新用户默认 `.officialBuiltin`）。
3. **UI 升级**：
   - 新增独立模块化视图 `Views/SettingsSummaryEngineSection.swift`（两档 `EngineOption` 卡片 + 官方内置余额/计价说明面板 + BYOK 模型配置区 + 自定义提示词），接入 `Views/SettingsView.swift`。
   - 更新 `Views/MeetingSummarySheet.swift`：根据 `CloudModelManager.shared.summaryEngineTier` 动态渲染底部栏（官方内置显示预计扣时与剩余余额、余额不足时一键弹出 `CloudQuotaStoreSheet`、BYOK 保留原体验）；`generateSummary` 分发至 `OfficialHostedSummaryService` 或 `CloudLLMService`。
   - 补齐 `SettingsView.swift` 本地化词典（中英文）与隐私说明。

### 阶段 4：官网与文档同步（`AuraNote/`）
- 更新 `index.html`、`PRIVACY.md`、`PRIVACY.html`、`AppStore/2.0.0/listing.md`、`review-notes.md`、`release-review.md`、`README.md`、`prd.md`：移除首次下载赠送 2 小时表述，同步补充“官方内置 AI 纪要”与“海外直连 OpenRouter（0 音频/文本过网关）”说明。

### 阶段 5：单元测试、网关自测与实机窗口检查
1. 运行 `../scanMan/cloud/worker/` 全量相关 `selftest-*.mjs`。
2. 编写/更新 `AuraNoteTests` 单元测试：
   - `SummaryCreditPricing` 计价边界测试（0 字、1 字、2000 字、2001 字、含空白字符）；
   - `DirectEphemeralProviderClient` URL 白名单校验、百炼与 OpenRouter 请求体/响应体解析；
   - `OfficialHostedSummaryService` 成功扣费与失败 0 扣费退回测试；
   - `OfficialCloudTranscriptionService` 海外临时凭证直连 MAI 测试；
   - `CloudQuotaStoreSheet` 去赠礼标题测试与 `LaunchIntroduction` 顺序测试。
3. 运行 `xcodebuild test` 全量通过。
4. 启动 Debug 版 `AuraNote.app`，检查实际窗口效果（首次启动 `CloudQuotaStoreSheet`、设置页 `SettingsCloudEngineCard` & `SettingsSummaryEngineSection`、`MeetingSummarySheet`）。
5. 编写并保存 `doc/dev-process/walkthrough_20261216_gift_summary_and_cloud_asr.md`。
