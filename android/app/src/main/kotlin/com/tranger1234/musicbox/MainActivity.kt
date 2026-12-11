package com.tranger1234.musicbox

import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor()
    private var progressSink: EventChannel.EventSink? = null
    private var platformChannel: MethodChannel? = null
    private var initialSharedFiles: List<String> = emptyList()
    private var dartReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AppLog.init(this)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        EventChannel(messenger, "musicbox/engine_progress").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    progressSink = events
                }

                override fun onCancel(arguments: Any?) {
                    progressSink = null
                }
            }
        )

        MethodChannel(messenger, "musicbox/engine").setMethodCallHandler { call, result ->
            if (call.method == "readEmbeddedLyrics") {
                val audioPath = call.argument<String>("audioPath") ?: ""
                executor.execute {
                    val lyrics = FfmpegDecoder.readEmbeddedLyrics(audioPath)
                    mainHandler.post { result.success(lyrics) }
                }
            } else if (call.method == "transcribe") {
                val audioPath = call.argument<String>("audioPath") ?: ""
                val modelPath = call.argument<String>("modelPath") ?: ""
                val language = call.argument<String>("language") ?: "zh"
                executor.execute {
                    try {
                        val segments = transcribe(audioPath, modelPath, language)
                        mainHandler.post { result.success(segments) }
                    } catch (e: OutOfMemoryError) {
                        AppLog.log("识别内存不足", e)
                        // 内存不足不能闪退：明确提示换小模型
                        mainHandler.post {
                            result.error(
                                "transcribe_failed",
                                "内存不足，识别已停止。请到设置换 base 或 tiny 模型，或关闭其他 App 后重试",
                                null,
                            )
                        }
                    } catch (e: Throwable) {
                        AppLog.log("识别失败", e)
                        mainHandler.post {
                            result.error(
                                "transcribe_failed",
                                e.message ?: "识别失败（${e.javaClass.simpleName}）",
                                null,
                            )
                        }
                    }
                }
            } else {
                result.notImplemented()
            }
        }

        platformChannel = MethodChannel(messenger, "musicbox/platform")
        platformChannel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialSharedFiles" -> {
                    dartReady = true
                    result.success(initialSharedFiles)
                    initialSharedFiles = emptyList()
                }
                "saveToDownloads" -> {
                    val fileName = call.argument<String>("fileName") ?: "lyrics.txt"
                    val content = call.argument<String>("content") ?: ""
                    executor.execute {
                        val where = saveToDownloads(fileName, content)
                        mainHandler.post { result.success(where) }
                    }
                }
                "shareTextFile" -> {
                    val fileName = call.argument<String>("fileName") ?: "lyrics.txt"
                    val content = call.argument<String>("content") ?: ""
                    result.success(shareTextFile(fileName, content))
                }
                "shareLog" -> result.success(shareLog())
                "getExperimentalFast" ->
                    result.success(CpuFeatures.experimentalFastEnabled)
                "setExperimentalFast" -> {
                    EnginePrefs.setExperimentalFast(
                        this, call.argument<Boolean>("enabled") ?: false
                    )
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        initialSharedFiles = extractSharedFiles(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val files = extractSharedFiles(intent)
        if (files.isEmpty()) return
        if (dartReady) {
            platformChannel?.invokeMethod("sharedFiles", files)
        } else {
            initialSharedFiles = files
        }
    }

    // ---------- 识别 ----------

    private fun emitProgress(stage: String, progress: Double) {
        mainHandler.post {
            progressSink?.success(mapOf("stage" to stage, "progress" to progress))
        }
    }

    private fun transcribe(
        audioPath: String,
        modelPath: String,
        language: String,
    ): List<Map<String, Any>> {
        // CPU 特性与引擎变体选择在 WhisperBridge 里（全核交集，
        // 特性不全走基线库，不再拦截报错、更不会闪退）。
        val audioFile = File(audioPath)
        AppLog.log(
            "识别开始 audio=${audioFile.name} size=${audioFile.length()} " +
                "model=${File(modelPath).name} modelSize=${File(modelPath).length()} " +
                "lang=$language variant=${CpuFeatures.selectedVariant()}"
        )
        val modelFile = File(modelPath)
        if (!modelFile.exists() || modelFile.length() < 10L * 1024 * 1024) {
            throw Exception("模型文件不完整，请到设置重新下载模型")
        }
        // 识别期间持 WakeLock：锁屏后 CPU 不休眠、进程不被轻易杀掉，
        // 避免识别几分钟后中断消失（用户感知为闪退）。
        val powerManager = getSystemService(POWER_SERVICE) as PowerManager
        val wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK, "musicbox:transcribe"
        )
        wakeLock.setReferenceCounted(false)
        wakeLock.acquire(60 * 60 * 1000L)
        try {
            return transcribeLocked(audioPath, modelPath, language)
        } finally {
            if (wakeLock.isHeld) wakeLock.release()
        }
    }

    private fun transcribeLocked(
        audioPath: String,
        modelPath: String,
        language: String,
    ): List<Map<String, Any>> {
        emitProgress("converting", 0.0)
        AppLog.log("FFmpeg 解码开始")
        val pcm = FfmpegDecoder.decodeToPcm16kMono(audioPath, cacheDir) { p ->
            emitProgress("converting", p)
        }
        AppLog.log("FFmpeg 解码完成 samples=${pcm.size} 时长约 ${pcm.size / 16000} 秒")
        emitProgress("recognizing", 0.0)
        AppLog.log("native 识别开始（崩溃时日志停在这里即 native 层问题）")
        try {
            WhisperBridge.nativeInstallCrashHandler(AppLog.path())
        } catch (e: Throwable) {
            AppLog.log("安装崩溃记录失败", e)
        }
        var lastLoggedPercent = -1
        val lines = WhisperBridge.nativeTranscribe(
            modelPath, pcm, language,
        ) { percent ->
            if (percent != lastLoggedPercent) {
                lastLoggedPercent = percent
                AppLog.log("识别进度 $percent%")
            }
            emitProgress("recognizing", percent / 100.0)
        }
            ?: throw Exception("whisper 识别失败，模型文件可能已损坏，请重新下载模型")
        AppLog.log("native 识别完成 segments=${lines.size}")
        return lines.mapNotNull { line ->
            val parts = line.split("\t", limit = 3)
            if (parts.size < 3) null
            else mapOf(
                "startMs" to (parts[0].toLongOrNull() ?: 0L),
                "endMs" to (parts[1].toLongOrNull() ?: 0L),
                "text" to parts[2],
            )
        }
    }

    // ---------- 分享接收 ----------

    private fun extractSharedFiles(intent: Intent?): List<String> {
        if (intent == null) return emptyList()
        val uris = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                (intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
                    ?.let { uris.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                    ?.let { uris.addAll(it) }
            }
            Intent.ACTION_VIEW -> intent.data?.let { uris.add(it) }
            else -> return emptyList()
        }
        return uris.mapNotNull { copyToCache(it) }
    }

    private fun copyToCache(uri: Uri): String? {
        return try {
            var name = "shared_audio.mp3"
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && cursor.moveToFirst()) {
                    cursor.getString(idx)?.let { name = it }
                }
            }
            val dir = File(cacheDir, "shared").apply { mkdirs() }
            val target = File(dir, name)
            contentResolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            } ?: return null
            target.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    // ---------- 导出 ----------

    /** 保存到系统「下载/musicBox」，返回展示路径；失败返回 null。 */
    private fun saveToDownloads(fileName: String, content: String): String? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(MediaStore.Downloads.MIME_TYPE, "text/plain")
                    put(
                        MediaStore.Downloads.RELATIVE_PATH,
                        Environment.DIRECTORY_DOWNLOADS + "/musicBox",
                    )
                }
                val uri = contentResolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI, values,
                ) ?: return null
                contentResolver.openOutputStream(uri)?.use {
                    it.write(content.toByteArray(Charsets.UTF_8))
                } ?: return null
                "下载/musicBox/$fileName"
            } else {
                // Android 9 及以下：写应用专属外部目录，无需存储权限
                val base = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                    ?: filesDir
                val dir = File(base, "musicBox").apply { mkdirs() }
                val file = File(dir, fileName)
                file.writeText(content, Charsets.UTF_8)
                file.absolutePath
            }
        } catch (_: Exception) {
            null
        }
    }

    /** 分享诊断日志文件（设置页「导出诊断日志」）。 */
    private fun shareLog(): Boolean {
        return try {
            val file = AppLog.file() ?: return false
            val uri = FileProvider.getUriForFile(
                this, "$packageName.fileprovider", file,
            )
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, "分享诊断日志"))
            true
        } catch (e: Throwable) {
            AppLog.log("分享日志失败", e)
            false
        }
    }

    private fun shareTextFile(fileName: String, content: String): Boolean {
        return try {
            val dir = File(cacheDir, "share").apply { mkdirs() }
            val file = File(dir, fileName)
            file.writeText(content, Charsets.UTF_8)
            val uri = FileProvider.getUriForFile(
                this, "$packageName.fileprovider", file,
            )
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, "分享歌词文件"))
            true
        } catch (_: Exception) {
            false
        }
    }
}
