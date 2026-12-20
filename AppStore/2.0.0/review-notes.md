# 听纪 2.0.0 · App Review Notes

## App 版本审核备注

下方构建 19 的审核备注已保存至 App Store Connect 的 2.0.0 草稿，包含 3.1.1 的验证路径。提交状态和验证范围见[发布走查](release-review.md)。

```text
AuraNote records and transcribes meetings on Apple silicon Macs running macOS 15.5 or later. No separate AuraNote account is required.

On first launch, click Start Transcription. Apple Native Speech (Offline) is selected by default. Record or import a short spoken clip. From the review window, choose Export > Export Word or Markdown > Word Document (.docx) or Markdown (.md). Both files include notes grouped by speaker and the timestamped transcript. Offline transcription and export require no cloud time, API key or AI summary. The Mac may need to download language resources first.

Testing optional cloud purchases
1. Return to the meeting list, click Start Transcription and select High-Accuracy Cloud. Click the available-time balance directly below the engine selector.
2. Note the current Remaining Transcription Time. Click Top Up beside the 5-, 20-, or 60-hour pack and confirm the purchase in Apple's sandbox. After verification, the balance increases by 5, 20, or 60 hours respectively. Click Refresh to read the updated balance. These are repeatable consumable purchases. Unused time does not expire.
3. To use the credit, click Done, keep High-Accuracy Cloud selected, and record or import a short spoken clip. On first use, the app asks for permission to send speech clips to the named provider. Only successfully transcribed speech clips count toward usage, measured in whole seconds.

Guideline 3.1.1 — Optional registration and Restore Purchases
1. In Settings under Default Transcription Engine, click Register Recovery Account, then Register. This is also available in the time packs window. Users can register before or after purchase, or choose Not Now. No email, password or separate sign-in is required. The server links the recovery ID to the verified App Store download account.
2. Install AuraNote on another Mac with the same App Store account. In Settings, click Restore Purchases. Confirm any Apple prompt. The app calls AppStore.sync(), verifies the signed AppTransaction and purchase history, retries unfinished purchases and retrieves the unused balance from our server. The recovery ID matches on both Macs. Used time is not reissued. Existing buyers can restore even without prior registration.
3. Choose Manage > Delete Account to remove the recovery ID and registration and restore dates. Deletion preserves purchase records and unused time.

Each pack is a quantity of usage credit with no expiration date. Cloud transcription and built-in AI summaries draw from the same balance. Each successful built-in summary uses one minute per 2,000 non-whitespace characters, rounded up to the next whole minute. Failed summaries do not consume time.

To review speaker identification, select Apple Native Speech (Offline) and record or import a conversation with two speakers. Speaker matching runs on the Mac. In the meeting transcript, play a line or click its speaker label to correct the assignment. A speaker can be named and saved to Contacts from the speaker statistics in the sidebar. Both this workflow and Official Cloud transcription work without a provider API key.

AI summaries are optional. Use the built-in service with cloud time or configure a text provider with your own API key. Generating a summary sends transcript text and speaker names to the selected text provider. After saving a summary, choose Export > Export AI Summary > Word Document (.docx) or Markdown (.md). The saved summary precedes the notes and transcript.
```

### 中文对照

听纪适用于运行 macOS 15.5 或更高版本的 Apple 芯片 Mac，无需单独注册听纪账户。

首次打开后点「开始语音转写」，默认选中「Apple 原生语音（离线）」。录制或导入一小段语音，在回顾页选择「导出 → 导出 Word 或 Markdown → Word 文档（.docx）」或「Markdown（.md）」。两种文件均包含按发言人整理的记录和带时间戳的发言原文。本机转写和导出无需云端时长、密钥或 AI 摘要。初次使用可能需要先下载系统语言资源。

如需测试云端时长购买，请按以下步骤操作。

1. 回到会议列表点「开始语音转写」，选择「云端高精服务」，再点引擎下方的可用时长即可打开购买页。
2. 记下「当前可用云端转写时长」。在 5、20 或 60 小时包旁点「购买充值」，在 Apple 沙盒中确认。交易验证后，余额应在原有基础上分别增加 5、20 或 60 小时，可点「刷新余额」复核。三个商品都可重复购买，剩余时长长期有效。
3. 点「完成」，继续使用云端引擎，录制或导入一小段有人声的音频。首次使用时会询问是否允许向指定服务商发送语音片段。只有成功转写的语音片段按整秒计费。

3.1.1 可选注册与恢复购买

1. 在「设置」的「默认转写引擎」下点「注册恢复账户」，再点「注册」。时长包窗口也有同一入口。购买前后都能注册，也可选「以后再说」。无需邮箱、密码或另行登录，服务器将恢复编号与经过验证的 App Store 下载账户关联。
2. 在另一台 Mac 上用同一 App Store 账户下载听纪，在「设置」点「恢复购买」，按需完成 Apple 验证。应用通过 AppStore.sync() 同步，再核验下载凭证和购买历史、处理未完成交易，并从服务器取回剩余时长。两台 Mac 的恢复编号应一致。已使用的时长不会重复发放，之前未注册的用户也可恢复。
3. 通过「管理 → 删除账户」删除恢复编号、注册时间和上次恢复时间。购买记录和未用时长继续保留。

时长包按实际用量扣减，未用时长不随时间流逝而失效。官方云端转写和内置 AI 纪要共用余额。内置纪要成功生成后，每 2,000 个非空白字符折算 1 分钟，不足 1 分钟按 1 分钟计算，失败不扣时长。

要体验发言人识别，可选择「Apple 原生语音（离线）」录制或导入一段双人对话。声纹匹配在 Mac 本机完成。在会议回顾中可以逐句回听、纠正发言人，也可以在侧栏的发言统计中命名并保存联系人。本机流程与官方云端转写均免填服务商密钥。

AI 摘要可按需生成，使用官方云端时长或自带密钥。生成时会将转写文字和发言人名称发送给所选文本服务商。保存摘要后，在回顾页选择「导出 → 导出 AI 纪要 → Word 文档（.docx）」或「Markdown（.md）」。文档先显示已保存的摘要，随后是记录和发言原文。

## 三个内购项目的审核备注

三个商品的英文审核备注均已保存并回读。每个商品只能保留一张审核截图。[Apple 内购审核资料说明](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-information/)

### AuraNote.5H

```text
This consumable adds 5 hours of cloud time with no expiration. Choose Start Transcription > High-Accuracy Cloud and click the time balance. Click Top Up next to “5-Hour Cloud Transcription” and confirm in the sandbox. The balance should increase by 5 hours. In Settings or the same window, choose Register Recovery Account (optional) or Restore Purchases to retrieve unused time on another Mac with the same App Store account.
```

### AuraNote.20H

```text
This consumable adds 20 hours of cloud time with no expiration. Choose Start Transcription > High-Accuracy Cloud and click the time balance. Click Top Up next to “20-Hour Cloud Transcription” and confirm in the sandbox. The balance should increase by 20 hours. In Settings or the same window, choose Register Recovery Account (optional) or Restore Purchases to retrieve unused time on another Mac with the same App Store account.
```

### AuraNote.60H

```text
This consumable adds 60 hours of cloud time with no expiration. Choose Start Transcription > High-Accuracy Cloud and click the time balance. Click Top Up next to “60-Hour Cloud Transcription” and confirm in the sandbox. The balance should increase by 60 hours. In Settings or the same window, choose Register Recovery Account (optional) or Restore Purchases to retrieve unused time on another Mac with the same App Store account.
```

### 内购审核截图

| 商品 ID | 美国英语 | 简体中文 |
| --- | --- | --- |
| AuraNote.5H | [5 小时 · $3.99](IAP-Review/en-US/AuraNote.5H.png) | [5 小时 · ¥8.00](IAP-Review/zh-Hans/AuraNote.5H.png) |
| AuraNote.20H | [20 小时 · $12.99](IAP-Review/en-US/AuraNote.20H.png) | [20 小时 · ¥28.00](IAP-Review/zh-Hans/AuraNote.20H.png) |
| AuraNote.60H | [60 小时 · $34.99](IAP-Review/en-US/AuraNote.60H.png) | [60 小时 · ¥68.00](IAP-Review/zh-Hans/AuraNote.60H.png) |

三个商品共用同一个购买窗口，App Store Connect 已为三档商品分别保存同一张美国英语审核图。简体中文图保留在本地。图片来自构建 19 对应的 SwiftUI 窗口，使用本机 StoreKit 测试商品和模拟余额。5 小时包使用 2 秒后显示 04:59:58，拍摄过程未产生交易。三档价格和「恢复购买」「注册恢复账户」入口均在同一张图中。图片仅供内购审核，商店公开截图沿用原图。
