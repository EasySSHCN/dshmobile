package com.dshmobile.app.ota

/**
 * OTA 中文文案基线：72 条与 p57 `ota/vectors/copy.json` 逐字一致（Harmony `OtaCopy.ets` 同源），
 * 另有 Android 应用侧补充键（`OTA_APP_EXTRA_KEYS`），不进入 72 条基线。
 * 任何失败/阻断/灰度未命中/公钥未确认文案都不得等于 `up_to_date`（已是最新版本）。
 */
object OtaCopy {
    val COPY: Map<String, String> = linkedMapOf(
        // Settings entry
        "settings_update_section" to "检查更新",
        "settings_check_button" to "检查更新",
        "settings_current_version" to "当前版本：v{currentVersion}",
        "settings_latest_version" to "最新版本：v{latestVersion}",
        "settings_release_notes" to "更新说明",
        "settings_auto_check" to "自动检查更新",
        "settings_auto_check_launch" to "每次启动",
        "settings_auto_check_daily" to "每天",
        "settings_auto_check_weekly" to "每周",
        "settings_auto_check_off" to "关闭",
        "settings_wifi_only" to "仅 Wi-Fi 下载",
        "settings_wifi_only_hint" to "开启后仅在连接 Wi-Fi 时下载更新（建议开启）",
        "settings_beta_channel" to "内测渠道",
        "settings_beta_channel_hint" to "开启后可收到内测版本更新",
        "settings_manual_download" to "官网手动下载",

        // Check / update states
        "checking" to "正在检查更新…",
        "up_to_date" to "已是最新版本",
        "update_available_title" to "发现新版本",
        "update_available_message" to "发现新版本 v{version}（{size}），是否更新？",
        "download_now" to "立即更新",
        "later" to "稍后",
        "retry" to "重试",
        "cancel" to "取消",
        "open_official" to "前往官网下载",
        "manual_download" to "官网手动下载",

        // Download / verify / install states
        "downloading" to "正在下载更新… {percent}%",
        "verifying" to "正在校验安装包…",
        "ready_to_install" to "校验通过，准备安装",
        "install_permission_required" to "需要允许安装未知应用，请授权后重试",
        "awaiting_system_install" to "已交给系统安装器，请在系统弹窗中确认安装",
        "awaiting_market_update" to "已交给应用市场更新，请在系统弹窗中确认更新",
        "installed_pending_restart" to "安装完成，请重新打开应用以使用新版本",
        "manual_opened" to "已打开官网下载页，请下载并安装新版本",

        // Check failures (must never render "已是最新版本")
        "check_failed" to "检查更新失败，请稍后重试",
        "network_error" to "网络连接失败，请检查网络后重试",
        "timeout" to "检查更新超时，请稍后重试",
        "http_error" to "服务器返回异常（HTTP {status}），请稍后重试",
        "http_not_found" to "更新清单不存在（HTTP 404），请稍后重试或前往官网手动下载",
        "manifest_invalid" to "更新清单格式无效，已停止更新",
        "manifest_schema_invalid" to "更新清单内容不符合规范，已停止更新",
        "schema_unsupported" to "更新清单版本不受支持，请升级 APP 或前往官网手动下载",
        "signature_invalid" to "更新清单签名校验失败，已停止更新",
        "app_id_mismatch" to "更新清单与应用不匹配，已停止更新",
        "platform_unsupported" to "当前平台暂无可用更新，请前往官网手动下载",
        "abi_unsupported" to "暂未找到适用于当前设备的更新包，请前往官网手动下载",
        "no_compatible_variant" to "暂未找到适用于当前设备的更新包，请前往官网手动下载",
        "sdk_unsupported" to "当前系统版本过低，暂不支持安装此更新，请前往官网手动下载",
        "api_unsupported" to "当前系统版本过低，暂不支持安装此更新，请前往官网手动下载",
        "channel_not_allowed" to "当前渠道暂无可用更新，可在设置中开启内测渠道或前往官网手动下载",
        "rollout_deferred" to "新版本正在分批推送中，暂未轮到你，请稍后再试",
        "downgrade_blocked" to "当前版本高于服务器版本，不执行降级；如需回退请前往官网手动下载",
        "min_version_blocked" to "当前版本过低，无法直接升级到最新版本，请前往官网下载完整安装包",
        "version_label_mismatch" to "更新清单版本与当前安装版本不一致，已停止更新",

        // Download / verify / install failures
        "wifi_required" to "当前未连接 Wi-Fi，已暂停下载。可在设置中关闭“仅 Wi-Fi 下载”或连接 Wi-Fi 后重试",
        "insufficient_storage" to "存储空间不足，请清理后重试",
        "download_failed" to "下载失败，请检查网络后重试",
        "download_cancelled" to "已取消下载",
        "size_mismatch" to "安装包大小校验失败，已删除临时文件，请重试",
        "sha256_mismatch" to "安装包完整性校验失败，已删除临时文件，请重试",
        "android_package_name_mismatch" to "安装包应用标识不匹配，已停止安装，请前往官网手动下载",
        "android_signing_cert_mismatch" to "安装包签名与当前应用不一致，已停止安装，请前往官网手动下载",
        "android_version_code_mismatch" to "安装包版本码与更新清单不一致，已停止安装，请重试",
        "android_version_name_mismatch" to "安装包版本号与更新清单不一致，已停止安装，请重试",
        "installer_unavailable" to "无法调起系统安装器，请前往官网手动下载",
        "install_cancelled" to "已取消安装，当前版本未更改",

        // Protocol / gateway compatibility
        "gateway_version_too_old" to "电脑端网关版本较旧，请升级电脑端后重试",
        "gateway_version_unavailable" to "无法确认电脑端网关版本，请稍后重试或升级电脑端网关",
        "app_version_too_old" to "手机 APP 版本较旧，请升级手机 APP 后重试",
        "protocol_incompatible" to "协议版本不兼容，请升级电脑端或手机 APP 后重试",
        "protocol_gateway_old" to "协议版本不兼容，电脑端网关版本较旧，请升级电脑端后重试",
        "protocol_app_old" to "协议版本不兼容，手机 APP 版本较旧，请升级手机 APP 后重试",
        "pairing_degraded" to "当前仅支持旧版扫码配对；如需口令配对请升级电脑端网关",
    )

    /** Android 应用侧补充文案键（不改变 72 条基线）。 */
    val APP_EXTRA: Map<String, String> = linkedMapOf(
        "pubkey_pending" to "当前为内部候选版本，尚未内置正式更新公钥，在线检查更新暂不可用；请前往官网手动下载",
        "internal_candidate_tag" to "内部候选（更新公钥待确认）",
        "official_download_hint" to "官网下载页可能尚未上线；如无法打开请稍后重试",
        "browser_open_failed" to "无法打开浏览器，请手动访问官网下载页：{url}",
        "last_check_at" to "上次检查：{time}",
        "never_checked" to "尚未检查更新",
        "auto_check_hint" to "默认每天检查一次；启动后延迟检查，可在下方修改频率",
        "wifi_only_android_hint" to "仅下载更新包时应用此限制；检查更新不受影响",
        "check_in_progress_hint" to "正在检查更新，请稍候…",
        "gateway_compat_info" to "兼容要求：电脑端网关 ≥ v{minGatewayVersion}；协议 app [{appMin},{appMax}] / 网关 [{gwMin},{gwMax}]",
        "channel_label_stable" to "稳定渠道",
        "channel_label_beta" to "内测渠道",
        "size_label" to "大小：{size}",
        "current_version_with_code" to "当前版本：v{currentVersion}（{versionCode}）",
        // Android-only
        "cert_pending" to "安装证书待确认，无法安装，请前往官网手动下载",
        "debug_self_pin" to "测试模式：使用当前调试签名证书校验（仅调试构建）",
        "apk_unparseable" to "安装包解析失败，已停止安装，请前往官网手动下载",
        "storage_unknown" to "未知",
        "unknown_sources_settings_failed" to "无法打开“安装未知应用”设置，请在系统设置中手动授权后返回重试",
        "signature_verification_info" to "清单使用 Ed25519 对原始字节验签（.sig 严格 base64，64 字节）",
        "install_now" to "立即安装",
        "grant_install_permission" to "去授权",
        "download_and_install" to "下载并安装",
        "channel_label" to "渠道：{channel}",
        "compat_title" to "兼容性",
        "downloaded_apk_deleted_hint" to "已删除校验失败的临时安装包，当前版本与数据未改动",
        // 0.3.0 OTA 自动安装
        "settings_install_mode" to "自动安装",
        "install_mode_confirm" to "手动确认",
        "install_mode_auto" to "自动安装",
        "install_mode_confirm_hint" to "下载并校验通过后，点击“立即安装”再交给系统安装器。",
        "install_mode_auto_hint" to "自动检查发现新版后自动下载并调起系统安装器；系统安装器仍需你确认，安装完成后自动重新打开应用（一次防循环）。",
        "install_mode_auto_charging_note" to "系统安装器确认永不省略；未授权“安装未知应用”时仍走权限引导。",
        "auto_install_waiting_system" to "已自动下载并校验通过，等待系统安装器确认安装",
    )

    val APP_EXTRA_KEYS: List<String> = APP_EXTRA.keys.toList()

    private val VAR_RE = Regex("\\{([A-Za-z0-9_]+)\\}")

    /** 与 Node `formatCopy` 一致：key 命中则取模板；未命中把入参当模板；未知占位符原样保留。 */
    fun formatCopy(templateOrKey: String, vars: Map<String, Any?> = emptyMap()): String {
        val template = COPY[templateOrKey] ?: APP_EXTRA[templateOrKey] ?: templateOrKey
        return VAR_RE.replace(template) { m ->
            val k = m.groupValues[1]
            if (vars.containsKey(k) && vars[k] != null) vars[k].toString() else m.value
        }
    }

    fun copy(key: String): String = COPY[key] ?: APP_EXTRA[key] ?: key
}
