package com.tranger1234.musicbox

/** whisper.cpp JNI 桥。模型文件与 Windows 版通用（ggml-*.bin）。 */
object WhisperBridge {
    init {
        System.loadLibrary("musicbox_whisper")
    }

    fun interface ProgressCallback {
        fun onProgress(percent: Int)
    }

    /**
     * @param pcm 16kHz 单声道 float PCM（-1..1）
     * @return 分段列表，每项 "startMs\tendMs\ttext"；失败返回 null
     */
    external fun nativeTranscribe(
        modelPath: String,
        pcm: FloatArray,
        language: String,
        callback: ProgressCallback?,
    ): ArrayList<String>?
}
