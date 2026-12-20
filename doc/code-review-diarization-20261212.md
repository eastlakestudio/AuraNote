# AuraNote 声纹分离代码评审与 VoxNotes 对比报告

> [!IMPORTANT]
> 本次评审覆盖 **AuraNote（声纪，macOS）** 当前工作区（含未提交的 v2.0.0 重构改动）与 **VoxNotes（`ting`，iOS / Mac Catalyst / watchOS）** 的完整声纹分离、聚类、时间轴对齐及人脉匹配链路。总体来看，AuraNote 已成功移植了 VoxNotes 的 `vDSP` 矩阵加速层次聚类、长会议均衡均值中心化与双边置信度余量匹配器，并在**防未归一化模长偏移、双峰混响单人误判防护**上做了反向增强；但在**云端分块说话人归并、自适应阶跃停止初值、时间轴多段累加对齐、跨会议声纹闭环及 Actor 重入内存安全**上存在 5 项 **P0 级缺陷**和多项架构差异。

---

## 一、 架构范式对比：AuraNote vs. VoxNotes

```mermaid
flowchart TD
    subgraph AuraNote["AuraNote (声纪 macOS 当前管线)"]
        A1["音频输入 (录音已含 30x 动态 AGC / 导入线性插值降采样)"] --> A2["引擎路由"]
        A2 -->|"本地离线 Apple Speech"| A3["能量 VAD + Pyannote (threshold=0.1) 预切细段"]
        A3 -->|"自镜像往复填充至 1.6s"| A4["sherpa-onnx ERes2Net (CPU) + 在线聚类"]
        A3 -->|"AsyncStream 边切边转 (易破词)"| A5["AppleSpeechService 逐小段识别"]
        A4 --> A6["全局 AHC 重聚类 (prevD=0 阶跃隐患)"]
        A5 --> A7["SpeakerAlignmentService (单段最大分，无累加/无近邻兜底)"]
        A6 --> A7
        A2 -->|"BYOK 云端大模型 (>60s)"| A8["30s 硬切窗口 + 逐窗随机 UUID 说话人 (无本地声纹归并)"]
        A2 -->|"官方云端时长包"| A9["云端分片直连 + 并行本地 Pyannote/ERes2Net 对齐"]
    end

    subgraph VoxNotes["VoxNotes (ting iOS/Catalyst V3.4 管线)"]
        V1["纯净 16kHz 原声 WAV (零增益污染)"] --> V2["转写优先流水线 (Semantic-First / VAD-First / Cloud-Primary)"]
        V2 -->|"仅对 ASR 副本施加平滑增益包络"| V3["连续语义成句 + 真实语音证据区间 (boundedSpeechEvidence)"]
        V3 --> V4["事后 1:N 声纹归属细切 (≥2.8s 静音深谷 + 双侧声纹跳变检验)"]
        V1 -->|"防碰撞静音中点硬边界 (≤0.25s/侧)"| V4
        V4 --> V5["CoreML ERes2Net (ANE 加速 + 语音帧掩码 + CMN)"]
        V5 --> V6["全局 AHC 中心化聚类 + representedIdentities 幽灵簇过滤"]
        V6 --> V7["同说话人多段重叠累加对齐 + 近邻兜底 + 球面动量 EMA 声纹演进"]
    end
```

### 核心维度逐项对照表

| 评审维度 | AuraNote（当前实现） | VoxNotes（`ting` 实现） | 对比结论 |
| :--- | :--- | :--- | :--- |
| **声学前端与推理引擎** | `sherpa-onnx` C API：Pyannote INT8 分割 + ONNX ERes2Net（CPU 限 2 线程） | 原生 `vDSP` 80 维 Fbank + 静音脱敏增益 + 语音掩码 CMN + CoreML `VoiceprintERes2Net`（ANE 加速）+ 192D DSP 降级 | **各有侧重**：AuraNote 具备神经级重叠分割模型；VoxNotes 纯原生零 C++ 指针生命周期风险且吃满 ANE |
| **ASR 与声纹耦合顺序** | **声纹预切优先**：边用 Pyannote 切碎音频边送 `AppleSpeechService` | **语义/自然转写优先**：连续音频成句后，事后做 1:N 解耦声纹细切 | **VoxNotes 显著更优**：预切易在词中截断导致端侧 ASR 吞字或短片 1110 丢弃 |
| **录音原声纯净度** | 录音 Tap 内每 4096 帧施加最高 30x 动态 AGC 并**直接写入 WAV 与声纹切片** | 原声 WAV 100% 保持线性无增益；仅对送 ASR 的副本施加平滑 `SegmentGainEnvelope` | **VoxNotes 更优**：帧级跳变 AGC 会调制语谱能量分布，影响 ERes2Net 统计池化一致性 |
| **短句（`<1.6s`）补齐** | 时域正倒序自镜像往复拼接（Ping-Pong Padding），绝不向外借帧 | 以相邻句静音中点为防碰撞硬边界，每侧最多扩充 `0.25s` 真实采样 + Fbank 能量掩码 | **VoxNotes 更稳健**：语音倒放反转共振峰过渡与差分特征，导致短句向量失真易落入 `"?"` |
| **实时录音渐进精修** | 每 8s/4 段拼包做一次增量聚类；停录后（非官方云）**推倒重跑全量离线转写** | `LiveVoiceprintRefinementCoordinator`：每 12 句/60s 后台单飞全局精修；**停录零重跑文字**直接终局精修 | **VoxNotes 体验大幅领先**：停录秒级收尾且录音中说话人标签会自动全局纠偏 |
| **云端引擎声纹协同** | `officialCloud` 并行跑本地声纹；**BYOK `cloudModel` 完全无本地声纹且跨窗随机分裂** | `CloudPrimaryOfflinePipeline` + 本地 512D 声纹统一归属 + `CloudSpeakerAttributionResolver` 时间轴秒级复用 + 断网无感回退本地 | **AuraNote BYOK 存在严重断层**（详见 P0-1） |
| **跨会议与父子会议延续** | UI 存了 `parentMeetingId`、库里有 `fetchAllKnownVoiceprintProfiles`，但**均未接入匹配链路** | 自动加载父会议 `parentEmbeddings`，`resolvedLabels` 解决父子 `"Speaker_A"` 同名碰撞，实名回写 `publishToParent` | **AuraNote 功能闭环未接通**（详见 P1-1） |
| **联系人声纹库更新** | `newDuration >= 20s` 时 **100% 硬覆盖旧向量**，`< 20s` 完全忽略 | 超球面动量滑动平均 `normalize(0.7 * old + 0.3 * new)`，独立 `contact_embeddings` 表按需加载 | **VoxNotes 更科学**：防止单场 21s 嘈杂远场录音冲毁历史高质量母声纹 |
| **抗混响聚类细节** | 中心化前强制单位化、双峰混响单人误判防护、中心化距离反向校验、单次 ≥5s 长发言保护 | 依赖提取器已归一化、`isSingleSpeaker` 无双峰分位数检测、次要说话人要求至少 2 段 | **AuraNote 局部算法更优**（建议反向同步回 VoxNotes） |

---

## 二、 AuraNote 反向领先 VoxNotes 的亮点（建议保留并回哺 VoxNotes）

> [!TIP]
> 在移植 `IncrementalSpeakerClustering` 与 `LongSessionClusteringPolicy` 的过程中，AuraNote 演进出了 5 项比 VoxNotes 更严密的边界防护：

1. **均值中心化前强制 L2 单位化**（[LongSessionClusteringPolicy.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/Diarization/LongSessionClusteringPolicy.swift#L30)、[IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L325)）：消除了 `sherpa-onnx` 原始声纹模长差异对房间均值原点的拉偏。
2. **单人判据的双峰混响防护**（[IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L364-L371)）：当强混响共模偏置把两位说话人的原始余弦距离全部压缩到 `< 0.46` 内时，通过 `p90 > max(0.025, p25) * 2.4` 识别双峰分布，避免误判为单人独白。
3. **未中心化空间收敛的反向保护**（[IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L423-L429)）：在 `consolidateAndBuildRawCentroids` 中校验 `centeredDist >= 1.15 && d > maxIntra * 2.5`，防止去混响空间已拆开的两位远场参会人被原空间合并逻辑重新粘连。
4. **单次长发言（≥5.0s）独立参会人保留**（[IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L526-L532)）：解决了会议中只做过一次较长总结发言的参会人在 VoxNotes（硬性要求 `count >= 2`）中被微簇修剪吞并的问题。
5. **在线增量聚类短句质心隔离**（[IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L97-L99)）：仅当 `duration >= 0.9s` 时才向簇质心 `absorb(weighted)`，避免短促语气词拉偏实时质心。

---

## 三、 P0 级缺陷（崩溃隐患、严重逻辑错误与结果失真）

> [!CAUTION]
> 以下 5 项问题会直接导致多说话人结果碎裂、全量聚类失效或退出会议时发生 C++ 悬垂指针崩溃，建议最高优先级修复。

### P0-1：BYOK 云端大模型长音频（>60s）说话人跨窗爆炸，且完全缺失本地声纹提取与人脉匹配
- **代码位置**：
  - [CloudTranscriptionService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/CloudTranscriptionService.swift#L73-L87)（`scopeAnonymousSpeakers`）
  - [CloudTranscriptionService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/CloudTranscriptionService.swift#L394-L443)（30 秒固定宏窗口切分）
  - [RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L1051-L1098)（离线分支 1：BYOK 云端模型）
- **问题机理**：
  1. 音频超过 60 秒时，`transcribeOfflineAudio` 按固定 `30.0s` 整数采样硬切窗口（未对齐 VAD 静音低谷，会直接把跨 30s 边界的一句话劈成两半）。
  2. 每个 30s 窗口独立调用 `CloudDiarizedSentence.scopeAnonymousSpeakers`，将模型返回的 `Speaker_1` / `Speaker_2` 替换为 `Speaker_<48位随机十进制UUID>`。
  3. `officialCloud`（分支 0，[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L980-L1029)）并行跑了 `localDiarTask` 用本地声纹覆盖了随机 ID；但 **BYOK `cloudModel`（分支 1）完全没有运行本地声纹提取与对齐**！
  4. **直接后果**：一场 10 分钟（20 个窗口）的双人会议，UI 的 `MeetingSpeakerNames`（识别全数字后缀）会生成 **`发言人 1` ～ `发言人 40` 共 40 位未知发言人**；且 `meetings.embedding_blob` 为空，无法自动匹配通讯录声纹，也无法将发言人声纹存入人脉库。
- **修复建议**：
  - 宏窗口切分改用 `OfficialCloudTranscriptionService.speechSlices` 同款能量 VAD 静音边界打包（如 45~60s 静音谷底切分）；
  - 与 `officialCloud` 对齐，在 BYOK 离线分支并行启动本地声纹分离（或仿照 VoxNotes 在云端产出句段后调用 `diarizeTranscribedSegments` / `diarizeWithSentenceBoundaries`）完成全局聚类与人脉库匹配。

### P0-2：`FastAgglomerativeClusterer` 自适应阶跃停止在首轮（`prevD = 0`）误触发，阻断全部合并
- **代码位置**：
  - [FastAgglomerativeClusterer.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/Diarization/FastAgglomerativeClusterer.swift#L100-L131)
  - [IncrementalSpeakerClustering.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/IncrementalSpeakerClustering.swift#L213)
- **问题机理**：
  - VoxNotes 调用全局 AHC 时默认 `adaptiveJumpDelta: nil`；AuraNote 改为了默认开启 `adaptiveJumpDelta: Float? = 0.20`。
  - 在 `FastAgglomerativeClusterer` 第 100 行，`var prevD: Float = 0.0`。进入 `while activeIds.count > 1` 的**第 1 轮迭代**时，只要中心化空间内最近一对样本的余弦距离 `minD >= distanceThreshold * 0.85`（例如用户调小 `mergeDistance = 0.35` 时门槛降至 `0.663`，或短会议每人仅发言 2 句且带环境噪声），`(minD - prevD)` 即等于 `minD - 0.0 >= 0.663 >= 0.20`，**在尚未合并任何一对同人语音前直接 `break`**，导致所有片段 100% 碎裂成独立说话人。
- **修复建议**：增加 `hasMerged` 标记（或 `prevD > 0`），仅在已完成至少一次簇合并后才比较 `minD - prevD >= delta`。

### P0-3：`DiarizationService` Actor 重入叠加未追踪后台任务，退出会议 `reset()` 存在 C++ 悬垂指针崩溃风险
- **代码位置**：
  - [RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L497-L507)（`continueOfflineDiarization` 未赋给 `transcriptionTask`）
  - [RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L2336-L2375)（`finalizeExit` 调用 `DiarizationService.shared.reset()`）
  - [DiarizationService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L136-L145)、[L521-L545](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L521-L545)、[L1092-L1152](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L1092-L1152)
- **问题机理**：
  1. `continueOfflineDiarization`（`officialCloud` 停录后必走此路径）内部启动的 `Task` 与 `Task.detached` 没有存入 `self.transcriptionTask`；实时录音的 `processVoiceprintBatch`（[AudioRecorder.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/AudioRecorder.swift#L334-L337)）同样是无句柄 `Task`。
  2. 用户此时退出回顾页触发 `finalizeExit()`，`await task.value` 不会等待上述在途任务，直接调用 `await DiarizationService.shared.reset()` 销毁底层 `SherpaOnnxDiarizer` 与 `SherpaOnnxEmbeddingExtractor` 的 C++ `OpaquePointer`。
  3. Swift `actor` 在 `await` 挂起点具备**可重入性（Re-entrancy）**：`diarizeSegmented` 等方法在循环外取出了 `let ex = try getEmbeddingExtractor()`，循环体内每次 `await clustering.addEmbedding(...)` 挂起时，`reset()` 可重入执行 `ex.destroy()` 释放 C++ 对象，下一轮循环调用 `ex.extractEmbedding` 即触发 Use-After-Free 崩溃。
- **修复建议**：
  - 将 `continueOfflineDiarization` 纳入 `transcriptionTask` 统一取消与等待；
  - `DiarizationService` 维护活跃引用计数（`activeOperations > 0` 时将 `reset()` 标记为 `pendingReset`，待最后一个任务退出 `defer` 时再真正销毁 ONNX 句柄）。

### P0-4：`SpeakerAlignmentService.align` 未按同说话人累加多段得分，且 `< 0.15s` 硬过滤无近邻回退导致卡在 `pendingDiarization`
- **代码位置**：[SpeakerAlignmentService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/SpeakerAlignmentService.swift#L79-L115) vs. VoxNotes [SpeakerAlignmentService.swift](file:///Users/minghualiu/personal/EastlakeStudio/ting/Ting/Services/Diarization/SpeakerAlignmentService.swift#L25-L47)
- **问题机理**：
  1. **缺少同人分段累加**：AuraNote 遍历 `for dSegment in diarization` 时逐段孤立打分（`if score > maxWeightedScore`），而未像 VoxNotes 一样按 `speakerScores[dSegment.speakerId, default: 0] += score` 累加。若一句 4.0s 的转写内，说话人 A 发言两段各 1.2s（共 2.4s，中间换气停顿被 Pyannote 切开），说话人 B 尾随插话一段 1.4s，AuraNote 会因为 `1.4 > 1.2` 把整句错判给插话者 B。
  2. **硬门槛产孤儿 `"?"` 卡死完成态**：`guard fullOverlap >= 0.15 else { continue }` 且无近邻兜底。遇到短促回应（如“好”、“嗯”）或 ASR 与 VAD 边界偏移 150ms 时，`bestSpeaker` 为 `nil` 被置为 `"?"`。而在 `continueOfflineDiarization`（[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L609-L612)）与 `loadSegmentsFromDatabase`（[L1760-L1763](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L1760-L1763)）中，只要存在任意一句 `"?"`，会议状态就会被强制回退为 `.pendingDiarization` 永不收敛为 `.completed`。

### P0-5：`diarizeChunkSamples` 时间单位被二次除以 `16000.0`
- **代码位置**：[DiarizationService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L1843-L1852)
- **问题机理**：`SherpaOnnxDiarizer.process` 产出的 `seg.start` / `seg.end` 单位已是**秒**（参见同文件第 1078、1655 行），第 1848 行却写为 `Double(seg.start) / 16000.0`。目前属未调用残留方法，需修正或随死代码一并清理。

---

## 四、 P1 级问题（识别精度损耗与产品功能断链）

> [!WARNING]
> 以下问题不会导致崩溃，但会明显拉低声纹分离准确率，或使 UI 上已暴露的功能（如“延续上一次会议”）实际不生效。

### P1-1：「延续上一次会议 (`parentMeetingId`)」与历史声纹档案库完全未接通
- **代码位置**：[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L275-L285)、[DatabaseManager+Contacts.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DatabaseManager+Contacts.swift#L458-L502)
- **现状对比**：
  - 全工程检索确认：`fetchAllKnownVoiceprintProfiles()` **生产代码 0 调用**；`parentMeetingId` 仅用于侧边栏树状展示，**从未参与任何实时或离线声纹匹配**。
  - 并且 `saveMeetingEmbeddings` 写入 `meetings.embedding_blob` 的键始终是 `"Speaker_A"` 等匿名聚类号，用户重命名发言人后从未同步更新该 Blob 键名；而 `fetchAllKnownVoiceprintProfiles()` 第 484 行又写了 `guard !spkKey.hasPrefix("Speaker_") else { continue }`，形成死锁。
  - **建议对标 VoxNotes**：参考 VoxNotes [OfflineAnalysisCoordinator.swift](file:///Users/minghualiu/personal/EastlakeStudio/ting/Ting/ViewModels/OfflineAnalysisCoordinator.swift#L344-L371) 与 [SpeakerMatcher.swift](file:///Users/minghualiu/personal/EastlakeStudio/ting/Ting/Services/Diarization/SpeakerMatcher.swift#L19-L57)，引入 `representedIdentities`（过滤未对应任何可见文字的咳嗽/关门幽灵声纹簇，防止抢占 1:1 联系人名额）与 `resolvedLabels`（防父子会议 `"Speaker_A"` 撞名），并在人工指派/保存联系人时同步更新 `meetings.embedding_blob`。

### P1-2：实时录音攒批声纹 (`processVoiceprintBatch`) 存在局部时间轴错位、跨静音拼接与旧匹配器绕过
- **代码位置**：[AudioRecorder.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/AudioRecorder.swift#L828-L949)
- **三项叠加缺陷**：
  1. **局部相对时间传给全局聚类器**：每个 8 秒批次都从 `0.0s` 起算 `sub.start / sub.end` 并传给全局 `incrementalClustering.addEmbedding`（第 880 行）。导致跨批次时 `start - lastActiveEndTime` 变为负数（真实连续发言无法继承），甚至在相隔几分钟的后续批次恰逢同偏移（如 `7.8s` vs 上批末尾 `7.5s`）时**跨分钟误触发 `<= 1.2s` 连续发言继承**。
  2. **跨静音缝隙硬拼音频**：将剥离了静音间隔的 4 个 `AudioChunk` 直接拼接喂给 Pyannote，接缝处两侧不同说话人落入同一分割滑窗产生混合污染。
  3. **绕过 `SpeakerMatcher.matchSingle`**：第 872、981 行仍调用无 `minimumConfidenceMargin = 0.08` 保护的旧版 `DiarizationService.matchSingleEmbedding`，`SpeakerMatcher.matchSingle` 全工程 0 调用。

### P1-3：音频加载线性插值降采样无抗混叠滤波 + 录音动态 AGC 污染声纹原声
- **代码位置**：
  - [DiarizationService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L165-L217)（`loadAudioSamples` + `resample`）
  - [AudioRecorder.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/AudioRecorder.swift#L190-L207)（`applySpeechEnhancement` 写入 `audioFile`）
- **分析与建议**：
  - `loadAudioSamples` 注释写“始终输出 16kHz”，实则按 `originalRate`（48kHz）解码全量 Float 数组后再用无低通滤波的标量线性插值降到 16kHz，既造成 8kHz 以上高频混叠折叠进语音频带，又在导入 2 小时音频时额外消耗 >1.3GB 内存峰值。**直接将 `AVAssetReaderTrackOutput` 的 `AVSampleRateKey` 设为 `16000`** 即可由 CoreAudio 硬件抗混叠滤波一步输出。
  - 录音链路建议对齐 VoxNotes：落盘 WAV 与声纹提取保留原始线性电平，仅对喂给 ASR 的缓冲做平滑增益增强。

### P1-4：联系人声纹演进策略（`≥20s` 硬覆盖）与多处说话人平均声纹未归一化
- **代码位置**：
  - [DatabaseManager+Contacts.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DatabaseManager+Contacts.swift#L207-L225)
  - [RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L2047-L2089)（`assignSpeaker` 非首次检测分支未合并声纹）
  - [DiarizationService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L444-L451)、[L1012-L1023](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L1012-L1023)、[L1163-L1172](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift#L1163-L1172)
- **建议**：将 `mergeContactEmbedding` 升级为与时长挂钩的球面动量 EMA（如 $\alpha = \min(0.4, \max(0.15, \text{newDuration} / 60))$ 融合后 `l2Normalize`），并在所有产平均声纹的出口统一做时长加权与 `l2Normalize`。

### P1-5：本地离线转写的「声纹预切 → 交错 ASR」及增量早期实名污染
- **代码位置**：[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L1119-L1195)
- **分析**：
  - 本地离线分支用 Pyannote 细切后再喂给 `AppleSpeechService`，短句和交接处易丢字；建议参考 VoxNotes 切换为「自然 VAD / 连续流转写优先 → 事后声纹对齐 + `SpeakerTurnSubsplitter` 标点拆句」。
  - 第 1170~1177 行 `onIncrementalResult` 在增量聚类中途直接把 `self.transcriptSegments[i].speakerLabel` 从 `"Speaker_A"` 改写为联系人真名；后续第 30s `mergeSimilarClusters` 发生簇重编号时，已被改写成真名的句段因不再以 `"Speaker_"` 开头而无法跟随新簇修正（直至全场结束才被 `finalSegments` 覆盖，期间每 3s 自动落库还会写入错误中间态）。

---

## 五、 P2 级问题（并发隐患、内存驻留、网络代理一致性与代码规范）

### P2-1：并发安全与内存/性能隐患
1. **未加锁并发写风险**：[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L1117-L1144) 中 `nonisolated(unsafe) var collectedSegments` 在 `onSegmentComplete` 回调中裸 `append`（紧邻下一行 `pendingChunks` 使用了 `segmentQueue.sync` 保护），应统一放入同一同步队列或 Actor。
2. **长时实时录音 PCM 双重常驻内存与每秒无效刷新**：[AudioRecorder.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/AudioRecorder.swift#L482) 每个 `AudioChunk` 永久保留 `audioSamples: [Float]`，声纹批次消费后未清空；且 [RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift#L337-L343) 每秒定时器无条件执行 `audioChunks = audioRecorder.audioChunks` 触发 `@Observable` `speakerNameRevision` 自增重算。
3. **官方云端通道遗漏自定义代理注入**：[OfficialCloudTranscriptionService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/OfficialCloudTranscriptionService.swift#L48-L52) 创建 `directSession` 时未调用 `NetworkProxyManager.shared.applyProxy`，也未监听 `proxyDidChangeNotification`（而 `CloudTranscriptionService` 已接入），海外 Gemini 直连在需代理网络下会连接失败。

### P2-2：巨型文件与 >750 行废弃死代码（对比开发规范与 VoxNotes 模块化）
- **[DiarizationService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/DiarizationService.swift)（1,853 行）**：超过 40% 为早期 Whisper / FunASR 时代遗留的 **0 调用死代码**，包括 `diarizeWithSentenceBoundaries`（L509）、`intersectAndLabel` 及其下属 3 个切词辅助函数（L609-L875）、`refineWithEmbeddingSplit`（L888-L950）、`diarizeFromSegments` / `diarizeFromStream` / `processSegments`（L1282-L1596）、`matchSpeakers`（L1694）、`diarizeChunkSamples`（L1843）。
- **[RecordingViewModel.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/ViewModels/RecordingViewModel.swift)（2,455 行）**：耦合了录音生命周期、3 套离线转写管线、WAV BWF chunk 二进制日期解析（L1401-L1590）、联系人临时态与持久化事务。对比 VoxNotes 已按职责拆分为 `OfflineAnalysisCoordinator`、`LiveVoiceprintRefinementCoordinator`、`AudioMetadataExtractor`、`ReviewingViewModel+Speakers` 与 `OfflineTranscriptionPipeline` 策略实现，可维护性与单测隔离度高出很多。
- **[FunASRService.swift](file:///Users/minghualiu/personal/EastlakeStudio/AuraNote/AuraNote/AuraNote/Services/FunASRService.swift)**：已无任何转写调用方，仅剩 `SettingsManager` 清理/下载旧模型时引用，可归档移除。

---

## 六、 建议分阶段演进路线

1. **第一阶段（止血修复 P0，不动 UI）**：
   - 修复 `FastAgglomerativeClusterer` 首轮 `prevD = 0` 阶跃误停（P0-2）并补齐回归单测；
   - 修复 `SpeakerAlignmentService.align` 同说话人多段累加计分与近邻兜底（P0-4）；
   - 为 BYOK `cloudModel` 离线长音频接入 VAD 静音边界切窗与本地声纹并行对齐，消除 40 说话人分裂（P0-1）；
   - 收敛 `continueOfflineDiarization` 任务句柄并为 `DiarizationService.reset()` 增加活跃任务计数保护，根除 C++ Use-After-Free（P0-3）。
2. **第二阶段（声纹精度对齐 VoxNotes，解决 P1）**：
   - 接通 `parentMeetingId` 与 `representedIdentities` / `resolvedLabels` 跨会议声纹继承闭环，回写实名 `meeting_embeddings`；
   - 修复 `AudioRecorder.processVoiceprintBatch` 全局时间戳映射、接入 `SpeakerMatcher.matchSingle` 双边余量校验、分离纯净录音原声与 ASR 增益副本；
   - 将 `loadAudioSamples` 改为 `AVAssetReader` 原生 16kHz 硬件抗混叠重采样，联系人声纹更新升级为球面动量 EMA。
3. **第三阶段（模块化瘦身与体验升级，解决 P2）**：
   - 清理 `DiarizationService.swift` 中 750+ 行死代码与闲置 `FunASRService`；
   - 从 `RecordingViewModel` 拆出 `OfflineAnalysisCoordinator`、`AudioMetadataExtractor` 与类似 VoxNotes 的 `LiveVoiceprintRefinementCoordinator`（实现录音中周期精修与停录零重跑秒级收尾）。
