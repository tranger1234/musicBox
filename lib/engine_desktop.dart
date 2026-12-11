import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'core.dart';
import 'embedded_lyrics.dart';

/// Windows / 桌面引擎：ffmpeg 转 16kHz 单声道 WAV + whisper-cli 子进程。
class DesktopEngine implements TranscribeEngine {
  /// 在 exe 同目录的 tools/ 下递归找工具，找不到就退回系统 PATH 里的名字。
  String _findTool(String exeName) {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      p.join(exeDir, 'tools', 'ffmpeg', exeName),
      p.join(exeDir, 'tools', 'whisper', exeName),
      p.join(exeDir, 'tools', exeName),
      p.join(exeDir, exeName),
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    final toolsDir = Directory(p.join(exeDir, 'tools'));
    if (toolsDir.existsSync()) {
      for (final e in toolsDir.listSync(recursive: true)) {
        if (e is File && p.basename(e.path).toLowerCase() == exeName) {
          return e.path;
        }
      }
    }
    return exeName; // 交给 PATH
  }

  String get _ffmpeg => _findTool(Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg');

  String get _ffprobe =>
      _findTool(Platform.isWindows ? 'ffprobe.exe' : 'ffprobe');

  String get _whisper {
    final cli = _findTool(
      Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli',
    );
    if (cli.contains(p.separator)) return cli;
    final main = _findTool(Platform.isWindows ? 'main.exe' : 'main');
    return main.contains(p.separator) ? main : cli;
  }

  String _tail(String s) {
    final lines = s.trim().split('\n');
    return lines.length <= 2
        ? s.trim()
        : lines.sublist(lines.length - 2).join(' ');
  }

  @override
  Future<EmbeddedLyrics?> readEmbeddedLyrics(String audioPath) async {
    try {
      final result = await Process.run(_ffprobe, [
        '-v',
        'error',
        '-show_entries',
        'format_tags:stream_tags',
        '-of',
        'json',
        audioPath,
      ]);
      if (result.exitCode != 0) return null;
      final data = jsonDecode('${result.stdout}') as Map;
      String? findInTags(Object? tags) {
        if (tags is! Map) return null;
        for (final entry in tags.entries) {
          final key = '${entry.key}'.toLowerCase();
          if (key == 'lyrics' ||
              key == 'unsyncedlyrics' ||
              key == 'unsynced lyrics' ||
              key == 'syncedlyrics' ||
              key == 'synced lyrics' ||
              key.startsWith('lyrics-') ||
              key.startsWith('unsyncedlyrics-')) {
            final value = '${entry.value}'.trim();
            if (value.isNotEmpty) return value;
          }
        }
        return null;
      }

      var text = findInTags((data['format'] as Map?)?['tags']);
      if (text == null && data['streams'] is List) {
        for (final stream in data['streams'] as List) {
          if (stream is Map) {
            text = findInTags(stream['tags']);
            if (text != null) break;
          }
        }
      }
      if (text == null) return null;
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
    final tmpDir = await Directory.systemTemp.createTemp('musicbox_');
    try {
      onStage(JobStatus.converting, 0);
      final wavPath = p.join(tmpDir.path, 'input.wav');
      final ff = await Process.run(_ffmpeg, [
        '-y',
        '-i',
        audioPath,
        '-map',
        '0:a:0',
        '-vn',
        '-ar',
        '16000',
        '-ac',
        '1',
        '-c:a',
        'pcm_s16le',
        wavPath,
      ]);
      if (ff.exitCode != 0 || !File(wavPath).existsSync()) {
        throw Exception('ffmpeg 转换失败，请确认文件未损坏。${_tail('${ff.stderr}')}');
      }

      onStage(JobStatus.recognizing, 0);
      final outPrefix = p.join(tmpDir.path, 'out');
      final proc = await Process.start(_whisper, [
        '-m',
        modelPath,
        '-f',
        wavPath,
        '-l',
        language,
        '-oj',
        '-of',
        outPrefix,
        '-pp',
        // 关温度重试：音乐易触发升温多轮重解码，慢数倍且收益低
        '-bo',
        '1',
        '-tpi',
        '0',
        '-t',
        '${math.max(2, Platform.numberOfProcessors - 1)}',
      ]);
      final errBuf = StringBuffer();
      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        errBuf.writeln(line);
        final m = RegExp(r'progress\s*=\s*(\d+)%').firstMatch(line);
        if (m != null) {
          onStage(JobStatus.recognizing, int.parse(m.group(1)!) / 100);
        }
      });
      final outFuture = proc.stdout.transform(utf8.decoder).join();
      final code = await proc.exitCode;
      await outFuture;
      final jsonFile = File('$outPrefix.json');
      if (code != 0 || !jsonFile.existsSync()) {
        throw Exception('whisper 识别失败（退出码 $code）。${_tail(errBuf.toString())}');
      }
      final data = jsonDecode(await jsonFile.readAsString()) as Map;
      final items = (data['transcription'] as List? ?? []);
      return [
        for (final it in items)
          if (it is Map)
            Segment(
              ((it['offsets'] as Map?)?['from'] as num? ?? 0).toInt(),
              ((it['offsets'] as Map?)?['to'] as num? ?? 0).toInt(),
              ('${it['text'] ?? ''}').trim(),
            ),
      ].where((s) => s.text.isNotEmpty).toList();
    } finally {
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
