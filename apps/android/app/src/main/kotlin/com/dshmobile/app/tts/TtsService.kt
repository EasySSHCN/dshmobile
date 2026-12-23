package com.dshmobile.app.tts

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import com.dshmobile.app.model.TtsSpeechTracker
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

/**
 * 系统 TTS 封装（设计项：系统 TextToSpeech + 中文音色；无中文音色/初始化失败 → 降级仅显示文字，不内置引擎/不自动下载在线音色）。
 *
 *  - 回复朗读三档：关 / 手动点读（默认 manual）/ 自动（由 SettingsStore.ttsReadMode 持久化，阶段 UI 绑定）；
 *  - init()：绑定引擎（AndroidManifest `<queries>` TTS_SERVICE），设置 zh-CN；探测中文音色（engine.voices 中 language=zh）；
 *    无中文音色/缺失数据/初始化失败 → status.available=false，status.error=离线 TTS 不可用：已降级为仅显示文字；
 *  - speak(text, utteranceId)：仅朗读助手回复文本（不落盘、不日志正文）；同一时刻一条（QUEUE_FLUSH），可 stop()；
 *  - 音色/引擎由设备决定（与鸿蒙 Core Speech Kit 差异属白名单）；在 JVM 单测不加载 TTS（Android 运行时 API）。
 */
class TtsService(context: Context) {
    enum class ReadMode { OFF, MANUAL, AUTO }

    data class Status(
        val initialized: Boolean = false,
        val available: Boolean = false,
        val speaking: Boolean = false,
        val language: String = DEFAULT_LANGUAGE,
        val error: String = "",
    ) {
        val readModeDefault: ReadMode get() = ReadMode.MANUAL
    }

    interface Listener {
        fun onStatus(status: Status)
    }

    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val counter = AtomicInteger(0)
    private var engine: TextToSpeech? = null
    private var status = Status()
    private var listener: Listener? = null
    private var pendingReady: ((Boolean) -> Unit)? = null
    private val initLock = Any()
    /** 朗读回调代次守卫：停止/过期/被顶替的旧 onStart/onDone/onError 一律忽略。 */
    private val speech = TtsSpeechTracker()

    fun setListener(l: Listener?) {
        synchronized(initLock) { listener = l }
    }

    fun getStatus(): Status = synchronized(initLock) { status }

    /**
     * 统一向主线程投递“最新状态快照”：不捕获调用时的旧快照，而是在主线程投递时读取当前 status，
     * 避免引擎/控制线程交错时旧快照后到把 UI 覆盖回旧值（停止后界面不刷新/回跳旧态）。
     */
    private fun postStatus() {
        mainHandler.post {
            val pair = synchronized(initLock) { status to listener }
            pair.second?.onStatus(pair.first)
        }
    }

    /** 初始化系统 TTS 并选择中文音色；回调在主线程（true=可用）。重复调用复用现有引擎。 */
    fun init(onReady: (Boolean) -> Unit) {
        synchronized(initLock) {
            if (status.initialized) {
                val ok = status.available
                mainHandler.post { onReady(ok) }
                return
            }
            pendingReady = onReady
        }
        val created = TextToSpeech(appContext) { code ->
            val ready: ((Boolean) -> Unit)?
            if (code != TextToSpeech.SUCCESS) {
                val failedStatus = Status(initialized = true, available = false, error = FALLBACK_MESSAGE)
                val cb = synchronized(initLock) {
                    val p = pendingReady
                    pendingReady = null
                    status = failedStatus
                    p
                }
                postStatus()
                mainHandler.post { cb?.invoke(false) }
                return@TextToSpeech
            }
            var available = false
            var error = ""
            try {
                val t = engine
                if (t == null) {
                    error = FALLBACK_MESSAGE
                } else {
                    var result = t.setLanguage(Locale.SIMPLIFIED_CHINESE)
                    if (result == TextToSpeech.LANG_MISSING_DATA || result == TextToSpeech.LANG_NOT_SUPPORTED) {
                        result = t.setLanguage(Locale.CHINESE)
                    }
                    if (result == TextToSpeech.LANG_MISSING_DATA || result == TextToSpeech.LANG_NOT_SUPPORTED) {
                        error = FALLBACK_MESSAGE
                    } else {
                        // 探测中文音色（不自动下载/不联网安装音色数据）
                        val voices = try {
                            t.voices
                        } catch (_: Exception) {
                            null
                        }
                        val chineseVoice = voices?.firstOrNull { it.locale.language.equals("zh", ignoreCase = true) }
                        if (chineseVoice == null) {
                            error = FALLBACK_MESSAGE
                        } else {
                            try {
                                t.setLanguage(chineseVoice.locale)
                            } catch (_: Exception) {
                            }
                            available = true
                        }
                    }
                }
            } catch (_: Exception) {
                error = FALLBACK_MESSAGE
                available = false
            }
            val newStatus = Status(initialized = true, available = available, speaking = false, error = error)
            val cb = synchronized(initLock) {
                val p = pendingReady
                pendingReady = null
                status = newStatus
                p
            }
            postStatus()
            mainHandler.post { cb?.invoke(available) }
        }
        synchronized(initLock) { engine = created }
        try {
            created.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) = markSpeaking(utteranceId)

                override fun onDone(utteranceId: String?) = markFinished(utteranceId)

                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) = markFinished(utteranceId)

                override fun onError(utteranceId: String?, errorCode: Int) = markFinished(utteranceId)
            })
        } catch (_: Exception) {
        }
    }

    /** 仅当前朗读的 onStart 才把 speaking 置 true；停止后迟到的旧 onStart 忽略，不会把界面翻回朗读态。 */
    private fun markSpeaking(utteranceId: String?) {
        val changed = synchronized(initLock) {
            if (!speech.onStart(utteranceId)) return
            if (!status.speaking) {
                status = status.copy(speaking = true)
                true
            } else false
        }
        if (changed) postStatus()
    }

    /** 仅当前朗读的 onDone/onError 才把 speaking 置 false；过期回调忽略（不覆盖新朗读/停止态）。 */
    private fun markFinished(utteranceId: String?) {
        val changed = synchronized(initLock) {
            if (!speech.onDone(utteranceId)) return
            if (status.speaking) {
                status = status.copy(speaking = false)
                true
            } else false
        }
        if (changed) postStatus()
    }

    /** 朗读助手回复（只读文本；不落盘不打印）。返回是否已提交朗读。 */
    fun speak(text: String, utteranceId: String? = null): Boolean {
        val s = getStatus()
        if (!s.available || text.isBlank()) return false
        val t = synchronized(initLock) { engine } ?: return false
        val id = utteranceId ?: "dsh-tts-${counter.incrementAndGet()}"
        synchronized(initLock) { speech.begin(id) }
        return try {
            val result = t.speak(text, TextToSpeech.QUEUE_FLUSH, null, id)
            if (result == TextToSpeech.SUCCESS) {
                val changed = synchronized(initLock) {
                    // 提交期间可能被 stop()/新朗读顶替：仅仍是当前 id 才置 speaking=true
                    if (speech.isCurrent(id) && !status.speaking) {
                        status = status.copy(speaking = true)
                        true
                    } else false
                }
                if (changed) postStatus()
                true
            } else {
                synchronized(initLock) { if (speech.isCurrent(id)) speech.cancel() }
                false
            }
        } catch (_: Exception) {
            synchronized(initLock) { if (speech.isCurrent(id)) speech.cancel() }
            false
        }
    }

    fun stop() {
        try {
            synchronized(initLock) { engine }?.stop()
        } catch (_: Exception) {
        }
        val changed = synchronized(initLock) {
            speech.cancel()
            if (status.speaking) {
                status = status.copy(speaking = false)
                true
            } else false
        }
        if (changed) postStatus()
    }

    /** 释放引擎（Activity 销毁/退出时调用；之后可重新 init）。 */
    fun shutdown() {
        val old: TextToSpeech? = synchronized(initLock) {
            val e = engine
            engine = null
            speech.cancel()
            status = Status()
            e
        }
        try {
            old?.stop()
            old?.shutdown()
        } catch (_: Exception) {
        }
    }

    companion object {
        const val DEFAULT_LANGUAGE = "zh-CN"
        /** 无中文音色/初始化失败时的降级文案（Android 方案 §7 / 0.2.1 对齐；阶段 UI 以此为准）。 */
        const val FALLBACK_MESSAGE = "离线 TTS 不可用：已降级为仅显示文字"
    }
}
