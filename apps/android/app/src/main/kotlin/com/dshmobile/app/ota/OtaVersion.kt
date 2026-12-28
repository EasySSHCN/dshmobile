package com.dshmobile.app.ota

/**
 * 严格三段数值版本（MAJOR.MINOR.PATCH，无前导零、无预发布/构建后缀），与 p57 `version.mjs` 对齐。
 */
object OtaVersion {
    private val VERSION_RE = Regex("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$")
    private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991L

    fun isValidVersion(value: String?): Boolean {
        if (value == null || !VERSION_RE.matches(value)) return false
        val parts = value.split('.')
        return parts.all { p ->
            val n = p.toLongOrNull() ?: return false
            n in 0..MAX_SAFE_INTEGER
        }
    }

    fun parseVersion(value: String?): LongArray? {
        if (!isValidVersion(value)) return null
        val parts = value!!.split('.')
        return longArrayOf(parts[0].toLong(), parts[1].toLong(), parts[2].toLong())
    }

    /** 非法版本抛 IllegalArgumentException（对齐 Node compareVersions 抛 RangeError）。 */
    fun compareVersions(a: String, b: String): Int {
        val pa = parseVersion(a) ?: throw IllegalArgumentException("invalid version: $a")
        val pb = parseVersion(b) ?: throw IllegalArgumentException("invalid version: $b")
        for (i in 0..2) {
            if (pa[i] < pb[i]) return -1
            if (pa[i] > pb[i]) return 1
        }
        return 0
    }

    fun isValidVersionCode(value: Long?): Boolean = value != null && value in 1..OtaConstants.MAX_VERSION_CODE
}
