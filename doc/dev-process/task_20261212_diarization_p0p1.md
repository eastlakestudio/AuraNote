# 声纹分离 P0 / P1 修复任务清单（2026-12-12）

依据：[plan_20261212_diarization_p0p1.md](plan_20261212_diarization_p0p1.md)、[code-review-diarization-20261212.md](../code-review-diarization-20261212.md)

- [x] **P0-2 聚类首轮误停**：`FastAgglomerativeClusterer` 增加 `hasMerged`，阶跃停止只在已合并过一次后生效
- [x] **P0-4 时间轴对齐**：`SpeakerAlignmentService.resolveSpeaker` 按说话人累加多段得分；重叠不足时回退 0.8 秒内最近说话人；最终结果平票仍为 `"?"`
- [x] **P0-4 完成判定**：新增 `DiarizationCompletionPolicy`，个别 `"?"` 不再让会议停在「待分离」
- [x] **P0-5**：删除时间单位错误且无人调用的 `diarizeChunkSamples`
- [x] **P0-3 退出会议崩溃**：新增 `DiarizationResourceGate`；`DiarizationService` 各长任务入口登记，`reset()` 推迟到最后一个任务结束；`continueOfflineDiarization` 任务纳入 `transcriptionTask`
- [x] **P0-1 BYOK 长音频说话人分裂**：新增 `SpeechSliceCutter`，云端窗口只在静音处切；BYOK 离线分支并行本地声纹并统一归属；实时录音 BYOK 模式启用本地声纹批次
- [x] **P1-1 跨会议身份**：新增 `SpeakerIdentityResolver`、`OfflineVoiceprintAttributor`、`RecordingViewModel+Voiceprint`；档案包含父会议说话人；会议声纹按最终姓名存储，命名时同步改键；删除 `fetchAllKnownVoiceprintProfiles`
- [x] **P1-2 实时声纹批次**：新增 `VoiceprintBatchTimeline`（句段间插 0.4 秒静音、映射回全局时间）；改用 `SpeakerMatcher.matchSingle`；删除旧匹配函数与 `matchSpeakerForChunk`
- [x] **P1-3 原声与采样**：`loadAudioSamples` 由系统直接输出 16 kHz；录音 WAV 与声纹使用原声；新增 `AudioLevelNormalizer`，ASR 切片整段静态增益
- [x] **P1-4 声纹演进**：`mergeContactEmbedding` 改为球面滑动平均（α = clamp(时长/60, 0.1, 0.4)，短于 2 秒不更新）；平均声纹统一归一化
- [x] **P1-5 本地离线解耦**：Apple Speech 按自然停顿切句，声纹分离并行；增量阶段不改写真名
- [x] **单测**：新增 4 个测试文件共 18 个用例；更新 1 个云端窗口用例注释
- [x] **测试宿主**：单测宿主下跳过单实例锁（本机已打开 AuraNote 时测试进程会直接退出）
- [x] **端到端**：102 秒真实录音分出 2 人；分析中调用 `reset()` 被推迟，结束后释放，再次使用可重建
- [ ] **待决**：整组改派时让联系人学习声纹（`transferGroupVoiceprint`）与之后的开放集评审提案冲突，需产品决定
