# `AuraNote 2.0.0` Apple 原生端侧语音、声纹分离升级与 `padap.cn` 网关任务清单

- [x] **步骤 1：网关 `AppTransaction` `2.0.0+` 首次下载验签与管理页弹窗修复**
  - [x] 更新 `scanMan/cloud/worker/speech-jws.js` 与 `speech-gateway.js`（支持 Apple Root CA - G3 签名的 `AppTransaction` JWS 验签；`AuraNote >= 2.0.0` 与 `VoxNotes >= 2.0.0 / Build >= 38` 首次下载赠送 2 小时，`1.x` 老用户免费升级不重复赠送，并按全局 `appTransactionId` 幂等防重领）
  - [x] 修复 `scanMan/cloud/worker/admin-page.js` 中 `#cred-modal` 与 `@media (prefers-color-scheme: dark)` 括号错位导致的「云端密钥」弹窗左下角漂移重叠问题
- [x] **步骤 2：构建模块化 Apple 原生端侧语音引擎**
  - [x] 新建 `FarFieldAudioEnhancer.swift`（`vDSP` 去桌面敲击尖峰、远场闷音高频预加重、弱音软膝限幅增益）
  - [x] 新建 `SpeechResultAccumulator.swift`（多语段 `CMTimeRange` 聚合、`< 180ms` 跨包伪句号缝合、单调词法消费游标与中英短语气词幻觉拦截）
  - [x] 新建 `SpeechAnalyzerEngine.swift` 与 `AppleSpeechService.swift`（`macOS 26+ SpeechAnalyzer + SpeechTranscriber`，必要时回退端侧 `SFSpeechRecognizer`，由 macOS 按需下载所选语言的资源）
- [x] **步骤 3：参考 `VoxNotes` 升级 512 维声纹分离与长会议抗混响聚类**
  - [x] 新建 `FastAgglomerativeClusterer.swift`（`Accelerate / vDSP_mmul` 硬件矩阵余弦距离与 Average Linkage AHC）
  - [x] 新建 `LongSessionClusteringPolicy.swift` 与 `SpeakerTurnSubsplitter.swift`（粗桶均衡去房间混响中心化、`<= 45s` 对数主干门槛封顶、少言参会人保护、段内多说话人标点边界自动拆句）
  - [x] 升级 `IncrementalSpeakerClustering.swift`、`SpeakerMatcher.swift`（`minimumConfidenceMargin = 0.08` 双边安全余量）、`DiarizationService.swift` 与 `SpeakerAlignmentService.swift`
- [x] **步骤 4：接入 `AuraNote 2.0.0 (Build 9)` 录音审阅流与设置界面**
  - [x] 更新 `project.yml`、`AudioRecorder.swift`、`RecordingViewModel.swift`、`SettingsManager.swift`、`SettingsCloudEngineCard.swift`、`SettingsView.swift`、`PRIVACY.html` 与 `PRIVACY.md`
- [x] **步骤 5：编写并运行网关与 macOS 全量单元测试**
  - [x] 新建 `AppleSpeechAndDiarizationOptimizationTests.swift`。评审修正前的 XCTest 结果为 84 通过、0 失败、0 跳过，见验收记录。网关自测原记录为 7 组通过。
- [x] **步骤 6：部署 `padap.cn` 网关并启动 `AuraNote 2.0.0` 桌面实测**
  - [x] 部署 `scanman-proxy`（版本 `04204ec5-cb41-4be8-8e5e-c0ac3966150d`）并在本机启动 `AuraNote 2.0.0 (Build 9)`
