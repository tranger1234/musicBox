import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'embedded_lyrics.dart';
import 'engine_android.dart';
import 'engine_desktop.dart';
import 'zh_simplify.dart';

/// 支持的音频格式。Windows 与安卓均由内置 ffmpeg 解码。
const supportedExtensions = [
  'mp3',
  'flac',
  'm4a',
  'm4b',
  'wav',
  'wave',
  'ogg',
  'oga',
  'aac',
  'wma',
  'opus',
  'aiff',
  'aif',
  'ape',
  'amr',
  'awb',
  'tta',
  'wv',
  'spx',
  'mp2',
  'mpa',
  'ac3',
  'eac3',
  'dts',
  'mka',
  'mkv',
  'mp4',
  'mov',
  'webm',
  'caf',
  'au',
  'snd',
  'ra',
  'rm',
  'mid',
  'midi',
  'voc',
  'vox',
  'gsm',
  'oma',
  'at3',
  'aa3',
  'shn',
  'aifc',
  'w64',
  'rf64',
  'bwf',
  'm4p',
  '3gp',
  '3gpp',
  'amrwb',
];

/// 文件选择器额外放行平台加密格式，选中后在队列里明确提示不支持，
/// 避免用户以为是软件没读到文件。
final pickerExtensions = [
  ...supportedExtensions,
  ...encryptedExtensions,
];

class WhisperModel {
  const WhisperModel(this.id, this.label, this.sizeMb, this.hint);
  final String id;
  final String label;
  final int sizeMb;
  final String hint;
  String get fileName => 'ggml-$id.bin';
}

const whisperModels = [
  WhisperModel('tiny', 'tiny 极速', 75, '最快，准确率低，适合先试流程'),
  WhisperModel('base', 'base 均衡', 142, '速度与准确率折中'),
  WhisperModel('small', 'small 推荐', 466, '中文歌词推荐，明显更准；手机识别一首约 1~3 分钟'),
  WhisperModel('small-q8_0', 'small 量化版', 252, '精度接近 small，体积与内存减半、识别更快，手机闪退/发热时换它'),
];

const languageOptions = <(String, String)>[
  ('zh', '中文（默认）'),
  ('auto', '自动检测'),
  ('en', '英文'),
  ('ja', '日文'),
  ('ko', '韩文'),
];

class Segment {
  Segment(this.startMs, this.endMs, this.text);
  final int startMs;
  final int endMs;
  String text;
}

enum JobStatus { waiting, converting, recognizing, done, error }

class Job {
  Job(this.path);
  final String path;
  JobStatus status = JobStatus.waiting;
  double progress = 0;
  String? error;
  List<Segment> segments = [];

  /// 结果来源：内嵌歌词（附标签类型）或 whisper 识别。
  String? sourceLabel;
  bool get isEmbeddedLyrics =>
      sourceLabel != null && sourceLabel!.startsWith('内嵌歌词');
  String get name => p.basename(path);
}

/// 平台识别引擎：输入音频文件路径与模型路径，输出带时间戳分段。
/// onStage 汇报 converting / recognizing 及 0~1 进度。
abstract class TranscribeEngine {
  /// ffprobe 元数据兜底读取内嵌歌词；本地标签解析在 core 中先行。
  Future<EmbeddedLyrics?> readEmbeddedLyrics(String audioPath);

  Future<List<Segment>> transcribe({
    required String audioPath,
    required String modelPath,
    required String language,
    required void Function(JobStatus stage, double progress) onStage,
  });
}

String fmtLrc(int ms) {
  final d = Duration(milliseconds: ms);
  final mm = d.inMinutes.toString().padLeft(2, '0');
  final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
  final cs = ((ms % 1000) ~/ 10).toString().padLeft(2, '0');
  return '[$mm:$ss.$cs]';
}

String fmtSrt(int ms) {
  final d = Duration(milliseconds: ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)},'
      '${(ms % 1000).toString().padLeft(3, '0')}';
}

String buildExportContent(List<Segment> segments, String kind) {
  switch (kind) {
    case 'lrc':
      return segments.map((s) => '${fmtLrc(s.startMs)}${s.text}').join('\n');
    case 'srt':
      final buf = StringBuffer();
      for (var i = 0; i < segments.length; i++) {
        final s = segments[i];
        buf.writeln(i + 1);
        buf.writeln('${fmtSrt(s.startMs)} --> ${fmtSrt(s.endMs)}');
        buf.writeln(s.text);
        buf.writeln();
      }
      return buf.toString();
    default:
      return segments.map((s) => s.text).join('\n');
  }
}

/// 全局状态与业务逻辑，桌面 / 安卓两套 UI 共用。
class AppController extends ChangeNotifier {
  AppController({TranscribeEngine? engine})
      : _engine =
            engine ?? (Platform.isAndroid ? AndroidEngine() : DesktopEngine());

  final TranscribeEngine _engine;

  final List<Job> jobs = [];
  Job? selected;
  bool busy = false;
  String language = 'zh';
  WhisperModel model = whisperModels[2];
  bool useMirror = true;

  /// 中文识别结果繁→简（whisper 中文输出常为繁体）。内嵌歌词不转换。
  bool zhToSimplified = true;
  bool modelReady = false;
  bool downloading = false;
  double downloadProgress = 0;
  String statusLine = Platform.isAndroid
      ? '添加音乐文件，或从其他 App 分享音频到 musicBox'
      : '把音乐文件拖进来，或点「添加文件」';
  final Map<Segment, TextEditingController> controllers = {};

  void setStatus(String s) {
    statusLine = s;
    notifyListeners();
  }

  // ---------- 模型 ----------

  Future<Directory> _modelDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'models'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> modelFile() async =>
      File(p.join((await _modelDir()).path, model.fileName));

  Future<void> refreshModelState() async {
    final f = await modelFile();
    modelReady = await f.exists() && await f.length() > 1024 * 1024;
    notifyListeners();
  }

  void selectModel(WhisperModel m) {
    model = m;
    notifyListeners();
    refreshModelState();
  }

  Future<void> downloadModel() async {
    if (downloading) return;
    final host = useMirror ? 'https://hf-mirror.com' : 'https://huggingface.co';
    final url = '$host/ggerganov/whisper.cpp/resolve/main/${model.fileName}';
    final target = await modelFile();
    final tmp = File('${target.path}.part');
    downloading = true;
    downloadProgress = 0;
    statusLine = '正在下载 ${model.label} 模型（约 ${model.sizeMb} MB）…';
    notifyListeners();
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw Exception('下载失败，HTTP ${resp.statusCode}，可切换镜像后重试');
      }
      final total = resp.contentLength;
      var received = 0;
      final sink = tmp.openWrite();
      await for (final chunk in resp) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          downloadProgress = received / total;
          notifyListeners();
        }
      }
      await sink.close();
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      modelReady = true;
      statusLine = '${model.label} 模型已就绪，可以开始识别';
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      statusLine = '模型下载失败：$e';
    } finally {
      client.close(force: true);
      downloading = false;
      notifyListeners();
    }
  }

  // ---------- 文件队列 ----------

  void addFiles(Iterable<String> paths) {
    var added = 0;
    var unsupported = 0;
    for (final path in paths) {
      if (jobs.any((j) => j.path == path)) continue;
      final reason = encryptedFormatReason(path);
      final ext = fileExtension(path);
      if (reason != null) {
        final job = Job(path)
          ..status = JobStatus.error
          ..error = reason;
        jobs.add(job);
        unsupported++;
        added++;
        continue;
      }
      if (!supportedExtensions.contains(ext)) continue;
      jobs.add(Job(path));
      added++;
    }
    selected ??= jobs.isEmpty ? null : jobs.first;
    statusLine = added > 0
        ? unsupported > 0
            ? '已加入 $added 个文件，其中 $unsupported 个为平台加密格式，不支持识别'
            : '已加入 $added 个文件，队列共 ${jobs.length} 个'
        : '没有可识别的音频文件（支持 MP3/FLAC/M4A/WAV/OGG/WMA/AIFF/APE 等）';
    notifyListeners();
  }

  Future<void> pickFiles() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择音频文件',
      type: FileType.custom,
      allowedExtensions: pickerExtensions,
    );
    addFiles(files.map((f) => f.path).whereType<String>());
  }

  void clearQueue() {
    if (busy) return;
    jobs.clear();
    selected = null;
    notifyListeners();
  }

  void selectJob(Job job) {
    selected = job;
    notifyListeners();
  }

  // ---------- 识别 ----------

  Future<void> runQueue() async {
    if (busy) return;
    final pending = jobs
        .where((j) => j.status != JobStatus.done && j.status != JobStatus.error)
        .toList();
    if (pending.isEmpty) {
      setStatus('队列里没有待识别的文件');
      return;
    }
    busy = true;
    notifyListeners();
    for (final job in pending) {
      await _runJob(job);
    }
    busy = false;
    statusLine = '队列处理完成';
    notifyListeners();
  }

  /// 忽略内嵌歌词，强制用 whisper 重新识别并覆盖当前结果。
  Future<void> rerunJobWithWhisper(Job job) async {
    if (busy) return;
    if (!modelReady) {
      setStatus('请先下载模型（默认 small，约 466 MB）');
      return;
    }
    busy = true;
    notifyListeners();
    await _runJob(job, forceWhisper: true);
    busy = false;
    notifyListeners();
  }

  Future<void> _runJob(Job job, {bool forceWhisper = false}) async {
    try {
      final encryptedReason = encryptedFormatReason(job.path);
      if (encryptedReason != null) {
        throw Exception(encryptedReason);
      }
      job.status = JobStatus.converting;
      job.progress = 0;
      job.error = null;
      selected = job;
      statusLine = forceWhisper
          ? '正在用 whisper 重新识别 ${job.name} …'
          : '正在读取 ${job.name} 的内嵌歌词 …';
      notifyListeners();

      if (!forceWhisper) {
        final embedded = await readEmbeddedLyricsFromTags(job.path) ??
            await _engine.readEmbeddedLyrics(job.path);
        if (embedded != null && embedded.lines.isNotEmpty) {
          job.segments = [
            for (final line in embedded.lines)
              Segment(line.startMs, line.endMs, line.text),
          ];
          job.sourceLabel = '内嵌歌词 · ${embedded.tagType}';
          job.status = JobStatus.done;
          job.progress = 1;
          statusLine = '${job.name} 已读取内嵌歌词，共 ${job.segments.length} 行（无需模型）';
          notifyListeners();
          return;
        }
      }

      if (!modelReady) {
        job.status = JobStatus.waiting;
        job.progress = 0;
        statusLine = '${job.name} 没有内嵌歌词，请先下载模型再识别';
        notifyListeners();
        return;
      }
      statusLine = '正在转换 ${job.name} …';
      notifyListeners();
      final modelPath = (await modelFile()).path;
      job.segments = await _engine.transcribe(
        audioPath: job.path,
        modelPath: modelPath,
        language: language,
        onStage: (stage, progress) {
          job.status = stage;
          job.progress = progress;
          statusLine = stage == JobStatus.converting
              ? '正在转换 ${job.name} …'
              : '正在识别 ${job.name}（${(progress * 100).toStringAsFixed(0)}%，伴奏会影响准确率）…';
          notifyListeners();
        },
      );
      // whisper 中文输出常为繁体，后处理转简体（双平台统一在此覆盖）。
      // 自动检测时若结果含假名判为日文，不转换以免误伤日文汉字。
      // 不用 initial prompt 引导简体：音乐场景下提示词有被识别进
      // 结果文本的污染风险，后处理已足够保证简体输出。
      if (zhToSimplified &&
          (language == 'zh' ||
              (language == 'auto' &&
                  !job.segments.any((s) => containsKana(s.text))))) {
        for (final s in job.segments) {
          s.text = toSimplifiedChinese(s.text);
        }
      }
      job.sourceLabel = 'whisper 识别';
      job.status = JobStatus.done;
      job.progress = 1;
      statusLine = job.segments.isEmpty
          ? '${job.name} 没识别出歌词（纯音乐或伴奏太强时会出现）'
          : '${job.name} 识别完成，共 ${job.segments.length} 行';
    } catch (e) {
      job.status = JobStatus.error;
      job.error = '$e';
      statusLine = '${job.name} 处理失败';
    }
    notifyListeners();
  }

  // ---------- 导出 ----------

  void syncEdits(Job job) {
    for (final s in job.segments) {
      final c = controllers[s];
      if (c != null) s.text = c.text.trim();
    }
  }

  Future<void> exportJob(Job job, String kind) async {
    syncEdits(job);
    final base = p.basenameWithoutExtension(job.name);
    final content = buildExportContent(job.segments, kind);
    if (Platform.isAndroid) {
      final where = await AndroidPlatform.saveToDownloads(
        '$base.$kind',
        content,
      );
      setStatus(where != null ? '已导出到 $where' : '导出失败，请改用分享导出');
      return;
    }
    Directory? dir;
    try {
      dir = await getDownloadsDirectory();
    } catch (_) {}
    dir ??= await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(dir.path, 'musicBox'));
    if (!await outDir.exists()) await outDir.create(recursive: true);
    final file = File(p.join(outDir.path, '$base.$kind'));
    await file.writeAsString(content);
    setStatus('已导出到 ${file.path}');
  }

  /// 安卓分享面板导出（桌面无此入口）。
  Future<void> shareJob(Job job, String kind) async {
    syncEdits(job);
    final base = p.basenameWithoutExtension(job.name);
    final ok = await AndroidPlatform.shareTextFile(
      '$base.$kind',
      buildExportContent(job.segments, kind),
    );
    if (!ok) setStatus('分享失败，请改用导出到下载目录');
  }

  Future<void> copyAll(Job job) async {
    syncEdits(job);
    await Clipboard.setData(
      ClipboardData(text: job.segments.map((s) => s.text).join('\n')),
    );
    setStatus('歌词全文已复制到剪贴板');
  }

  @override
  void dispose() {
    for (final c in controllers.values) {
      c.dispose();
    }
    super.dispose();
  }
}
