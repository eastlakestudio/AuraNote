# 实施方案：去掉 AuraNote 下载赠送（2 小时首装赠礼）

## 1. 背景与目标

取消 AuraNote（听纪）macOS 客户端 2.0.0+ 首次下载赠送 2 小时云端转写时长的策略，同时满足以下边界条件：
1. **保留存量已获赠用户的余额**：历史已获赠用户的 `remainingSeconds` 不被清空，旧账户余额迁移逻辑保持兼容。
2. **不影响 VoxNotes**：云端网关中 VoxNotes 的 3.0 赠礼规则、通知与自测保持零改动。
3. **保留首次启动弹窗**：首次进入会议列表时仍弹出 `CloudQuotaStoreSheet(isLaunchIntroduction: true)`，但标题与卡片文案仅介绍官方云端时长包，不再出现“首装赠礼 / Welcome credit”字样。
4. **全链路一致**：同步更新 macOS 客户端 UI/模型注释/单测、`scanMan` 云端网关与自测，以及官网 `index.html`、隐私政策、App Store 提审文案、`README.md` 与 `prd.md`。

---

## 2. UI 草稿与 macOS 原生 UI 审阅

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
│ │   按本机检测、且成功转写的语音片段时长计费，以整秒计。配置自带密钥或 │ │
│ │   准备好 Apple 语音语言后，可在开始录音前选择自带密钥或离线引擎。    │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
├─────────────────────────────────────────────────────────────────────────┤
│ [ 配置自带密钥 BYOK ]  [ 切换至 Apple 原生离线语音 ]    [ 继续使用听纪 ] │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.2 `SettingsCloudEngineCard`（设置 → 官方云端详情区）

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ 剩余云端时长  00:00:00                        [ ↻ 刷新余额 ] [ 购买时长 ]│
├─────────────────────────────────────────────────────────────────────────┤
│ 由阿里云百炼（DashScope）提供转写服务，无需填写 API Key。                │
│ [✓] 我同意将语音片段和已启用的热词直接发送给该服务商。         隐私详情… │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2.3 `macos-native-ui-design` 技能审阅结果与调整

| 审阅维度 | 现状问题 | 调整方案 |
| --- | --- | --- |
| 信息层级与减法 | 去掉 `gift` 赠礼提示行后，`balanceSummaryCard` 从三段文字精简为“余额 + 跨 Mac 共用说明”两段，视觉更聚焦。 | 删除 `CloudQuotaStoreSheet.welcomeMessage(...)` 及 `Label(..., systemImage: "gift")`；`SettingsCloudEngineCard` 删除 `已获赠 ...` 副标题行，保持单行对齐。 |
| 标题一致性 | `isLaunchIntroduction` 分支原先显示“首装赠礼与云端时长包”，容易误导新用户有免费赠额。 | 统一使用 `官方云端高精转写时长包` / `Official Cloud High-Accuracy Time Packs`（抽离静态方法 `headerTitle(isEnglish:)` 便于单测覆盖）。 |
| 描边与微交互（Rule 3 & Rule 5） | `CloudQuotaStoreSheet` 中卡片描边原为 `1pt`，`tierRow` 未加 `.contentShape(...)` 与平滑动画过渡。 | `cardBackground` 描边收细至 `0.5pt`（`separatorColor`），`tierRow` 非推荐态描边收细至 `0.5pt`，补齐 `.contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))` 与 `.animation(.easeInOut(duration: 0.15), value: isHovered)`，符合 macOS 原生细腻质感。 |
| 窗口尺寸与排版（Rule 4） | 去掉赠礼提示行后，窗口内容高度减少约 28pt，原 `height: 570` 略显留白偏多。 | 调整为更紧凑的 `height: 540`（同时保留 `ScrollView` 兜底，防止长文案或英文换行溢出），保持 8pt 网格间距与 `.monospacedDigit()`。 |

---

## 3. 模块化拆分与具体改动清单

### 模块 A：macOS 客户端 UI 与数据模型（`AuraNote/AuraNote/`）
1. `Views/CloudQuotaStoreSheet.swift`
   - 提取 `static func headerTitle(isEnglish: Bool) -> String`，统一不再区分“首装赠礼”标题。
   - 移除 `welcomeMessage(snapshot:showTerms:isEnglish:)` 及 `balanceSummaryCard` 中的 `gift` 提示行。
   - 按 macOS 原生 UI 审阅结果微调描边（`0.5pt`）、`.contentShape`、悬停过渡动画及面板高度（`540`）。
2. `Views/SettingsCloudEngineCard.swift`
   - 移除 `officialCloudDetailPanel` 中的 `if quotaManager.snapshot.welcomeGranted, quotaManager.snapshot.welcomeSeconds > 0` 赠礼展示块。
3. `Models/CloudQuotaModels.swift` & `Services/TranscriptionEngine.swift`
   - 保留 `CloudQuotaSnapshot.welcomeGranted` / `welcomeSeconds` 字段以确保与网关 JSON 和存量已获赠用户兼容，更新相关注释去掉“2.0.0+ 首装赠送体验时长”。

### 模块 B：云端网关（`../scanMan/cloud/worker/`）
1. `speech-jws.js`
   - 将 `SPEECH_APPS.auranote.defaultWelcomeSeconds` 从 `2 * 3600` 改为 `0`。
   - `SPEECH_APPS.voxnotes` 保持零改动。
2. `speech-gateway.js`
   - 核验 `evaluateWelcomeBonusIfNeeded` 流程：当 `baseWelcome <= 0` 时，新账户标记 `welcomeEvaluated = true`、`welcomeStatus = "WELCOME_DISABLED"` 且不发放 7200 秒；已获赠的老账户（`account.welcomeGranted === true`）提前返回，存量余额和旧账户迁移不受影响。

### 模块 C：官网与文档文案（`AuraNote/`）
1. `index.html`：更新中英文 `hero_fact`、`live_foot_right`、`m_cloud_p1`、`pr_sub`、`p1_l1`、`a1`，移除“首次下载赠送 2 小时”。
2. `PRIVACY.md` & `PRIVACY.html`：移除中英文中“核对首次下载赠礼资格 / checks eligibility for welcome credit”描述，保留同一 App Store 账户跨 Mac 共用余额说明。
3. `AppStore/2.0.0/listing.md`、`AppStore/2.0.0/review-notes.md`、`AppStore/2.0.0/release-review.md`：移除首次下载赠送 2 小时相关描述。
4. `README.md`、`prd.md`：同步移除首次下载赠送 2 小时相关说明。

### 模块 D：单元测试与自测验证
1. `AuraNote/AuraNoteTests/CloudQuotaAndRouterTests.swift`：
   - 更新启动页测试：验证 `CloudQuotaStoreSheet.headerTitle` 不再包含赠礼字样，保留 `LaunchIntroduction.next` 顺序测试与横幅状态测试。
2. `AuraNote/AuraNoteTests/AppleSpeechAndDiarizationOptimizationTests.swift`：
   - 补充网关返回 `welcomeGranted: false, welcomeSeconds: 0, remainingSeconds: 0` 的契约断言，同时保留历史字段反序列化兼容性。
3. `../scanMan/cloud/worker/selftest-speech-gateway.mjs`：
   - 更新 AuraNote 新下载默认获赠为 `0`（`WELCOME_DISABLED`）的断言，验证历史已获赠余额不被清空、VoxNotes 全部测试照常通过。
4. 运行 `xcodebuild test`（AuraNote 单元测试）与 `node selftest-speech-gateway.mjs`（网关自测），并启动应用窗口对照检查 `CloudQuotaStoreSheet` 与 `SettingsCloudEngineCard` 实际显示效果。
