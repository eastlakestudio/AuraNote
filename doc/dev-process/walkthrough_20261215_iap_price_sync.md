# 验收记录：AuraNote 三档内购价格同步与 ASC 截屏更新

- **日期**：2026-12-15
- **实施方案**：[plan_20261215_iap_price_sync.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/plan_20261215_iap_price_sync.md)
- **任务清单**：[task_20261215_iap_price_sync.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/task_20261215_iap_price_sync.md)

---

## 一、最终全端统一价格表

| 商品 ID | 时长 | 中国大陆（CNY · 阿里云百炼） | 美国及海外基准（USD · Microsoft MAI） | ASC 审核截屏 |
|---|---|---:|---:|---|
| `AuraNote.5H` | 5 小时 | `¥8.00` | `$3.99` | 已替换为新版 `AuraNote.5H.png` |
| `AuraNote.20H` | 20 小时 | `¥28.00` | `$12.99` | 已替换为新版 `AuraNote.20H.png` |
| `AuraNote.60H` | 60 小时 | `¥68.00`（已从 `¥78.00` 修正） | `$34.99` | 已替换为新版 `AuraNote.60H.png` |

> App 本体 Mac App Store 下载价保持现状（`$1.99`），留待版本发布后再评估调整。

---

## 二、变更与验证明细

1. **客户端与本地配置**：
   - [AuraNoteQuota.storekit](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Resources/AuraNoteQuota.storekit)：更新三档本地 StoreKit 价格为 `$3.99 / $12.99 / $34.99`。
   - [CloudQuotaModels.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Models/CloudQuotaModels.swift)：`fallbackPriceDisplay` 更新为国区 `¥8.00 / ¥28.00 / ¥68.00`、海外 `$3.99 / $12.99 / $34.99`。
   - [CloudQuotaAndRouterTests.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNoteTests/CloudQuotaAndRouterTests.swift)：补充价格断言，运行 **22 / 22 全部通过**。
2. **官网与线上发布**：
   - [index.html](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/index.html) 与 [test_website_contracts.py](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/Tools/test_website_contracts.py) 同步更新并通过 **8 / 8 网站契约测试**；
   - 执行 `sync-auranote.sh && npx -y wrangler deploy` 发布上线（`scanman-proxy` Version ID：`214b94c4-e827-4bd9-b28b-422961ae196c`）。
3. **中英文 6 张审核截图与 ASC 实操验收**：
   - 重新生成并验收 [IAP-Review/en-US/](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AppStore/2.0.0/IAP-Review/en-US)（`$3.99 / $12.99 / $34.99` + `Microsoft MAI-Transcribe-2.5`）与 [IAP-Review/zh-Hans/](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AppStore/2.0.0/IAP-Review/zh-Hans)（`¥8.00 / ¥28.00 / ¥68.00` + `阿里云百炼 Qwen-Audio 3.1`），全部为 1440 × 900 不透明 sRGB PNG；
   - 已在 App Store Connect 完成 `5H`、`20H`、`60H` 价格核对/修正（含 `60H` 中国大陆由 `¥78.00` 改为 `¥68.00`）以及 3 张新版审核截屏上传替换，未触发提交审核。

---

## 三、2.0.0 (Build 12) Mac App Store 打包与签名审计

- **版本与测试**：[project.yml](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/project.yml) 升至 `2.0.0 (Build 12)`，全量 `xcodebuild test` **203 / 203 通过（0 失败）**。
- **成品归档**：
  - Archive：[AuraNote.xcarchive](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/build/releases/AuraNote-2.0.0-build12/AuraNote.xcarchive)
  - PKG 安装包：[AuraNote-2.0.0-build12.pkg](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/build/releases/AuraNote-2.0.0-build12/AuraNote-2.0.0-build12.pkg)（76 MB）
  - SHA-256：`7784d882f57cd0a85a8639e9cf08d2a9f0b1efecf3beaa2d70e444bade443816`
- **解包签名核验（`package_mac_app_store.py`）**：
  - 安装包签名：`3rd Party Mac Developer Installer: Xinyu Liu (J4RT98GF7B)` + 受信任时间戳，最低系统 `macOS 15.5`；
  - 主应用、4 个动态库（`libonnxruntime.1.27.0.dylib`、`libonnxruntime.dylib`、`libsherpa-onnx-c-api.dylib`、`libsherpa-onnx-cxx-api.dylib`）与 2 个 SwiftPM 资源包（`swift-crypto_Crypto.bundle`、`swift-transformers_Hub.bundle`）全部使用同一张描述文件 `9c41cec4-4f3b-4fad-9e11-0ba2c0dfa560` 认可的 `Apple Distribution` 证书签名通过严格校验，无 90284 风险。
