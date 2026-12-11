package com.tranger1234.musicbox

import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.FFmpegSession
import com.arthenica.ffmpegkit.FFmpegSessionCompleteCallback
import com.arthenica.ffmpegkit.FFprobeKit
import com.arthenica.ffmpegkit.LogCallback
import com.arthenica.ffmpegkit.ReturnCode
import com.arthenica.ffmpegkit.StatisticsCallback
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class UnsupportedAudioException(message: String) : Exception(message)

/**
 * 安卓内置 FFmpeg（ffmpeg-kit-audio，LGPL-3.0）解码。
 *
 * 与 Windows 版统一：所有格式都走 FFmpeg 转 16kHz 单声道 PCM，
 * 不再依赖系统 MediaCodec，因此 WMA / AIFF / APE / AMR / TTA / WV / SPX
 * 等系统不支持的格式也能识别。
 */
object FfmpegDecoder {

    /** 用 ffprobe 元数据兜底读取内嵌歌词标签。 */
    fun readEmbeddedLyrics(path: String): String? {
        return try {
            val info = FFprobeKit.getMediaInformation(path).mediaInformation
                ?: return null
            lyricsFromTags(info.tags)?.let { return it }
            for (stream in info.streams) {
                lyricsFromTags(stream.tags)?.let { return it }
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun lyricsFromTags(tags: JSONObject?): String? {
        if (tags == null) return null
        val wanted = listOf(
            "lyrics",
            "unsyncedlyrics",
            "unsynced lyrics",
            "syncedlyrics",
            "synced lyrics",
        )
        val keys = tags.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val normalized = key.lowercase()
            if (wanted.contains(normalized) ||
                normalized.startsWith("lyrics-") ||
                normalized.startsWith("unsyncedlyrics-")
            ) {
                val value = tags.optString(key).trim()
                if (value.isNotEmpty()) return value
            }
        }
        return null
    }

    private fun durationMs(path: String): Long {
        return try {
            val raw = FFprobeKit.getMediaInformation(path)
                .mediaInformation?.duration?.toDoubleOrNull() ?: 0.0
            // ffprobe format.duration 为秒；个别构建可能给毫秒，做启发式区分。
            when {
                raw <= 0 -> 0L
                raw > 20_000 -> raw.toLong()
                else -> (raw * 1000).toLong()
            }
        } catch (_: Exception) {
            0L
        }
    }

    /**
     * 解码为 16kHz 单声道 int16 PCM（体积只有 float 的一半，
     * native 侧分段转 float，避免整首多份拷贝撑爆内存）。
     * [workDir] 为应用缓存目录，临时 raw 文件用完即删。
     */
    fun decodeToPcm16kMono(
        path: String,
        workDir: File,
        onProgress: (Double) -> Unit,
    ): ShortArray {
        val input = File(path)
        if (!input.exists() || input.length() == 0L) {
            throw UnsupportedAudioException("音频文件不存在或为空")
        }
        if (!workDir.exists()) workDir.mkdirs()
        val output = File.createTempFile("musicbox_pcm_", ".s16le", workDir)
        val duration = durationMs(path)
        val latch = CountDownLatch(1)
        var completedSession: FFmpegSession? = null
        var failure: Exception? = null
        val logTail = StringBuilder()

        try {
            FFmpegKit.executeWithArgumentsAsync(
                arrayOf(
                    "-hide_banner",
                    "-nostdin",
                    "-y",
                    "-i", path,
                    "-map", "0:a:0",
                    "-vn",
                    "-ac", "1",
                    "-ar", "16000",
                    "-f", "s16le",
                    output.absolutePath,
                ),
                FFmpegSessionCompleteCallback { session ->
                    completedSession = session
                    latch.countDown()
                },
                LogCallback { log ->
                    val message = log.message ?: return@LogCallback
                    synchronized(logTail) {
                        logTail.append(message)
                        if (logTail.length > 4000) {
                            logTail.delete(0, logTail.length - 4000)
                        }
                    }
                },
                StatisticsCallback { statistics ->
                    if (duration > 0) {
                        val timeMs = statistics.time.toDouble()
                        onProgress((timeMs / duration).coerceIn(0.0, 1.0))
                    }
                },
            )
            // 单曲转换给足时间；超时按失败处理，避免队列永久卡死。
            if (!latch.await(30, TimeUnit.MINUTES)) {
                throw UnsupportedAudioException("音频转换超时，文件可能已损坏")
            }
        } catch (e: UnsupportedAudioException) {
            failure = e
        } catch (e: Exception) {
            failure = UnsupportedAudioException(
                "FFmpeg 解码失败：${e.message ?: e.javaClass.simpleName}"
            )
        }

        try {
            failure?.let { throw it }
            val session = completedSession
                ?: throw UnsupportedAudioException("FFmpeg 解码失败，未返回结果")
            if (!ReturnCode.isSuccess(session.returnCode) ||
                !output.exists() || output.length() < 4
            ) {
                val detail = synchronized(logTail) {
                    logTail.toString().trim().lines()
                        .filter { it.isNotBlank() }
                        .takeLast(2)
                        .joinToString(" ")
                }
                throw UnsupportedAudioException(
                    "无法解码这个音频文件，可能已损坏或是平台加密格式" +
                        if (detail.isEmpty()) "" else "。$detail"
                )
            }
            onProgress(1.0)
            val bytes = try {
                output.readBytes()
            } catch (e: OutOfMemoryError) {
                throw UnsupportedAudioException(
                    "音频太长、内存不足，请换短一点的文件或关闭其他 App 后重试"
                )
            }
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            val shorts = ShortArray(bytes.size / 2)
            buffer.asShortBuffer().get(shorts)
            if (shorts.isEmpty()) {
                throw UnsupportedAudioException("没有解码出音频数据，文件可能已损坏")
            }
            return shorts
        } finally {
            try {
                output.delete()
            } catch (_: Exception) {
            }
        }
    }
}
