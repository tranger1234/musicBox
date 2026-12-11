package com.tranger1234.musicbox

import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 应用内诊断日志（v1.2.2 起）：识别全过程关键节点落盘到
 * filesDir/logs/musicbox.log，设置页可分享导出。
 * native 信号崩溃（SIGILL/SIGSEGV）无法捕获，但崩前最后一步已在日志里，
 * 以后真机问题有据可查，不再靠猜。
 */
object AppLog {
    private const val MAX_BYTES = 512 * 1024L
    private var logFile: File? = null
    private val timeFormat = SimpleDateFormat("MM-dd HH:mm:ss.SSS", Locale.US)

    @Synchronized
    fun init(context: Context) {
        if (logFile != null) return
        try {
            val dir = File(context.filesDir, "logs").apply { mkdirs() }
            logFile = File(dir, "musicbox.log")
            // 未捕获异常先落盘再交回系统默认处理
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                log("未捕获异常 thread=${thread.name}", error)
                previous?.uncaughtException(thread, error)
            }
            log(
                "App 启动 device=${Build.MANUFACTURER} ${Build.MODEL} " +
                    "android=${Build.VERSION.RELEASE} sdk=${Build.VERSION.SDK_INT} " +
                    "abi=${Build.SUPPORTED_ABIS.joinToString(",")}"
            )
            EnginePrefs.init(context)
            log("CPU 特性（全核交集）: ${CpuFeatures.cpuFeaturesSummary()}")
            log("识别引擎变体（将加载）: ${CpuFeatures.selectedVariant()}")
        } catch (_: Throwable) {
            // 日志本身绝不能拖垮 App
        }
    }

    @Synchronized
    fun log(message: String, error: Throwable? = null) {
        try {
            Log.i("musicBox", message, error)
            val file = logFile ?: return
            if (file.exists() && file.length() > MAX_BYTES) {
                val old = File(file.parentFile, "musicbox.log.old")
                old.delete()
                file.renameTo(old)
            }
            val line = buildString {
                append(timeFormat.format(Date()))
                append(' ')
                append(message)
                if (error != null) {
                    append('\n')
                    append(Log.getStackTraceString(error))
                }
                append('\n')
            }
            file.appendText(line)
        } catch (_: Throwable) {
        }
    }

    fun file(): File? = logFile?.takeIf { it.exists() && it.length() > 0 }

    fun path(): String = logFile?.absolutePath ?: ""
}
