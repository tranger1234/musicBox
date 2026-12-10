// JNI 桥：Kotlin 传入 16kHz 单声道 float PCM + ggml 模型路径，
// whisper.cpp 识别后返回分段列表（每项 "startMs\tendMs\ttext"）。
#include <jni.h>
#include <android/log.h>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <unistd.h>
#include <string>
#include <vector>

#include "whisper.h"

#define LOG_TAG "musicbox_whisper"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

struct ProgressCtx {
    JNIEnv *env;
    jobject callback;      // WhisperBridge.ProgressCallback
    jmethodID onProgress;  // (I)V
};

void progressCallback(struct whisper_context *, struct whisper_state *,
                      int progress, void *userData) {
    auto *ctx = static_cast<ProgressCtx *>(userData);
    if (ctx && ctx->callback && ctx->onProgress) {
        ctx->env->CallVoidMethod(ctx->callback, ctx->onProgress, progress);
        if (ctx->env->ExceptionCheck()) ctx->env->ExceptionClear();
    }
}

std::string jstringToStd(JNIEnv *env, jstring s) {
    if (!s) return "";
    const char *chars = env->GetStringUTFChars(s, nullptr);
    std::string out = chars ? chars : "";
    if (chars) env->ReleaseStringUTFChars(s, chars);
    return out;
}

}  // namespace

extern "C" JNIEXPORT jobject JNICALL
Java_com_tranger1234_musicbox_WhisperBridge_nativeTranscribe(
        JNIEnv *env, jobject /*thiz*/, jstring modelPath, jfloatArray pcm,
        jstring language, jobject callback) {
    const std::string model = jstringToStd(env, modelPath);
    const std::string lang = jstringToStd(env, language);

    jsize nSamples = env->GetArrayLength(pcm);
    std::vector<float> samples(nSamples);
    env->GetFloatArrayRegion(pcm, 0, nSamples, samples.data());
    LOGI("transcribe: model=%s lang=%s samples=%d", model.c_str(),
         lang.c_str(), (int)nSamples);

    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = false;
    whisper_context *ctx =
            whisper_init_from_file_with_params(model.c_str(), cparams);
    if (!ctx) {
        LOGE("failed to load model: %s", model.c_str());
        return nullptr;
    }

    whisper_full_params params =
            whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.language = lang.empty() ? "auto" : lang.c_str();
    params.translate = false;
    params.no_timestamps = false;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.print_special = false;
    params.suppress_blank = true;
    int threads = 4;
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    if (cores > 0) threads = (int)std::min<long>(std::max<long>(cores - 1, 2), 8);
    params.n_threads = threads;

    ProgressCtx pctx{env, callback, nullptr};
    if (callback) {
        jclass cls = env->GetObjectClass(callback);
        pctx.onProgress = env->GetMethodID(cls, "onProgress", "(I)V");
        params.progress_callback = progressCallback;
        params.progress_callback_user_data = &pctx;
    }

    const int rc = whisper_full(ctx, params, samples.data(), nSamples);
    if (rc != 0) {
        LOGE("whisper_full failed: %d", rc);
        whisper_free(ctx);
        return nullptr;
    }

    jclass arrayListCls = env->FindClass("java/util/ArrayList");
    jmethodID listInit = env->GetMethodID(arrayListCls, "<init>", "()V");
    jmethodID listAdd =
            env->GetMethodID(arrayListCls, "add", "(Ljava/lang/Object;)Z");
    jobject list = env->NewObject(arrayListCls, listInit);

    const int nSegments = whisper_full_n_segments(ctx);
    for (int i = 0; i < nSegments; i++) {
        const int64_t t0 = whisper_full_get_segment_t0(ctx, i);  // 厘秒
        const int64_t t1 = whisper_full_get_segment_t1(ctx, i);
        const char *text = whisper_full_get_segment_text(ctx, i);
        char buf[64];
        snprintf(buf, sizeof(buf), "%lld\t%lld\t",
                 (long long)(t0 * 10), (long long)(t1 * 10));
        std::string line = std::string(buf) + (text ? text : "");
        jstring jline = env->NewStringUTF(line.c_str());
        env->CallBooleanMethod(list, listAdd, jline);
        env->DeleteLocalRef(jline);
    }
    LOGI("done: %d segments", nSegments);
    whisper_free(ctx);
    return list;
}
