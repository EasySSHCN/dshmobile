package com.dshmobile.app.sound

/**
 * SoundPlaybackLogic：Android 新消息提示音生命周期纯逻辑（2026-12-23 对齐 Harmony AVPlayer 口径）。
 *
 * 背景：Harmony 端由 AVPlayer 每次新建 → 设 fdSrc → prepare → setVolume(1.0) → play →
 * completed/error 后 release，并用 `playing` 标志保证同一时刻只播一次。Android 原先用
 * SoundPool（自带混音/重采样路径，与 AVPlayer 媒体管线不同），项目组 听感与 Harmony 不一致。
 * 2026-12-23 起 Android 改用 MediaPlayer（与 AVPlayer 同为媒体播放器管线），本类把
 * 「何时接受播放 / 生命周期事件如何推进 / 哪些日志锚点」抽成纯逻辑，供 JVM 单测复算。
 *
 * 状态机（单飞，对齐 Harmony `playing` 标志）：
 *   IDLE --request()--> PREPARING --prepared()--> PREPARED --started()--> STARTED
 *   任意非 IDLE 状态 --terminal()--> IDLE（调用方负责 release MediaPlayer）
 *
 * 参数口径（与 Harmony NotificationSound.ets / SoundPlaybackLogic.ets 对齐）：
 *   - 音频用途：通知流（Android USAGE_NOTIFICATION ↔ Harmony STREAM_USAGE_NOTIFICATION）；
 *   - 相对音量：1.0（Harmony SOUND_VOLUME = 1.0）；
 *   - 循环：关闭（Harmony 单次播放，completed 即 release）；
 *   - 并发：1（Harmony `if (playing) return`）。
 */
object SoundPlaybackLogic {
    /** 与 Harmony `SOUND_VOLUME = 1.0` 对齐（0.0~1.0 相对音量）。 */
    const val VOLUME: Float = 1.0f

    /** 单次播放，不循环（对齐 Harmony completed → release）。 */
    const val LOOPING: Boolean = false

    /** 同一时刻最多一个播放实例（对齐 Harmony `playing` 短路）。 */
    const val MAX_CONCURRENT: Int = 1

    /** logcat 锚点 tag（`adb logcat -s DshSound`）。 */
    const val LOG_TAG: String = "DshSound"

    /** 生命周期日志锚点文案（不带时间戳；由调用方拼 tag 输出）。 */
    const val LOG_LOADING: String = "sound_state preparing"
    const val LOG_PREPARED: String = "sound_state prepared"
    const val LOG_START: String = "sound_start volume=1.0"
    const val LOG_COMPLETED: String = "sound_state completed"
    const val LOG_DONE: String = "sound_done completed"

    fun anchorPreparing(): String = LOG_LOADING
    fun anchorPrepared(): String = LOG_PREPARED
    fun anchorStart(volume: Float = VOLUME): String = "sound_start volume=$volume"
    fun anchorCompleted(): String = LOG_COMPLETED
    fun anchorDone(reason: String): String = "sound_done $reason"
    fun anchorError(reason: String): String = "sound_error $reason"
}

/**
 * 单飞播放状态机（非线程安全；生产由 NotificationSound 在 lock 内驱动，测试单线程驱动）。
 */
class SoundPlaybackState {
    enum class Phase { IDLE, PREPARING, PREPARED, STARTED }

    var phase: Phase = Phase.IDLE
        private set

    /** 新消息触发播放：仅 IDLE 接受；PREPARING/PREPARED/STARTED 期间忽略（对齐 Harmony playing 单飞）。 */
    fun request(): Boolean {
        if (phase != Phase.IDLE) return false
        phase = Phase.PREPARING
        return true
    }

    /** onPrepared 回调：仅 PREPARING 合法 → PREPARED（调用方随后 start）。 */
    fun prepared(): Boolean {
        if (phase != Phase.PREPARING) return false
        phase = Phase.PREPARED
        return true
    }

    /** start() 成功后：PREPARED → STARTED。 */
    fun started(): Boolean {
        if (phase != Phase.PREPARED) return false
        phase = Phase.STARTED
        return true
    }

    /** 完成/出错/start 失败：任意非 IDLE → IDLE（调用方释放 MediaPlayer 并置空）。 */
    fun terminal(): Boolean {
        if (phase == Phase.IDLE) return false
        phase = Phase.IDLE
        return true
    }
}
