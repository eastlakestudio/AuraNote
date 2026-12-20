import SwiftUI

// MARK: - 国际化
func usesEnglishInterface(_ preference: String) -> Bool {
    let language = preference.isEmpty ? Locale.preferredLanguages.first ?? "zh" : preference
    return language.lowercased().hasPrefix("en")
}

func loc(_ key: String) -> String {
    let lang = UserDefaults.standard.string(forKey: "ui_language") ?? ""
    return (usesEnglishInterface(lang) ? enLocale : zhLocale)[key] ?? key
}

let zhLocale: [String: String] = [
    "contact_directory": "通讯录",
    "speaker_segment_unavailable": "发言已更新，请重新选择。",
    "speaker_contact_unavailable": "联系人已不存在，请重新选择。",
    "speaker_name_required": "请输入姓名。",
    "assign_speaker_action": "指定发言人",
    "filter_speaker_action": "筛选这位发言人的发言",
    "unassigned_speaker": "未指定",
    "cloud_apple_account_unavailable": "无法验证获取听纪时使用的 App Store 账户。请登录该账户，再点击「刷新余额」。",
    "settings": "系统配置", "save": "保存",
    "speech_model": "语音转写", "downloaded": "已下载", "model_label": "模型", "redownload_hint": "点击重新下载模型", "redownload_confirm_title": "重新下载模型", "redownload_confirm_msg": "重新下载将覆盖现有模型文件，需重新从网络下载约 1.6 GB 数据。确定要继续吗？", "redownload_confirm_ok": "重新下载",
    "china_mirror": "HF-Mirror", "huggingface": "HuggingFace",
    "about_desc": "端云双栖智能会议纪要系统  |  Apple Speech + 512 维声纹",
    "about_copyright": "© 2026 Eastlake Studio. 保留所有权利。",
    "about_feature_desc": "听纪是一款端云双栖智能会议纪要系统。\n本地模式基于 Apple 原生端侧语音引擎与 512 维声纹分离技术，\n支持实时录音转写、多语种混合识别、多说话人声纹分离与熟人声纹匹配，并可选官方云端高精转写与 BYOK 自带密钥直连。",
    "about_feature_desc_en": "AuraNote is an intelligent meeting minutes system for macOS.\nPowered by Apple Native On-Device Speech and 512-dim speaker voiceprint diarization,\nit supports live transcription, multi-speaker separation & contact matching, plus optional Official Cloud AI and BYOK direct API key mode.",
    "about_menu": "关于听纪",
    "about_window_title": "关于听纪",
    "copyright": "© 2026 Eastlake Studio",
    "model_name": "模型名称",
    "zhipu": "智谱AI",
    "err_model_not_downloaded": "语音模型未下载\n请前往「系统配置」选择存储路径并下载模型",
    "err_model_load_failed": "语音模型加载失败\n请前往「系统配置」重新下载模型",
    "err_start_record_failed": "启动录音失败",
    "err_offline_transcribe_failed": "离线转写失败\n可尝试在「系统配置」中重新下载模型",
    "err_download_failed": "模型下载失败",
    "err_retry_hint": "可尝试在「系统配置」中重新下载模型",
    "err_permission_denied": "权限被拒绝",
    "err_create_meeting_failed": "创建会议失败",
    "err_unsupported_audio_format": "不支持的音频格式",
    "err_file_copy_failed": "文件复制失败",
    "click_to_download": "点击下载",
    "voice_model_not_ready": "语音模型未下载",
    "model_not_downloaded_banner_title": "语音模型尚未下载",
    "model_not_downloaded_banner_desc": "点击此处前往系统配置下载模型，完成后即可使用全部功能",
    "cloud_model_not_ready": "云端模型未配置 Key",
    "cloud_model_ready_prefix": "云端大模型",
    "cloud_key_missing_banner_title": "云端大模型尚未配置 API Key",
    "cloud_key_missing_banner_desc": "点击此处前往系统配置填入 API Key，开启高精识别与抢话分离",
    "switch_to_cloud_engine": "切换为云端大模型",
    "voice_model_ready": "已就绪",
    "model_downloading": "正在下载语音模型...",
    "settings_saved": "配置已保存",
    "download_error_label": "下载失败",
    "status_ready": "准备就绪",
    "permission_hint": "请前往「系统设置 - 隐私与安全性 - 麦克风/语音识别」中开启权限。",
    "model_ready_suffix": "已就绪",
    "app_title": "听纪",
    "personnel_voiceprint": "人员与声纹",
    "personnel_voiceprint_help": "全局人员与声纹管理",
    "personnel_management": "参会人管理",
    "start_meeting": "创建会议",
    "permission_insufficient": "权限不足",
    "confirm": "确定",
    "no_meetings": "暂无会议记录",
    "start_transcription": "开始语音转写",
    "start_recording_action": "开始录音",
    "recording_starting": "正在启动…",
    "recording_session_engine": "本次转写引擎",
    "import_and_transcribe": "导入并转写",
    "delete_meeting": "删除会议",
    "save_recording": "另存录音文件",
    "status_recording": "录音中",
    "status_pending_diarization": "未分离",
    "status_processing_llm": "分离未完成",
    "status_completed": "完成分离",
    "delete_confirm_detail": "以下关联会议将被删除（含录音文件、转写文本和说话人分离数据），此操作不可撤销。在删除前，您可以点击录音文件右侧的导出按钮手动导出所需文件。",
    "audio_file_label": "录音文件",
    "voice_clips_label": "语音剪辑",
    "created_label": "创建",
    "extend_label": "延续",
    "cancel": "取消",
    "confirm_delete": "确认删除",
    "switching_model_hint": "正在下载其他模型",
    "review_title": "会议回顾",
    "transcribing_progress": "转写中...",
    "transcribing_segments": "已完成 %d 段 · %d%%",
    "transcribing_segments_done": "已完成 %d / %d 段 (%d%%)",
    "transcribing_segments_with_time": "已完成 %d 段 · %@ / %@ (%d%%)",
    "transcribing_placeholder": "等待转写中...",
    "debug_log": "调试日志",
    "analyzing": "分析中...",
    "continue_analysis": "继续分离发言人",
    "copy": "拷贝",
    "copy_meeting_record": "拷贝会议记录",
    "export": "导出",
    "export_audio": "导出音频",
    "done": "完成",
    "back": "返回",
    "meeting_inspector": "会议属性检查器",
    "confirm_retranscribe": "重新转写",
    "choose_retranscription_engine": "选择本次转写使用的引擎。",
    "confirm_retranscribe_msg": "请选择本次使用的引擎。重新转写会替换现有的 %d 段文字，并重新识别发言人。",
    "transcribing_hint": "正在使用本地大模型高精度转写...",
    "transcript_missing_hint": "点击上方「重新转写」，选择引擎生成文字。",
    "rerun_transcription": "重新转写",
    "review_audio_missing": "未找到原录音，无法播放或重新转写。",
    "no_transcript": "暂无转写内容",
    "load_from_db": "从数据库加载",
    "segments_count": "%d 段",
    "export_meeting_record": "导出会议记录",
    "record_file_label": "会议记录",
    "export_document": "导出 Word 或 Markdown",
    "record_minutes_heading": "一、记录",
    "record_transcript_heading": "二、发言原文",
    "status_pending": "待分离",
    "status_ai_processing": "AI 处理中",
    "status_done": "已完成",
    "debug_log_empty": "暂无日志",
    "refresh": "刷新",
    "external_import": "外部导入",
    "meeting_info": "会议信息",
    "recording": "录音中",
    "listening": "正在聆听...",
    "stop_recording": "停止录音",
    "merge_prev": "合并到上一段",
    "attendees_section": "参会人",
    "global_staff": "全局人员",
    "new_speaker_ellipsis": "新建说话人...",
    "new_voiceprint": "新建声纹人",
    "name": "姓名",
    "confirm_delete_person": "确认删除",
    "confirm_delete_person_msg": "确定删除「%@」吗？此操作不可撤销。\n该人员的声纹向量和发言记录关联将被清除。",
    "delete_speech_clip": "删除发言",
    "delete_speech_clip_msg": "确定删除这条发言记录吗？此操作不可撤销。",
    "delete_meeting_clips": "删除该会议发言",
    "delete_meeting_clips_msg": "确定删除「%@」的全部 %d 条发言记录吗？此操作不可撤销。",
    "clear_all_clips": "全部清空",
    "clear_all_clips_msg": "确定清空所有人员的全部发言记录吗？此操作不可撤销。",
    "clear_voiceprint": "清除声纹",
    "clear_voiceprint_msg": "确定清除「%@」的声纹特征吗？清除后需重新录制/分析才能再次匹配。",
    "voiceprint_registered": "已注册声纹",
    "voiceprint_not_registered": "未注册声纹",
    "clear_all_voiceprints": "清除所有声纹",
    "clear_all_voiceprints_msg": "确定清除所有联系人的声纹特征吗？此操作不可撤销。",
    "batch_select": "批量选择",
    "select_all": "全选",
    "selected_count_fmt": "已选 %d",
    "batch_delete_count": "删除(%d)",
    "batch_manage": "批量管理",
    "batch_delete_meetings": "批量删除会议",
    "batch_delete_meetings_msg": "确定删除选中的 %d 场会议吗？此操作不可撤销。",
    "batch_delete_clips": "批量删除发言",
    "batch_delete_clips_msg": "确定删除选中的 %d 条发言记录吗？此操作不可撤销。",
    "batch_delete_contacts": "批量删除发言人",
    "batch_delete_contacts_msg": "确定删除选中的 %d 位发言人吗？此操作不可撤销。",
    "save_new_speakers_title": "保存新发言人",
    "save_new_speakers_msg": "本次会议识别出 %d 位新发言人，请选择要保存到全局人员库的联系人：",
    "save_new_speakers_save": "保存",
    "save_new_speakers_save_selected": "保存已选",
    "save_new_speakers_discard": "全部放弃",
    "personnel_list": "人员列表",
    "add_person": "添加人员",
    "no_personnel": "暂无人员",
    "edit": "编辑",
    "delete": "删除",
    "person_attributes": "人员属性",
    "role": "职位",
    "org": "组织",
    "personnel_overview": "人员总览",
    "total": "总计",
    "review_line_one": "%d 句",
    "review_line_many": "%d 句",
    "review_speaker_one": "%d 人",
    "review_speaker_many": "%d 人",
    "no_speech_records": "暂无发言记录",
    "speech_count_fmt": "%d 条发言 · %d 场会议",
        "speech_count_fmt_short": "%d 条",
    "no_company": "未分组",
    "new_meeting": "新建会议",
    "meeting_language": "会议语言",
    "chinese": "中文",
    "meeting_topic": "会议主题",
    "enter_topic": "输入会议主题",
    "start_time": "开始时间",
    "meeting_location": "会议地点",
    "enter_location": "输入地点",
    "attendees": "参会人",
    "select_from_personnel": "从全局人员库选择...",
    "audio_source": "音频来源",
    "live_recording": "实时录音",
    "audio_file": "音频文件",
    "no_audio_selected": "未选择音频文件",
    "select_audio_file": "选择音频文件",
    "extend_meeting": "延续历史会议",
    "start": "开始",
    "meeting_properties": "会议属性",
    "rename_attendee": "重命名参会人",
    "new_name": "新名称",
    "topic": "会议主题",
    "end_time": "结束时间",
    "location_label": "地点",
    "meeting_place": "会议地点",
    "search_person": "搜索人员...",
    "new_personnel": "新建人员",
    "select_from_db": "从全局人员库多选",
    "speaker_matching": "说话人匹配",
    "dictionary": "字典",
    "no_unmatched": "暂无未匹配说话人",
    "bind_to_attendee": "绑定到参会人",
    "bind": "绑定",
    "speech_stats": "发言统计",
    "no_data": "暂无数据",
    "reassign": "重新分配到参会人",
    "rename": "重命名",
    "remove_from_attendees": "从参会人中移除",
    "person_name": "人名",
    "name_required": "姓名（必填）",
    "role_hint": "如：总经理、开发工程师",
    "org_hint": "如：阿里巴巴、腾讯",
    "create": "创建",
    "select_attendees": "选择参会人",
    "search": "搜索...",
    "no_match": "无匹配人员",
    "new": "新建",
    "selected_count": "已选 %d 人",
    "confirm_btn": "确认",
    "initializing": "正在初始化...",
    "error": "错误",
    "filter_prefix": "过滤: %@",
    "play": "播放",
    "other_speakers": "其他说话人",
    "new_ellipsis": "新建...",
    "new_speaker": "新建说话人",
    "merge": "合并",
    "duration_min_sec": "%d分%d秒",
    "duration_sec_only": "%d秒",
    "copy_topic": "会议主题: %@",
    "copy_location": "会议地点: %@",
    "copy_time": "开始时间: %@",
    "copy_attendees": "参会人员: %@",
    "not_specified": "未指定",
    "export_record_title": "会议记录",
    "record_duration_fmt": "录音时长: %@",
    "follow_system": "跟随系统",
    "simplified_chinese": "简体中文",
    "path_not_exist": "不存在",
    "download_timeout": "下载超时，请检查网络连接",
    "no_attendees_yet": "暂无参会人",
    "sentences_count_fmt": "%d句",
    "people_count_fmt": "%d人",
    "model_not_downloaded_settings": "模型未下载，请前往系统设置选择路径并进行下载。",
    "model_load_failed": "模型加载失败，请检查网络后重试",
    "model_not_loaded": "模型尚未加载完成",
    "audio_file_not_found_name": "音频文件不存在: %@",
    "player_init_failed": "初始化播放器失败: %@",
    "mic_permission_required": "需要麦克风权限才能录制会议",
    "mic_permission_denied": "麦克风权限被拒绝",
    "default_meeting_title": "会议记录_%@",
    "audio_file_not_found_diag": "录音文件未找到（%@.* 不存在于 Documents 目录）",
    "audio_file_missing_diag": "录音文件 %@ 不存在，但发现相关文件: %@",
    // 算法参数配置
    "algo_params": "算法参数",
    "algo_params_desc": "调整语音识别与声纹分离算法的基础参数，修改后即时生效。",
    "audio_processing": "音频处理",
    "silence_threshold": "静音阈值",
    "silence_threshold_desc": "振幅低于此值视为无声",
    "pause_window": "停顿时长",
    "pause_window_desc": "无声持续此秒数后触发文本固化",
    "live_transcribe_interval": "实时轮询间隔",
    "live_transcribe_interval_desc": "实时转写后台轮询间隔",
    "noise_gate": "噪声门限",
    "noise_gate_desc": "峰值低于此值不做增益",
    "target_peak": "目标峰值",
    "target_peak_desc": "有语音时的目标电平 (-3dBFS)",
    "max_gain": "最大增益",
    "max_gain_desc": "语音增强的最大放大倍数",
    
    // 模型状态
    "model_online_label": "流式转写: ",
    "model_offline_label": "离线高精度: ",
    "model_punct_label": "标点恢复: ",
    "model_ready": "已就绪",
    "model_not_found": "未找到",
    "model_built_in_hint": "核心语音模型已内置于应用中，无需额外下载",
    "base_gain": "基础增益",
    "base_gain_desc": "中高电平语音的基础增益",
    "vad_params": "语音活动检测",
    "vad_threshold": "VAD 阈值",
    "vad_threshold_desc": "Silero VAD 语音检测阈值 (0.05~0.5)：越低越敏感，能检测到更微弱的声音",
    "voice_segmentation": "语音分段与转写",
    "speaker_recognition": "声纹处理",
    "speaker_diarization": "声纹分离",
    "clustering_threshold": "聚类阈值",
    "clustering_threshold_desc": "余弦距离阈值 (0~2)：越低越细分，说话人越多",
    "incremental_clustering_distance": "增量聚类距离",
    "incremental_clustering_distance_desc": "逐段合并阈值 (0~2)：越低越保守，避免异人误合并",
    "cluster_merge_distance": "聚类合并距离",
    "cluster_merge_distance_desc": "簇级合并阈值 (0~2)：平均声纹更稳定，可比逐段阈值宽松",
    "max_diarization_speakers": "最大说话人数",
    "matching_threshold": "匹配阈值",
    "matching_threshold_desc": "声纹匹配的最低余弦相似度",
    "high_confidence_threshold": "高置信度阈值",
    "high_confidence_threshold_desc": "高于此值自动绑定到已知联系人",
    "live_matching_threshold": "实时匹配阈值",
    "live_matching_threshold_desc": "实时录音中声纹匹配的余弦相似度最低分（短片段声纹质量较低，阈值可设更低）",
    "min_duration_on": "最短语音段",
    "min_duration_on_desc": "sherpa-onnx 声纹分离的最短语音段时长（秒），太短会产生碎段",
    "min_duration_off": "最小静音间隔",
    "min_duration_off_desc": "sherpa-onnx 声纹分离的最小静音间隔（秒），更小 = 更精细的切分",
    "embedding_split_threshold": "句内拆分阈值",
    "embedding_split_threshold_desc": "句内前后半段声纹余弦距离阈值（0~2），低于此值触发说话人切换拆分",
    "consumer_poll_interval": "消费轮询间隔",
    "consumer_poll_interval_desc": "离线转写消费者从队列取数据的间隔",
    "max_chunk_duration": "最大片段时长",
    "max_chunk_duration_desc": "实时录音单段最大秒数，超时强制切分",
    "reset_defaults": "恢复默认",
    "unit_seconds": "秒",
    "unit_times": "倍",
    // 滑动条左右提示
    "hint_more_precise": "更精准",
    "hint_more_lenient": "更宽松",
    "hint_shorter": "更短",
    "hint_longer": "更长",
    "hint_lower": "更低",
    "hint_higher": "更高",
    "hint_quieter": "更安静",
    "hint_louder": "更大声",
    "hint_more_strict": "更严格",
    "hint_more_tolerant": "更宽容",
    "hint_fewer_speakers": "更少人",
    "hint_more_speakers": "更多人",
    "hint_more_sensitive": "更灵敏",
    "hint_more_stable": "更稳定",
    "pickup_sensitivity": "拾音灵敏度",
    "pickup_level_low": "稳定",
    "pickup_level_medium_low": "偏稳定",
    "pickup_level_medium_high": "偏灵敏",
    "pickup_level_high": "灵敏",
    "pickup_reduce_noise": "过滤底噪",
    "pickup_quiet_speech": "拾取小声",
    "pickup_sensitivity_help": "向左调可过滤环境底噪，向右调可拾取更轻的说话声。",
    "meeting_vocabulary_none": "预设行业词库：未选择",
    "vocabulary_group_one": "%d 组",
    "vocabulary_group_many": "%d 组",
    "vocabulary_picker_title": "选择行业词库",
    "vocabulary_no_selection": "未选择任何词库",
    "vocabulary_selected_one": "已选 %d 组",
    "vocabulary_selected_many": "已选 %d 组",
    "vocabulary_clear": "清空",
    "vocabulary_term_one": "%d 个热词",
    "vocabulary_term_many": "%d 个热词",
    "vocabulary_use_none": "确认（不使用词库）",
    "vocabulary_use_one": "确认选择 %d 组词库",
    "vocabulary_use_many": "确认选择 %d 组词库",
    "hint_finer_grained": "更精细",
    "hint_more_relaxed": "更宽松",
    "time_group_today": "今天",
    "time_group_yesterday": "昨天",
    "time_group_this_week": "本周",
    "time_group_this_month": "本月",
    "time_group_last_month": "上月",
    "time_group_earlier": "更早",
    "hint_create_meeting_title": "欢迎使用听纪",
    "hint_create_meeting_desc": "点击此按钮即可创建新会议，支持实时录音或导入音频文件。",
    "got_it": "知道了",
    "welcome_title": "欢迎使用听纪",
    "wizard_settings_title": "系统配置",
    "wizard_settings_desc": "选择转写引擎与识别语种，调整录音与声纹分离算法参数，让听纪适配你的使用场景。",
    "enable_debug": "启用调试",
    "settings_expanded": "已展开", "settings_collapsed": "已折叠",
    "wizard_personnel_title": "人员管理",
    "wizard_personnel_desc": "保存联系人和声纹，帮助识别再次发言的人。",
    "wizard_meeting_desc": "从首页底部进入，选择本次引擎，然后开始录音或导入音频文件。",
    "wizard_hotwords_title": "热词管理",
    "wizard_hotwords_desc": "添加常用人名和专业术语，也可以按行业整理词表。",
    "wizard_batch_title": "会议管理",
    "wizard_batch_desc": "选中多条会议记录后，可以一起删除。",
    "wizard_language_title": "切换界面语言",
    "wizard_language_desc": "一键在简体中文、English 与跟随系统之间切换界面语言，切换后立即生效。",
    "wizard_next": "下一步",
    "wizard_help_title": "使用帮助",
    "wizard_help_desc": "此处可随时重新打开本引导。",
    "wizard_help": "使用帮助",
    "guide_finish": "完成向导",
    "skip": "跳过",
    "start_using": "开始使用",
    
    // 语言与热词设定
    "ui_language_setting": "界面语言",
    "ui_language_desc": "切换应用显示的语言，重启后可能需要部分刷新生效。",
    "hotwords_management": "全局热词管理",
    "global_custom_hotwords": "自定义热词",
    "global_custom_hotwords_desc": "输入需要全局生效的热词（如人名、公司名、项目代号等），多个词用空格隔开。",
    "hotwords_weight": "热词生效权重",
    "hotwords_weight_desc": "增大权重可强制模型输出热词，但过高可能导致语法不通畅。",
    "current_weight": "当前权重: %.1f",
    
    "hotwords_settings": "热词设定",
    "global_custom_hotwords_hint": "全局自定义热词 (多个词用空格隔开)",
    "global_custom_hotwords_help": "这里输入的热词全局生效，会应用到所有的录音识别中。",
    "preset_industry_hotwords": "热词分组",
    
    // 行业词库管理
    "industry_hotwords_management": "热词分组管理",
    "add_industry": "添加分组",
    "industry_name": "分组名称",
    "industry_words": "热词（空格分隔）",
    "add": "添加",

    // 声纹分离策略区
    "funasr_engine_title": "Apple 引擎与声纹识别详情",
    "model_precision_label": "模型精度",
    "model_precision_int8": "int8 (内置)",
    "model_precision_fp32": "fp32 (高精度)",
    "model_precision_int8_desc": "量化模型已内置 (227MB)，体积小速度快，日常会议够用",
    "model_precision_fp32_desc": "全精度约 823MB，识别更准，适合高要求场景",
    "download_fp32": "下载 fp32 模型",
    "remove_fp32": "移除 fp32 模型",
    "fp32_downloading": "下载中...",
    "fp32_restart_hint": "fp32 模型已下载，重启应用后生效",
    "diarization_strategy_title": "声纹分离",
    "offline_diarization_engine": "会后分析引擎",
    "offline_diarization_classic": "经典分离",
    "offline_diarization_help": "用于录音结束、导入和重新分析。Community-1 自动估计人数。上方预设用于实时分组、经典分离及联系人匹配。",
    "diarization_strategy_hint": "切换预设会重置下方的高级参数。",
    "preset_strict": "更多人",
    "preset_balanced": "均衡",
    "preset_aggressive": "更少人",
    "preset_standard": "默认",
    "preset_custom": "自定义",
    "advanced_settings": "高级参数",
    "summary_settings_title": "AI 纪要（可选）",
    "summary_settings_hint": "点击「生成 AI 纪要」时，会将转写文字发给这里选择的模型。",
    "summary_model_select": "纪要模型",
    "summary_test_model": "测试纪要模型",
    "summary_not_configured": "未配置",
    "summary_shares_transcription_key": "与 BYOK 转写共用此模型的密钥。",
    "transcription_model_select": "转写模型",
    "choose_cloud_model": "请选择模型",
    "proxy_status_enabled": "已启用",
    "proxy_status_system": "跟随系统",
    "cloud_show_key": "显示密钥",
    "cloud_hide_key": "隐藏密钥",
    "cloud_model_api_url": "API URL",
    "cloud_model_id": "模型 ID",
    "cloud_model_id_placeholder": "服务商提供的模型 ID",
    "custom_transcription_hint": "填写支持 input_audio 音频输入的 OpenAI 兼容 Chat Completions 接口和模型 ID。",
    "azure_resource_url": "资源地址",
    "azure_resource_key": "资源密钥",
    "azure_key_placeholder": "输入 Azure Speech 资源密钥",
    "azure_resource_hint": "在 Azure 门户打开语音资源，从「密钥和终结点」复制终结点和同一资源的密钥。",
    "cloud_api_key_label": "API Key",
    "transcription_key_label": "转写密钥",
    "summary_key_label": "纪要密钥",
    "cloud_api_key_placeholder": "请输入该模型的 API Key",
    "cloud_api_key_saved": "已保存到钥匙串",
    "cloud_api_key_empty": "未配置 Key",
    "cloud_keychain_write_failed": "无法更新钥匙串。请解锁钥匙串后重试。",
    "cloud_clear_key": "清除 Key",
    "cloud_test_connection": "测试连接",
    "cloud_testing": "连接测试中...",
    "cloud_test_success": "连接成功",
    "cloud_test_failed": "连接失败",
    "proxy_setting_title": "网络代理",
    "proxy_enable_custom": "启用自定义代理",
    "proxy_test_button": "测试代理",
    "proxy_presets_label": "常用端口",
    "proxy_placeholder": "如 http://127.0.0.1:7890",
    "cloud_prompt_title": "纪要整理提示词",
    "cloud_prompt_zh": "中文提示词",
    "cloud_prompt_en": "英文提示词",
    "generate_ai_summary": "生成 AI 纪要",
    "regenerate_summary": "重新生成纪要",
    "ai_summary_title": "AI 会议纪要",
    "summary_empty": "尚未生成会议纪要",
    "summary_sends_to": "生成时会将转写文字和发言人称呼发送给 %@。",
    "summary_needs_transcript": "生成纪要前，请先完成语音转写。",
    "summary_setup_hint": "在设置中选择文字模型，即可生成会议纪要。",
    "configure_summary_model": "配置纪要模型…",
    "cancel_generation": "取消生成",
    "summary_meeting_missing": "会议记录已不存在，无法保存纪要。",
    "export_summary": "导出 AI 纪要",
    "word_document": "Word 文档",
    "report_contents": "目录",
    "report_summary_heading": "一、摘要",
    "report_minutes_heading": "二、记录",
    "report_transcript_heading": "三、发言原文",
    "audio_resample_failed": "音频采样率转换失败",
    "diarization_complete_msg": "发言人分析已完成。",
    "export_failed": "导出失败",
    "ai_summary_short": "AI 纪要",
    "ai_generating_summary": "AI 正在分析发言记录并生成纪要...",
    "copy_summary": "拷贝纪要",
    "copied": "已拷贝",
    "transcription_engine_preference": "转写引擎首选项",
    "engine_local_funasr": "Apple 原生语音 (离线)",
    "engine_cloud_model": "自带密钥 BYOK",
    "engine_official_cloud": "官方云端高精",
    "test_audio_transcription": "测试语音转写",
    "testing_audio_transcription": "转写测试中...",
    "model_supports_audio": "支持语音转写",
    "cloud_transcribe_engine_hint": "在实时会议或录音转写时，使用云端大模型进行高精度识别（支持阿里云百炼 Qwen-Audio 3.1、Google Gemini、OpenAI GPT-Transcribe、OpenRouter 等）",
    "retranscribe_with_local": "Apple 原生离线",
    "retranscribe_with_cloud": "自带密钥（BYOK）",
    "retranscribe_with_official_cloud": "官方云端（消耗云端时长）",
    "quota_exhausted_banner_title": "官方云端转写时长已用完",
    "quota_unavailable_banner_title": "尚无可用官方云端转写时长",
    "quota_exhausted_banner_desc": "点击充值云端时长加油包，或在系统配置中切换至自带密钥 BYOK / Apple 原生离线模式",
    "quota_banner_action_buy": "购买时长",
] 
let enLocale: [String: String] = [
    "contact_directory": "Contacts",
    "speaker_segment_unavailable": "This segment has changed. Select it again.",
    "speaker_contact_unavailable": "This contact is no longer available. Choose another contact.",
    "speaker_name_required": "Enter a name.",
    "assign_speaker_action": "Assign Speaker",
    "filter_speaker_action": "Filter this speaker’s remarks",
    "unassigned_speaker": "Unassigned",
    "cloud_apple_account_unavailable": "Sign in to the App Store account you used to get AuraNote, then refresh your balance.",
    "settings": "Settings", "save": "Save",
    "speech_model": "Speech Transcription", "downloaded": "Downloaded",
    "cache": "Cache", "model_label": "Model", "redownload_hint": "Click to re-download", "redownload_confirm_title": "Re-download Model", "redownload_confirm_msg": "This will overwrite the existing model and re-download ~1.6 GB from the network. Are you sure you want to continue?", "redownload_confirm_ok": "Re-download",
    "china_mirror": "HF-Mirror", "huggingface": "HuggingFace",
    "about_desc": "Intelligent Meeting Minutes  |  Apple Speech + 512-dim Voiceprint",
    "about_copyright": "© 2026 Eastlake Studio. All rights reserved.",
    "about_feature_desc": "AuraNote is an intelligent meeting minutes system for macOS.\nPowered by Apple Native On-Device Speech and 512-dim speaker voiceprint diarization,\nit supports live transcription, multi-speaker separation & contact matching, plus optional Official Cloud AI and BYOK direct API key mode.",
    "about_feature_desc_en": "AuraNote is an intelligent meeting minutes system for macOS.\nPowered by Apple Native On-Device Speech and 512-dim speaker voiceprint diarization,\nit supports live transcription, multi-speaker separation & contact matching, plus optional Official Cloud AI and BYOK direct API key mode.",
    "about_menu": "About AuraNote",
    "about_window_title": "About AuraNote",
    "copyright": "© 2026 Eastlake Studio",
    "model_name": "Model Name",
    "zhipu": "Zhipu AI",
    "err_model_not_downloaded": "Voice model not downloaded\nPlease go to Settings to select a storage path and download the model",
    "err_model_load_failed": "Voice model failed to load\nPlease go to Settings to re-download the model",
    "err_start_record_failed": "Failed to start recording",
    "err_offline_transcribe_failed": "Offline transcription failed\nTry re-downloading the model in Settings",
    "err_download_failed": "Model download failed",
    "err_retry_hint": "Try re-downloading the model in Settings",
    "err_permission_denied": "Permission denied",
    "err_create_meeting_failed": "Failed to create meeting",
    "err_unsupported_audio_format": "Unsupported audio format",
    "err_file_copy_failed": "File copy failed",
    "click_to_download": "Download",
    "voice_model_not_ready": "Voice model not downloaded",
    "model_not_downloaded_banner_title": "Voice model not downloaded",
    "model_not_downloaded_banner_desc": "Tap to download the model in Settings to unlock all features",
    "cloud_model_not_ready": "Cloud Key Not Set",
    "cloud_model_ready_prefix": "Cloud Model",
    "cloud_key_missing_banner_title": "Cloud Model API Key Required",
    "cloud_key_missing_banner_desc": "Tap here to configure API Key in Settings to start high-accuracy transcription",
    "switch_to_cloud_engine": "Switch to Cloud Model",
    "voice_model_ready": "Ready",
    "model_downloading": "Downloading voice model...",
    "settings_saved": "Settings saved",
    "download_error_label": "Download failed",
    "status_ready": "Ready",
    "permission_hint": "Please enable permissions in System Settings - Privacy & Security - Microphone/Audio Recognition.",
    "model_ready_suffix": "Ready",
    "app_title": "AuraNote",
    "personnel_voiceprint": "Personnel & Voiceprint",
    "personnel_voiceprint_help": "Global personnel and voiceprint management",
    "personnel_management": "Attendee Management",
    "start_meeting": "Create Meeting",
    "permission_insufficient": "Insufficient Permissions",
    "confirm": "OK",
    "no_meetings": "No meetings yet",
    "start_transcription": "Start Transcription",
    "start_recording_action": "Start Recording",
    "recording_starting": "Starting…",
    "recording_session_engine": "Transcription engine",
    "import_and_transcribe": "Import and Transcribe",
    "delete_meeting": "Delete Meeting",
    "save_recording": "Save Recording File",
    "status_recording": "Recording",
    "status_pending_diarization": "Not Diarized",
    "status_processing_llm": "Diarization Incomplete",
    "status_completed": "Diarized",
    "delete_confirm_detail": "The following linked meetings will be deleted (including recordings, transcripts, and speaker diarization data). This operation cannot be undone. Before deleting, you can click the export button next to a recording file to manually export it.",
    "audio_file_label": "Audio File",
    "voice_clips_label": "Voice Clips",
    "created_label": "Created",
    "extend_label": "Extend",
    "cancel": "Cancel",
    "confirm_delete": "Confirm Delete",
    "switching_model_hint": "Downloading a different model",
    "review_title": "Meeting Review",
    "transcribing_progress": "Transcribing...",
    "transcribing_segments": "%d segments · %d%%",
    "transcribing_segments_done": "%d / %d segments (%d%%)",
    "transcribing_segments_with_time": "%d segments · %@ / %@ (%d%%)",
    "transcribing_placeholder": "Awaiting transcription...",
    "debug_log": "Debug Log",
    "analyzing": "Analyzing...",
    "continue_analysis": "Resume Speaker Separation",
    "copy": "Copy",
    "copy_meeting_record": "Copy Meeting Record",
    "export": "Export",
    "export_audio": "Export Audio",
    "done": "Done",
    "back": "Back",
    "meeting_inspector": "Meeting Inspector",
    "confirm_retranscribe": "Re-transcribe",
    "choose_retranscription_engine": "Choose a transcription engine for this recording.",
    "confirm_retranscribe_msg": "Choose an engine. This will replace the %d existing transcript segments and identify speakers again.",
    "transcribing_hint": "Transcribing with local AI model...",
    "transcript_missing_hint": "Click Re-transcribe above to choose an engine and generate a transcript.",
    "rerun_transcription": "Re-transcribe",
    "review_audio_missing": "The original recording is missing. Playback and re-transcription are unavailable.",
    "no_transcript": "No Transcript Content",
    "load_from_db": "Load from Database",
    "segments_count": "%d segments",
    "export_meeting_record": "Export Meeting Record",
    "record_file_label": "Meeting Record",
    "export_document": "Export Word or Markdown",
    "record_minutes_heading": "1. Minutes",
    "record_transcript_heading": "2. Transcript",
    "status_pending": "Pending Diarization",
    "status_ai_processing": "AI Processing",
    "status_done": "Completed",
    "debug_log_empty": "No logs yet",
    "refresh": "Refresh",
    "external_import": "External Import",
    "meeting_info": "Meeting Info",
    "recording": "Recording",
    "listening": "Listening...",
    "stop_recording": "Stop Recording",
    "merge_prev": "Merge with Previous",
    "attendees_section": "Attendees",
    "global_staff": "All Personnel",
    "new_speaker_ellipsis": "New Speaker...",
    "new_voiceprint": "New Voiceprint",
    "name": "Name",
    "confirm_delete_person": "Confirm Delete",
    "confirm_delete_person_msg": "Are you sure you want to delete '%@'? This cannot be undone.\nThe person's voiceprint and speech record associations will be cleared.",
    "delete_speech_clip": "Delete Clip",
    "delete_speech_clip_msg": "Delete this speech record? This cannot be undone.",
    "delete_meeting_clips": "Delete Meeting Clips",
    "delete_meeting_clips_msg": "Delete all %d clips from '%@'? This cannot be undone.",
    "clear_all_clips": "Clear All",
    "clear_all_clips_msg": "Clear all speech records for all personnel? This cannot be undone.",
    "clear_voiceprint": "Clear Voiceprint",
    "clear_voiceprint_msg": "Clear the voiceprint for '%@'? Re-recording/re-analysis will be needed for matching again.",
    "voiceprint_registered": "Voiceprint registered",
    "voiceprint_not_registered": "No voiceprint",
    "clear_all_voiceprints": "Clear All Voiceprints",
    "clear_all_voiceprints_msg": "Clear all voiceprints for all contacts? This cannot be undone.",
    "batch_select": "Batch Select",
    "select_all": "Select All",
    "selected_count_fmt": "%d selected",
    "batch_delete_count": "Delete(%d)",
    "batch_manage": "Batch Manage",
    "wizard_hotwords_title": "Manage Vocabulary",
    "wizard_hotwords_desc": "Add names and specialist terms, or organize word lists by industry.",
    "wizard_batch_title": "Meeting Management",
    "wizard_batch_desc": "Select multiple meetings to delete them together.",
    "wizard_language_title": "Switch Interface Language",
    "wizard_language_desc": "Quickly switch the app interface between Simplified Chinese, English, or System Default.",
    "batch_delete_meetings": "Delete Meetings",
    "batch_delete_meetings_msg": "Delete %d selected meetings? This cannot be undone.",
    "batch_delete_clips": "Batch Delete",
    "batch_delete_clips_msg": "Delete %d selected speech records? This cannot be undone.",
    "batch_delete_contacts": "Batch Delete Contacts",
    "batch_delete_contacts_msg": "Delete %d selected contacts? This cannot be undone.",
    "save_new_speakers_title": "Save New Speakers",
    "save_new_speakers_msg": "This meeting identified %d new speaker(s). Select which to save to global contacts:",
    "save_new_speakers_save": "Save",
    "save_new_speakers_save_selected": "Save Selected",
    "save_new_speakers_discard": "Discard All",
    "personnel_list": "Personnel List",
    "add_person": "Add Person",
    "no_personnel": "No Personnel",
    "edit": "Edit",
    "delete": "Delete",
    "person_attributes": "Attributes",
    "role": "Position",
    "org": "Organization",
    "personnel_overview": "Personnel Overview",
    "total": "Total",
    "review_line_one": "%d line",
    "review_line_many": "%d lines",
    "review_speaker_one": "%d speaker",
    "review_speaker_many": "%d speakers",
    "no_speech_records": "No Speech Records",
    "speech_count_fmt": "%d speeches · %d meetings",
        "speech_count_fmt_short": "%d clips",
    "no_company": "No Group",
    "new_meeting": "New Meeting",
    "meeting_language": "Language",
    "chinese": "中文",
    "meeting_topic": "Topic",
    "enter_topic": "Enter topic",
    "start_time": "Start Time",
    "meeting_location": "Location",
    "enter_location": "Enter location",
    "attendees": "Attendees",
    "select_from_personnel": "Select from personnel...",
    "audio_source": "Audio Source",
    "live_recording": "Live Recording",
    "audio_file": "Audio File",
    "no_audio_selected": "No audio file selected",
    "select_audio_file": "Select Audio File",
    "extend_meeting": "Extend Meeting",
    "start": "Start",
    "meeting_properties": "Meeting Properties",
    "rename_attendee": "Rename Attendee",
    "new_name": "New Name",
    "topic": "Topic",
    "end_time": "End Time",
    "location_label": "Location",
    "meeting_place": "Meeting Place",
    "search_person": "Search...",
    "new_personnel": "New Person",
    "select_from_db": "Select from personnel",
    "speaker_matching": "Speaker Matching",
    "dictionary": "Dictionary",
    "no_unmatched": "No unmatched speakers",
    "bind_to_attendee": "Bind to Attendee",
    "bind": "Bind",
    "speech_stats": "Speech Stats",
    "no_data": "No data",
    "reassign": "Reassign",
    "rename": "Rename",
    "remove_from_attendees": "Remove from Attendees",
    "person_name": "Name",
    "name_required": "Name (required)",
    "role_hint": "e.g. CEO, Developer",
    "org_hint": "e.g. Google, Apple",
    "create": "Create",
    "select_attendees": "Select Attendees",
    "search": "Search...",
    "no_match": "No matches",
    "new": "New",
    "selected_count": "%d selected",
    "confirm_btn": "Confirm",
    "initializing": "Initializing...",
    "error": "Error",
    "filter_prefix": "Filter: %@",
    "play": "Play",
    "other_speakers": "Other Speakers",
    "new_ellipsis": "New...",
    "new_speaker": "New Speaker",
    "merge": "Merge",
    "duration_min_sec": "%d min %d sec",
    "duration_sec_only": "%d sec",
    "copy_topic": "Topic: %@",
    "copy_location": "Location: %@",
    "copy_time": "Start Time: %@",
    "copy_attendees": "Attendees: %@",
    "not_specified": "Not specified",
    "export_record_title": "Meeting Minutes",
    "record_duration_fmt": "Duration: %@",
    "follow_system": "Follow System",
    "simplified_chinese": "简体中文",
    "path_not_exist": "Not Found",
    "download_timeout": "Download timed out, check network connection",
    "no_attendees_yet": "No attendees yet",
    "sentences_count_fmt": "%d sentences",
    "people_count_fmt": "%d people",
    "model_not_downloaded_settings": "Model not downloaded, please go to Settings to select a path and download.",
    "model_load_failed": "Failed to load model, please check network and retry",
    "model_not_loaded": "Model has not finished loading",
    "audio_file_not_found_name": "Audio file not found: %@",
    "player_init_failed": "Failed to initialize player: %@",
    "mic_permission_required": "Microphone permission is required to record meetings",
    "mic_permission_denied": "Microphone permission denied",
    "default_meeting_title": "Meeting Record_%@",
    "audio_file_not_found_diag": "Audio file not found (%@.* does not exist in Documents directory)",
    "audio_file_missing_diag": "Audio file %@ not found, but found related files: %@",
    // Data Storage Path
    // Algorithm Parameters
    "algo_params": "Algorithm Parameters",
    "algo_params_desc": "Adjust base parameters for speech recognition and voiceprint diarization. Changes take effect immediately.",
    "audio_processing": "Audio Processing",
    "silence_threshold": "Silence Threshold",
    "silence_threshold_desc": "Amplitude below this is treated as silence",
    "pause_window": "Pause Window",
    "pause_window_desc": "Silence duration before text is finalized",
    "live_transcribe_interval": "Live Polling Interval",
    "live_transcribe_interval_desc": "Background polling interval for live transcription",
    "noise_gate": "Noise Gate",
    "noise_gate_desc": "Peaks below this are not amplified",
    "target_peak": "Target Peak",
    "target_peak_desc": "Target level for speech (-3dBFS)",
    "max_gain": "Max Gain",
    "max_gain_desc": "Maximum amplification factor for voice enhancement",
    
    // Model status
    "model_online_label": "Streaming: ",
    "model_offline_label": "Offline High-Accuracy: ",
    "model_punct_label": "Punctuation: ",
    "model_ready": "Ready",
    "model_not_found": "Not Found",
    "model_built_in_hint": "Core speech models are built into the app. No extra download needed.",
    "base_gain": "Base Gain",
    "base_gain_desc": "Base gain for mid-high level speech",
    "vad_params": "Voice Activity Detection",
    "vad_threshold": "VAD Threshold",
    "vad_threshold_desc": "Silero VAD threshold (0.05~0.5): lower is more sensitive",
    "voice_segmentation": "Voice Segmentation & Transcription",
    "speaker_recognition": "Speaker Recognition",
    "speaker_diarization": "Speaker Diarization",
    "clustering_threshold": "Clustering Threshold",
    "clustering_threshold_desc": "Cosine distance (0~2): lower = more speakers",
    "incremental_clustering_distance": "Incremental Clustering Dist",
    "incremental_clustering_distance_desc": "Per-segment merge threshold (0~2): lower = more conservative",
    "cluster_merge_distance": "Cluster Merge Distance",
    "cluster_merge_distance_desc": "Cluster-level merge threshold (0~2): avg embeddings are stabler, can be looser",
    "max_diarization_speakers": "Max Speakers",
    "matching_threshold": "Matching Threshold",
    "matching_threshold_desc": "Minimum cosine similarity for voiceprint matching",
    "high_confidence_threshold": "High Confidence Threshold",
    "high_confidence_threshold_desc": "Auto-bind to known contacts above this score",
    "live_matching_threshold": "Real-time Matching Threshold",
    "live_matching_threshold_desc": "Min cosine similarity for voiceprint matching during live recording (lower for short clips)",
    "min_duration_on": "Min Speech Duration",
    "min_duration_on_desc": "Minimum speech segment duration (s) for sherpa-onnx diarization",
    "min_duration_off": "Min Silence Gap",
    "min_duration_off_desc": "Minimum silence gap (s) for sherpa-onnx diarization, smaller = finer split",
    "embedding_split_threshold": "Intra-Sentence Split",
    "embedding_split_threshold_desc": "Cosine distance threshold (0~2) for splitting sentences at speaker change points",
    "consumer_poll_interval": "Consumer Poll Interval",
    "consumer_poll_interval_desc": "Interval for offline transcription consumer to fetch data",
    "max_chunk_duration": "Max Chunk Duration",
    "max_chunk_duration_desc": "Max seconds per live segment, force split on timeout",
    "reset_defaults": "Reset Defaults",
    "unit_seconds": "s",
    "unit_times": "x",
    // Slider hints
    "hint_more_precise": "More Precise",
    "hint_more_lenient": "More Lenient",
    "hint_shorter": "Shorter",
    "hint_longer": "Longer",
    "hint_lower": "Lower",
    "hint_higher": "Higher",
    "hint_quieter": "Quieter",
    "hint_louder": "Louder",
    "hint_more_strict": "Stricter",
    "hint_more_tolerant": "More Tolerant",
    "hint_fewer_speakers": "Fewer Speakers",
    "hint_more_speakers": "More Speakers",
    "hint_more_sensitive": "More Sensitive",
    "hint_more_stable": "More Stable",
    "pickup_sensitivity": "Microphone Sensitivity",
    "pickup_level_low": "Low",
    "pickup_level_medium_low": "Medium-low",
    "pickup_level_medium_high": "Medium-high",
    "pickup_level_high": "High",
    "pickup_reduce_noise": "Reduce noise",
    "pickup_quiet_speech": "Pick up quiet speech",
    "pickup_sensitivity_help": "Move left to filter out background noise or right to pick up quieter speech.",
    "hotwords_settings": "Vocabulary",
    "meeting_vocabulary_none": "Preset groups: None",
    "vocabulary_group_one": "%d group",
    "vocabulary_group_many": "%d groups",
    "vocabulary_picker_title": "Choose vocabulary groups",
    "vocabulary_no_selection": "No groups selected",
    "vocabulary_selected_one": "%d group selected",
    "vocabulary_selected_many": "%d groups selected",
    "vocabulary_clear": "Clear",
    "vocabulary_term_one": "%d term",
    "vocabulary_term_many": "%d terms",
    "vocabulary_use_none": "Use no groups",
    "vocabulary_use_one": "Use %d group",
    "vocabulary_use_many": "Use %d groups",
    "hotwords_management": "Vocabulary",
    "global_custom_hotwords": "Custom terms",
    "global_custom_hotwords_desc": "Enter names, company names or project terms. Separate each term with a space.",
    "hotwords_weight": "Vocabulary weight",
    "hotwords_weight_desc": "Higher values favor these terms during recognition. Too much weight can reduce transcription accuracy.",
    "hint_finer_grained": "Finer Grained",
    "hint_more_relaxed": "More Relaxed",
    "time_group_today": "Today",
    "time_group_yesterday": "Yesterday",
    "time_group_this_week": "This Week",
    "time_group_this_month": "This Month",
    "time_group_last_month": "Last Month",
    "time_group_earlier": "Earlier",
    "hint_create_meeting_title": "Welcome to AuraNote",
    "hint_create_meeting_desc": "Tap this button to start a new meeting — record live or import an audio file.",
    "got_it": "Got It",
    "welcome_title": "Welcome to AuraNote",
    "wizard_settings_title": "Settings",
    "wizard_settings_desc": "Choose transcription engine & recognition language, and fine-tune recording & diarization parameters to fit your needs.",
    "enable_debug": "Enable Debug",
    "settings_expanded": "Expanded", "settings_collapsed": "Collapsed",
    "wizard_personnel_title": "Personnel",
    "wizard_personnel_desc": "Save contacts and voiceprints to help recognize returning speakers.",
    "wizard_meeting_desc": "Use the button at the bottom of the home window to choose an engine, then record live or import an audio file.",
    "wizard_next": "Next",
    "wizard_help_title": "Help",
    "wizard_help_desc": "Reopen this guide here at any time.",
    "wizard_help": "Help",
    "ui_language_setting": "App Language",
    "guide_finish": "Finish Guide",
    "skip": "Skip",
    "start_using": "Start Using",
    "industry_hotwords_management": "Vocabulary Groups",
    "add_industry": "Add Group",
    "industry_name": "Group Name",
    "industry_words": "Terms (separated by spaces)",
    "add": "Add",
    "funasr_engine_title": "Apple Speech and Voiceprint Details",
    "model_precision_label": "Precision",
    "model_precision_int8": "int8 (built-in)",
    "model_precision_fp32": "fp32 (high precision)",
    "model_precision_int8_desc": "Quantized model built-in (227MB), compact & fast for daily use",
    "model_precision_fp32_desc": "Full-precision ~823MB, better accuracy for demanding scenarios",
    "download_fp32": "Download fp32 Model",
    "remove_fp32": "Remove fp32 Model",
    "fp32_downloading": "Downloading...",
    "fp32_restart_hint": "fp32 model downloaded. Restart the app to take effect.",
    "diarization_strategy_title": "Speaker Separation",
    "offline_diarization_engine": "Post-recording engine",
    "offline_diarization_classic": "Classic",
    "offline_diarization_help": "Used after recording, on import, and during reanalysis. Community-1 estimates the speaker count automatically. Presets apply to live grouping, Classic, and contact matching.",
    "diarization_strategy_hint": "Switching presets resets the advanced settings below.",
    "preset_strict": "More Speakers",
    "preset_balanced": "Balanced",
    "preset_aggressive": "Fewer Speakers",
    "preset_standard": "Default",
    "preset_custom": "Custom",
    "advanced_settings": "Advanced Settings",
    "summary_settings_title": "AI Meeting Summary (Optional)",
    "summary_settings_hint": "Generating an AI summary sends the transcript text to the model selected here.",
    "summary_model_select": "Model",
    "summary_test_model": "Test Summary Model",
    "summary_not_configured": "Not Configured",
    "summary_shares_transcription_key": "Shares this model’s API key with BYOK transcription.",
    "transcription_model_select": "Model",
    "choose_cloud_model": "Choose a Model",
    "proxy_status_enabled": "Enabled",
    "proxy_status_system": "System Default",
    "cloud_show_key": "Show API Key",
    "cloud_hide_key": "Hide API Key",
    "cloud_model_api_url": "API URL",
    "cloud_model_id": "Model ID",
    "cloud_model_id_placeholder": "Model ID from your provider",
    "custom_transcription_hint": "Enter an OpenAI-compatible Chat Completions endpoint and a model ID that accepts input_audio.",
    "azure_resource_url": "Endpoint",
    "azure_resource_key": "Speech key",
    "azure_key_placeholder": "Enter your Azure Speech resource key",
    "azure_resource_hint": "In the Azure portal, open Keys and Endpoint for your Speech resource. Copy its endpoint and one of its keys.",
    "cloud_api_key_label": "API Key",
    "transcription_key_label": "API Key",
    "summary_key_label": "API Key",
    "cloud_api_key_placeholder": "Enter API Key for this model",
    "cloud_api_key_saved": "Securely stored in Keychain",
    "cloud_api_key_empty": "Key not configured",
    "cloud_keychain_write_failed": "Could not update Keychain. Unlock your keychain and try again.",
    "cloud_clear_key": "Clear Key",
    "cloud_test_connection": "Test Connection",
    "cloud_testing": "Testing connection...",
    "cloud_test_success": "Connected successfully",
    "cloud_test_failed": "Connection failed",
    "proxy_setting_title": "Network Proxy",
    "proxy_enable_custom": "Enable Custom Proxy",
    "proxy_test_button": "Test Proxy",
    "proxy_presets_label": "Presets",
    "proxy_placeholder": "e.g. http://127.0.0.1:7890",
    "cloud_prompt_title": "Summary Prompts",
    "cloud_prompt_zh": "Chinese Prompt",
    "cloud_prompt_en": "English Prompt",
    "generate_ai_summary": "Generate AI Summary",
    "regenerate_summary": "Regenerate Summary",
    "ai_summary_title": "AI Meeting Summary",
    "summary_empty": "No meeting summary yet",
    "summary_sends_to": "Generating a summary sends the transcript and speaker names to %@.",
    "summary_needs_transcript": "Transcribe the recording before generating a summary.",
    "summary_setup_hint": "Choose a text model in Settings to generate a summary.",
    "configure_summary_model": "Set Up Summary Model…",
    "cancel_generation": "Cancel Generation",
    "summary_meeting_missing": "This meeting no longer exists. The summary could not be saved.",
    "export_summary": "Export AI Summary",
    "word_document": "Word Document",
    "report_contents": "Contents",
    "report_summary_heading": "1. Summary",
    "report_minutes_heading": "2. Minutes",
    "report_transcript_heading": "3. Raw Transcript",
    "audio_resample_failed": "Could not convert the audio sample rate",
    "diarization_complete_msg": "Speaker analysis is complete.",
    "export_failed": "Export Failed",
    "ai_summary_short": "AI Summary",
    "ai_generating_summary": "AI is generating meeting summary...",
    "copy_summary": "Copy Summary",
    "copied": "Copied",
    "transcription_engine_preference": "Transcription Engine Preference",
    "engine_local_funasr": "Apple Native Speech (Offline)",
    "engine_cloud_model": "Bring Your Own Key (BYOK)",
    "engine_official_cloud": "Official Cloud AI",
    "test_audio_transcription": "Test Transcription",
    "testing_audio_transcription": "Testing transcribe...",
    "model_supports_audio": "Audio Capable",
    "cloud_transcribe_engine_hint": "Use cloud AI for high-accuracy speech transcription during live meetings or recording reviews.",
    "retranscribe_with_local": "Apple On-Device",
    "retranscribe_with_cloud": "Bring Your Own Key (BYOK)",
    "retranscribe_with_official_cloud": "Official Cloud (uses cloud time)",
    "quota_exhausted_banner_title": "Official Cloud Transcription Time Exhausted",
    "quota_unavailable_banner_title": "No Official Cloud Transcription Time",
    "quota_exhausted_banner_desc": "Click to top up a cloud time pack, or switch to BYOK / Apple Native Offline mode in Settings",
    "quota_banner_action_buy": "Buy Time",
]

struct SettingsSectionLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
        }
    }
}

private struct SettingsRowDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    configuration.label
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? loc("settings_expanded") : loc("settings_collapsed"))

            if configuration.isExpanded {
                configuration.content
                    .padding(.bottom, 20)
            }
        }
    }
}

struct SettingsView: View {
    private let opensSummarySettings: Bool
    @Environment(\.colorScheme) private var colorScheme

    @State private var settings = SettingsManager.shared
    @State private var cloudModelManager = CloudModelManager.shared
    @State private var showAdvancedAlgorithms = false
    @State private var showSummarySettings: Bool
    @State private var showPromptSettings = false
    @State private var showNetworkSettings = false
    @State private var showConfirmClearLocalModels = false
    @State private var legacyModelCacheBytes: Int64 = 0
    @State private var isTestingProxy = false
    @State private var proxyTestResult: (success: Bool, message: String)?

    init(opensSummarySettings: Bool = false) {
        self.opensSummarySettings = opensSummarySettings
        _showSummarySettings = State(initialValue: opensSummarySettings)
    }

    var body: some View {
        @Bindable var settings = settings
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(loc("settings"))
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 4)

                    settingsSurface { modelsSection }
                    settingsSurface { algorithmSection }

                    settingsSurface(verticalPadding: 0) {
                        summarySection.id("ai-summary-settings")
                        Divider()
                        networkSection
                    }
                    .disclosureGroupStyle(SettingsRowDisclosureStyle())

                    #if DEBUG
                    DebugRegionPreviewSection(isEnglish: usesEnglishInterface(settings.langSetting))
                    #endif

                    HStack(spacing: 12) {
                        Text("AuraNote \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0")")
                            .monospacedDigit()
                        Text(loc("copyright"))
                        Spacer()
                        #if DEBUG
                        Toggle(loc("enable_debug"), isOn: $settings.showDebug)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        #endif
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .task {
                guard opensSummarySettings else { return }
                await Task.yield()
                scroll.scrollTo("ai-summary-settings", anchor: .top)
            }
        }
        .frame(minWidth: 820, minHeight: 600)
        .background {
            Color(nsColor: .windowBackgroundColor)
                .overlay(Color.primary.opacity(colorScheme == .light ? 0.045 : 0))
        }
        .onAppear {
            settings.load()
            TranscriptionEngineCoordinator.shared.migrateCloudTranscriptionSelectionIfNeeded()
            legacyModelCacheBytes = settings.legacyModelCacheBytes
        }
        .navigationTitle(loc("settings"))
    }

    // MARK: - Subsections

    private func settingsSurface<Content: View>(
        verticalPadding: CGFloat = 16,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, verticalPadding)
            .background {
                Color(nsColor: .controlBackgroundColor)
                    .overlay(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
    }

    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCloudEngineCard(settings: settings)

            if settings.transcriptionEngine == .cloudModel {
                BYOKTranscriptionSettings()
            }

            if legacyModelCacheBytes > 0 {
                Divider()

                let cacheSize = legacyModelCacheBytes.formatted(.byteCount(style: .file))
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(usesEnglishInterface(settings.langSetting) ? "Legacy Local Model Cache Cleanup" : "旧版离线模型缓存清理")
                            .font(.body.weight(.medium))
                        Text(usesEnglishInterface(settings.langSetting)
                             ? "Current sandbox cache: \(cacheSize)"
                             : "旧模型占用 \(cacheSize)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Button(usesEnglishInterface(settings.langSetting) ? "Clear Legacy Cache" : "清理历史模型缓存") {
                        showConfirmClearLocalModels = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .tint(.red)
                }
                .confirmationDialog(
                    "确认清理历史离线模型缓存",
                    isPresented: $showConfirmClearLocalModels,
                    titleVisibility: .visible
                ) {
                    Button("确认彻底删除旧版离线模型文件", role: .destructive) {
                        settings.removeAllLocalASRModels()
                        legacyModelCacheBytes = settings.legacyModelCacheBytes
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将彻底删除沙盒内 1.x 版本遗留的 FunASR / WhisperKit 离线模型文件。Apple 原生端侧语音与云端大模型转写不受任何影响。")
                }
            }
        }
    }


    private var summarySection: some View {
        SettingsSummaryEngineSection(
            settings: settings,
            isExpanded: $showSummarySettings,
            showPromptSettings: $showPromptSettings,
            promptEditorContent: { AnyView(summaryPromptSettings) }
        )
    }

    private var summaryPromptSettings: some View {
        @Bindable var settings = settings
        return DisclosureGroup(loc("cloud_prompt_title"), isExpanded: $showPromptSettings) {
            VStack(alignment: .leading, spacing: 8) {
                promptEditor(loc("cloud_prompt_zh"), text: $settings.summaryPromptZH)
                promptEditor(loc("cloud_prompt_en"), text: $settings.summaryPromptEN)
            }
            .padding(.top, 8)
        }
        .disclosureGroupStyle(.automatic)
    }

    private func promptEditor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundStyle(.secondary)
            TextEditor(text: text)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 108)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel(title)
        }
    }

    private var networkSection: some View {
        @Bindable var settings = settings
        return DisclosureGroup(isExpanded: $showNetworkSettings) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(loc("proxy_enable_custom"), isOn: $settings.isCustomProxyEnabled)
                    .toggleStyle(.checkbox)

                HStack(spacing: 8) {
                    TextField(loc("proxy_placeholder"), text: $settings.customProxyURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: 320)
                        .onChange(of: settings.customProxyURL) { _, value in
                            proxyTestResult = nil
                            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                settings.isCustomProxyEnabled = true
                            }
                        }

                    Button(loc("proxy_test_button"), action: testProxy)
                        .disabled(isTestingProxy || settings.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if isTestingProxy { ProgressView().controlSize(.small) }
                }

                HStack(spacing: 8) {
                    Text(loc("proxy_presets_label"))
                        .foregroundStyle(.secondary)
                    ForEach([
                        ("Clash (7890)", "http://127.0.0.1:7890"),
                        ("Surge (6152)", "http://127.0.0.1:6152"),
                        ("V2Ray (10808)", "http://127.0.0.1:10808"),
                        ("SOCKS5 (7890)", "socks5://127.0.0.1:7890")
                    ], id: \.0) { name, url in
                        Button(name) {
                            settings.customProxyURL = url
                            settings.isCustomProxyEnabled = true
                            proxyTestResult = nil
                        }
                        .controlSize(.small)
                    }
                }
                .font(.callout)

                if let result = proxyTestResult {
                    Label(result.message, systemImage: result.success ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(result.success ? Color.green : Color.red)
                }
            }
        } label: {
            HStack {
                SettingsSectionLabel(title: loc("proxy_setting_title"), systemImage: "network")
                Spacer()
                Text(loc(settings.isCustomProxyEnabled ? "proxy_status_enabled" : "proxy_status_system"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func testProxy() {
        let url = settings.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }

        isTestingProxy = true
        proxyTestResult = nil
        Task {
            let result = await NetworkProxyManager.shared.testProxyConnectivity(proxyString: url)
            isTestingProxy = false
            if settings.customProxyURL.trimmingCharacters(in: .whitespacesAndNewlines) == url {
                proxyTestResult = (result.success, result.message)
            }
        }
    }

    private var algorithmSection: some View {
        @Bindable var settings = settings
        let preset = SpeakerPreset.current(in: settings)
        let heading = SettingsSectionLabel(title: loc("diarization_strategy_title"), systemImage: "person.2.wave.2")
        let presets = Picker(loc("diarization_strategy_title"), selection: Binding(
            get: { SpeakerPreset.current(in: settings) },
            set: { $0?.apply(to: settings) }
        )) {
            Text(loc("preset_standard")).tag(Optional(SpeakerPreset.standard))
            Text(loc("preset_strict")).tag(Optional(SpeakerPreset.strict))
            Text(loc("preset_balanced")).tag(Optional(SpeakerPreset.balanced))
            Text(loc("preset_aggressive")).tag(Optional(SpeakerPreset.aggressive))
            if preset == nil {
                Text(loc("preset_custom")).tag(SpeakerPreset?.none).disabled(true)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
        .help(loc("diarization_strategy_hint"))

        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    presets
                }
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    presets
                }
            }

            if preset == nil {
                Text(loc("diarization_strategy_hint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            #if os(macOS) && arch(arm64)
            HStack {
                Text(loc("offline_diarization_engine"))
                    .accessibilityHidden(true)
                Spacer()
                Picker(loc("offline_diarization_engine"), selection: $settings.offlineDiarizationEngine) {
                    Text("Community-1").tag(OfflineDiarizationEngine.community1)
                    Text(loc("offline_diarization_classic")).tag(OfflineDiarizationEngine.classic)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help(loc("offline_diarization_help"))
            }
            #endif

            Divider()

            DisclosureGroup(loc("advanced_settings"), isExpanded: $showAdvancedAlgorithms) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(loc("algo_params_desc"))
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    // ---- 音频处理 ----
                    algoSectionHeader(loc("audio_processing"), "waveform")

                    LazyVGrid(columns: algoColumns, spacing: 10) {
                        algoCell(loc("silence_threshold"), value: $settings.silenceThreshold,
                                 range: 0.0...0.1, fmt: "%.4f",
                                 hintLow: loc("hint_more_precise"), hintHigh: loc("hint_more_lenient"))
                        algoCell(loc("noise_gate"), value: $settings.noiseGate,
                                 range: 0.0...0.01, fmt: "%.4f",
                                 hintLow: loc("hint_more_precise"), hintHigh: loc("hint_more_lenient"))
                        algoCell(loc("target_peak"), value: $settings.targetPeak,
                                 range: 0.3...0.95, fmt: "%.2f",
                                 hintLow: loc("hint_quieter"), hintHigh: loc("hint_louder"))
                        algoCell(loc("base_gain"), value: $settings.baseGain,
                                 range: 1.0...5.0, fmt: "%.1f", unit: loc("unit_times"),
                                 hintLow: loc("hint_lower"), hintHigh: loc("hint_higher"))
                    }

                    // ---- 语音分段与转写 ----
                    algoSectionHeader(loc("voice_segmentation"), "text.bubble")

                    LazyVGrid(columns: algoColumns, spacing: 10) {
                        algoCell(loc("pause_window"), value: $settings.pauseWindow,
                                 range: 0.5...5.0, fmt: "%.1f", unit: loc("unit_seconds"),
                                 hintLow: loc("hint_shorter"), hintHigh: loc("hint_longer"))
                        algoCell(loc("max_chunk_duration"), value: $settings.maxChunkDuration,
                                 range: 3.0...20.0, fmt: "%.0f", unit: loc("unit_seconds"),
                                 hintLow: loc("hint_shorter"), hintHigh: loc("hint_longer"))
                        algoCell(loc("min_duration_on"), value: $settings.minDurationOn,
                                 range: 0.1...2.0, fmt: "%.1f",
                                 hintLow: loc("hint_more_sensitive"), hintHigh: loc("hint_more_stable"))
                        algoCell(loc("min_duration_off"), value: $settings.minDurationOff,
                                 range: 0.1...2.0, fmt: "%.1f",
                                 hintLow: loc("hint_finer_grained"), hintHigh: loc("hint_more_relaxed"))
                        algoCell(loc("embedding_split_threshold"), value: $settings.embeddingSplitThreshold,
                                 range: 0.2...0.7, fmt: "%.2f",
                                 hintLow: loc("hint_more_sensitive"), hintHigh: loc("hint_more_stable"))
                        algoCell(loc("live_transcribe_interval"), value: $settings.liveTranscribeInterval,
                                 range: 0.5...5.0, fmt: "%.1f", unit: loc("unit_seconds"),
                                 hintLow: loc("hint_shorter"), hintHigh: loc("hint_longer"))
                    }

                    // ---- 声纹处理 ----
                    algoSectionHeader(loc("speaker_recognition"), "person.2.wave.2")

                    LazyVGrid(columns: algoColumns, spacing: 10) {
                        algoCell(loc("clustering_threshold"), value: $settings.clusteringThreshold,
                                 range: 0.5...1.0, fmt: "%.2f",
                                 hintLow: loc("hint_more_speakers"), hintHigh: loc("hint_fewer_speakers"))
                        algoCell(loc("incremental_clustering_distance"), value: $settings.incrementalClusteringDistance,
                                 range: 0.1...0.55, fmt: "%.2f",
                                 hintLow: loc("hint_more_speakers"), hintHigh: loc("hint_fewer_speakers"))
                        algoCell(loc("cluster_merge_distance"), value: $settings.clusterMergeDistance,
                                 range: 0.3...0.7, fmt: "%.2f",
                                 hintLow: loc("hint_more_speakers"), hintHigh: loc("hint_fewer_speakers"))
                        algoCell(loc("matching_threshold"), value: $settings.matchingThreshold,
                                 range: 0.3...0.9, fmt: "%.3f",
                                 hintLow: loc("hint_more_tolerant"), hintHigh: loc("hint_more_strict"))
                        algoCell(loc("high_confidence_threshold"), value: $settings.highConfidenceThreshold,
                                 range: 0.5...0.95, fmt: "%.3f",
                                 hintLow: loc("hint_more_lenient"), hintHigh: loc("hint_more_precise"))
                        algoCell(loc("live_matching_threshold"), value: $settings.liveMatchingThreshold,
                                 range: 0.3...0.8, fmt: "%.3f",
                                 hintLow: loc("hint_more_tolerant"), hintHigh: loc("hint_more_strict"))
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private let algoColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]
    
    private func algoCell<V: BinaryFloatingPoint & LosslessStringConvertible>(
        _ label: String,
        value: Binding<V>, range: ClosedRange<V>, fmt: String, unit: String = "",
        hintLow: String = "", hintHigh: String = ""
    ) -> some View where V.Stride: BinaryFloatingPoint {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text(label)
                    .font(.body.weight(.medium))
                Spacer()
                let displayValue = Double(value.wrappedValue)
                Text("\(String(format: fmt, displayValue))\(unit)")
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .accessibilityLabel(label)
                .controlSize(.regular)
            if !hintLow.isEmpty || !hintHigh.isEmpty {
                HStack {
                    Text(hintLow).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(hintHigh).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 8)
    }
    
    private func algoSectionHeader(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }
}

struct BYOKTranscriptionSettings: View {
    private var settings: SettingsManager { .shared }

    var body: some View {
        let selectedModel = TranscriptionEngineCoordinator.shared.selectedCloudTranscriptionModel
        return VStack(alignment: .leading, spacing: 12) {
            if let selectedModel {
                BYOKCredentialEditor(model: selectedModel, purpose: .transcription)
                    .id(selectedModel.id)
                    .onAppear {
                        if settings.cloudTranscriptionModelId != selectedModel.id {
                            settings.cloudTranscriptionModelId = selectedModel.id
                        }
                    }
            }

            Text(usesEnglishInterface(settings.langSetting)
                 ? "Your Mac sends audio directly to the endpoint URL you configure."
                 : "转写时，Mac 会将音频直接发送到您手工填写的接口地址。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ModelFieldLabel: View {
    let title: String
    @ScaledMetric(relativeTo: .body) private var width = 60.0

    var body: some View {
        Text(title)
            .frame(width: width, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// 转写和纪要各自选择模型，使用同一个模型时复用钥匙串条目。
struct BYOKCredentialEditor: View {
    enum Purpose {
        case transcription
        case summary

        var testLabel: String {
            loc(self == .transcription ? "test_audio_transcription" : "summary_test_model")
        }
    }

    let model: CloudModel
    let purpose: Purpose

    @State private var manager = CloudModelManager.shared
    @State private var inputKey = ""
    @State private var revealsKey = false
    @State private var isTesting = false
    @State private var saveFailed = false
    @State private var testResult: (success: Bool, message: String)?

    private var savedKey: String { manager.apiKey(for: model.id) }
    private var isAzureSpeech: Bool { model.audioEndpointType == .azureSpeech }
    private var keyLabel: String {
        if isAzureSpeech { return loc("azure_resource_key") }
        return loc(purpose == .transcription ? "transcription_key_label" : "summary_key_label")
    }

    private var canTest: Bool { model.hasConfiguredEndpoint && !isTesting && !savedKey.isEmpty && !saveFailed }

    private var keyInput: Binding<String> {
        Binding(get: { inputKey }, set: { value in
            inputKey = value
            testResult = nil
            saveFailed = !manager.saveApiKey(value, for: model.id)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isAzureSpeech {
                modelField(loc("azure_resource_url"), placeholder: "https://<resource>.cognitiveservices.azure.com", keyPath: \.apiURL)
                Text(loc("azure_resource_hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.isCustomConfigurable {
                modelField(loc("cloud_model_api_url"), placeholder: "https://…/v1/chat/completions", keyPath: \.apiURL)
                modelField(loc("cloud_model_id"), placeholder: loc("cloud_model_id_placeholder"), keyPath: \.modelName)
                if purpose == .transcription {
                    Text(loc("custom_transcription_hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                ModelFieldLabel(title: keyLabel)
                Group {
                    if revealsKey {
                        TextField(loc(isAzureSpeech ? "azure_key_placeholder" : "cloud_api_key_placeholder"), text: keyInput)
                    } else {
                        SecureField(loc(isAzureSpeech ? "azure_key_placeholder" : "cloud_api_key_placeholder"), text: keyInput)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .frame(maxWidth: 360)
                .accessibilityLabel(keyLabel)
                .disabled(isTesting)

                Button {
                    revealsKey.toggle()
                } label: {
                    Image(systemName: revealsKey ? "eye.slash" : "eye")
                }
                .help(loc(revealsKey ? "cloud_hide_key" : "cloud_show_key"))
                .accessibilityLabel(loc(revealsKey ? "cloud_hide_key" : "cloud_show_key"))

                if !savedKey.isEmpty {
                    Button(loc("cloud_clear_key")) {
                        if manager.deleteApiKey(for: model.id) {
                            inputKey = ""
                            saveFailed = false
                            testResult = nil
                        } else {
                            saveFailed = true
                        }
                    }
                    .disabled(isTesting)
                }

                Button(purpose.testLabel, action: testModel)
                    .disabled(!canTest)
                if isTesting { ProgressView().controlSize(.small) }
            }
            .controlSize(.regular)

            if saveFailed {
                Label(loc("cloud_keychain_write_failed"), systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if !savedKey.isEmpty {
                Text(loc("cloud_api_key_saved"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let result = testResult {
                Label(result.message, systemImage: result.success ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(result.success ? Color.green : Color.red)
            }
        }
        .onAppear { inputKey = savedKey }
        .onChange(of: savedKey) { _, value in
            if !saveFailed, inputKey.trimmingCharacters(in: .whitespacesAndNewlines) != value {
                inputKey = value
                testResult = nil
            }
        }
    }

    private func modelField(_ label: String, placeholder: String, keyPath: WritableKeyPath<CloudModel, String>) -> some View {
        HStack(spacing: 8) {
            ModelFieldLabel(title: label)
            TextField(placeholder, text: Binding(
                get: { model[keyPath: keyPath] },
                set: { value in
                    guard var updated = manager.models.first(where: { $0.id == model.id }) else { return }
                    updated[keyPath: keyPath] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    manager.updateModel(updated)
                    testResult = nil
                }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(.callout, design: .monospaced))
            .accessibilityLabel(label)
            .frame(maxWidth: 360)
            .disabled(isTesting)
        }
    }

    private func testModel() {
        let key = savedKey
        guard canTest else { return }
        isTesting = true
        testResult = nil

        Task {
            defer { isTesting = false }
            switch purpose {
            case .transcription:
                testResult = await CloudTranscriptionService.shared.testAudioConnection(model: model, apiKey: key)
            case .summary:
                do {
                    _ = try await CloudLLMService.shared.testConnection(model: model, apiKey: key)
                    testResult = (true, loc("cloud_test_success"))
                } catch {
                    testResult = (false, error.localizedDescription)
                }
            }
        }
    }
}
