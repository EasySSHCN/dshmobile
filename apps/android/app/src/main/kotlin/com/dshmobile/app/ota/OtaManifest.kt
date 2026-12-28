package com.dshmobile.app.ota

import com.dshmobile.core.json.JsonArray
import com.dshmobile.core.json.JsonNumber
import com.dshmobile.core.json.JsonObject
import com.dshmobile.core.json.JsonString
import com.dshmobile.core.json.JsonValue
import java.time.LocalDateTime

data class OtaSchemaError(val code: String, val path: String, val message: String)

/** protocolRange 的两个闭区间（app / gateway）。 */
data class OtaProtocolWindow(val app: List<Int>, val gateway: List<Int>)

data class OtaVariant(
    val version: String,
    val versionCode: Long,
    val url: String,
    val sha256: String,
    val size: Long,
    val abi: String,
    val channel: String,
    val minVersion: String,
    val notes: String,
    val publishedAt: String,
    val rolloutPercent: Int,
    val minGatewayVersion: String,
    val protocolRange: OtaProtocolWindow,
    val minSdk: Int? = null,
    val api: Int? = null,
)

data class OtaPlatformEntry(val appId: String, val variants: List<OtaVariant>)

data class OtaManifest(
    val schema: String,
    val generatedAt: String,
    val platforms: Map<String, OtaPlatformEntry>,
)

data class OtaSchemaResult(val ok: Boolean, val errors: List<OtaSchemaError>)

data class OtaValidateOptions(
    val expectedAppId: String? = null,
    val expectedAppIds: Map<String, String> = emptyMap(),
    val requirePlatforms: List<String> = emptyList(),
)

/**
 * OTA 清单 schema 严格校验（逐条对齐 p57 `ota/lib/manifest.mjs`）：
 * 根/平台/变体严格键集、版本/版本码/URL/sha256/size/ABI/SDK/渠道/notes/时间戳/灰度/网关版本/协议窗口、
 * 同 (abi, channel) 分组的 versionCode/version 唯一与单调性。
 */
object OtaManifestValidator {
    private val ROOT_KEYS = listOf("schema", "generatedAt", "platforms")
    private val PLATFORM_KEYS = listOf("appId", "variants")
    private val COMMON_VARIANT_KEYS = listOf(
        "version", "versionCode", "url", "sha256", "size", "abi", "channel", "minVersion",
        "notes", "publishedAt", "rolloutPercent", "minGatewayVersion", "protocolRange",
    )
    private const val MAX_PACKAGE_SIZE = 8L * 1024L * 1024L * 1024L
    private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991L
    private val APP_ID_RE = Regex("^[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+$")
    private val SHA256_RE = Regex("^[0-9a-f]{64}$")
    private val TIMESTAMP_RE = Regex("^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(?:\\.(\\d{1,3}))?Z$")
    private val URL_REST_RE = Regex("^[A-Za-z0-9][A-Za-z0-9._/-]*$")
    private val URL_BASE_RE = Regex("^[A-Za-z0-9][A-Za-z0-9._-]*$")
    private val NOTES_CTRL_RE = Regex("[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F]")

    fun isPlainObject(value: JsonValue?): Boolean = value is JsonObject

    /** 协议窗口单区间校验（1..64，min<=max，跨度<=16）。 */
    fun isValidRangeList(range: List<Int>?): Boolean {
        if (range == null || range.size != 2) return false
        val min = range[0].toLong()
        val max = range[1].toLong()
        return min >= 1 && max <= OtaConstants.MAX_PROTOCOL_VERSION && min <= max &&
            max - min <= OtaConstants.PROTOCOL_RANGE_MAX_SPAN
    }

    fun isValidProtocolWindow(window: OtaProtocolWindow?): Boolean =
        window != null && isValidRangeList(window.app) && isValidRangeList(window.gateway)

    /** JS Number 语义下的安全整数（JSON 2 与 2.0 等价；类型不对/非整数/超安全范围返回 null）。 */
    fun jsonNumberAsDouble(value: JsonValue?): Double? {
        val raw = (value as? JsonNumber)?.raw ?: return null
        val d = raw.toDoubleOrNull() ?: return null
        return if (d.isFinite()) d else null
    }

    fun jsonSafeLong(value: JsonValue?): Long? {
        val d = jsonNumberAsDouble(value) ?: return null
        if (d != Math.floor(d) || Math.abs(d) > MAX_SAFE_INTEGER.toDouble()) return null
        return d.toLong()
    }

    private fun err(errors: MutableList<OtaSchemaError>, code: String, path: String, message: String) {
        errors.add(OtaSchemaError(code, path, message))
    }

    private fun child(path: String, key: String): String = if (path.isEmpty()) key else "$path.$key"

    private fun checkExactKeys(
        obj: JsonObject,
        allowed: List<String>,
        required: List<String>,
        path: String,
        errors: MutableList<OtaSchemaError>,
    ) {
        for (key in obj.keys) {
            if (key !in allowed) err(errors, "unknown_field", child(path, key), "unknown field \"$key\"")
        }
        for (key in required) {
            if (!obj.has(key)) err(errors, "missing_field", child(path, key), "missing required field \"$key\"")
        }
    }

    fun isValidTimestamp(value: JsonValue?): Boolean {
        val text = (value as? JsonString)?.value ?: return false
        val m = TIMESTAMP_RE.matchEntire(text) ?: return false
        val g = m.groupValues
        val year = g[1].toInt()
        val month = g[2].toInt()
        val day = g[3].toInt()
        val hour = g[4].toInt()
        val minute = g[5].toInt()
        val second = g[6].toInt()
        val ms = if (g[7].isEmpty()) 0 else g[7].padEnd(3, '0').toInt()
        if (month < 1 || month > 12 || day < 1 || day > 31) return false
        if (hour > 23 || minute > 59 || second > 59) return false
        // JS `Date.UTC(year, ...)` 会把 0..99 映射到 1900..1999，往返比较失败。
        if (year < 100) return false
        return try {
            LocalDateTime.of(year, month, day, hour, minute, second, ms * 1_000_000)
            true
        } catch (_: Exception) {
            false
        }
    }

    fun isValidAppId(value: JsonValue?): Boolean {
        val text = (value as? JsonString)?.value ?: return false
        return text.length <= 128 && APP_ID_RE.matches(text)
    }

    /** 返回 null 表示合法，否则返回错误描述（对齐 Node validateVariantUrl 返回值）。 */
    fun validateVariantUrl(platform: String, url: String?): String? {
        if (url == null) return "url must be a string"
        if (url.length > 512) return "url length invalid"
        if (!url.startsWith(OtaConstants.VARIANT_URL_PREFIX)) return "url must start with ${OtaConstants.VARIANT_URL_PREFIX}"
        val rest = url.substring(OtaConstants.VARIANT_URL_PREFIX.length)
        if (rest.length < 5) return "url length invalid"
        if (rest.contains("..") || rest.contains("//") || rest.endsWith("/")) return "url path traversal/invalid"
        if (!URL_REST_RE.matches(rest)) return "url path contains invalid characters"
        val segments = rest.split("/")
        if (segments.any { it.isEmpty() || it == "." || it == ".." }) return "url path segment invalid"
        if (segments[0] != platform) return "url must be under files/$platform/"
        val base = segments.last()
        if (base == "manifest.json" || base == "manifest.json.sig") return "variant url cannot point at manifest"
        val expectedExt = if (platform == "android") ".apk" else ".hap"
        if (!base.endsWith(expectedExt)) return "url must end with $expectedExt"
        if (!URL_BASE_RE.matches(base)) return "url basename invalid"
        return null
    }

    private fun validateProtocolRange(value: JsonValue?, path: String, errors: MutableList<OtaSchemaError>) {
        if (value !is JsonObject) {
            err(errors, "protocol_range_invalid", path, "protocolRange must be an object with app/gateway")
            return
        }
        checkExactKeys(value, OtaConstants.PROTOCOL_RANGE_KEYS, OtaConstants.PROTOCOL_RANGE_KEYS, path, errors)
        for (key in OtaConstants.PROTOCOL_RANGE_KEYS) {
            if (!value.has(key)) continue
            val range = value[key]
            val rangePath = "$path.$key"
            if (range !is JsonArray || range.items.size != 2) {
                err(errors, "protocol_range_invalid", rangePath, "range must be [min, max]")
                continue
            }
            val min = jsonSafeLong(range.items[0])
            val max = jsonSafeLong(range.items[1])
            if (min == null || max == null) {
                err(errors, "protocol_range_invalid", rangePath, "range bounds must be integers")
                continue
            }
            if (min < 1 || max > OtaConstants.MAX_PROTOCOL_VERSION) {
                err(errors, "protocol_range_invalid", rangePath, "bounds must be within 1..${OtaConstants.MAX_PROTOCOL_VERSION}")
                continue
            }
            if (min > max) {
                err(errors, "protocol_range_invalid", rangePath, "min must be <= max")
                continue
            }
            if (max - min > OtaConstants.PROTOCOL_RANGE_MAX_SPAN) {
                err(errors, "protocol_range_invalid", rangePath, "range span must be <= ${OtaConstants.PROTOCOL_RANGE_MAX_SPAN}")
            }
        }
    }

    private fun validateVariant(platform: String, variant: JsonValue?, index: Int, errors: MutableList<OtaSchemaError>) {
        val path = "platforms.$platform.variants[$index]"
        if (variant !is JsonObject) {
            err(errors, "variant_not_object", path, "variant must be an object")
            return
        }
        val sdkField = OtaConstants.SDK_FIELD_BY_PLATFORM.getValue(platform)
        val allowed = COMMON_VARIANT_KEYS + sdkField
        checkExactKeys(variant, allowed, allowed, path, errors)

        val version = variant["version"]
        if (variant.has("version") && !(version is JsonString && OtaVersion.isValidVersion(version.value))) {
            err(errors, "version_invalid", "$path.version", "version must be MAJOR.MINOR.PATCH without leading zeros")
        }
        if (variant.has("versionCode") && !OtaVersion.isValidVersionCode(jsonSafeLong(variant["versionCode"]))) {
            err(errors, "version_code_invalid", "$path.versionCode", "versionCode must be an integer in 1..${OtaConstants.MAX_VERSION_CODE}")
        }
        if (variant.has("url")) {
            val url = (variant["url"] as? JsonString)?.value
            val urlError = validateVariantUrl(platform, url)
            if (urlError != null) err(errors, "url_invalid", "$path.url", urlError)
        }
        if (variant.has("sha256")) {
            val sha = (variant["sha256"] as? JsonString)?.value
            if (sha == null || !SHA256_RE.matches(sha)) err(errors, "sha256_invalid", "$path.sha256", "sha256 must be 64 lowercase hex characters")
        }
        if (variant.has("size")) {
            val size = jsonSafeLong(variant["size"])
            if (size == null || size <= 0 || size > MAX_PACKAGE_SIZE) err(errors, "size_invalid", "$path.size", "size must be a positive safe integer")
        }
        if (variant.has("abi")) {
            val abi = (variant["abi"] as? JsonString)?.value
            if (abi == null || abi !in OtaConstants.ABI_BY_PLATFORM.getValue(platform)) {
                err(errors, "abi_invalid", "$path.abi", "abi must be one of ${OtaConstants.ABI_BY_PLATFORM.getValue(platform).joinToString(", ")}")
            }
        }
        if (variant.has(sdkField)) {
            val v = jsonSafeLong(variant[sdkField])
            if (v == null || v < 1 || v > 100000) {
                err(errors, if (sdkField == "minSdk") "min_sdk_invalid" else "api_invalid", "$path.$sdkField", "$sdkField must be a positive integer")
            }
        }
        if (variant.has("channel")) {
            val ch = (variant["channel"] as? JsonString)?.value
            if (ch == null || ch !in OtaConstants.CHANNELS) err(errors, "channel_invalid", "$path.channel", "channel must be one of ${OtaConstants.CHANNELS.joinToString(", ")}")
        }
        if (variant.has("minVersion")) {
            val mv = variant["minVersion"]
            if (!(mv is JsonString && OtaVersion.isValidVersion(mv.value))) err(errors, "min_version_invalid", "$path.minVersion", "minVersion must be MAJOR.MINOR.PATCH")
        }
        if (variant.has("notes")) {
            val notes = (variant["notes"] as? JsonString)?.value
            if (notes == null || notes.trim().isEmpty() || notes.length > OtaConstants.MAX_NOTES_LENGTH) {
                err(errors, "notes_invalid", "$path.notes", "notes must be a non-empty string of at most ${OtaConstants.MAX_NOTES_LENGTH} chars")
            } else if (NOTES_CTRL_RE.containsMatchIn(notes)) {
                err(errors, "notes_invalid", "$path.notes", "notes contains disallowed control characters")
            }
        }
        if (variant.has("publishedAt") && !isValidTimestamp(variant["publishedAt"])) {
            err(errors, "timestamp_invalid", "$path.publishedAt", "publishedAt must be an ISO-8601 UTC timestamp ending in Z")
        }
        if (variant.has("rolloutPercent")) {
            val p = jsonSafeLong(variant["rolloutPercent"])
            if (p == null || p < OtaConstants.MIN_ROLLOUT_PERCENT || p > OtaConstants.MAX_ROLLOUT_PERCENT) {
                err(errors, "rollout_invalid", "$path.rolloutPercent", "rolloutPercent must be an integer in ${OtaConstants.MIN_ROLLOUT_PERCENT}..${OtaConstants.MAX_ROLLOUT_PERCENT}")
            }
        }
        if (variant.has("minGatewayVersion")) {
            val mg = variant["minGatewayVersion"]
            if (!(mg is JsonString && OtaVersion.isValidVersion(mg.value))) err(errors, "min_gateway_version_invalid", "$path.minGatewayVersion", "minGatewayVersion must be MAJOR.MINOR.PATCH")
        }
        if (variant.has("protocolRange")) validateProtocolRange(variant["protocolRange"], "$path.protocolRange", errors)
    }

    fun validateManifest(manifest: JsonValue?, options: OtaValidateOptions = OtaValidateOptions()): OtaSchemaResult {
        val errors = ArrayList<OtaSchemaError>()
        if (manifest !is JsonObject) {
            err(errors, "manifest_not_object", "", "manifest must be a JSON object")
            return OtaSchemaResult(false, errors)
        }
        checkExactKeys(manifest, ROOT_KEYS, ROOT_KEYS, "", errors)
        if (manifest.has("schema") && (manifest["schema"] as? JsonString)?.value != OtaConstants.SCHEMA_ID) {
            err(errors, "schema_unsupported", "schema", "schema must be \"${OtaConstants.SCHEMA_ID}\"")
        }
        if (manifest.has("generatedAt") && !isValidTimestamp(manifest["generatedAt"])) {
            err(errors, "timestamp_invalid", "generatedAt", "generatedAt must be an ISO-8601 UTC timestamp ending in Z")
        }
        val platforms = manifest["platforms"]
        if (!manifest.has("platforms") || platforms !is JsonObject) {
            if (manifest.has("platforms")) err(errors, "platforms_invalid", "platforms", "platforms must be an object")
            return OtaSchemaResult(false, errors)
        }
        checkExactKeys(platforms, OtaConstants.PLATFORMS, OtaConstants.PLATFORMS, "platforms", errors)

        for (platform in OtaConstants.PLATFORMS) {
            if (!platforms.has(platform)) continue
            val p = platforms[platform]
            val ppath = "platforms.$platform"
            if (p !is JsonObject) {
                err(errors, "platform_invalid", ppath, "platform entry must be an object")
                continue
            }
            checkExactKeys(p, PLATFORM_KEYS, PLATFORM_KEYS, ppath, errors)
            if (p.has("appId") && !isValidAppId(p["appId"])) {
                err(errors, "app_id_invalid", "$ppath.appId", "appId must be a dotted application identifier")
            }
            if (!p.has("variants")) continue
            val variants = p["variants"]
            if (variants !is JsonArray) {
                err(errors, "variants_not_array", "$ppath.variants", "variants must be an array")
                continue
            }
            variants.items.forEachIndexed { index, variant -> validateVariant(platform, variant, index, errors) }
            if (platform in options.requirePlatforms && variants.items.isEmpty()) {
                err(errors, "variants_empty", "$ppath.variants", "platform $platform must have at least one variant")
            }
            // 唯一性 + 每个 (abi, channel) 分组内 version 随 versionCode 严格递增。
            val groups = LinkedHashMap<String, MutableList<JsonValue>>()
            for (variant in variants.items) {
                if (variant !is JsonObject) continue
                val abi = (variant["abi"] as? JsonString)?.value ?: continue
                val channel = (variant["channel"] as? JsonString)?.value ?: continue
                groups.getOrPut("$abi|$channel") { ArrayList() }.add(variant)
            }
            for ((key, list) in groups) {
                val seenCodes = HashSet<Double>()
                val seenVersions = HashSet<String>()
                for (vj in list) {
                    val v = vj as JsonObject
                    val codeNum = jsonNumberAsDouble(v["versionCode"])
                    val verStr = (v["version"] as? JsonString)?.value
                    if (codeNum == null || verStr == null) continue
                    if (!seenCodes.add(codeNum) || !seenVersions.add(verStr)) {
                        err(errors, "duplicate_variant", "$ppath.variants", "duplicate version/versionCode in group $key")
                    }
                }
                val ordered = list.filterIsInstance<JsonObject>().sortedBy { jsonNumberAsDouble(it["versionCode"]) ?: 0.0 }
                for (i in 1 until ordered.size) {
                    val prev = ordered[i - 1]
                    val cur = ordered[i]
                    val pv = (prev["version"] as? JsonString)?.value
                    val cv = (cur["version"] as? JsonString)?.value
                    if (pv != null && cv != null && OtaVersion.isValidVersion(pv) && OtaVersion.isValidVersion(cv) &&
                        OtaVersion.compareVersions(cv, pv) <= 0
                    ) {
                        err(errors, "variant_version_order", "$ppath.variants", "group $key: version must strictly increase with versionCode")
                    }
                }
            }
        }

        options.expectedAppId?.let { expected ->
            for (platform in OtaConstants.PLATFORMS) {
                val p = platforms[platform] as? JsonObject ?: continue
                val appId = (p["appId"] as? JsonString)?.value ?: continue
                if (appId != expected) err(errors, "app_id_mismatch", "platforms.$platform.appId", "appId must be $expected")
            }
        }
        for (platform in OtaConstants.PLATFORMS) {
            val expected = options.expectedAppIds[platform] ?: continue
            val p = platforms[platform] as? JsonObject ?: continue
            val appId = (p["appId"] as? JsonString)?.value ?: continue
            if (appId != expected) err(errors, "app_id_mismatch", "platforms.$platform.appId", "appId must be $expected")
        }
        return OtaSchemaResult(errors.isEmpty(), errors)
    }

    /** 已通过校验的 JSON → 强类型模型（未通过校验时调用方不应调用；字段缺失抛异常）。 */
    fun parseManifest(manifest: JsonValue): OtaManifest {
        require(manifest is JsonObject) { "manifest must be an object" }
        val platformsJson = manifest["platforms"] as? JsonObject ?: throw IllegalArgumentException("platforms missing")
        val platforms = LinkedHashMap<String, OtaPlatformEntry>()
        for ((platform, entryValue) in platformsJson.fields) {
            val entry = entryValue as? JsonObject ?: throw IllegalArgumentException("platform entry invalid")
            val appId = (entry["appId"] as? JsonString)?.value ?: throw IllegalArgumentException("appId missing")
            val variantsJson = entry["variants"] as? JsonArray ?: throw IllegalArgumentException("variants missing")
            val variants = variantsJson.items.map { parseVariant(platform, it) }
            platforms[platform] = OtaPlatformEntry(appId, variants)
        }
        return OtaManifest(
            schema = (manifest["schema"] as? JsonString)?.value ?: "",
            generatedAt = (manifest["generatedAt"] as? JsonString)?.value ?: "",
            platforms = platforms,
        )
    }

    private fun parseIntRange(value: JsonValue?, path: String): List<Int> {
        val arr = value as? JsonArray ?: throw IllegalArgumentException("$path must be an array")
        require(arr.items.size == 2) { "$path must have two bounds" }
        return arr.items.map {
            val l = jsonSafeLong(it) ?: throw IllegalArgumentException("$path bounds must be integers")
            l.toInt()
        }
    }

    private fun parseVariant(platform: String, value: JsonValue): OtaVariant {
        val v = value as? JsonObject ?: throw IllegalArgumentException("variant must be an object")
        fun str(key: String): String = (v[key] as? JsonString)?.value ?: throw IllegalArgumentException("$key missing")
        fun long(key: String): Long = jsonSafeLong(v[key]) ?: throw IllegalArgumentException("$key invalid")
        val range = v["protocolRange"] as? JsonObject ?: throw IllegalArgumentException("protocolRange missing")
        val sdkField = OtaConstants.SDK_FIELD_BY_PLATFORM.getValue(platform)
        val sdkValue = long(sdkField).toInt()
        return OtaVariant(
            version = str("version"),
            versionCode = long("versionCode"),
            url = str("url"),
            sha256 = str("sha256"),
            size = long("size"),
            abi = str("abi"),
            channel = str("channel"),
            minVersion = str("minVersion"),
            notes = str("notes"),
            publishedAt = str("publishedAt"),
            rolloutPercent = long("rolloutPercent").toInt(),
            minGatewayVersion = str("minGatewayVersion"),
            protocolRange = OtaProtocolWindow(
                app = parseIntRange(range["app"], "protocolRange.app"),
                gateway = parseIntRange(range["gateway"], "protocolRange.gateway"),
            ),
            minSdk = if (sdkField == "minSdk") sdkValue else null,
            api = if (sdkField == "api") sdkValue else null,
        )
    }
}
