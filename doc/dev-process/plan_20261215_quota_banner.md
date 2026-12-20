# 首页官方云端余额引导横幅修复实施方案

## 1. 背景与问题

当前 `AuraNote/AuraNote/Views/MeetingListView.swift` 中，首页 `engineAlertBanner` 在选择「官方云端」引擎时依赖 `StoreKitQuotaManager.shared.snapshot.welcomeGranted` 才显示 `quotaExhaustedBanner`，导致 1.x 升级上来的老用户（`welcomeGranted == false` 且 `remainingSeconds == 0`）在首页看不到充值引导横幅。

同时，原有横幅逻辑内联在 View 中难以单测，文案未区分“时长已用完”与“尚无可用时长”，且样式仍停留在旧版全宽渐变条。

## 2. UI 草稿与 macOS 原生 UI 设计审阅

### 线框草稿

```text
┌───────────────────────────────────────────────────────────────────────────┐
│ 听纪                                      [?]  [⚙]  [📖]  [👥]  [☑]  [🌐]  │
├───────────────────────────────────────────────────────────────────────────┤
│ ⚡ 就绪                               [ ✨ 阿里云百炼 Qwen 3.1 · 00:00:00 + ]│
├───────────────────────────────────────────────────────────────────────────┤
│  ┌─────────────────────────────────────────────────────────────────────┐  │
│  │  (✨)  尚无可用官方云端转写时长                         [ 购买时长 ]  │  │
│  │        购买云端时长加油包即可使用，或在设置中切换自带密钥 / 离线模式    │  │
│  └─────────────────────────────────────────────────────────────────────┘  │
│                            会议列表 / 空状态                               │
├───────────────────────────────────────────────────────────────────────────┤
│                         [ 🌊 开始录音转写 ]                                │
└───────────────────────────────────────────────────────────────────────────┘
```

### 按 `macos-native-ui-design` 技能审阅后的设计调整
- **材质与暗色模式**：去高饱和全宽渐变，改用 `Color(nsColor: .controlBackgroundColor)` 语义卡片表面 + `0.5pt` `Color(nsColor: .separatorColor)` 细描边。
- **形状与留白**：`RoundedRectangle(cornerRadius: 10, style: .continuous)`，外边距 `horizontal: 16, top: 10`，内边距 `horizontal: 14, vertical: 12`。
- **排版与图标**：`28×28` 柔和 `Color.orange.opacity(0.14)` 图标徽章 + `.headline` 主标题 + `.callout` 副标题。
- **桌面微交互**：补齐 `.contentShape` 与 `.onHover` 过渡高亮，右侧提供原生 `.borderedProminent`「购买时长 / Buy Time」主按钮。

## 3. 代码改造方案

1. **`Models/CloudQuotaModels.swift`**：新增纯逻辑枚举 `OfficialCloudQuotaBannerState`（`.exhausted` / `.unavailable`）及静态解析方法 `resolve(availability:isRefreshingQuota:snapshot:)`：
   - 仅在 `availability == .depleted && !isRefreshingQuota` 时返回非空状态，天然排除未验签、无快照、刷新中、Xcode 本地 StoreKit 测试及余额充足状态；
   - 根据 `welcomeGranted || totalPurchasedSeconds > 0 || totalConsumedSeconds > 0` 区分 `.exhausted` 与 `.unavailable`。
2. **`Views/SettingsView.swift`**：补充中英文键 `quota_unavailable_banner_title` 与 `quota_banner_action_buy`。
3. **`Views/MeetingListView.swift`**：`engineAlertBanner` 接入 `OfficialCloudQuotaBannerState.resolve(...)`，拆分独立子视图 `OfficialCloudQuotaBanner`。
4. **`AuraNoteTests/CloudQuotaAndRouterTests.swift`**：补充覆盖全状态矩阵及 `StoreKitQuotaManager` 集成流程的单元测试。

## 4. 验证与归档

1. 执行 `xcodebuild test` 验证全量单测通过；
2. 构建运行并对照实际 macOS 窗口核查视觉与交互效果；
3. 生成中文 `task_20261215_quota_banner.md` 与 `walkthrough_20261215_quota_banner.md`。
