package com.dshmobile.app.ota

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import androidx.core.content.FileProvider
import com.dshmobile.app.settings.SettingsStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

/**
 * Android OTA 平台实现：
 * - 网络：OkHttp（见 `OtaHttp`：仅 https，清单/签名 `Cache-Control: no-cache`、客户端无 Cache、不跟随重定向；
 *   超时 → TIMEOUT；断网/IO → NETWORK_ERROR；HTTP 404 → HTTP_NOT_FOUND；其它非 200 → HTTP_ERROR）。
 * - 下载：应用私有 `filesDir/ota/ota-update.apk.part` 流式写入 → 校验 size/SHA-256 → 重命名为
 *   `ota-update.apk`；取消/失败/空间不足清理 `.part`；不触碰当前已安装版本与数据。
 * - 安装：PackageManager.getPackageArchiveInfo 取包名/versionCode/versionName/签名证书 SHA-256；
 *   canRequestPackageInstalls() → Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES；FileProvider
 *   （authority `${applicationId}.fileprovider`，仅暴露 filesDir/ota/）→ ACTION_VIEW +
 *   application/vnd.android.package-archive + FLAG_GRANT_READ_URI_PERMISSION → 系统安装器确认。
 *   不静默安装（不调用系统静默安装 API）、不强制重启。
 */
class AndroidOtaPlatform(
    context: Context,
    private val settingsStore: SettingsStore,
    private val manifestUrl: String = OtaConstants.MANIFEST_URL,
    private val sigUrl: String = OtaConstants.MANIFEST_SIG_URL,
    private val apiClient: OkHttpClient = defaultApiClient(),
    private val downloadClient: OkHttpClient = defaultDownloadClient(),
) : OtaPlatform {
    private val appContext: Context = context.applicationContext

    override suspend fun loadPrefs(): OtaPrefs = settingsStore.otaSnapshot()
    override suspend fun saveAutoCheck(value: String) { settingsStore.setOtaAutoCheck(value) }
    override suspend fun saveWifiOnly(value: Boolean) { settingsStore.setOtaWifiOnly(value) }
    override suspend fun saveBetaChannel(value: Boolean) { settingsStore.setOtaBetaChannel(value) }
    override suspend fun saveLastCheckAt(ms: Long) { settingsStore.setOtaLastCheckAt(ms) }
    override suspend fun saveInstallId(id: String) { settingsStore.setOtaInstallId(id) }
    override suspend fun saveInstallMode(value: String) { settingsStore.setOtaInstallMode(value) }
    override suspend fun savePendingInstallVersionCode(code: Long) { settingsStore.setOtaPendingInstallVersionCode(code) }
    override suspend fun saveRelaunchGuardVersionCode(code: Long) { settingsStore.setOtaRelaunchGuardVersionCode(code) }

    override fun deviceInfo(): OtaDeviceInfo {
        val pm = appContext.packageManager
        return try {
            val pi = pm.getPackageInfo(appContext.packageName, 0)
            val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "arm64-v8a"
            OtaDeviceInfo(
                appId = appContext.packageName,
                versionName = pi.versionName ?: OtaConstants.BASELINE_ANDROID_VERSION,
                versionCode = if (Build.VERSION.SDK_INT >= 28) pi.longVersionCode else pi.versionCode.toLong(),
                abi = abi,
                minSdk = Build.VERSION.SDK_INT,
            )
        } catch (_: Exception) {
            OtaDeviceInfo(appId = appContext.packageName)
        }
    }

    private fun signerSha256(pi: android.content.pm.PackageInfo): String? {
        return try {
            val info = if (Build.VERSION.SDK_INT >= 28) pi.signingInfo else null
            val signers = info?.apkContentsSigners
            if (signers != null && signers.size == 1) {
                OtaCrypto.hexEncode(MessageDigest.getInstance("SHA-256").digest(signers[0].toByteArray()))
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    override fun currentAppCertSha256(): String? {
        return try {
            val pm = appContext.packageManager
            val pi = if (Build.VERSION.SDK_INT >= 28) {
                pm.getPackageInfo(appContext.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(appContext.packageName, PackageManager.GET_SIGNATURES)
            }
            signerSha256(pi)
        } catch (_: Exception) {
            null
        }
    }

    override fun networkType(): String {
        val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return "other"
        val caps = cm.getNetworkCapabilities(cm.activeNetwork ?: return "none") ?: return "none"
        if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
    }

    // ------------------------------------------------------------------ network

    override suspend fun fetchManifest(): OtaFetchResult = withContext(Dispatchers.IO) {
        val manifest = when (val r = OtaHttp.getBytesLimited(apiClient, manifestUrl, OtaConstants.MAX_MANIFEST_BYTES)) {
            is OtaHttpOutcome.Failure -> return@withContext OtaFetchResult.Failure(r.result)
            is OtaHttpOutcome.Ok -> r.bytes
        }
        val sigBytes = when (val r = OtaHttp.getBytesLimited(apiClient, sigUrl, OtaConstants.MAX_SIGNATURE_BYTES)) {
            is OtaHttpOutcome.Failure -> return@withContext OtaFetchResult.Failure(r.result)
            is OtaHttpOutcome.Ok -> r.bytes
        }
        val sig = OtaCrypto.decodeUtf8Strict(sigBytes)
            ?: return@withContext OtaFetchResult.Failure(OtaRules.checkFailure("SIGNATURE_ENCODING_INVALID"))
        OtaFetchResult.Ok(manifest, sig)
    }

    private fun otaDir(): File = File(appContext.filesDir, OtaConstants.OTA_SUBDIR)

    override suspend fun downloadApk(variant: OtaVariant, onProgress: (Int) -> Unit, isCancelled: () -> Boolean): OtaDownloadOutcome = withContext(Dispatchers.IO) {
        val dir = otaDir()
        if (!dir.exists() && !dir.mkdirs()) return@withContext OtaDownloadOutcome.Failure("DOWNLOAD_FAILED")
        val part = File(dir, "ota-update.apk.part")
        val target = File(dir, "ota-update.apk")
        try {
            val stat = StatFs(dir.absolutePath)
            if (stat.availableBytes < variant.size + 1024L * 1024L) {
                return@withContext OtaDownloadOutcome.Failure("INSUFFICIENT_STORAGE")
            }
        } catch (_: Exception) {
            // StatFs 不可用时不阻塞下载；空间不足会在写入时以 IO 异常暴露。
        }
        val outcome = OtaHttp.downloadToFile(
            client = downloadClient, url = variant.url, expectedSize = variant.size,
            part = part, target = target, onProgress = onProgress, isCancelled = isCancelled,
        )
        if (outcome is OtaDownloadOutcome.Failure && outcome.reason == "DOWNLOAD_FAILED") {
            val usable = try {
                dir.usableSpace
            } catch (_: Exception) {
                Long.MAX_VALUE
            }
            if (usable < variant.size) return@withContext OtaDownloadOutcome.Failure("INSUFFICIENT_STORAGE")
        }
        outcome
    }

    // ------------------------------------------------------------------ APK inspection / install

    override fun inspectApk(filePath: String): OtaApkArchiveInfo {
        val pm = appContext.packageManager
        val flags = PackageManager.GET_SIGNING_CERTIFICATES
        val pkg = try {
            pm.getPackageArchiveInfo(filePath, flags)
        } catch (_: Exception) {
            null
        } ?: return OtaApkArchiveInfo("", 0, "", null, parseError = true)
        val versionCode = if (Build.VERSION.SDK_INT >= 28) pkg.longVersionCode else pkg.versionCode.toLong()
        return OtaApkArchiveInfo(
            packageName = pkg.packageName ?: "",
            versionCode = versionCode,
            versionName = pkg.versionName ?: "",
            signingCertSha256 = signerSha256(pkg),
            parseError = false,
        )
    }

    override fun deleteApk(filePath: String) {
        try {
            val f = File(filePath)
            if (f.exists() && f.parentFile?.canonicalPath == otaDir().canonicalPath) f.delete()
        } catch (_: Exception) {
        }
    }

    override fun canRequestPackageInstalls(): Boolean {
        return try {
            appContext.packageManager.canRequestPackageInstalls()
        } catch (_: Exception) {
            false
        }
    }

    override fun openUnknownSourcesSettings(): Boolean {
        val intents = listOf(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + appContext.packageName)),
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + appContext.packageName)),
        )
        for (intent in intents) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                appContext.startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
            } catch (_: Exception) {
            }
        }
        return false
    }

    override fun openSystemInstaller(apkPath: String): Boolean {
        val file = File(apkPath)
        if (!file.exists()) return false
        return try {
            val uri = FileProvider.getUriForFile(appContext, appContext.packageName + OtaConstants.FILE_PROVIDER_AUTHORITY_SUFFIX, file)
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, OtaConstants.APK_MIME_TYPE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            intent.clipData = ClipData.newRawUri("ota-apk", uri)
            appContext.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    /** auto 档安装成功后自动打开自身 launcher（一次防循环由 OtaManager 持久化标记保证）。 */
    override fun relaunchSelf(): Boolean {
        return try {
            val intent = appContext.packageManager.getLaunchIntentForPackage(appContext.packageName) ?: return false
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun openOfficialDownloadPage(): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(OtaConstants.OFFICIAL_DOWNLOAD_PAGE_URL))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    override fun nowMs(): Long = System.currentTimeMillis()

    companion object {
        fun defaultApiClient(): OkHttpClient = OkHttpClient.Builder()
            .cache(null)
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(15, TimeUnit.SECONDS)
            .writeTimeout(15, TimeUnit.SECONDS)
            .callTimeout(60, TimeUnit.SECONDS)
            .build()

        fun defaultDownloadClient(): OkHttpClient = OkHttpClient.Builder()
            .cache(null)
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .writeTimeout(30, TimeUnit.SECONDS)
            .callTimeout(0, TimeUnit.SECONDS)
            .build()
    }
}
