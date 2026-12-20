# AuraNote 内购价格与 VoxNotes 对齐实施方案

## 1. 目标定价（对齐 VoxNotes 3.0.0）

- `AuraNote.5H`：美区 **`$3.99`** / 国区 **`¥28`**（原 `$1.99` / `¥8`）
- `AuraNote.20H`：美区 **`$12.99`** / 国区 **`¥88`**（原 `$5.99` / `¥28`）
- `AuraNote.60H`：美区 **`$34.99`** / 国区 **`¥228`**（原 `$14.99` / `¥68`）
- App 本体下载价 `$1.99` 保持不变。

## 2. 实施项

1. 更新 `AuraNoteQuota.storekit`、`CloudQuotaModels.swift` 并补充 `CloudQuotaAndRouterTests.swift` 单元测试；
2. 更新 `index.html`、`test_website_contracts.py` 并运行 `sync-auranote.sh && npx -y wrangler deploy` 同步至 `padap.cn/auranote/`；
3. 更新 `AppStore/2.0.0/review-notes.md` 并重截中英文 6 张 1440×900 审核截图；
4. 在已登录的 App Store Connect 页面同步更新三档内购定价与审核截图（仅保存，不提交审核）；
5. 持久化中文 `task_20261215_iap_price_sync.md` 与 `walkthrough_20261215_iap_price_sync.md`。
