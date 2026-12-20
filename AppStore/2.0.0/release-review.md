# 听纪 2.0.0 · Mac App Store 发布走查

## 2026-12-20 · 构建 19

[Apple 3.1.1 反馈](https://appstoreconnect.apple.com/apps/6790763833/distribution/reviewsubmissions/details/fa7235d4-c2b3-45d3-9ca4-03cede70658e) 要求支持可选注册和跨设备恢复。听纪 2.0.0 现在提供以下操作。

- 「设置 → 默认转写引擎」和时长包窗口均可注册恢复账户、恢复购买。可在购买前或购买后注册，离线使用、购买和找回既有余额均可跳过注册。
- 恢复时由用户触发 AppStore.sync()，核实 Apple 签名的下载账户，重试未完成交易，核对历史订单并从服务端读取可用时长。已使用的时长不会再次入账。
- 「管理 → 删除账户」须单独确认。删除恢复编号、注册和上次恢复时间，保留已购时长及必要的结算记录。

### 验证范围

- 214 项 macOS 测试和 8 项网站测试通过。另用本机 StoreKit 测试商品及模拟账户核查中英文窗口。5、20 和 60 小时包位于同一购买窗口，见[内购审核图](review-notes.md)。
- 线上网关已更新。使用本地签名测试凭证和 SQLite 账本模拟第二台 Mac。5 小时包用掉 2 秒后，多次恢复仍为 04:59:58。验证了账户切换、重复注册、跨账户隔离和删除后余额保留。生产接口已验证拒绝无凭证访问。
- [听纪中英文隐私说明](https://padap.cn/auranote/PRIVACY.html) 已更新，包含可选登记信息、删除入口和当前云端处理路径。未变更官网首页或其他应用页面。
- 2.0.0 的中英文描述、更新说明、版本及三项内购审核备注已回读，公开截图保持原样。5、20、60 小时包的内购审核图均已替换为构建 19 的英文购买窗口。三张图片在 Apple 端均为 COMPLETE，文件校验值与本地一致。
- 签名包已通过 Apple 验证并上传。2.0.0 草稿已选中有效构建 19，状态为 PREPARE_FOR_SUBMISSION，保留手动发布。没有进行中的审核，1.2.1 继续在售。
- 安装包 SHA-256 为 `807f450f4c2804e0c42cf7afaf0eeccf54ddbd865bd9e6790ec918f2b3c1b0fc`。
- 尚未用两台真实 Mac 和同一 Apple 沙盒账户完成购买、扣时、恢复及删除。提交前应验证这一流程，并检查三档内购的审核资料及关联情况。本次未重新提交审核。

## 2026-12-20 · 构建 18 的历史记录

已在 [App Store Connect](https://appstoreconnect.apple.com/apps/6790763833/distribution/reviewsubmissions) 撤回构建 17 的整次提交。审核记录显示 Removed，版本页仍保留上次的 Rejected 结果。5、20 和 60 小时三个内购均已回到 Ready to Submit。1.2.1 仍在售。

**构建 18 当时尚未处理 3.1.1。** [Apple 在 12 月 18 日的反馈](https://appstoreconnect.apple.com/apps/6790763833/distribution/reviewsubmissions/details/fa7235d4-c2b3-45d3-9ca4-03cede70658e) 要求提供可选注册机制，方便用户跨设备恢复已购权益。构建 18 仍通过原 App Store 账户和「刷新余额」核对余量，未新增独立注册或「恢复购买」按钮。应先解决该问题，并用同一账户在两台 Mac 上验证购买、扣时和剩余时长恢复。

- 已保存并回读简体中文和美国英语的[商店文案](listing.md)与英文[审核备注](review-notes.md)，共 13 个字段。文案说明了默认离线转写、无摘要导出及余额查询步骤。
- 已核对商店中英文各 5 张截图的顺序与校验值。三个内购审核图与本地美国英语图一致，六张中英文图的价格均与对应地区当前定价一致。没有替换图片。购买界面调整后再同步更新内购审核图。
- 归档、应用和安装包均为 2.0.0（18），支持 Apple 芯片及 macOS 15.5 或更高版本。使用项目导出脚本签名，解包后已核验主应用、两个资源包和四个动态库。此次未重新送审。

---

## 2026-12-12 · 构建 9 至 11 的历史记录

2026-12-12，在 Apple 芯片 Mac 上用构建 9 走查了从启动、选择引擎到回顾和导出的流程。用于提交的安装包已更新为 2.0.0（构建 11）。商店素材采用简体中文和美国英语，使用虚构的「冬日书展筹备会」及其本机合成配音。

### 当时的发布前待办

| 优先级 | 走查发现 | 完成条件 |
| --- | --- | --- |
| 高 | 线上官网已经介绍 2.0 云端功能，首页需同步为 macOS 15.5、按需购买时长包（已取消首装赠送）以及官方内置 AI 纪要。 | 同步仓库首页，确认线上中英文首屏及 FAQ 均写明 15.5、Apple 芯片和按需时长包说明。 |
| 高 | 线上隐私页把本机模式描述为零网络传输，缺少启动时查询余额和验证 Apple 下载凭证的说明。选择本机转写时，语音处理在 Mac 上执行，应用启动仍会查询 StoreKit 并联系时长网关。 | 同步仓库中英文隐私页，再从 ASC 的隐私链接打开检查。同时核对 ASC 的 App 隐私问卷与正式服务的实际处理方式。 |
| 发布验证 | ASC 以 90284 拒绝了构建 10 的两个 Swift Package 资源包。构建 11 已修复分发签名并通过本机解包核验。三个时长包的购买页面和中美定价已核对，实拍使用本机 StoreKit 测试商品。 | 上传构建 11 并确认 Apple 处理完成，再用 TestFlight 完成一笔沙盒购买和一次短云端转写，分别核对充值和扣时。 |

公开首页和隐私页均按实际 HTTP 响应核对。仓库已有相应的更新版本。 [线上首页](https://padap.cn/auranote/) · [待发布首页](../../index.html) · [线上隐私页](https://padap.cn/auranote/PRIVACY.html) · [待发布隐私页](../../PRIVACY.html)

## 流程与证据

| 流程 | 已核对的行为 | 验证方式 |
| --- | --- | --- |
| 首次启动 | 先展示云端时长包介绍（不含首装赠送），再进入功能向导。向导最后指向底部开始转写入口。 | 启动顺序、时长包展示、Apple 下载凭证和账户隔离测试。 [启动页面](../../AuraNote/AuraNote/Views/MeetingListView.swift) · [额度测试](../../AuraNote/AuraNoteTests/CloudQuotaAndRouterTests.swift) |
| 录音与导入 | 从同一弹窗开始录音或导入音频。沿用上次成功启动的引擎，可在开始前更换。官方云端、自带密钥与本机转写的使用条件不同。 | 中英文原生窗口实拍。引擎不可用、缺少云端同意或切换账户时的行为由测试验证。 [录音弹窗](../../AuraNote/AuraNote/Views/NewMeetingSheet.swift) · [启动与重新转写测试](../../AuraNote/AuraNoteTests/DatabaseManagerTests.swift) |
| 发言人与通讯录 | 回顾页逐句回听、手工指定发言人，通讯录按会议展开个人发言。会后分析默认 Community-1，经典引擎仍可选。 | 从隔离数据库打开示例会议与人物档案。另有引擎选择、静音、身份绑定、声纹持久化测试。本次商店样例不用于衡量识别准确率。 [会后分析测试](../../AuraNote/AuraNoteTests/OfflineDiarizationEngineTests.swift) · [会议人员测试](../../AuraNote/AuraNoteTests/MeetingPeopleTests.swift) |
| 词库和语言 | 预设词库、词数、已选组数、确认按钮和拾音灵敏度都有英文。内置分类按界面语言显示，用户输入的名称和词条保留原文。 | 真实英文窗口和旧版词库数据回归。一个预设组在侧栏显示 “1 group · 22 terms”，选择器显示 “General Business” 和 “Use 1 group”。 [词库模型](../../AuraNote/AuraNote/Models/HotwordPresets.swift) · [词库测试](../../AuraNote/AuraNoteTests/HotwordPresetsTests.swift) |
| 纪要与导出 | 摘要按会议保存，读者可在摘要、整理记录和逐句原文间跳转。导出菜单支持 Word、Markdown、会议文本及原音频。生成摘要需要配置文本模型并主动发起。 | 中英文原生导出菜单各写出 DOCX、Markdown 和 TXT。DOCX 已重新打开、渲染检查，覆盖表格、段落标题、中英文及末句时间戳。 [报告模型](../../AuraNote/AuraNote/Models/MeetingMinutesReport.swift) · [文档测试](../../AuraNote/AuraNoteTests/MeetingMinutesTests.swift) |

## 此次修正

- 统一英文系统的语言判定。购买页、重新转写、云端同意、通讯录及语音引擎名称可跟随英文系统。系统级麦克风及语音识别说明也有中英文资源。 [系统权限英文资源](../../AuraNote/AuraNote/en.lproj/InfoPlist.strings) · [本地化文案](../../AuraNote/AuraNote/Views/SettingsView.swift)
- 词库摘要分别显示组数和词数，会议回顾补上英文发言人数单位，通讯录按数量显示 “1 meeting” 或 “5 meetings”、“1 clip” 或 “4 clips”。补齐了音频重采样失败和发言人分析完成的提示。 [会议侧栏](../../AuraNote/AuraNote/Views/MeetingInfoSidebar.swift) · [会议回顾](../../AuraNote/AuraNote/Views/ReviewingView.swift)
- 修正两个原音频导出入口。确认替换已有文件后会原子写入，失败时给出错误，目标文件保留已有内容。覆盖新内容、同文件保存和源文件缺失均有测试。 [原音频导出](../../AuraNote/AuraNote/Services/RecordingAudioReader.swift) · [回归测试](../../AuraNote/AuraNoteTests/VoiceprintPersistenceAndAudioTests.swift)

## 构建与素材验收

- 本机全量 204 项测试通过，其中 202 项为项目测试，另两项从隔离的原生窗口操作中英文导出菜单和商店展示流程。截图使用同一份产品视图，联系人、发言和配音均为示例。购买、余额与服务商请求的自动用例使用模拟响应。
- Debug 和 Release 均编译成功。Release 应用内的版本是 2.0.0（9），最低系统 15.5，可执行文件为 arm64。已验证开发签名及嵌入运行库，并检查两种语言的权限文案和四份 Community-1 Core ML 模型资源。
- 构建 10 的安装器签名有效，但 `swift-transformers_Hub.bundle` 和 `swift-crypto_Crypto.bundle` 使用了开发证书。新的导出工具在原成品上准确报出这两项。构建 11 从内向外重新签名，解开最终 PKG 后逐一核验了主应用、两个资源包和四个动态库。七项使用同一张内嵌描述文件认可的分发证书。 [导出工具](../../AuraNote/Tools/package_mac_app_store.py)
- 已再次通过中英文原生菜单导出并重新打开 Word 文件。文档包含摘要、按发言人整理的记录和带时间戳的原文。没有保存摘要的会议仍可导出 TXT 会议记录。
- 三档内购各备美国英语、简体中文审核图一张，共六张 1440 × 900 的不透明 sRGB PNG。每张都可读出商品名、价格和购买按钮。应用版本与三个内购项目的英文审核备注已分别备好。 [审核备注与对应截图](review-notes.md)
- 每种语言五张 2880 × 1800、16∶10、不透明 sRGB PNG。图片按文件名 01 到 05 排列，展示原生应用正在使用的界面。 [Apple 的 Mac 截图规格](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) · [审核指南 2.3.3](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata)
- 已校验名称、副标题、宣传文本、描述、新增内容和关键词长度。美式英语关键词共 91 个字符。两个名称均沿用公开的 1.2.1 产品页。 [应用名称与副标题](https://developer.apple.com/help/app-store-connect/reference/app-information/app-and-compliance-information/) · [产品页文案](listing.md)

### 简体中文关键词

产品页文案使用 22 个词，含英文逗号共 100 个字符，按 UTF-8 编码为 254 字节。Apple 产品页指南写明上限为 100 个字符，ASC 字段参考写的是 100 字节。AppDrift 核对的 130 条已发布简中记录中，有 76 条超过 100 字节。这组新词已本地校验，尚未在听纪的 ASC 版本页保存。 [Apple 产品页指南](https://developer.apple.com/cn/app-store/product-page/) · [ASC 字段参考](https://developer.apple.com/cn/help/app-store-connect/reference/app-information/platform-version-information) · [已发布记录的统计](https://appdrift.co/blog/aso-localization)

如果保存时提示超出字节限制，可使用以下 12 个词，含逗号共 100 个 UTF-8 字节。

```text
录音转文字,多人,转写,逐字稿,AI总结,离线,说话人,访谈,速记,例会,复盘,笔记
```
