// JNI 桥：Kotlin 传入 16kHz 单声道 int16 PCM + ggml 模型路径，
// whisper.cpp 分段识别（30 秒一段、段间重叠 2 秒）后返回分段列表
// （每项 "startMs\tendMs\ttext"）。分段是为了让进度真实推进、
// 单段失败可控，也避免整首音频一次性拷贝进 native 内存。
#include <jni.h>
#include <android/log.h>
#include <algorithm>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>
#include <string>
#include <vector>

#include "whisper.h"

#define LOG_TAG "musicbox_whisper"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

constexpr int kSampleRate = 16000;
constexpr int kChunkSamples = 30 * kSampleRate;    // 每段 30 秒（whisper 窗口）
constexpr int kOverlapSamples = 2 * kSampleRate;   // 段间重叠 2 秒防切词
constexpr int kStepSamples = kChunkSamples - kOverlapSamples;

struct ProgressCtx {
    JNIEnv *env;
    jobject callback;      // WhisperBridge.ProgressCallback
    jmethodID onProgress;  // (I)V
    int chunkIndex;
    int chunkCount;
};

void reportProgress(ProgressCtx *ctx, int percent) {
    if (ctx && ctx->callback && ctx->onProgress) {
        ctx->env->CallVoidMethod(ctx->callback, ctx->onProgress,
                                 std::clamp(percent, 0, 100));
        if (ctx->env->ExceptionCheck()) ctx->env->ExceptionClear();
    }
}

// whisper 内部进度（单个 30 秒段内）映射到整首进度。
void progressCallback(struct whisper_context *, struct whisper_state *,
                      int progress, void *userData) {
    auto *ctx = static_cast<ProgressCtx *>(userData);
    if (!ctx || ctx->chunkCount <= 0) return;
    const int total =
            (ctx->chunkIndex * 100 + std::clamp(progress, 0, 100)) /
            ctx->chunkCount;
    reportProgress(ctx, total);
}

std::string jstringToStd(JNIEnv *env, jstring s) {
    if (!s) return "";
    const char *chars = env->GetStringUTFChars(s, nullptr);
    std::string out = chars ? chars : "";
    if (chars) env->ReleaseStringUTFChars(s, chars);
    return out;
}

// whisper 输出是标准 UTF-8，NewStringUTF 要求 modified UTF-8，
// 遇到补充平面字符等可能出问题；改走 byte[] + String(bytes, "UTF-8")。
jstring makeJavaString(JNIEnv *env, const std::string &s) {
    jclass stringCls = env->FindClass("java/lang/String");
    if (!stringCls) return nullptr;
    jmethodID ctor = env->GetMethodID(stringCls, "<init>", "([BLjava/lang/String;)V");
    if (!ctor) return nullptr;
    jbyteArray bytes = env->NewByteArray((jsize)s.size());
    if (!bytes) return nullptr;
    env->SetByteArrayRegion(bytes, 0, (jsize)s.size(),
                            reinterpret_cast<const jbyte *>(s.data()));
    jstring charset = env->NewStringUTF("UTF-8");
    jobject result = env->NewObject(stringCls, ctor, bytes, charset);
    env->DeleteLocalRef(bytes);
    if (charset) env->DeleteLocalRef(charset);
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return nullptr;
    }
    return static_cast<jstring>(result);
}

// native 信号崩溃记录：崩前把信号号写进诊断日志，再恢复默认处理照常崩溃，
// 保证下次真机闪退有据可查（日志最后一行即崩溃点附近）。
char g_crashLogPath[512] = {0};

// 识别关键步骤落诊断日志：崩溃时最后一行即崩溃点（v1.2.3 细化，
// 上一版只能看到「native 识别开始」，分不清模型加载还是首段计算）。
void logStep(const char *step) {
    if (!g_crashLogPath[0]) return;
    int fd = open(g_crashLogPath, O_WRONLY | O_APPEND | O_CREAT, 0644);
    if (fd < 0) return;
    char buf[256];
    int n = snprintf(buf, sizeof(buf), "native 步骤: %s\n", step);
    if (n > 0) (void)write(fd, buf, (size_t)n);
    close(fd);
}

void crashSignalHandler(int sig) {
    if (g_crashLogPath[0]) {
        int fd = open(g_crashLogPath, O_WRONLY | O_APPEND | O_CREAT, 0644);
        if (fd >= 0) {
            char buf[128];
            int n = snprintf(buf, sizeof(buf),
                             "native 信号崩溃 signal=%d（%s）\n", sig,
                             sig == SIGILL ? "SIGILL 非法指令"
                             : sig == SIGSEGV ? "SIGSEGV 段错误"
                             : sig == SIGABRT ? "SIGABRT"
                                              : "其他");
            if (n > 0) (void)write(fd, buf, (size_t)n);
            close(fd);
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

}  // namespace

extern "C" JNIEXPORT void JNICALL
Java_com_tranger1234_musicbox_WhisperBridge_nativeInstallCrashHandler(
        JNIEnv *env, jobject /*thiz*/, jstring logPath) {
    const std::string path = jstringToStd(env, logPath);
    snprintf(g_crashLogPath, sizeof(g_crashLogPath), "%s", path.c_str());
    struct sigaction sa {};
    sa.sa_handler = crashSignalHandler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0;
    sigaction(SIGSEGV, &sa, nullptr);
    sigaction(SIGILL, &sa, nullptr);
    sigaction(SIGABRT, &sa, nullptr);
    sigaction(SIGBUS, &sa, nullptr);
    sigaction(SIGFPE, &sa, nullptr);
}

extern "C" JNIEXPORT jobject JNICALL
Java_com_tranger1234_musicbox_WhisperBridge_nativeTranscribe(
        JNIEnv *env, jobject /*thiz*/, jstring modelPath, jshortArray pcm,
        jstring language, jobject callback) {
    if (!modelPath || !pcm) {
        LOGE("null argument");
        return nullptr;
    }
    const std::string model = jstringToStd(env, modelPath);
    const std::string lang = jstringToStd(env, language);
    const jsize nSamples = env->GetArrayLength(pcm);
    if (nSamples <= 0) {
        LOGE("empty pcm");
        return nullptr;
    }
    LOGI("transcribe: model=%s lang=%s samples=%d (%.1fs)", model.c_str(),
         lang.c_str(), (int)nSamples, nSamples / (double)kSampleRate);

    logStep("nativeTranscribe 进入，开始加载模型");
    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = false;
    whisper_context *ctx =
            whisper_init_from_file_with_params(model.c_str(), cparams);
    if (!ctx) {
        LOGE("failed to load model: %s", model.c_str());
        logStep("模型加载失败（返回空）");
        return nullptr;
    }
    logStep("模型加载完成");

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
    // 关键速度修复：默认 temperature_inc=0.2 + best_of=5 时，音乐类音频
    // 很容易不满足熵/置信阈值，同一段会被升温重试最多 6 轮、每轮 5 个候选，
    // 手机上等于慢几十倍。歌词识别单轮贪心足够，关掉重试。
    params.temperature = 0.0f;
    params.temperature_inc = 0.0f;
    params.greedy.best_of = 1;
    // 线程数封顶 4：大核跑满即可，拉上小核只会拖尾、发热、饿死 UI。
    int threads = 4;
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    if (cores > 0) threads = (int)std::clamp<long>(cores / 2, 2, 4);
    params.n_threads = threads;
    LOGI("threads=%d cores=%ld", threads, cores);

    const int chunkCount =
            (int)((nSamples + kStepSamples - 1) / kStepSamples);
    ProgressCtx pctx{env, callback, nullptr, 0, chunkCount};
    if (callback) {
        jclass cls = env->GetObjectClass(callback);
        if (cls) pctx.onProgress = env->GetMethodID(cls, "onProgress", "(I)V");
        if (pctx.onProgress) {
            params.progress_callback = progressCallback;
            params.progress_callback_user_data = &pctx;
        }
    }
    reportProgress(&pctx, 0);

    jclass arrayListCls = env->FindClass("java/util/ArrayList");
    if (!arrayListCls) {
        whisper_free(ctx);
        return nullptr;
    }
    jmethodID listInit = env->GetMethodID(arrayListCls, "<init>", "()V");
    jmethodID listAdd =
            env->GetMethodID(arrayListCls, "add", "(Ljava/lang/Object;)Z");
    jobject list = env->NewObject(arrayListCls, listInit);
    if (!list || !listAdd) {
        whisper_free(ctx);
        return nullptr;
    }

    std::vector<jshort> chunkRaw(kChunkSamples);
    std::vector<float> chunkFloat(kChunkSamples);
    std::string lastLine;
    int totalSegments = 0;

    for (int chunk = 0; chunk < chunkCount; chunk++) {
        pctx.chunkIndex = chunk;
        const jsize start = (jsize)chunk * kStepSamples;
        const jsize len = std::min<jsize>(kChunkSamples, nSamples - start);
        const bool isLast = (chunk == chunkCount - 1);
        env->GetShortArrayRegion(pcm, start, len, chunkRaw.data());
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
            LOGE("GetShortArrayRegion failed at chunk %d", chunk);
            whisper_free(ctx);
            return nullptr;
        }
        for (jsize i = 0; i < len; i++) {
            chunkFloat[i] = chunkRaw[i] / 32768.0f;
        }

        if (chunk == 0) logStep("首段识别开始");
        const int rc = whisper_full(ctx, params, chunkFloat.data(), len);
        if (chunk == 0) logStep("首段识别完成");
        if (rc != 0) {
            LOGE("whisper_full failed chunk %d/%d rc=%d", chunk + 1,
                 chunkCount, rc);
            whisper_free(ctx);
            return nullptr;
        }

        const int64_t chunkStartMs = (int64_t)start * 1000 / kSampleRate;
        // 非最后一段只保留核心区（前 28 秒）开始的分段，重叠区交给下一段，
        // 避免重复歌词；最后一段全收。
        const int64_t coreEndMs =
                chunkStartMs + (int64_t)kStepSamples * 1000 / kSampleRate;
        const int nSegments = whisper_full_n_segments(ctx);
        for (int i = 0; i < nSegments; i++) {
            const int64_t t0 =
                    chunkStartMs + whisper_full_get_segment_t0(ctx, i) * 10;
            const int64_t t1 =
                    chunkStartMs + whisper_full_get_segment_t1(ctx, i) * 10;
            if (!isLast && t0 >= coreEndMs) continue;
            const char *text = whisper_full_get_segment_text(ctx, i);
            char buf[64];
            snprintf(buf, sizeof(buf), "%lld\t%lld\t", (long long)t0,
                     (long long)t1);
            std::string line = std::string(buf) + (text ? text : "");
            if (line == lastLine) continue;
            lastLine = line;
            jstring jline = makeJavaString(env, line);
            if (!jline) continue;
            env->CallBooleanMethod(list, listAdd, jline);
            env->DeleteLocalRef(jline);
            if (env->ExceptionCheck()) env->ExceptionClear();
            totalSegments++;
        }
        reportProgress(&pctx, (chunk + 1) * 100 / chunkCount);
        LOGI("chunk %d/%d done, segments so far %d", chunk + 1, chunkCount,
             totalSegments);
    }

    LOGI("done: %d segments", totalSegments);
    whisper_free(ctx);
    return list;
}
