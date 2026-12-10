package com.tranger1234.musicbox

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

class UnsupportedAudioException(message: String) : Exception(message)

/**
 * 用系统 MediaExtractor + MediaCodec 把音频解码为 16kHz 单声道 float PCM，
 * 等价于 Windows 版 ffmpeg 的转码步骤。
 * 系统支持：MP3 / FLAC / M4A / AAC / WAV / OGG / OPUS 等；
 * WMA / AIFF 系统不支持，抛 UnsupportedAudioException 给 UI 明确提示。
 */
object AudioDecoder {
    private const val TARGET_RATE = 16000

    fun decodeToPcm16kMono(
        path: String,
        onProgress: (Double) -> Unit,
    ): FloatArray {
        val ext = File(path).extension.lowercase()
        if (ext == "wma" || ext == "aiff" || ext == "aif") {
            throw UnsupportedAudioException(
                "安卓系统不支持 ${ext.uppercase()} 格式，请先转成 MP3 再识别（Windows 版可直接识别）"
            )
        }
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(path)
        } catch (e: Exception) {
            extractor.release()
            throw UnsupportedAudioException("无法打开这个音频文件，可能已损坏或格式不受支持")
        }
        var trackIndex = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val f = extractor.getTrackFormat(i)
            val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) {
                trackIndex = i
                format = f
                break
            }
        }
        if (trackIndex < 0 || format == null) {
            extractor.release()
            throw UnsupportedAudioException("文件里没有找到音频轨道")
        }
        extractor.selectTrack(trackIndex)
        val mime = format.getString(MediaFormat.KEY_MIME)!!
        val durationUs =
            if (format.containsKey(MediaFormat.KEY_DURATION))
                format.getLong(MediaFormat.KEY_DURATION)
            else 0L

        val codec = try {
            MediaCodec.createDecoderByType(mime)
        } catch (e: Exception) {
            extractor.release()
            throw UnsupportedAudioException("安卓系统不支持这种音频编码（$mime），请先转成 MP3 再识别")
        }

        // 输出 float 单声道，先按源采样率收集，之后统一重采样到 16k。
        var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels =
            if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT))
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            else 1
        var pcmEncoding = android.media.AudioFormat.ENCODING_PCM_16BIT

        val mono = FloatArrayBuilder()
        try {
            codec.configure(format, null, null, 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = codec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val inBuf = codec.getInputBuffer(inIndex)!!
                        val size = extractor.readSampleData(inBuf, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(
                                inIndex, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(
                                inIndex, 0, size, extractor.sampleTime, 0,
                            )
                            extractor.advance()
                        }
                    }
                }
                val outIndex = codec.dequeueOutputBuffer(info, 10_000)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFormat = codec.outputFormat
                        if (outFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = outFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (outFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = outFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (outFormat.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            pcmEncoding = outFormat.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    }
                    outIndex >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIndex)
                        if (outBuf != null && info.size > 0) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            appendMono(outBuf, channels, pcmEncoding, mono)
                        }
                        codec.releaseOutputBuffer(outIndex, false)
                        if (durationUs > 0) {
                            onProgress(
                                (info.presentationTimeUs.toDouble() / durationUs)
                                    .coerceIn(0.0, 1.0)
                            )
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                    }
                }
            }
        } catch (e: UnsupportedAudioException) {
            throw e
        } catch (e: Exception) {
            throw UnsupportedAudioException("音频解码失败：${e.message ?: e.javaClass.simpleName}")
        } finally {
            try {
                codec.stop()
            } catch (_: Exception) {
            }
            codec.release()
            extractor.release()
        }

        val samples = mono.toFloatArray()
        if (samples.isEmpty()) {
            throw UnsupportedAudioException("没有解码出音频数据，文件可能已损坏")
        }
        return resample(samples, sampleRate, TARGET_RATE)
    }

    private fun appendMono(
        buf: ByteBuffer,
        channels: Int,
        pcmEncoding: Int,
        out: FloatArrayBuilder,
    ) {
        buf.order(ByteOrder.LITTLE_ENDIAN)
        val ch = channels.coerceAtLeast(1)
        when (pcmEncoding) {
            android.media.AudioFormat.ENCODING_PCM_FLOAT -> {
                val fb = buf.asFloatBuffer()
                val frames = fb.remaining() / ch
                for (i in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until ch) sum += fb.get(i * ch + c)
                    out.add(sum / ch)
                }
            }
            android.media.AudioFormat.ENCODING_PCM_8BIT -> {
                val frames = buf.remaining() / ch
                for (i in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until ch) {
                        sum += ((buf.get(i * ch + c).toInt() and 0xFF) - 128) / 128f
                    }
                    out.add(sum / ch)
                }
            }
            else -> { // 默认 PCM 16bit
                val sb = buf.asShortBuffer()
                val frames = sb.remaining() / ch
                for (i in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until ch) sum += sb.get(i * ch + c) / 32768f
                    out.add(sum / ch)
                }
            }
        }
    }

    /** 线性插值重采样，歌词识别足够。 */
    private fun resample(input: FloatArray, fromRate: Int, toRate: Int): FloatArray {
        if (fromRate == toRate || fromRate <= 0) return input
        val outLength = (input.size.toLong() * toRate / fromRate).toInt()
        val out = FloatArray(outLength)
        val ratio = fromRate.toDouble() / toRate
        for (i in 0 until outLength) {
            val pos = i * ratio
            val idx = pos.toInt()
            val frac = (pos - idx).toFloat()
            val a = input[idx.coerceAtMost(input.size - 1)]
            val b = input[(idx + 1).coerceAtMost(input.size - 1)]
            out[i] = a + (b - a) * frac
        }
        return out
    }

    private class FloatArrayBuilder {
        private var buf = FloatArray(1 shl 16)
        private var size = 0

        fun add(v: Float) {
            if (size == buf.size) buf = buf.copyOf(buf.size * 2)
            buf[size++] = v
        }

        fun toFloatArray(): FloatArray = buf.copyOf(size)
    }

    @Suppress("unused")
    private fun Float.rounded(): Int = roundToInt()
}
