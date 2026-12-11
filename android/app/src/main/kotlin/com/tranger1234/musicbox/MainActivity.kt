package com.tranger1234.musicbox

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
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
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingFolderResult: MethodChannel.Result? = null

    companion object {
        private const val REQ_AUDIO_PERMISSION = 4101
        private const val REQ_PICK_FOLDER = 4102
        // 可识别的普通音频格式（与 Dart 侧 supportedExtensions 对齐，安卓子集）
        private val AUDIO_EXTS = setOf(
            "mp3", "flac", "m4a", "wav", "ogg", "aac", "opus",
        )
        // 各平台加密下载格式：只列出并标注不支持，绝不尝试解密
        private val ENCRYPTED_EXTS = setOf(
            "kgg", "ncm", "mflac", "mgg", "kgm", "kgma",
            "qmc", "qmc0", "qmc2", "qmc3", "qmcflac", "qmcogg",
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
            if (call.method == "transcribe") {
                val audioPath = call.argument<String>("audioPath") ?: ""
                val modelPath = call.argument<String>("modelPath") ?: ""
                val language = call.argument<String>("language") ?: "zh"
                executor.execute {
                    try {
                        val segments = transcribe(audioPath, modelPath, language)
                        mainHandler.post { result.success(segments) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("transcribe_failed", e.message, null)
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
                // ---------- 本地曲库 ----------
                "hasAudioPermission" -> result.success(hasAudioPermission())
                "requestAudioPermission" -> requestAudioPermission(result)
                "scanMediaStore" -> {
                    executor.execute {
                        try {
                            val songs = scanMediaStore()
                            mainHandler.post { result.success(songs) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("scan_failed", e.message, null)
                            }
                        }
                    }
                }
                "pickFolder" -> pickFolder(result)
                "materializeFiles" -> {
                    @Suppress("UNCHECKED_CAST")
                    val items = call.argument<List<Map<String, Any>>>("items")
                        ?: emptyList()
                    executor.execute {
                        val paths = items.mapNotNull { item ->
                            val uri = (item["uri"] as? String)?.let(Uri::parse)
                            val name = item["name"] as? String ?: "song.mp3"
                            uri?.let { copyUriToLibraryCache(it, name) }
                        }
                        mainHandler.post { result.success(paths) }
                    }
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
        emitProgress("converting", 0.0)
        val pcm = AudioDecoder.decodeToPcm16kMono(audioPath) { p ->
            emitProgress("converting", p)
        }
        emitProgress("recognizing", 0.0)
        val lines = WhisperBridge.nativeTranscribe(
            modelPath, pcm, language,
        ) { percent -> emitProgress("recognizing", percent / 100.0) }
            ?: throw Exception("whisper 识别失败，模型文件可能已损坏，请重新下载模型")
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
    // ---------- 本地曲库：权限 / MediaStore 扫描 / SAF 文件夹 ----------

    private fun audioPermission(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun hasAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(
            this, audioPermission(),
        ) == PackageManager.PERMISSION_GRANTED

    private fun requestAudioPermission(result: MethodChannel.Result) {
        if (hasAudioPermission()) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this, arrayOf(audioPermission()), REQ_AUDIO_PERMISSION,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_AUDIO_PERMISSION) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    private fun extOf(name: String): String =
        name.substringAfterLast('.', "").lowercase()

    /** 加密格式判断：注意 .kgg.flac 双后缀，不能因以 .flac 结尾就放行。 */
    private fun isEncryptedName(name: String): Boolean =
        extOf(name) in ENCRYPTED_EXTS ||
            name.lowercase().endsWith(".kgg.flac")

    private fun isAudioOrEncrypted(name: String): Boolean =
        extOf(name) in AUDIO_EXTS || isEncryptedName(name)

    /**
     * 文件头校验：扩展名是 .flac 但魔数不是 fLaC 的，多半是酷狗 KGG
     * 等加密文件伪装，标注 badHeader 让 UI 按加密格式处理。读不到头
     * 时不误杀（返回 false），交给解码阶段报错。
     */
    private fun hasBadFlacHeader(uri: Uri, name: String): Boolean {
        if (extOf(name) != "flac" || isEncryptedName(name)) return false
        return try {
            contentResolver.openInputStream(uri)?.use { input ->
                val head = ByteArray(4)
                val read = input.read(head)
                read == 4 && String(head, Charsets.US_ASCII) != "fLaC"
            } ?: false
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 扫描 MediaStore 音频库；另从 Files 集合捞平台加密格式（.ncm 等
     * 通常不进音频库），只为在列表中标注「加密格式，不支持」。
     */
    private fun scanMediaStore(): List<Map<String, Any?>> {
        val out = mutableListOf<Map<String, Any?>>()
        val seenPaths = mutableSetOf<String>()

        val audioUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val projection = mutableListOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.DISPLAY_NAME,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.SIZE,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            projection.add(MediaStore.Audio.Media.RELATIVE_PATH)
        }
        contentResolver.query(
            audioUri, projection.toTypedArray(), null, null,
            MediaStore.Audio.Media.TITLE + " COLLATE NOCASE ASC",
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val dataIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
            val nameIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val titleIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val artistIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val durIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val sizeIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            val relIdx = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.Audio.Media.RELATIVE_PATH)
            } else {
                -1
            }
            while (cursor.moveToNext() && out.size < 3000) {
                val name = cursor.getString(nameIdx) ?: continue
                if (!isAudioOrEncrypted(name)) continue
                val path = cursor.getString(dataIdx) ?: ""
                if (path.isNotEmpty() && !seenPaths.add(path)) continue
                val folder = when {
                    relIdx >= 0 && !cursor.getString(relIdx).isNullOrEmpty() ->
                        cursor.getString(relIdx)!!.trimEnd('/')
                    path.isNotEmpty() -> File(path).parent ?: ""
                    else -> ""
                }
                val itemUri = ContentUris.withAppendedId(
                    audioUri, cursor.getLong(idIdx),
                )
                out.add(
                    mapOf(
                        "uri" to itemUri.toString(),
                        "badHeader" to hasBadFlacHeader(itemUri, name),
                        "name" to name,
                        "title" to (cursor.getString(titleIdx) ?: ""),
                        "artist" to (cursor.getString(artistIdx) ?: ""),
                        "durationMs" to cursor.getLong(durIdx),
                        "sizeBytes" to cursor.getLong(sizeIdx),
                        "folder" to folder,
                        "path" to path,
                    ),
                )
            }
        }

        // 加密格式补充扫描（Files 集合）。部分机型/版本可能查不到，
        // 查不到不报错，SAF 文件夹导入仍可看到并标注。
        try {
            val filesUri = MediaStore.Files.getContentUri("external")
            val patterns = ENCRYPTED_EXTS.map { "%.$it" } + "%.kgg.flac"
            val selection = patterns.joinToString(" OR ") {
                "${MediaStore.Files.FileColumns.DATA} LIKE ?"
            }
            val args = patterns.toTypedArray()
            contentResolver.query(
                filesUri,
                arrayOf(
                    MediaStore.Files.FileColumns._ID,
                    MediaStore.Files.FileColumns.DATA,
                    MediaStore.Files.FileColumns.DISPLAY_NAME,
                    MediaStore.Files.FileColumns.SIZE,
                ),
                selection, args, null,
            )?.use { cursor ->
                val idIdx =
                    cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns._ID)
                val dataIdx =
                    cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATA)
                val nameIdx = cursor.getColumnIndexOrThrow(
                    MediaStore.Files.FileColumns.DISPLAY_NAME,
                )
                val sizeIdx =
                    cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.SIZE)
                while (cursor.moveToNext() && out.size < 3000) {
                    val name = cursor.getString(nameIdx) ?: continue
                    if (!isEncryptedName(name)) continue
                    val path = cursor.getString(dataIdx) ?: ""
                    if (path.isNotEmpty() && !seenPaths.add(path)) continue
                    out.add(
                        mapOf(
                            "uri" to ContentUris.withAppendedId(
                                filesUri, cursor.getLong(idIdx),
                            ).toString(),
                            "name" to name,
                            "title" to "",
                            "artist" to "",
                            "durationMs" to 0L,
                            "sizeBytes" to cursor.getLong(sizeIdx),
                            "folder" to if (path.isNotEmpty()) {
                                File(path).parent ?: ""
                            } else {
                                ""
                            },
                            "path" to path,
                        ),
                    )
                }
            }
        } catch (_: Exception) {
            // Files 集合在部分系统上受限，忽略即可
        }
        return out
    }

    private fun pickFolder(result: MethodChannel.Result) {
        pendingFolderResult?.success(null)
        pendingFolderResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
            )
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_PICK_FOLDER)
        } catch (e: Exception) {
            pendingFolderResult = null
            result.error("pick_folder_failed", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_FOLDER) return
        val result = pendingFolderResult ?: return
        pendingFolderResult = null
        val treeUri = data?.data
        if (resultCode != RESULT_OK || treeUri == null) {
            result.success(null) // 用户取消
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                treeUri, Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 拿不到持久授权也不影响本次扫描
        }
        executor.execute {
            try {
                val songs = mutableListOf<Map<String, Any?>>()
                val root = DocumentFile.fromTreeUri(this, treeUri)
                if (root != null) {
                    walkFolder(root, root.name ?: "", 0, songs)
                }
                mainHandler.post { result.success(songs) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("folder_scan_failed", e.message, null)
                }
            }
        }
    }

    private fun walkFolder(
        dir: DocumentFile,
        folderPath: String,
        depth: Int,
        out: MutableList<Map<String, Any?>>,
    ) {
        if (depth > 6 || out.size >= 2000) return
        for (child in dir.listFiles()) {
            if (out.size >= 2000) return
            val name = child.name ?: continue
            if (child.isDirectory) {
                walkFolder(child, "$folderPath/$name", depth + 1, out)
            } else if (child.isFile) {
                if (!isAudioOrEncrypted(name)) continue
                out.add(
                    mapOf(
                        "uri" to child.uri.toString(),
                        "name" to name,
                        "title" to "",
                        "artist" to "",
                        "durationMs" to 0L,
                        "sizeBytes" to child.length(),
                        "folder" to folderPath,
                        "path" to "",
                    ),
                )
            }
        }
    }

    /**
     * 把选中的曲库文件复制到应用缓存，得到可直接喂给解码器的文件路径。
     * 分区存储下其他 App 的媒体文件直读路径不一定可靠，复制一份最稳。
     */
    private fun copyUriToLibraryCache(uri: Uri, name: String): String? {
        return try {
            val dir = File(cacheDir, "library").apply { mkdirs() }
            var target = File(dir, name)
            var n = 1
            while (target.exists()) {
                val stem = name.substringBeforeLast('.')
                val ext = name.substringAfterLast('.', "")
                target = File(
                    dir,
                    if (ext.isEmpty()) "$stem ($n)" else "$stem ($n).$ext",
                )
                n++
            }
            contentResolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            } ?: return null
            target.absolutePath
        } catch (_: Exception) {
            null
        }
    }

}
