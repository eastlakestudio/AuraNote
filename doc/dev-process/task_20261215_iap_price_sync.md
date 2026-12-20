# 任务清单：AuraNote 三档内购价格同步（海外对齐 VoxNotes，国区保持 ¥8/¥28/¥68）

- **日期**：2026-12-15
- **对应方案**：[plan_20261215_iap_price_sync.md](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/doc/dev-process/plan_20261215_iap_price_sync.md)

## 检查项

- [x] **1. 客户端与 StoreKit 配置更新**
  - [x] `AuraNote/Resources/AuraNoteQuota.storekit` 更新美区基准价为 `$3.99` / `$12.99` / `$34.99`
  - [x] `Models/CloudQuotaModels.swift` 更新 `fallbackPriceDisplay(isChinaRegion:)`（国区 `¥8.00 / ¥28.00 / ¥68.00`，海外 `$3.99 / $12.99 / $34.99`）
  - [x] `AuraNoteTests/CloudQuotaAndRouterTests.swift` 补充中区与美区三档兜底价断言并验证 22/22 全部通过
- [x] **2. 官网落地页与契约测试上线**
  - [x] `index.html` 中英文同步更新三档时长包价格为 `¥8 / $3.99`、`¥28 / $12.99`、`¥68 / $34.99`（App 本体 `$1.99` 保持暂不调整）
  - [x] `AuraNote/Tools/test_website_contracts.py` 同步断言并验证 8/8 通过
  - [x] 执行 `scanMan/cloud/worker/sync-auranote.sh && npx -y wrangler deploy` 发布上线（Version ID `214b94c4-e827-4bd9-b28b-422961ae196c`）
- [x] **3. 中英文 6 张内购审核截图与审核文档更新**
  - [x] 更新 `AppStore/2.0.0/review-notes.md` 内购价格对照表
  - [x] 重新渲染 `AppStore/2.0.0/IAP-Review/en-US/AuraNote.{5H,20H,60H}.png`（`$3.99/$12.99/$34.99` + `Microsoft MAI-Transcribe-2.5`）
  - [x] 重新渲染 `AppStore/2.0.0/IAP-Review/zh-Hans/AuraNote.{5H,20H,60H}.png`（`¥8.00/¥28.00/¥68.00` + `阿里云百炼 Qwen-Audio 3.1`）
- [x] **4. App Store Connect 三档内购价格与审核截屏同步**
  - [x] `AuraNote.5H`：核验美区 `$3.99` / 中国大陆 `¥8.00`，上传替换 `AuraNote.5H.png`
  - [x] `AuraNote.20H`：核验美区 `$12.99` / 中国大陆 `¥28.00`，上传替换 `AuraNote.20H.png`
  - [x] `AuraNote.60H`：核验美区 `$34.99`，将中国大陆由 `¥78.00` 修正为 `¥68.00`，上传替换 `AuraNote.60H.png`
  - [x] 未改动 App 本体下载价、未点击提交审核
- [x] **5. 升至 2.0.0 (Build 12) 并完成 Mac App Store 归档打包与签名核验**
  - [x] `AuraNote/project.yml` 升级 `CURRENT_PROJECT_VERSION: "12"` 并重新生成 `AuraNote.xcodeproj`
  - [x] 全量 `xcodebuild test` **203/203 通过（0 失败）**
  - [x] `xcodebuild archive` + `package_mac_app_store.py` 导出并解包核验 `build/releases/AuraNote-2.0.0-build12/AuraNote-2.0.0-build12.pkg`（76 MB，主应用、4 个 dylib 与 2 个 SwiftPM 资源包全部与 MAS 描述文件证书一致）
- [x] **6. 持久化归档中文任务记录与验收文档**
