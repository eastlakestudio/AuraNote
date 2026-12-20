# AuraNote 听纪隐私政策 / AuraNote Privacy Policy

最后更新 / Last updated 2026-12-20

## 语音转写模式

- **本机离线。** 录音、语音识别和 512 维声纹匹配均在 Mac 上处理。首次使用某种识别语言时，macOS 可能需要联网下载 Apple 语音语言资源。下载完成后，可离线识别，会议音频不随资源下载发送。
- **官方云端高精。** 选择官方云端并同意当前服务商的处理说明后，Mac 会通过加密连接发送需要识别的语音片段和已启用的自定义热词。中国大陆 App Store 区域使用阿里云百炼。其他区域（包括港澳台）使用 OpenRouter 接入 Microsoft MAI-Transcribe-2.5。听纪 2.0.0 的构建 19 通过听纪网关取得短期凭证，由 Mac 直接向相应服务商发送上述内容。采用旧版海外转发方式的客户端通过听纪网关向 OpenRouter 发送语音片段和热词。转发时，网关不保存音频，仅为断线重试缓存转写结果，最长 10 分钟。官方转写不会自动发送联系人库姓名或声纹向量。上游服务商按其条款和所用服务的配置处理数据。有关处理和留存，请参阅 [阿里云百炼模型日志说明](https://help.aliyun.com/zh/model-studio/model-log)、[OpenRouter 隐私政策](https://openrouter.ai/privacy) 和 [Microsoft 隐私声明](https://privacy.microsoft.com/zh-cn/privacystatement)。
- **自带密钥（BYOK）。** 选择此模式进行转写时，所选服务商会收到识别所需的音频和可用识别提示，例如热词或候选说话人姓名。

您可以为录音、导入和重新转写操作选择引擎，也可以在系统配置中撤回官方云端授权。撤回后，新的官方云端转写请求需要重新授权。

## 可选 AI 纪要

使用任何转写方式都可以选择生成 AI 纪要。您主动生成纪要时，Mac 会向所选文本服务商发送转写文字、其中的发言人姓名、您提供的会议标题和生成指令。听纪 2.0.0 构建 19 的内置纪要使用官方云端时长。听纪网关核对余额并签发短期凭证，Mac 直接将上述内容发往阿里云百炼或经 OpenRouter 接入的模型。使用自带密钥时，转写和纪要的 API 密钥保存在 macOS 钥匙串中，费用由对应服务商收取。请求可经您配置的代理发送。

## 账户、余额和内购

启动听纪时，应用会向 Apple StoreKit 查询商品与下载凭证，并联系听纪的 `padap.cn` 网关查询余额、核对未完成的购买和时长结算。这些查询也会在尚未选择云端转写时进行。查询或使用云端时长（包括官方云端转写与官方内置 AI 纪要）时，应用会向网关提交 Apple 签名的听纪下载凭证（AppTransaction）。网关核验凭证中的下载交易标识，以便用同一 App Store 账户下载听纪的多台 Mac 共用余额，并签发短期直连访问令牌。充值时，应用还会提交 Apple 签名的内购交易凭证。首次查询该账户或手动刷新余额时，应用也会提交可验证的历史时长包交易，以核对旧版余额的归属。结算旧版已开始的转写时，应用会向网关提交该笔用量对应的旧匿名账户标识。网关处理应用版本和商店区域，并保存余额、用量和必要的交易核验记录，用于结算和防止重复入账。

您可在购买前后自愿注册恢复账户。网关将随机生成的恢复编号、注册时间和最近一次恢复时间与已验证的 App Store 下载账户关联，供您在不同 Mac 上核对。无需向听纪提供邮箱或密码。选择「恢复购买」时，应用会与 App Store 同步，核对购买记录并取回未用时长。未注册也能恢复。在「设置 → 默认转写引擎 → 管理 → 删除账户」确认后，网关会删除恢复编号和上述时间记录。用于保留未用时长、结算和防止重复入账的购买及用量记录会继续保留。

## 本机数据与权限

原始录音、SQLite 会议数据库及联系人声纹保存在 Mac 的应用沙盒中。麦克风和本机语音识别权限用于录音和识别。文件访问用于您选择的导入和导出。您可通过 macOS 系统设置管理应用权限。

听纪不面向 13 岁以下儿童。如有隐私相关问题，请联系 [mingh.liu@gmail.com](mailto:mingh.liu@gmail.com)。

---

## Transcription modes

- **On-Device Offline.** Recording, speech recognition, and 512-dimensional voiceprint matching run on your Mac. macOS may need an internet connection to download Apple speech assets for a language on first use. Recognition can run offline once the assets are available, and the asset download does not send your meeting audio.
- **Official Cloud.** When you select Official Cloud and consent to the current provider, your Mac sends the speech clips needed for transcription and any enabled custom hotwords over an encrypted connection. On the mainland China App Store storefront, the provider is Alibaba Cloud Bailian. On other storefronts, including Hong Kong, Macao and Taiwan, the app uses OpenRouter to access Microsoft MAI-Transcribe-2.5. In AuraNote 2.0.0 build 19, the Mac obtains a short-lived credential from the AuraNote gateway and sends clips and hotwords directly to the provider. Older clients that use the overseas relay send clips and hotwords via the gateway to OpenRouter. For those requests, the gateway does not store audio and caches transcription results for up to 10 minutes to support retries. Official transcription does not automatically send contact directory names or voiceprint vectors. Each upstream provider processes data under its own terms and configuration. See the [Alibaba Cloud Model Studio logging documentation](https://help.aliyun.com/zh/model-studio/model-log), [OpenRouter Privacy Policy](https://openrouter.ai/privacy), and [Microsoft Privacy Statement](https://privacy.microsoft.com/en-us/privacystatement) for processing and retention details.
- **Bring Your Own Key (BYOK).** BYOK transcription sends audio and available recognition hints, such as hotwords or candidate speaker names, to your selected provider.

Choose an engine for recording, import, or retranscription. You can revoke Official Cloud permission in Settings. New Official Cloud transcription requests require permission again after revocation.

## Optional AI meeting minutes

AI meeting minutes are optional with every transcription mode. When you request a summary, your Mac sends transcript text, speaker names included in the text, any meeting title you provide and the summary instructions to the selected text provider. In AuraNote 2.0.0 build 19, built-in summaries use cloud time. The AuraNote gateway checks the balance and issues short-lived credentials. Your Mac sends the content directly to Alibaba Cloud Bailian or to a model via OpenRouter. If you use your own API keys, AuraNote stores them in macOS Keychain and the selected provider bills you directly. Requests can pass through a proxy you configure.

## Account, balance, and purchases

At launch, AuraNote contacts Apple StoreKit for products and the app download transaction. It also contacts its `padap.cn` gateway to check your balance and reconcile unfinished purchases and usage, even if you have not selected cloud transcription. When checking or using cloud time (for Official Cloud transcription or built-in AI minutes), the app sends its Apple-signed download transaction (AppTransaction) to the gateway. The gateway verifies the download transaction identifier so Macs that downloaded AuraNote with the same App Store account can share a balance and receive short-lived direct provider tokens. When you buy time, the app sends the Apple-signed in-app purchase transaction. On the first balance check for an account or when you manually refresh, the app also sends available verified transactions for previous time packs to match any balance from an earlier version. To settle outstanding usage from an earlier version, the app sends the associated legacy account identifier. The gateway processes the app version and storefront region and keeps balance, usage and transaction verification records to settle usage and prevent duplicate credits.

You can register a recovery account before or after purchase. The gateway links a random recovery ID, registration date and most recent restore date to your verified App Store download account so you can recognize it on your other Macs. AuraNote does not ask for your email address or password. Restore Purchases syncs with the App Store, checks purchase records and retrieves unused time, even without prior registration. In Settings under Default Transcription Engine, choose Manage > Delete Account and confirm to delete the recovery ID and these dates. Purchase and usage records are retained to preserve unused time, settle usage and prevent duplicate credits.

## Local data and permissions

Original recordings, the SQLite meeting database, and contact voiceprints are saved in the app sandbox on your Mac. Microphone and on-device speech permissions support recording and recognition. File access supports imports and exports you select. You can manage app permissions in macOS System Settings.

AuraNote is intended for users aged 13 and older. For privacy inquiries, contact [mingh.liu@gmail.com](mailto:mingh.liu@gmail.com).
