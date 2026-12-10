import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

void main() {
  runApp(const MusicBoxApp());
}

/// 支持的音频格式（ffmpeg 负责解码，whisper 只吃 16kHz 单声道 WAV）。
const supportedExtensions = [
  'mp3',
  'flac',
  'm4a',
  'wav',
  'ogg',
  'aac',
  'wma',
  'opus',
  'aiff',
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
  WhisperModel('small', 'small 推荐', 466, '中文歌词推荐，明显更准但更慢'),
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
  String get name => p.basename(path);
}

class MusicBoxApp extends StatelessWidget {
  const MusicBoxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'musicBox',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C5CFF),
          brightness: Brightness.dark,
        ),
        fontFamilyFallback: const [
          'Microsoft YaHei',
          'PingFang SC',
          'sans-serif',
        ],
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final List<Job> _jobs = [];
  Job? _selected;
  bool _dragging = false;
  bool _busy = false;
  String _language = 'zh';
  WhisperModel _model = whisperModels[2];
  bool _useMirror = true;
  bool _modelReady = false;
  bool _downloading = false;
  double _downloadProgress = 0;
  String _statusLine = '把音乐文件拖进来，或点「添加文件」';
  final Map<Segment, TextEditingController> _controllers = {};

  @override
  void initState() {
    super.initState();
    _refreshModelState();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ---------- 路径与工具定位 ----------

  Future<Directory> _modelDir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'models'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _modelFile() async =>
      File(p.join((await _modelDir()).path, _model.fileName));

  Future<void> _refreshModelState() async {
    final f = await _modelFile();
    final ok = await f.exists() && await f.length() > 1024 * 1024;
    if (mounted) setState(() => _modelReady = ok);
  }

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

  String get _whisper {
    final cli = _findTool(
      Platform.isWindows ? 'whisper-cli.exe' : 'whisper-cli',
    );
    if (cli.contains(p.separator)) return cli;
    final main = _findTool(Platform.isWindows ? 'main.exe' : 'main');
    return main.contains(p.separator) ? main : cli;
  }

  // ---------- 模型下载 ----------

  Future<void> _downloadModel() async {
    if (_downloading) return;
    final host = _useMirror
        ? 'https://hf-mirror.com'
        : 'https://huggingface.co';
    final url = '$host/ggerganov/whisper.cpp/resolve/main/${_model.fileName}';
    final target = await _modelFile();
    final tmp = File('${target.path}.part');
    setState(() {
      _downloading = true;
      _downloadProgress = 0;
      _statusLine = '正在下载 ${_model.label} 模型（约 ${_model.sizeMb} MB）…';
    });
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
        if (mounted && total > 0) {
          setState(() => _downloadProgress = received / total);
        }
      }
      await sink.close();
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      setState(() {
        _modelReady = true;
        _statusLine = '${_model.label} 模型已就绪，可以开始识别';
      });
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      setState(() => _statusLine = '模型下载失败：$e');
    } finally {
      client.close(force: true);
      if (mounted) setState(() => _downloading = false);
    }
  }

  // ---------- 文件队列 ----------

  void _addFiles(Iterable<String> paths) {
    var added = 0;
    for (final path in paths) {
      final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
      if (!supportedExtensions.contains(ext)) continue;
      if (_jobs.any((j) => j.path == path)) continue;
      _jobs.add(Job(path));
      added++;
    }
    setState(() {
      _selected ??= _jobs.isEmpty ? null : _jobs.first;
      _statusLine = added > 0
          ? '已加入 $added 个文件，队列共 ${_jobs.length} 个'
          : '没有可识别的音频文件（支持 ${supportedExtensions.join('/')}）';
    });
  }

  Future<void> _pickFiles() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择音频文件',
      type: FileType.custom,
      allowedExtensions: supportedExtensions,
    );
    _addFiles(files.map((f) => f.path).whereType<String>());
  }

  // ---------- 识别流水线 ----------

  Future<void> _runQueue() async {
    if (_busy) return;
    if (!_modelReady) {
      setState(() => _statusLine = '请先下载模型（默认 small，约 466 MB）');
      return;
    }
    final pending = _jobs.where((j) => j.status != JobStatus.done).toList();
    if (pending.isEmpty) {
      setState(() => _statusLine = '队列里没有待识别的文件');
      return;
    }
    setState(() => _busy = true);
    for (final job in pending) {
      await _runJob(job);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _statusLine = '队列处理完成';
      });
    }
  }

  Future<void> _runJob(Job job) async {
    final tmpDir = await Directory.systemTemp.createTemp('musicbox_');
    try {
      // 1) ffmpeg 转 16kHz 单声道 WAV
      setState(() {
        job.status = JobStatus.converting;
        job.progress = 0;
        job.error = null;
        _selected = job;
        _statusLine = '正在转换 ${job.name} …';
      });
      final wavPath = p.join(tmpDir.path, 'input.wav');
      final ff = await Process.run(_ffmpeg, [
        '-y',
        '-i',
        job.path,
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

      // 2) whisper.cpp 识别，JSON 带时间戳
      setState(() {
        job.status = JobStatus.recognizing;
        _statusLine = '正在识别 ${job.name}（伴奏会影响准确率，耐心等一下）…';
      });
      final model = await _modelFile();
      final outPrefix = p.join(tmpDir.path, 'out');
      final proc = await Process.start(_whisper, [
        '-m',
        model.path,
        '-f',
        wavPath,
        '-l',
        _language,
        '-oj',
        '-of',
        outPrefix,
        '-pp',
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
            if (m != null && mounted) {
              setState(() => job.progress = int.parse(m.group(1)!) / 100);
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
      job.segments = [
        for (final it in items)
          if (it is Map)
            Segment(
              ((it['offsets'] as Map?)?['from'] as num? ?? 0).toInt(),
              ((it['offsets'] as Map?)?['to'] as num? ?? 0).toInt(),
              ('${it['text'] ?? ''}').trim(),
            ),
      ].where((s) => s.text.isNotEmpty).toList();
      setState(() {
        job.status = JobStatus.done;
        job.progress = 1;
        _statusLine = job.segments.isEmpty
            ? '${job.name} 没识别出歌词（纯音乐或伴奏太强时会出现）'
            : '${job.name} 识别完成，共 ${job.segments.length} 行';
      });
    } catch (e) {
      setState(() {
        job.status = JobStatus.error;
        job.error = '$e';
        _statusLine = '${job.name} 处理失败';
      });
    } finally {
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  String _tail(String s) {
    final lines = s.trim().split('\n');
    return lines.length <= 2
        ? s.trim()
        : lines.sublist(lines.length - 2).join(' ');
  }

  // ---------- 导出 ----------

  String _fmtLrc(int ms) {
    final d = Duration(milliseconds: ms);
    final mm = d.inMinutes.toString().padLeft(2, '0');
    final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
    final cs = ((ms % 1000) ~/ 10).toString().padLeft(2, '0');
    return '[$mm:$ss.$cs]';
  }

  String _fmtSrt(int ms) {
    final d = Duration(milliseconds: ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)},'
        '${(ms % 1000).toString().padLeft(3, '0')}';
  }

  void _syncEdits(Job job) {
    for (final s in job.segments) {
      final c = _controllers[s];
      if (c != null) s.text = c.text.trim();
    }
  }

  Future<void> _export(Job job, String kind) async {
    _syncEdits(job);
    final base = p.basenameWithoutExtension(job.name);
    final String content;
    switch (kind) {
      case 'lrc':
        content = job.segments
            .map((s) => '${_fmtLrc(s.startMs)}${s.text}')
            .join('\n');
      case 'srt':
        final buf = StringBuffer();
        for (var i = 0; i < job.segments.length; i++) {
          final s = job.segments[i];
          buf.writeln(i + 1);
          buf.writeln('${_fmtSrt(s.startMs)} --> ${_fmtSrt(s.endMs)}');
          buf.writeln(s.text);
          buf.writeln();
        }
        content = buf.toString();
      default:
        content = job.segments.map((s) => s.text).join('\n');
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
    setState(() => _statusLine = '已导出到 ${file.path}');
  }

  Future<void> _copyAll(Job job) async {
    _syncEdits(job);
    await Clipboard.setData(
      ClipboardData(text: job.segments.map((s) => s.text).join('\n')),
    );
    setState(() => _statusLine = '歌词全文已复制到剪贴板');
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF17122B), Color(0xFF241447), Color(0xFF0E2A3A)],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _header(),
                const SizedBox(height: 16),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: 380, child: _leftPanel()),
                      const SizedBox(width: 16),
                      Expanded(child: _lyricsPanel()),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _statusBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Row(
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            gradient: const LinearGradient(
              colors: [Color(0xFF7C5CFF), Color(0xFF38BDF8)],
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF7C5CFF).withValues(alpha: 0.45),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: const Icon(Icons.music_note_rounded, color: Colors.white),
        ),
        const SizedBox(width: 14),
        const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'musicBox',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
            ),
            Text(
              '本地离线识别 · 音乐提取歌词 · whisper.cpp',
              style: TextStyle(color: Colors.white60, fontSize: 13),
            ),
          ],
        ),
        const Spacer(),
        _pill(
          _modelReady ? '模型已就绪' : '模型未下载',
          _modelReady ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
        ),
      ],
    );
  }

  Widget _pill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(text, style: TextStyle(color: color, fontSize: 13)),
        ],
      ),
    );
  }

  Widget _glass({required Widget child, EdgeInsets? padding}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: Container(
          padding: padding ?? const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _leftPanel() {
    return Column(
      children: [
        _dropZone(),
        const SizedBox(height: 14),
        _settingsCard(),
        const SizedBox(height: 14),
        Expanded(child: _queueCard()),
      ],
    );
  }

  Widget _dropZone() {
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (detail) {
        setState(() => _dragging = false);
        _addFiles(detail.files.map((f) => f.path));
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          color: _dragging
              ? const Color(0xFF7C5CFF).withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.06),
          border: Border.all(
            color: _dragging
                ? const Color(0xFFA78BFA)
                : Colors.white.withValues(alpha: 0.22),
            width: _dragging ? 2 : 1,
          ),
        ),
        child: Column(
          children: [
            Icon(
              Icons.library_music_rounded,
              size: 40,
              color: _dragging ? Colors.white : Colors.white70,
            ),
            const SizedBox(height: 10),
            Text(
              _dragging ? '松手放进来' : '把音乐文件拖到这里',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            const Text(
              'MP3 / FLAC / M4A / WAV / OGG / AAC / WMA，可多选排队',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _pickFiles,
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加文件'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settingsCard() {
    return _glass(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '识别设置',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('语言', style: TextStyle(color: Colors.white70)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _language,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF241447),
                  underline: const SizedBox.shrink(),
                  items: const [
                    DropdownMenuItem(value: 'zh', child: Text('中文（默认）')),
                    DropdownMenuItem(value: 'auto', child: Text('自动检测')),
                    DropdownMenuItem(value: 'en', child: Text('英文')),
                    DropdownMenuItem(value: 'ja', child: Text('日文')),
                    DropdownMenuItem(value: 'ko', child: Text('韩文')),
                  ],
                  onChanged: (v) => setState(() => _language = v ?? 'zh'),
                ),
              ),
            ],
          ),
          Row(
            children: [
              const Text('模型', style: TextStyle(color: Colors.white70)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<WhisperModel>(
                  value: _model,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF241447),
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final m in whisperModels)
                      DropdownMenuItem(
                        value: m,
                        child: Text('${m.label} · 约 ${m.sizeMb} MB'),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() => _model = v);
                    _refreshModelState();
                  },
                ),
              ),
            ],
          ),
          Text(
            _model.hint,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Switch(
                value: _useMirror,
                onChanged: (v) => setState(() => _useMirror = v),
              ),
              const Expanded(
                child: Text(
                  '用 hf-mirror 镜像下载（国内推荐）',
                  style: TextStyle(fontSize: 13, color: Colors.white70),
                ),
              ),
            ],
          ),
          if (_downloading) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _downloadProgress > 0 ? _downloadProgress : null,
              borderRadius: BorderRadius.circular(8),
            ),
            const SizedBox(height: 6),
            Text(
              '下载中 ${(_downloadProgress * 100).toStringAsFixed(0)}%',
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _downloading ? null : _downloadModel,
                  icon: const Icon(Icons.download_rounded),
                  label: Text(_modelReady ? '重新下载模型' : '下载模型'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _runQueue,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded),
                  label: Text(_busy ? '识别中…' : '开始识别'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _queueCard() {
    return _glass(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '队列',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              if (_jobs.isNotEmpty)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _jobs.clear();
                          _selected = null;
                        }),
                  child: const Text('清空'),
                ),
            ],
          ),
          Expanded(
            child: _jobs.isEmpty
                ? const Center(
                    child: Text(
                      '还没有文件',
                      style: TextStyle(color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    itemCount: _jobs.length,
                    itemBuilder: (context, i) => _jobTile(_jobs[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _jobTile(Job job) {
    final selected = identical(job, _selected);
    final (icon, color, label) = switch (job.status) {
      JobStatus.waiting => (Icons.schedule_rounded, Colors.white54, '等待'),
      JobStatus.converting => (
        Icons.swap_horiz_rounded,
        const Color(0xFF38BDF8),
        '转换中',
      ),
      JobStatus.recognizing => (
        Icons.graphic_eq_rounded,
        const Color(0xFFA78BFA),
        '识别中 ${(job.progress * 100).toStringAsFixed(0)}%',
      ),
      JobStatus.done => (
        Icons.check_circle_rounded,
        const Color(0xFF34D399),
        '完成',
      ),
      JobStatus.error => (Icons.error_rounded, const Color(0xFFF87171), '失败'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _selected = job),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: selected
                ? const Color(0xFF7C5CFF).withValues(alpha: 0.20)
                : Colors.white.withValues(alpha: 0.05),
            border: Border.all(
              color: selected
                  ? const Color(0xFFA78BFA).withValues(alpha: 0.7)
                  : Colors.white.withValues(alpha: 0.08),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    if (job.status == JobStatus.recognizing)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: LinearProgressIndicator(
                          value: job.progress > 0 ? job.progress : null,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    if (job.error != null)
                      Text(
                        job.error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF87171),
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(color: color, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lyricsPanel() {
    final job = _selected;
    return _glass(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '歌词结果',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              if (job != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    job.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                ),
              ] else
                const Spacer(),
              if (job != null && job.segments.isNotEmpty) ...[
                TextButton.icon(
                  onPressed: () => _copyAll(job),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('复制全文'),
                ),
                PopupMenuButton<String>(
                  tooltip: '导出',
                  onSelected: (kind) => _export(job, kind),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'lrc', child: Text('导出 LRC 歌词')),
                    PopupMenuItem(value: 'txt', child: Text('导出 TXT 文本')),
                    PopupMenuItem(value: 'srt', child: Text('导出 SRT 字幕')),
                  ],
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.ios_share_rounded, size: 16),
                        SizedBox(width: 6),
                        Text('导出'),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '每行可直接点击修改，导出时会用修改后的文字',
            style: TextStyle(color: Colors.white38, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Expanded(child: _lyricsBody(job)),
        ],
      ),
    );
  }

  Widget _lyricsBody(Job? job) {
    if (job == null) {
      return const Center(
        child: Text(
          '识别完成后，带时间戳的歌词会出现在这里',
          style: TextStyle(color: Colors.white38),
        ),
      );
    }
    if (job.status == JobStatus.recognizing ||
        job.status == JobStatus.converting) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const DotGridLoader(),
            const SizedBox(height: 18),
            Text(
              job.status == JobStatus.converting
                  ? '正在转换音频格式…'
                  : '正在聆听并识别歌词 ${(job.progress * 100).toStringAsFixed(0)}%',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
      );
    }
    if (job.segments.isEmpty) {
      return Center(
        child: Text(
          job.status == JobStatus.done
              ? '没识别出歌词。纯音乐、伴奏太强或人声太弱时会出现这种情况，\n可以换更大的模型再试。'
              : '点左侧「开始识别」后，这里会显示结果',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white38, height: 1.6),
        ),
      );
    }
    return ListView.builder(
      itemCount: job.segments.length,
      itemBuilder: (context, i) {
        final s = job.segments[i];
        final controller = _controllers.putIfAbsent(
          s,
          () => TextEditingController(text: s.text),
        );
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 86,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _fmtLrc(s.startMs),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF7DD3FC),
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: controller,
                  style: const TextStyle(fontSize: 15.5, height: 1.35),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 6),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _statusBar() {
    return Row(
      children: [
        const Icon(Icons.info_outline_rounded, size: 16, color: Colors.white54),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _statusLine,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ),
        const Text(
          '导出位置：下载文件夹 / musicBox',
          style: TextStyle(color: Colors.white38, fontSize: 12),
        ),
      ],
    );
  }
}

/// 参考 LeiBox「点阵加载」的等待反馈：点阵围绕移动焦点呼吸。
class DotGridLoader extends StatefulWidget {
  const DotGridLoader({super.key});

  @override
  State<DotGridLoader> createState() => _DotGridLoaderState();
}

class _DotGridLoaderState extends State<DotGridLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => CustomPaint(
        size: const Size(120, 120),
        painter: _DotGridPainter(_c.value),
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  _DotGridPainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 9;
    final step = size.width / n;
    final fx = size.width * (0.5 + 0.32 * math.cos(t * 2 * math.pi));
    final fy = size.height * (0.5 + 0.32 * math.sin(t * 2 * math.pi));
    for (var i = 0; i < n; i++) {
      for (var j = 0; j < n; j++) {
        final x = step * (i + 0.5);
        final y = step * (j + 0.5);
        final dist = math.sqrt((x - fx) * (x - fx) + (y - fy) * (y - fy));
        final glow = math.max(0.0, 1 - dist / (size.width * 0.55));
        final radius = 1.6 + 3.4 * glow;
        final paint = Paint()
          ..color = Color.lerp(
            const Color(0xFF38BDF8).withValues(alpha: 0.25),
            const Color(0xFFA78BFA),
            glow,
          )!;
        canvas.drawCircle(Offset(x, y), radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) => old.t != t;
}
