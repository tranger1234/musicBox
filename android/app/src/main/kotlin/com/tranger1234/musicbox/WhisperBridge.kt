package com.tranger1234.musicbox

import java.io.File

/**
 * whisper.cpp JNI 桥。模型文件与 Windows 版通用（ggml-*.bin）。
 *
 * 引擎选择（v1.2.3 起，能跑优先）：
 * 默认加载 armv8-a 基线库——v1.2.0 已在真机验证可跑。
 * fast 库（armv8-a+fp16）在 iQOO 13（骁龙 8 Elite，Android 17）
 * 上模型加载阶段 SIGABRT（v1.2.2 诊断日志实锤：库能加载、
 * 崩溃记录能装，崩在 nativeTranscribe 首个进度回调之前），
 * 确切断言点无 tombstone 不敢断言，故 fast 降为设置页手动
 * 开启的实验选项，默认关，开启后重启 App 生效。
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

    /** 实验性 fast 引擎开关（设置页手动开，默认关；见 EnginePrefs）。 */
    @Volatile var experimentalFastEnabled: Boolean = false

    fun useFast(): Boolean =
        experimentalFastEnabled && cpuFeatures.containsAll(fastRequired)

    fun selectedVariant(): String = when {
        useFast() -> "fast (fp16，实验选项已开启)"
        experimentalFastEnabled ->
            "base (armv8-a 基线，实验选项已开但缺 ${fastRequired.filter { it !in cpuFeatures }})"
        else -> "base (armv8-a 基线，默认)"
    }

}

/** 实验性 fast 引擎开关的持久化（SharedPreferences，默认关）。 */
object EnginePrefs {
    private const val PREFS = "musicbox_engine"
    private const val KEY_FAST = "experimental_fast_engine"

    fun init(context: android.content.Context) {
        try {
            CpuFeatures.experimentalFastEnabled = context
                .getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
                .getBoolean(KEY_FAST, false)
        } catch (_: Throwable) {
        }
    }

    fun setExperimentalFast(context: android.content.Context, enabled: Boolean) {
        try {
            context.getSharedPreferences(PREFS, android.content.Context.MODE_PRIVATE)
                .edit().putBoolean(KEY_FAST, enabled).apply()
            CpuFeatures.experimentalFastEnabled = enabled
            AppLog.log("实验性 FP16 引擎开关已${if (enabled) "开启" else "关闭"}（重启 App 后生效）")
        } catch (_: Throwable) {
        }
    }
}

object WhisperBridge {
    init {
        val lib = if (CpuFeatures.useFast()) {
            "musicbox_whisper_fast"
        } else {
            "musicbox_whisper"
        }
        AppLog.log("加载识别引擎库 lib$lib.so 之前，CPU 特性: ${CpuFeatures.cpuFeaturesSummary()}")
        System.loadLibrary(lib)
        AppLog.log("识别引擎库 lib$lib.so 加载完成")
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
