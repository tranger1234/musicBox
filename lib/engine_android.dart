import 'dart:async';

import 'package:flutter/services.dart';

import 'core.dart';
import 'embedded_lyrics.dart';

/// 安卓引擎：Kotlin 侧内置 FFmpeg 解码为 16kHz 单声道 PCM，
/// JNI 调 whisper.cpp（与 Windows 版同一套 ggml 模型）识别。
class AndroidEngine implements TranscribeEngine {
  static const _method = MethodChannel('musicbox/engine');
  static const _progress = EventChannel('musicbox/engine_progress');

  @override
  Future<EmbeddedLyrics?> readEmbeddedLyrics(String audioPath) async {
    try {
      final text = await _method.invokeMethod<String>('readEmbeddedLyrics', {
        'audioPath': audioPath,
      });
      if (text == null || text.trim().isEmpty) return null;
      final lines = parseLyricText(text);
      return lines.isEmpty ? null : EmbeddedLyrics(lines, 'ffprobe 元数据');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<Segment>> transcribe({
    required String audioPath,
    required String modelPath,
    required String language,
    required void Function(JobStatus stage, double progress) onStage,
  }) async {
    final sub = _progress.receiveBroadcastStream().listen((event) {
      if (event is Map) {
        final stage = event['stage'] == 'converting'
            ? JobStatus.converting
            : JobStatus.recognizing;
        final progress = (event['progress'] as num?)?.toDouble() ?? 0;
        onStage(stage, progress.clamp(0, 1));
      }
    });
    try {
      final result = await _method.invokeListMethod<dynamic>('transcribe', {
        'audioPath': audioPath,
        'modelPath': modelPath,
        'language': language,
      });
      return [
        for (final it in result ?? const [])
          if (it is Map)
            Segment(
              (it['startMs'] as num? ?? 0).toInt(),
              (it['endMs'] as num? ?? 0).toInt(),
              ('${it['text'] ?? ''}').trim(),
            ),
      ].where((s) => s.text.isNotEmpty).toList();
    } on PlatformException catch (e) {
      throw Exception(e.message ?? '安卓识别失败（${e.code}）');
    } finally {
      await sub.cancel();
    }
  }
}

/// 安卓平台能力：分享接收、导出到下载目录、分享面板导出。
class AndroidPlatform {
  static const _channel = MethodChannel('musicbox/platform');

  /// 冷启动时通过分享进入的音频文件路径（已复制到应用缓存）。
  static Future<List<String>> initialSharedFiles() async {
    try {
      final files = await _channel.invokeListMethod<String>(
        'getInitialSharedFiles',
      );
      return files ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// 运行时新分享进来的文件回调（Kotlin 侧 onNewIntent 推送）。
  static void onSharedFiles(void Function(List<String>) handler) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'sharedFiles' && call.arguments is List) {
        handler((call.arguments as List).whereType<String>().toList());
      }
    });
  }

  /// 保存到系统「下载/musicBox」，返回展示用路径；失败返回 null。
  static Future<String?> saveToDownloads(
      String fileName, String content) async {
    try {
      return await _channel.invokeMethod<String>('saveToDownloads', {
        'fileName': fileName,
        'content': content,
      });
    } catch (_) {
      return null;
    }
  }

  /// 实验性 FP16 引擎开关（默认关；开启可能闪退，重启 App 生效）。
  static Future<bool> experimentalFast() async {
    try {
      return await _channel.invokeMethod<bool>('getExperimentalFast') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> setExperimentalFast(bool enabled) async {
    try {
      await _channel.invokeMethod('setExperimentalFast', {'enabled': enabled});
    } catch (_) {}
  }

  /// 分享诊断日志（识别崩溃/失败时导出给开发者排查）。
  static Future<bool> shareLog() async {
    try {
      final ok = await _channel.invokeMethod<bool>('shareLog');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> shareTextFile(String fileName, String content) async {
    try {
      final ok = await _channel.invokeMethod<bool>('shareTextFile', {
        'fileName': fileName,
        'content': content,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
