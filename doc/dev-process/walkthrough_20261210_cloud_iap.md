# `AuraNote 2.0.0` Apple 原生语音、声纹聚类优化与 `padap.cn` 升级验收报告

## 1. `https://padap.cn/admin`「云端密钥」弹窗界面修复

- 修复了 `admin-page.js` 中 `@media (prefers-color-scheme: dark)` 与 `#cred-modal` CSS 花括号错位导致的左下角漂移重叠问题，补充 `.cred-block .row + .row { margin-top: 8px; }` 行间距，已发布至线上 Worker（版本 `04204ec5-cb41-4be8-8e5e-c0ac3966150d`），原有百度/腾讯 OCR 密钥与 KV 配置完整无损。

## 2. Apple 原生端侧语音引擎替换本地 FunASR（`AuraNote 2.0.0 Build 9`）

- 新增 `Services/AppleSpeech/` 模块（`FarFieldAudioEnhancer.swift`、`SpeechResultAccumulator.swift`、`SpeechAnalyzerEngine.swift`、`AppleSpeechService.swift`）：
  - `macOS 26+` 使用 `SpeechAnalyzer + SpeechTranscriber`，必要时回退端侧 `SFSpeechRecognizer`。未安装所选语言资源时，系统可能需要联网下载 Apple 语音资源。构建需要 Xcode 26 或更新版本及 macOS 26 或更新版本 SDK。
  - `AudioRecorder.swift`、`RecordingViewModel.swift`、`SettingsCloudEngineCard.swift` 与 `SettingsView.swift` 已全链路切换至 Apple 原生离线引擎，并保留一键清理 `1.x` 旧版离线模型缓存入口。

## 3. 参考 `VoxNotes` 升级 512 维声纹分离算法

- 新增 `Services/Diarization/` 模块（`FastAgglomerativeClusterer.swift`、`LongSessionClusteringPolicy.swift`、`SpeakerTurnSubsplitter.swift`）并升级 `IncrementalSpeakerClustering.swift` 与 `SpeakerMatcher.swift`：
  - 支持 `vDSP_mmul` 硬件矩阵凝聚层次聚类、长会议房间混响均衡均值中心化与双峰防误合、`<= 45s` 对数主干门槛封顶与少言参会人保护、`>= 2.8s` 句内跨说话人标点拆句、以及 `0.08` 双边置信度差值安全匹配。

## 4. 多应用 `AppTransaction` `2.0.0+` 首次下载 2 小时赠礼验签

- `AuraNote`（`>= 2.0.0`）与 `VoxNotes`（`>= 2.0.0` / Build `>= 38`）同步支持 StoreKit 2 `AppTransaction` Apple Root CA - G3 验签：仅 `2.0.0` 及以后首次下载赠送 2 小时（7,200 秒），`1.x` 免费升级不重复赠送，按 Apple ID 全局交易号防刷。

## 5. 评审修正前的测试记录

- `AuraNoteTests` 84 项通过、0 失败、0 跳过。结果来自 2026-12-11 00:49（北京时间）的 `build_derived/Logs/Test/Test-AuraNote-2026.12.11_00-49-06-+0800.xcresult`。
- 原验收记录中的 `selftest-speech-gateway.mjs` 为 7 组通过。
- 官网同步契约测试现在将同步脚本和网站文件复制到临时目录执行。
