# 声纹分离 P0 / P1 修复 Walkthrough（2026-12-12）

## 结论

评审报告中的 5 项 P0 与 5 项 P1 已全部实现，并有单测覆盖。当前工作区全量单测 **202 项通过、0 失败、0 跳过**，结果见 `build_derived/Logs/Test/Test-AuraNote-2026.12.12_20-56-16-+0800.xcresult`。

> [!NOTE]
> 本次修改完成于 11:27。之后到 20:54 之间，工作区又有人在这批改动之上继续开发（Community-1 会后引擎、逐词时间、`SpeakerTurnBoundary` 等），并修改了 `SpeechSliceCutter`、`OfflineVoiceprintAttributor`、`SpeakerIdentityResolver`、`SpeakerAlignmentService`、`DiarizationService`、`RecordingViewModel`。上面的 202 项结果是在包含这些后续改动的当前代码上跑的；只含本次改动的快照当时为 175 项全部通过。

## 新增模块

| 文件 | 职责 |
| --- | --- |
| `Services/Diarization/DiarizationResourceGate.swift` | 在途任务计数，`reset()` 推迟到最后一个任务结束 |
| `Services/Diarization/SpeechSliceCutter.swift` | 按能量 VAD 在静音处切片；超长段在能量谷底切开；可合并短停顿 |
| `Services/Diarization/VoiceprintBatchTimeline.swift` | 实时声纹批次拼接（句段间插静音）与批内→全局时间映射 |
| `Services/Diarization/SpeakerIdentityResolver.swift` | 过滤无文字的幽灵簇；父会议只继承名字；同名匿名簇重新编号 |
| `Services/Diarization/OfflineVoiceprintAttributor.swift` | 四条离线路径共用的对齐 → 匹配 → 改名 → 按姓名生成会议声纹 |
| `Services/AudioLevelNormalizer.swift` | ASR 切片整段静态增益 |
| `ViewModels/RecordingViewModel+Voiceprint.swift` | 声纹归属收尾（保存、登记参会人、临时联系人）与完成提示 |

## 逐项说明

| 编号 | 修改 | 主要文件 |
| --- | --- | --- |
| P0-1 | BYOK 长音频窗口改为静音对齐（≤45 秒）；离线分支并行本地声纹并统一归属，不再出现每窗口一批新说话人；实时 BYOK 也启用本地声纹批次 | `CloudTranscriptionService`、`RecordingViewModel`、`AudioRecorder` |
| P0-2 | 阶跃停止只在至少合并过一次后生效 | `FastAgglomerativeClusterer` |
| P0-3 | 资源闸门；`continueOfflineDiarization` 纳入 `transcriptionTask` | `DiarizationService`、`RecordingViewModel` |
| P0-4 | 同一说话人多段累加计分；0.8 秒近邻回退；`DiarizationCompletionPolicy` | `SpeakerAlignmentService`、`RecordingViewModel` |
| P0-5 | 删除 `diarizeChunkSamples` | `DiarizationService` |
| P1-1 | 档案 = 通讯录 + 父会议；会议声纹按最终姓名存储；命名/整组改派时同步改键 | `DatabaseManager+Contacts`、`RecordingViewModel` |
| P1-2 | 批次时间轴、`SpeakerMatcher.matchSingle`（0.08 余量）、删除旧匹配函数 | `AudioRecorder` |
| P1-3 | 16 kHz 直接解码；WAV 与声纹用原声；识别前静态增益（官方云、BYOK、Apple 三条路径） | `DiarizationService`、`AudioRecorder`、`OfficialCloudTranscriptionService` |
| P1-4 | 联系人声纹球面滑动平均与累计时长；平均声纹统一归一化 | `DatabaseManager+Contacts`、`DiarizationService` |
| P1-5 | 本地离线按自然停顿切句识别，声纹并行；增量阶段只写共享状态，消费者用非最终对齐派生显示名 | `RecordingViewModel` |

其他：单测宿主下跳过 App 单实例锁（`AuraNoteApp.swift`），否则本机打开着 AuraNote 时测试进程会直接退出。

## 验证

1. `xcodegen generate` 重新生成工程，仅新增文件引用与 `LastUpgradeCheck`。
2. 新增测试：`DiarizationClusteringAndAlignmentTests`（7）、`SpeechSliceAndBatchTimelineTests`（5）、`SpeakerIdentityAndAttributionTests`（3）、`VoiceprintPersistenceAndAudioTests`（5）。
3. 端到端（临时测试，验证后已删除）：`sample_data` 中 102 秒录音分出 2 位说话人、10 段，耗时约 23.5 秒；分析进行中调用 `reset()`，日志显示「Reset deferred: 2 operation(s) in flight」，任务结束后才释放模型，之后再次提取声纹正常。

## 尚未验证

- 没有在界面上手动跑完整录音、导入、退出会议的流程。
- 用户可感知的变化：录音文件改存原声，回放音量会比以前低。

## 待决问题

整组改派给联系人时自动让联系人学习这段声纹（`RecordingViewModel.transferGroupVoiceprint`），与之后写成的 [开放集评审稿](open-set-speaker-diarization-and-identification.md) 中「只有用户明确选择才更新长期声纹」的提案冲突，[验证记录](open-set-speaker-validation-20261212.md) 也把「整组改派自动学习」列为待修缺陷。需产品决定是否去掉其中的联系人学习部分（会议声纹改键保留）。
