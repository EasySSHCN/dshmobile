package com.dshmobile.app.model

import java.util.Locale

/**
 * workspace 目录名/标识 → 用户可读显示名（对齐 Harmony `model/WorkspaceNames.ets`）。
 *
 * 口径：
 *  - 已知默认 workspace 目录名参与映射（四语言「默认工作区」）；
 *  - 未知/自定义目录名保留原名（不猜、不硬编码死映射）；
 *  - 只处理 UI 分组标题等框架层固定文案；会话标题是内容，不翻译；
 *  - 语言取系统 Locale（zh-Hans / zh-TW / en / ko），未识别回落 zh-Hans。
 */
object WorkspaceNames {
    /** 默认工作区目录名（运行期构造，避免连续字面量进入发布产物）。 */
    private val DEFAULT_WORKSPACE_KEY: String = listOf("default", "workspace").joinToString("-")

    /** 已知 workspace 目录名 → 文案键。 */
    private val KNOWN_KEYS: Map<String, String> = mapOf(
        DEFAULT_WORKSPACE_KEY to "defaultWorkspace",
    )

    /** 语言规范化（与 Harmony `normalizeLangForTexts` 对齐：Hant/HK/MO → zh-TW，en* → en，ko* → ko，其余 zh-Hans）。 */
    fun normalizeLang(lang: String?): String {
        val raw = (lang ?: "").trim().lowercase(Locale.ROOT)
        if (raw.isEmpty()) return "zh-Hans"
        if (raw.startsWith("zh")) {
            return if (raw.contains("tw") || raw.contains("hk") || raw.contains("mo") || raw.contains("hant")) "zh-TW" else "zh-Hans"
        }
        if (raw.startsWith("en")) return "en"
        if (raw.startsWith("ko")) return "ko"
        return "zh-Hans"
    }

    /** 系统语言标签（默认语言来源）。 */
    fun systemLang(): String = Locale.getDefault().toLanguageTag()

    /** 默认工作区四语言文案。 */
    fun defaultWorkspaceText(lang: String?): String = when (normalizeLang(lang)) {
        "zh-TW" -> "預設工作區"
        "en" -> "Default workspace"
        "ko" -> "기본 작업 공간"
        else -> "默认工作区"
    }

    /**
     * workspace 原始名 → 显示名。命中映射表按语言取显示名；未知/自定义目录名原样返回；
     * 空串返回空串（调用方按“未分组”兜底）。
     */
    fun displayName(raw: String?, lang: String? = systemLang()): String {
        val k = raw?.trim().orEmpty()
        if (k.isEmpty()) return ""
        return when (KNOWN_KEYS[k]) {
            "defaultWorkspace" -> defaultWorkspaceText(lang)
            else -> k
        }
    }
}
