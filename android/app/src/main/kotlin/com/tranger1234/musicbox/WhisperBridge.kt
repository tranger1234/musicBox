package com.tranger1234.musicbox

import java.io.File

/**
 * whisper.cpp JNI 桥。模型文件与 Windows 版通用（ggml-*.bin）。
 *
 * 双变体（v1.2.2 起）：fast 库按 armv8-a+fp16 编译，
 * 全核都有 asimdhp 才加载；否则加载 armv8-a 基线库
 * （慢一些但所有 arm64 都能跑）。v1.2.1 的 armv8.2+dotprod
 * 单变体在真机一识别就闪退，已弃用。
 */
object CpuFeatures {

    /** fast 变体需要的 CPU 特性（对应 -march=armv8-a+fp16）。
     *  不用 dotprod/LSE：v1.2.1 在骁龙 8 Elite 上一识别就闪退，
     *  该芯片特性齐全、不是缺指令，dotprod 内核本身嫌疑未排除，先避开。 */
    val fastRequired = listOf("asimdhp")

    /** /proc/cpuinfo 全部核心 Features 的交集；读不到返回空集（走基线，安全侧）。 */
    val cpuFeatures: Set<String> by lazy {
        try {
            val lines = File("/proc/cpuinfo").readLines()
                .filter { it.startsWith("Features") }
            if (lines.isEmpty()) {
                emptySet()
            } else {
                lines.map { line ->
                    line.substringAfter(':').trim().split(Regex("\\s+")).toSet()
                }.reduce { acc, set -> acc intersect set }
            }
        } catch (_: Throwable) {
            emptySet()
        }
    }

    fun cpuFeaturesSummary(): String =
        if (cpuFeatures.isEmpty()) "（读不到 /proc/cpuinfo Features）"
        else cpuFeatures.sorted().joinToString(" ")

    fun selectedVariant(): String =
        if (cpuFeatures.containsAll(fastRequired)) "fast (fp16)"
        else "base (armv8-a 基线，缺 ${fastRequired.filter { it !in cpuFeatures }})"

}

object WhisperBridge {
    init {
        val lib = if (CpuFeatures.cpuFeatures.containsAll(CpuFeatures.fastRequired)) {
            "musicbox_whisper_fast"
        } else {
            "musicbox_whisper"
        }
        AppLog.log("加载识别引擎库 lib$lib.so，CPU 特性: ${CpuFeatures.cpuFeaturesSummary()}")
        System.loadLibrary(lib)
    }

    fun interface ProgressCallback {
        fun onProgress(percent: Int)
    }

    /** 安装 native 信号崩溃记录（SIGSEGV/SIGILL 写日志后照常崩溃）。 */
    external fun nativeInstallCrashHandler(logPath: String)

    /**
     * @param pcm 16kHz 单声道 int16 PCM（native 侧分段转 float，省内存）
     * @return 分段列表，每项 "startMs\tendMs\ttext"；失败返回 null
     */

    external fun nativeTranscribe(
        modelPath: String,
        pcm: ShortArray,
        language: String,
        callback: ProgressCallback?,
    ): ArrayList<String>?
}
