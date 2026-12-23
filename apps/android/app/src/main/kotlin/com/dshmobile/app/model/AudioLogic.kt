package com.dshmobile.app.model

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64

/** 录音 WAV 封装纯逻辑（16kHz 单声道 PCM16 → 44 字节标准 RIFF/WAVE 头；仅内存，不落盘）。 */
object WavEncoder {
    const val SAMPLE_RATE = VoiceSend.SAMPLE_RATE
    const val CHANNELS = 1
    const val BITS_PER_SAMPLE = 16
    const val HEADER_BYTES = 44

    fun pcm16ToWav(pcm: ByteArray): ByteArray {
        val dataLen = pcm.size
        val out = ByteBuffer.allocate(HEADER_BYTES + dataLen).order(ByteOrder.LITTLE_ENDIAN)
        out.put("RIFF".toByteArray(Charsets.US_ASCII))
        out.putInt(36 + dataLen)
        out.put("WAVE".toByteArray(Charsets.US_ASCII))
        out.put("fmt ".toByteArray(Charsets.US_ASCII))
        out.putInt(16)
        out.putShort(1) // PCM
        out.putShort(CHANNELS.toShort())
        out.putInt(SAMPLE_RATE)
        out.putInt(SAMPLE_RATE * CHANNELS * BITS_PER_SAMPLE / 8)
        out.putShort((CHANNELS * BITS_PER_SAMPLE / 8).toShort())
        out.putShort(BITS_PER_SAMPLE.toShort())
        out.put("data".toByteArray(Charsets.US_ASCII))
        out.putInt(dataLen)
        out.put(pcm)
        return out.array()
    }

    fun wavToBase64(pcm: ByteArray): String = Base64.getEncoder().encodeToString(pcm16ToWav(pcm))

    /** 估算第 n 块电平（0..1）：按块内 16bit 样本峰值归一化，用于波形显示。 */
    fun levelOf(pcmChunk: ByteArray): Float {
        var peak = 0
        var i = 0
        while (i + 1 < pcmChunk.size) {
            val lo = pcmChunk[i].toInt() and 0xFF
            val hi = pcmChunk[i + 1].toInt()
            val sample = if (hi < 0) ((hi shl 8) or lo).toShort().toInt() else ((hi shl 8) or lo).toShort().toInt()
            val abs = if (sample < 0) -sample else sample
            if (abs > peak) peak = abs
            i += 2
        }
        return (peak / 32768f).coerceIn(0f, 1f)
    }
}
