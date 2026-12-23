package com.dshmobile.app.sound

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.util.Log
import com.dshmobile.app.R
import com.dshmobile.app.state.SoundPort

/**
 * NotificationSound：新消息提示音（Android 平台实现）。
 *  - 资源：res/raw/new_message.wav（与 Harmony rawfile/new_message.wav 字节一致：双音「叮铃」615ms 44.1kHz/16bit 单声道）；
 *  - 2026-12-23 对齐 Harmony AVPlayer（项目组 听感反馈「与 Harmony 不一致」）：
 *      Android 原先用 SoundPool（自带 16bit 混音/重采样路径），现改为 MediaPlayer——与 Harmony AVPlayer
 *      一样走系统媒体解码/输出管线（平台高质量重采样），每次播放新建实例、完成后 release，一一对应
 *      Harmony 的 createAVPlayer → prepare → play → release 生命周期；
 *  - 音频属性：USAGE_NOTIFICATION（通知流）+ CONTENT_TYPE_SONIFICATION；相对音量 1.0；不循环；
 *  - 单飞：同一时刻最多一个播放实例（对齐 Harmony `playing` 标志，播放中/准备中再次触发忽略）；
 *  - 日志锚点（logcat -s DshSound）：sound_state（preparing/prepared/completed）/ sound_start（volume=1.0）
 *    / sound_done（completed/…）/ sound_error（不记任何正文）；
 *  - 失败静默（声音不打断主流程）。
 */
class NotificationSound(context: Context) : SoundPort {
    private val appContext: Context = context.applicationContext
    private val lock = Any()
    private val state = SoundPlaybackState()
    private var player: MediaPlayer? = null

    private val audioAttributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    override fun playNewMessageSound() {
        synchronized(lock) {
            if (!state.request()) {
                Log.i(TAG, "sound_state skip_busy")
                return
            }
        }
        val mp = MediaPlayer()
        synchronized(lock) { player = mp }
        try {
            mp.setAudioAttributes(audioAttributes)
            // 显式相对音量 1.0（对齐 Harmony setVolume(1.0)），双声道都设，不做任何额外增益
            mp.setVolume(SoundPlaybackLogic.VOLUME, SoundPlaybackLogic.VOLUME)
            mp.isLooping = SoundPlaybackLogic.LOOPING
            mp.setDataSource(
                appContext,
                Uri.parse("android.resource://${appContext.packageName}/${R.raw.new_message}"),
            )
            mp.setOnPreparedListener { p -> onPrepared(p) }
            mp.setOnCompletionListener { p -> onCompleted(p) }
            mp.setOnErrorListener { p, what, extra -> onError(p, what, extra) }
            Log.i(TAG, SoundPlaybackLogic.anchorPreparing())
            mp.prepareAsync()
        } catch (e: Exception) {
            Log.w(TAG, SoundPlaybackLogic.anchorError("prepare_exception=${e.javaClass.simpleName}"))
            finish(mp, "prepare_failed")
        }
    }

    private fun onPrepared(mp: MediaPlayer) {
        val accepted = synchronized(lock) { state.prepared() }
        if (!accepted) {
            finish(mp, "stale_prepared")
            return
        }
        Log.i(TAG, SoundPlaybackLogic.anchorPrepared())
        try {
            mp.start()
            synchronized(lock) { state.started() }
            Log.i(TAG, SoundPlaybackLogic.anchorStart())
        } catch (e: Exception) {
            Log.w(TAG, SoundPlaybackLogic.anchorError("start_exception=${e.javaClass.simpleName}"))
            finish(mp, "start_failed")
        }
    }

    private fun onCompleted(mp: MediaPlayer) {
        Log.i(TAG, SoundPlaybackLogic.anchorCompleted())
        finish(mp, "completed")
    }

    private fun onError(mp: MediaPlayer, what: Int, extra: Int): Boolean {
        Log.w(TAG, SoundPlaybackLogic.anchorError("what=$what extra=$extra"))
        finish(mp, "error")
        return true
    }

    /** 幂等收尾：仅当仍是当前实例时置 IDLE、释放 MediaPlayer 并记 sound_done。 */
    private fun finish(mp: MediaPlayer, why: String) {
        val owned = synchronized(lock) {
            if (player !== mp) {
                false
            } else {
                player = null
                state.terminal()
                true
            }
        }
        if (!owned) return
        try {
            mp.release()
        } catch (_: Exception) {
            // 释放失败不追究
        }
        Log.i(TAG, SoundPlaybackLogic.anchorDone(why))
    }

    companion object {
        private const val TAG = SoundPlaybackLogic.LOG_TAG
    }
}
