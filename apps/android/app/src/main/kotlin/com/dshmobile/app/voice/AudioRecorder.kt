package com.dshmobile.app.voice

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import com.dshmobile.app.model.VoiceSend
import com.dshmobile.app.model.WavEncoder
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android 录音控制器（对齐 Harmony VoiceRecorder / 0.2.1 设计对齐 §1.4）：
 *  - AudioRecord：16kHz / 单声道 / PCM16，MIC 源；独立线程读取，每块深拷贝累积到内存（不落盘）；
 *  - 墙钟 60s 或累计 1,920,000B 任一到达 → onAutoStop 只通知一次（页面据此进入转写或取消丢弃）；
 *  - 松手 stop() → onRecorded(pcm, durationMs)，空数据 → onFailed("empty", …)；
 *  - cancel()/页面退出 → 立即释放、丢弃缓冲、使迟到回调失效（generation）。
 * 权限（RECORD_AUDIO）由页面在按下前/启动时请求，拒绝走 onFailed("permission_denied", …)。
 */
class AudioRecorder(private val now: () -> Long = { System.currentTimeMillis() }) {
    interface Callbacks {
        fun onElapsed(elapsedMs: Long)
        fun onLevel(level: Float)
        fun onAutoStop()
        fun onRecorded(pcm: ByteArray, durationMs: Long)
        fun onFailed(kind: String, message: String)
    }

    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()
    private var state = "idle" // idle / starting / recording / autoStopping / finishing
    private var generation = 0
    private var stopRequested = false
    private var autoStopNotified = false
    private var recorder: AudioRecord? = null
    private var reader: Thread? = null
    private var buffer = ByteArrayOutputStream()
    private var startedAt = 0L
    private var callback: Callbacks? = null

    fun setCallbacks(cb: Callbacks?) { callback = cb }

    fun isRecording(): Boolean = synchronized(lock) { state == "recording" || state == "starting" }

    /** 开始录音（权限已由页面确认；初始化失败走 onFailed start_failed）。 */
    @SuppressLint("MissingPermission")
    fun start() {
        val gen: Int
        synchronized(lock) {
            if (state != "idle") return
            state = "starting"
            generation++
            gen = generation
            stopRequested = false
            autoStopNotified = false
            buffer = ByteArrayOutputStream()
        }
        val minBuf = AudioRecord.getMinBufferSize(VoiceSend.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = try {
            AudioRecord(
                MediaRecorder.AudioSource.MIC, VoiceSend.SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
                if (minBuf > 0) minBuf * 2 else 8192,
            )
        } catch (_: Exception) { null }
        if (rec == null || rec.state != AudioRecord.STATE_INITIALIZED) {
            try { rec?.release() } catch (_: Exception) {}
            synchronized(lock) { if (gen == generation) state = "idle" }
            fireFailed(gen, "start_failed", VoiceSend.START_FAILED_TEXT)
            return
        }
        synchronized(lock) {
            if (gen != generation) { try { rec.release() } catch (_: Exception) {}; return }
            if (stopRequested) {
                stopRequested = false
                state = "idle"
                try { rec.release() } catch (_: Exception) {}
                fireFailed(gen, "too_short", VoiceSend.TOO_SHORT_TEXT)
                return
            }
            recorder = rec
        }
        try {
            rec.startRecording()
        } catch (_: Exception) {
            synchronized(lock) { if (gen == generation) state = "idle"; recorder = null; if (recorder === rec) recorder = null }
            try { rec.release() } catch (_: Exception) {}
            fireFailed(gen, "start_failed", VoiceSend.START_FAILED_TEXT)
            return
        }
        synchronized(lock) {
            if (gen != generation) { try { rec.stop(); rec.release() } catch (_: Exception) {}; return }
            state = "recording"
            startedAt = now()
        }
        val t = Thread({ readLoop(gen, rec) }, "dsh-audio-recorder")
        t.isDaemon = true
        reader = t
        t.start()
    }

    private fun readLoop(gen: Int, rec: AudioRecord) {
        val buf = ByteArray(3200) // 100ms @16k mono PCM16
        var lastTick = 0L
        try {
            while (true) {
                val s = synchronized(lock) { if (gen != generation) return; state }
                if (s != "recording") break
                val n = rec.read(buf, 0, buf.size)
                if (n > 0) {
                    val chunk = buf.copyOf(n) // 深拷贝（原生缓冲复用）
                    var full = false
                    val elapsed: Long
                    synchronized(lock) {
                        if (gen != generation || state != "recording") return
                        val remain = VoiceSend.MAX_PCM_BYTES - buffer.size()
                        if (remain > 0) buffer.write(chunk, 0, minOf(remain, chunk.size))
                        full = buffer.size() >= VoiceSend.MAX_PCM_BYTES
                        elapsed = now() - startedAt
                    }
                    val t = now()
                    if (t - lastTick >= 100) {
                        lastTick = t
                        val lv = WavEncoder.levelOf(chunk)
                        main.post { if (gen == generation) callback?.onLevel(lv) }
                    }
                    if (elapsed >= VoiceSend.MAX_RECORD_MS || full) {
                        notifyAutoStop(gen)
                        break
                    }
                } else if (n < 0) {
                    notifyAutoStop(gen)
                    break
                }
            }
        } catch (_: Exception) {
            notifyAutoStop(gen)
        }
    }

    private fun notifyAutoStop(gen: Int) {
        val doNotify: Boolean
        synchronized(lock) {
            if (gen != generation || autoStopNotified || state != "recording") return
            autoStopNotified = true
            state = "autoStopping"
            doNotify = true
        }
        if (doNotify) main.post { if (gen == generation) callback?.onAutoStop() }
    }

    /** 松手（未取消）：停止并回调 onRecorded / onFailed("empty")。 */
    fun stop() {
        val gen: Int
        val rec: AudioRecord?
        val wasStarting: Boolean
        synchronized(lock) {
            gen = generation
            if (state == "starting") { stopRequested = true; return }
            if (state != "recording" && state != "autoStopping") return
            state = "finishing"
            rec = recorder
            recorder = null
            wasStarting = false
        }
        val t = reader
        try { rec?.stop() } catch (_: Exception) {}
        try { rec?.release() } catch (_: Exception) {}
        // 读取线程在 stop/release 后退出；短等避免主线程 ANR 风险
        if (t != null && t !== Thread.currentThread()) {
            try { t.join(300) } catch (_: InterruptedException) {}
        }
        val pcm: ByteArray
        val duration: Long
        synchronized(lock) {
            if (gen != generation) return
            pcm = buffer.toByteArray()
            buffer.reset()
            duration = (pcm.size.toLong() * 1000L / (VoiceSend.SAMPLE_RATE * 2L)).coerceAtMost(VoiceSend.MAX_RECORD_MS)
            state = "idle"
        }
        if (pcm.isEmpty()) {
            fireFailed(gen, "empty", VoiceSend.EMPTY_CAPTURE_TEXT)
        } else {
            main.post { if (gen == generation) callback?.onRecorded(pcm, maxOf(1L, duration)) }
        }
    }

    /** 取消/页面退出：立即释放并丢弃缓冲；迟到回调因 generation 失效。 */
    fun cancel() {
        val rec: AudioRecord?
        synchronized(lock) {
            generation++
            state = "idle"
            stopRequested = false
            autoStopNotified = false
            rec = recorder
            recorder = null
            buffer.reset()
        }
        try { rec?.stop() } catch (_: Exception) {}
        try { rec?.release() } catch (_: Exception) {}
    }

    private fun fireFailed(gen: Int, kind: String, message: String) {
        main.post { if (gen == generation) callback?.onFailed(kind, message) }
    }
}
