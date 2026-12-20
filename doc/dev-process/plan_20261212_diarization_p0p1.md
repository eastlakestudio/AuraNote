# 实施方案：AuraNote 声纹分离 P0 / P1 修复

> 依据：[diarization_code_review.md](file:///Users/minghualiu/.gemini/antigravity/brain/2e2a97dd-49c7-4d89-9dba-540c5e72ab08/diarization_code_review.md)
> 范围：P0-1 ～ P0-5、P1-1 ～ P1-5。P2（死代码大清理、`RecordingViewModel` 整体拆分）本次不做。
> 本方案确认后再写代码。完成后在 `doc/dev-process/` 生成 task 与 walkthrough 文档。

## 一、设计原则

- **新逻辑放进小模块**：不再往 `RecordingViewModel.swift`（2455 行）和 `DiarizationService.swift`（1853 行）里堆代码。三处重复的「声纹匹配 + 改名 + 建临时联系人」代码合并成一个组件，`RecordingViewModel` 预计净减少约 150 行。
- **纯逻辑与 I/O 分离**：切片、时间轴映射、身份解析、资源闸门都写成无副作用的 `enum` / `struct`，便于单测。
- **不改 UI 布局**：本次只改数据与算法，不触发 AGENTS.md 的界面草稿流程。

## 二、新增模块

| 新文件（`Services/Diarization/`） | 职责 | 解决 |
| --- | --- | --- |
| `DiarizationResourceGate.swift` | 记录在途任务数；有任务时把 `reset()` 推迟到最后一个任务结束 | P0-3 |
| `SpeechSliceCutter.swift` | 按能量 VAD 静音切片；超长段在末尾 3 秒内的能量谷底切开，不在词中硬切 | P0-1、P1-5 |
| `VoiceprintBatchTimeline.swift` | 实时声纹批次：句段之间插 0.4 秒静音再拼接；把批内相对时间映射回录音全局时间 | P1-2 |
| `SpeakerIdentityResolver.swift` | 移植 VoxNotes `representedIdentities` / `resolvedLabels`：过滤无文字的幽灵簇、处理父子会议同名标签 | P1-1 |
| `OfflineVoiceprintAttributor.swift` | 统一的离线收尾：对齐 → 身份匹配 → 改名 → 按最终姓名生成会议声纹 | P0-1、P1-1 |
| `Services/AudioLevelNormalizer.swift` | 整段静态增益（单一倍数，不随帧变化），只给 ASR 用 | P1-3 |

## 三、逐项修改

### P0-1 BYOK 云端长音频说话人分裂

1. `CloudTranscriptionService.transcribeOfflineAudio`：删掉 30 秒整数硬切，改用 `SpeechSliceCutter`（最长 45 秒，在静音处切）。
2. `RecordingViewModel` 离线分支 1（BYOK）：与官方云分支一样，并行运行本地 `diarizeForAlignment`，结束后交给 `OfflineVoiceprintAttributor`，云端随机 `Speaker_<UUID>` 被本地聚类标签替换，并写入会议声纹、匹配通讯录。
3. 本地声纹失败时的降级：保留云端标签，并把同一窗口内的随机标签收敛到不超过窗口内真实人数（现状行为不变，只是不再是默认路径）。
4. 实时录音 BYOK 模式也启用本地声纹批次（`AudioRecorder.useLocalLiveVoiceprint` 加入 `.cloudModel`，`applyVoiceprintTurns` 的挂起逻辑同样适用）。

### P0-2 聚类首轮误停

`FastAgglomerativeClusterer`：增加 `hasMerged` 标记，只有在至少合并过一次之后才比较 `minD - prevD >= delta`。

### P0-3 退出会议时 ONNX 句柄悬垂

1. `DiarizationService` 的所有对外长任务入口（`diarizeWithEmbeddings`、`diarizeSegmented`、`extractHybridSegments`、`extractEmbedding`、`diarizeForAlignment`）在开头 `gate.begin()`，`defer` 中 `gate.end()`；`end()` 返回需要执行的延迟 reset 时再销毁句柄。
2. `reset()` 改为：有在途任务则只置 `pendingReset`。
3. `RecordingViewModel.continueOfflineDiarization` 的任务存入 `transcriptionTask`，`finalizeExit` 能取消并等待它。

### P0-4 时间轴对齐

`SpeakerAlignmentService.align`：
1. 按说话人**累加**多段得分（核心区 ×2 + 中点命中 + 全区 ×0.5）。
2. 平票时（仅 `isFinal`）仍置 `"?"`，保留现有测试语义。
3. 无足够重叠时，回退到间距 ≤ 0.8 秒的最近说话人；超过 0.8 秒仍为 `"?"`（现有「1 秒空隙」测试保持通过）。

完成判定：新增 `DiarizationCompletionPolicy`。声纹分离成功后会议即标记 `.completed`，残留 `"?"` 视为「待人工指定」，不再让会议永久停在 `pendingDiarization`；`loadSegmentsFromDatabase` 只在**全部**句段都没有说话人时才回退状态。（见决策点 3）

### P0-5 时间单位二次除法

删除未被调用的 `diarizeChunkSamples`。

### P1-1 父会议延续与跨会议身份

1. `VoiceprintProfile.SourceType` 增加 `.parentMeeting`。
2. 声纹档案 = 通讯录声纹 + 父会议 `embedding_blob`（父会议标签匹配时 `contactId` 为空，只继承名字）。
3. 会议声纹改为**按最终显示名**存储（已匹配联系人存姓名，未匹配存 `Speaker_X`），与 VoxNotes 一致。
4. 用户「命名并存入通讯录」或把整组发言指给已有联系人时，同步把会议声纹的键从 `Speaker_X` 改成新姓名。
5. 删除未接入且会误导的 `fetchAllKnownVoiceprintProfiles`，以 `fetchVoiceprintProfiles(parentMeetingId:)` 取代。

### P1-2 实时声纹批次

1. 用 `VoiceprintBatchTimeline` 拼接（句段间 0.4 秒静音），把子段时间映射回全局后再传给增量聚类，连续发言继承才有效。
2. 联系人匹配改用 `SpeakerMatcher.matchSingle`（0.08 双边余量）。删除旧的 `DiarizationService.matchSingleEmbedding`、`matchSpeakers` 和未被调用的 `AudioRecorder.matchSpeakerForChunk`。
3. 档案同样包含父会议声纹。

### P1-3 采样与原声纯净度

1. `loadAudioSamples`：`AVSampleRateKey` 直接设为 16000，由系统重采样（带抗混叠），删除手写线性插值；`reserveCapacity` 预分配。
2. 录音：WAV 文件与声纹切片使用**未增益**的 16 kHz 原声；`AudioLevelNormalizer` 给每个 ASR 切片施加整段静态增益（实时流草稿仍用现有逐帧增强）。离线云端切片发送前同样做静态归一化。（见决策点 1）

### P1-4 联系人声纹演进与平均声纹

1. `mergeContactEmbedding`：旧向量与新向量先各自归一化，再按 `α = clamp(时长/60, 0.1, 0.4)` 做球面滑动平均后归一化；时长 < 2 秒不更新；累计时长相加。
2. `DiarizationService` 中 4 处平均声纹出口统一做 `l2Normalize`。

### P1-5 本地离线转写

1. **转写与声纹解耦**（见决策点 2）：本地分支改为 `SpeechSliceCutter`（最长 15 秒、静音 0.5 秒）自然切片后交给 Apple Speech；声纹分离作为独立并行任务运行；两者结束后用对齐 + `SpeakerTurnSubsplitter` 合并。官方云、BYOK、本地三条路径从此结构一致。
2. **增量阶段不改写真名**：`onIncrementalResult` 只把临时分离结果与匹配表写入 `DiarSharedState`；消费者每轮从匿名标签重新派生显示名（`align(isFinal: false)`），真名只在最终收尾时落库。

## 四、单元测试清单

| 测试文件 | 覆盖 |
| --- | --- |
| `FastAgglomerativeClustererTests`（新） | 首轮距离超过阶跃门槛时仍能合并同人；已有阶跃停止行为不变 |
| `SpeakerMatcherTests`（扩充） | 多段累加判给主讲人；0.8 秒内近邻回退；超过 0.8 秒保持 `"?"`；原有 5 个对齐用例保持通过 |
| `DiarizationResourceGateTests`（新） | 在途时 reset 推迟；最后一个任务结束触发；无任务时立即 reset |
| `SpeechSliceCutterTests`（新） | 静音处切分；超长段在能量谷底切开且不超上限；偏移量正确 |
| `VoiceprintBatchTimelineTests`（新） | 插静音后的偏移；局部→全局映射；落在静音间隙的子段被丢弃 |
| `SpeakerIdentityResolverTests`（新） | 幽灵簇不抢联系人；父会议同名标签改号；父会议匹配不写 contactId |
| `DatabaseManagerTests`（扩充） | 声纹球面滑动平均、短样本忽略、会议声纹改键 |
| `AudioProcessingTests`（新） | 48 kHz WAV 加载为 16 kHz 且样本数正确；静态增益不削顶、静音不放大 |
| `DiarizationCompletionPolicyTests`（新） | 有 `"?"` 仍完成；全部无说话人时不完成 |

## 五、验证步骤

1. `xcodegen generate` 重新生成工程（新增文件需要）。
2. `xcodebuild test -scheme AuraNote -destination 'platform=macOS'` 全量单测通过。
3. 用 `sample_data` 中的多人录音分别走本地、BYOK 两条离线路径，检查说话人数量与日志。
4. 退出会议压力：离线分析中途反复进出会议，确认无崩溃。

## 六、需要你确认的 3 个决策

1. **录音 WAV 改为原声（P1-3）**：回放音量会比现在低（现在是逐帧放大到 -3 dBFS）。建议接受，ASR 通过静态归一化保持识别率。也可以选择「WAV 保持现状，仅声纹切片用原声」，但离线重新分析时仍会读到增益后的 WAV。
2. **本地离线改为转写与声纹解耦（P1-5）**：识别文字会更完整，但处理期间说话人标签出现得比现在稍晚。建议接受。
3. **残留 `"?"` 不再阻止会议完成（P0-4）**：建议接受；否则带一句「嗯」的会议会一直显示「待分离」。
