# AuraNote · 听纪

> **Mac 会议录音、语音转写与声纹分离**。每次录音、导入或重新转写时可选本机离线、官方云端或自带密钥。

[![Platform](https://img.shields.io/badge/平台-macOS%2015.5%2B-blue?style=flat-square)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9-orange?style=flat-square&logo=swift)](https://swift.org/)
[![Version](https://img.shields.io/badge/版本-2.0.0-green?style=flat-square)](https://github.com/EastlakeStudio/AuraNote)
[![License](https://img.shields.io/badge/许可-Private-red?style=flat-square)](./PRIVACY.md)

---

## 📖 产品简介

**AuraNote（听纪）** 是一款用 SwiftUI 开发的 Mac 会议录音与转写应用，支持 Apple 芯片和 macOS 15.5 及以上。

- **本机离线**使用 Apple 端侧语音识别，无需填写 API 密钥。系统可能需要联网准备所选语言的语音资源。
- **官方云端**在你选择引擎并授予当前服务商权限后，直连阿里云百炼或 Google Gemini Live，按送去识别的片段时长结算，无需填写 API 密钥。在另一台 Mac 上用同一 App Store 账户下载听纪，即可共用该账户的云端时长余额。
- **自带密钥（BYOK）**使用你在转写设置中选择的语音模型和 API 密钥。服务商的使用条款和费用适用。

所有转写引擎都可以搭配可选的 **AI 纪要**。在设置里选择文本模型并配置 API 密钥，点击「生成 AI 纪要」后，会议转写文字会发送给所选服务商。

在会议回顾中点「AI 纪要」可以直接打开三段式报告。第一段是摘要，第二段将同一发言人的连续发言整理成段，第三段保留逐句发言原文和起止时间。「目录」可跳到任意一段。生成成功后，摘要和整理结果随会议保存在本机。在「导出 → 导出 AI 纪要」中可将三段报告存为 Word 文档（.docx）或 Markdown（.md）。选「导出会议记录」可连同会议基本信息导出为 TXT。尚未生成摘要的会议也可导出逐字稿。

BYOK 转写提供四个选项：阿里云百炼 Qwen-Audio 3.1 ASR Flash、Google Gemini 3.5 Transcribe、微软 MAI-Transcribe-2.5 和自定义兼容模型。微软选项需要 Azure Speech 资源地址和密钥。自定义转写需填写支持 `input_audio` 的 Chat Completions 地址、模型 ID 和密钥。

旧版匿名账户里的剩余时长，需要凭原首装赠礼或内购记录核实归属后才能迁入。暂时无法核实的余额会保留在旧账户中。

---

## ✨ 核心功能

### 🎙️ 实时录音与流式转写
- 点击首页的「开始语音转写」，可使用上次的引擎或为本次另选引擎。点「开始录音」即可开录，也可导入已有音频，核对文件后开始转写。会议时间会自动预填，主题和地点可在弹窗里展开填写，也可在录音中补填。
- 首页工具栏的问号可以重看使用向导。最后一步指向页面底部的「开始语音转写」，点击即可打开转写弹窗。
- 麦克风实时录制会议音频，支持回放
- 本机转写使用 **Apple Speech**，可按操作选择其他引擎
- 自适应语音增强（智能降噪、增益控制）
- 语音识别引擎返回标点和时间信息时，可直接用于审阅

### 📁 音频文件导入
- 支持导入 WAV / MP3 / M4A / AAC / FLAC / OGG / CAF 格式
- 自动从文件元数据提取真实录制时间（BWF、ID3、QuickTime 等多种格式）
- 导入后使用此次选择的引擎转写，并结合本机声纹分析

### 🔄 重新转写
- 打开「会议回顾」，点击顶部播放栏右侧的「重新转写」，选择本次使用的引擎。官方云端会消耗云端时长。
- 重新转写会替换原文并重新识别发言人。如需保留手工修改，请先导出。找不到原录音时，按钮会置灰，已有文字仍可查看。

### 🧑‍🤝‍🧑 声纹分离与说话人识别
- 「设置 → 声纹分离 → 会后分析引擎」默认使用 **Community-1**，也可切换为 **经典分离**。选择用于下一次录音结束后的分析、音频导入和重新分析。Apple 本机、官方云端和 BYOK 转写均在本机完成这一步。
- Community-1 使用内置 Core ML 模型，自动估计发言人数，保留同时讲话的时间段。联系人匹配仍从原始录音的独占发言片段提取 512 维 ERes2Net 声纹，可继续使用已有联系人。模型加载或推理失败时自动使用经典分离。
- 声纹分离预设用于录音中的实时分组、经典会后分离和联系人匹配。经典分离使用能量 VAD、Pyannote 3.0 分段与 ERes2Net 聚类。
- 每场会议按识别到的声音分组显示「发言人 1」「发言人 2」等临时编号。缺少说话人信息的发言可逐句指定。命名或关联联系人后，正文和发言统计会显示姓名。
- 已知联系人按余弦相似度和候选人的分差匹配，匹配阈值随所选预设调整。
- 在录音或会议回顾右侧的「发言统计」中，点击新发言人旁的「命名并保存…」。只填姓名即可保存，也可展开「公司和岗位（选填）」补充资料。保存后，本场归给该人的发言会显示其姓名。退出会议时也可以为尚未保存的新发言人填写姓名。
- 点击发言旁的姓名或「指定发言人」，可将这一句或本场同一发言人的多句发言指派给联系人，也可使用临时称呼或移除指派。若两个人被识别为同一人，选择「仅这句」分别纠正。

### 📚 声纹人脉库
- 本地 SQLite 持久化存储每位联系人的声纹向量（512 维）
- 自动分析保存本场会议声纹。手动登记声纹或将整组发言指派给联系人时，可以更新其通讯录声纹。
- 从工具栏打开「通讯录」，按姓名、职位或组织搜索，新增或编辑联系人，并查看其声纹状态、发言会议数和累计发言时长。有原录音时，可在个人记录中回听对应片段。

### 🤝 会议管理
- 记录会议元数据：标题、时间、地点、参会人、热词分类
- **会议延续性**：同一主题的上下午场会议可无缝衔接，继续上次录音
- 本地 SQLite 持久化所有历史会议记录

### 🔥 行业热词注入
- 内置热词预设管理器（支持自定义行业词汇表）
- 热词的可用范围因引擎而异。本机语音识别可使用会议上下文，官方云端可使用明确配置的自定义热词

### ⚙️ 会议整理与转写审阅
- 转写完成后进入**审阅模式**，支持手动编辑文本
- 统一编辑器（`UnifiedTranscriptEditor`）支持分段编辑、说话人标签修改
- 侧边栏（`MeetingInfoSidebar`）展示会议元数据与参会人统计
- 离线分析进度条实时显示处理进度

---

## 🏗️ 技术架构

### 技术栈

| 层级 | 技术 |
|------|------|
| UI 框架 | SwiftUI（macOS 15.5+） |
| 数据库 | SQLite（本地沙盒） |
| 本机 ASR | macOS 26+ 使用 SpeechAnalyzer / SpeechTranscriber，必要时使用端侧 SFSpeechRecognizer |
| 云端 ASR | 官方云端按 App Store 区域选择服务商，BYOK 使用自行配置的模型 |
| 声纹分割 | 会后可选 Community-1（Core ML）或经典 Pyannote 3.0 INT8 |
| 声纹提取 | eres2net（512 维声纹向量） |
| VAD | 端侧语音活动检测，辅助录音分段和声纹处理 |
| 声纹推理 | Core ML（Community-1）、ONNX Runtime（经典分离及 ERes2Net） |

### 目录结构

```
AuraNote/
├── AuraNote/              # macOS 主应用
│   ├── AuraNote/
│   │   ├── AuraNoteApp.swift          # 应用入口、模型预加载
│   │   ├── Models/                    # 数据模型（Meeting、SpeechClip、Contact 等）
│   │   ├── ViewModels/                # 业务逻辑（RecordingViewModel 等）
│   │   ├── Views/                     # UI 视图层
│   │   │   ├── MeetingListView.swift  # 会议列表首页
│   │   │   ├── RecordingView.swift    # 实时录音视图
│   │   │   ├── ReviewingView.swift    # 转写审阅视图
│   │   │   ├── MeetingInfoSidebar.swift
│   │   │   ├── PersonnelManagementView.swift  # 联系人/声纹管理
│   │   │   ├── SettingsView.swift     # 设置（模型路径、热词等）
│   │   │   └── HotwordsManagementView.swift
│   │   ├── Services/                  # 核心服务层
│   │   │   ├── AppleSpeech/           # Apple 端侧语音服务
│   │   │   ├── OfficialCloudTranscriptionService.swift
│   │   │   ├── CloudTranscriptionService.swift
│   │   │   ├── DiarizationService.swift  # 声纹分离服务
│   │   │   ├── SpeakerMatcher.swift   # 声纹匹配
│   │   │   ├── SpeakerAlignmentService.swift  # 转写-声纹对齐
│   │   │   ├── IncrementalSpeakerClustering.swift
│   │   │   ├── AudioRecorder.swift    # 麦克风录音
│   │   │   ├── DatabaseManager.swift  # SQLite 数据库
│   │   │   └── SettingsManager.swift  # 用户设置
│   │   └── Resources/                 # 本地化资源
│   └── AuraNoteTests/                 # 单元测试
├── doc/                               # 产品文档
│   ├── functional_spec.md             # 完整功能规格说明
│   ├── feature.md                     # 功能需求说明
│   └── pipeline.md                    # 处理流水线详解
└── openspec/                          # 变更规格管理
```

### 核心数据模型

```
Meeting ──1:N── SpeechClip ──N:1── Contact
  │                                    │
  │  id, title, audioPath,             │  id, name, role, company
  │  duration, status,                 │  └── ContactEmbedding (512维向量)
  │  attendees, hotwordCategories      │
  └── 1:N ── AudioChunk (实时录音阶段)

Meeting.Status: recording → pendingDiarization → processingLlm → completed
```

---

## 🤖 AI 模型清单

| 模型 | 大小 | 用途 |
|------|------|------|
| Apple Speech | 随语言和系统而异 | 本机语音转写 |
| Community-1（Core ML） | 约 21 MB | 会后匿名发言人分组 |
| Pyannote 3.0 INT8 | 1.5MB | 帧级说话人切换检测 |
| eres2net | ~40MB | 512 维声纹向量提取 |

> 两套声纹分离引擎的模型都随 macOS 应用提供。Apple 语音资源由 macOS 管理，首次转写前可能需要下载。

---

## 🚀 构建与运行

### 环境要求

- 运行：Apple 芯片 Mac，macOS 15.5+
- 构建：Xcode 26 或更新版本，使用 macOS 26 或更新版本 SDK
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（用于从 `project.yml` 生成 `.xcodeproj`）

### 构建步骤

```bash
# 1. 克隆仓库
git clone https://github.com/EastlakeStudio/AuraNote.git
cd AuraNote/AuraNote

# 2. 生成 Xcode 项目
xcodegen generate

# 3. 用 Xcode 打开并构建
open AuraNote.xcodeproj
```

> **注意**：项目依赖 sherpa-onnx 动态库和 ONNX 模型文件（存放于 `Libraries/sherpa-onnx/`），这些文件因体积较大未纳入版本控制，请联系开发团队获取。

### 导出 Mac App Store 安装包

从工程根目录用 Release 归档导出。将 `AURANOTE_STORE_PROFILE` 指向本机的 Mac App Store 分发描述文件，另两个变量分别填写该描述文件允许的应用分发证书和同团队的 Mac 安装器分发证书。签名身份可使用钥匙串中的证书名称或 SHA-1 指纹。

```bash
python3 AuraNote/Tools/package_mac_app_store.py \
  build/releases/AuraNote-2.0.0-build11/AuraNote.xcarchive \
  --profile "$AURANOTE_STORE_PROFILE" \
  --app-identity "$AURANOTE_APP_IDENTITY" \
  --installer-identity "$AURANOTE_INSTALLER_IDENTITY" \
  --output build/releases/AuraNote-2.0.0-build11/AuraNote-2.0.0-build11.pkg
```

脚本从内向外签名动态库、Swift Package 资源包和主应用。写出提交文件前，会解开生成的 PKG，逐项核对签名证书与内嵌描述文件，并验证安装器签名。[Apple 的 macOS 分发签名说明](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac)

### 本机调试云端转写与内购

- **测真实云端识别**。打开「设置 → 语音转写 → 自带密钥 BYOK」，选择服务商并保存该服务商的 API Key。点「测试语音转写」检查连接，再新建录音、选择 BYOK，录一小段语音核对结果。用量计入该密钥所属的服务商账户。
- **测云端时长包购买界面**。用 Xcode 的 AuraNote scheme 运行 Debug，确认 Edit Scheme → Run → Options 下的 StoreKit Configuration 选中 `AuraNoteQuota.storekit`。首次进入会议列表会展示三个云端时长包。模拟购买仅用于验证收银台，官方转写余额不会增加。要再次查看启动提示，可临时在 Run → Arguments Passed On Launch 添加 `-showCloudTimeIntroduction`，测完移除。
- **测官方额度和实际扣时**。用开发签名运行，将 StoreKit Configuration 设为 None，在 Mac App Store 设置中登录 Sandbox Apple Account。正式网关接受 Apple 签发的沙盒凭证，沙盒和正式购买分别记账。沙盒购买不向测试者收费，调用真实云端转写会产生服务商费用。先刷新余额或模拟购买一个已配置的沙盒时长包，再选「官方云端」录一段短音频，核对转写和扣时。需要独立测试网关时，可在 Debug 的 Run 启动参数中指定 `-auranote_cloud_gateway_url https://你的测试网关`。

---

## 🔒 隐私承诺

- 本机离线转写将会议音频和文本留在 Mac。应用启动时仍会查询 StoreKit 商品和时长余额。
- 官方云端与 BYOK 的会上音频和识别提示会传给接收该请求的服务商。仅在你主动生成 AI 纪要时，才向所选纪要服务商发送所需的逐字稿。
- 原始录音、会议数据库和声纹保存在应用沙盒，麦克风按录音操作使用。 [隐私政策](./PRIVACY.md)

---

## 📊 处理流水线概述

```
实时录音
  麦克风 → 音频处理与分段 → 此次选定的转写引擎 → 实时文本
                       └─→ 本机声纹提取与匹配 → 说话人标签

整场处理
  录音或导入文件 → 解码
                 ├─→ 此次选定的转写引擎 → 逐字稿
                 └─→ 本机声纹分离与匹配 → 发言人
                                     ↓
                         转写与发言人对齐 → 本机持久化
```

---

## 📝 更新日志

### v2.0.0（当前工作版本）

- 接入 Apple 端侧语音、官方云端时长包与 BYOK 转写。
- 每次操作选择转写引擎，官方云端按服务商确认授权。
- 优化长会议的声纹聚类与联系人匹配。

### v1.1.4
- 声纹分离三级流水线优化（能量 VAD → Pyannote → eres2net）
- 增量聚类算法优化，提升多说话人区分准确率
- 实时录音与离线分析双模式并行架构
- 音频导入支持多种元数据格式提取录制时间
- 会议整理视图全面重构（UnifiedTranscriptEditor）
- 热词预设管理器上线

---

## 📄 文档

| 文档 | 描述 |
|------|------|
| [产品需求文档](./prd.md) | 听纪 2.0 的转写、发言人、纪要交付、云端时长与验收条件 |
| [2.0.0 开发记录](./doc/dev-process/walkthrough_20261210_cloud_iap.md) | Apple 语音、声纹与云端时长 |
| [功能规格说明](./doc/functional_spec.md) | 早期功能与处理流水线 |
| [功能需求](./doc/feature.md) | 早期产品功能需求 |
| [处理流水线](./doc/pipeline.md) | 早期声纹分离与转写处理管线 |
| [声纹分离逻辑](./doc/speaker_diarization_logic.md) | 声纹分离算法背景 |
| [隐私政策](./PRIVACY.md) | 数据隐私声明 |

---

<p align="center">
  <sub>Built with ❤️ by <a href="https://github.com/EastlakeStudio">EastlakeStudio</a> · 数据你做主，隐私不将就</sub>
</p>
