import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';

import 'core.dart';
import 'widgets.dart';

/// Windows / 桌面界面（v1.0 布局，逻辑走 AppController）。
class DesktopHome extends StatefulWidget {
  const DesktopHome({super.key, required this.controller});

  final AppController controller;

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> {
  bool _dragging = false;
  AppController get c => widget.controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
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
        StatusPill(
          c.modelReady ? '模型已就绪' : '模型未下载',
          c.modelReady ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
        ),
      ],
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
        c.addFiles(detail.files.map((f) => f.path));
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
              'MP3 / FLAC / M4A / WAV / OGG / WMA / AIFF / APE 等，可多选排队',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: c.pickFiles,
              icon: const Icon(Icons.add_rounded),
              label: const Text('添加文件'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settingsCard() {
    return LiquidGlass(
      radius: 24,
      blur: 18,
      tintAlpha: 0.07,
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
                  value: c.language,
                  isExpanded: true,
                  dropdownColor: const Color(0xFF241447),
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final (value, label) in languageOptions)
                      DropdownMenuItem(value: value, child: Text(label)),
                  ],
                  onChanged: (v) {
                    c.language = v ?? 'zh';
                    c.setStatus(c.statusLine);
                  },
                ),
              ),
            ],
          ),
          Row(
            children: [
              Switch(
                value: c.zhToSimplified,
                onChanged: (v) {
                  c.zhToSimplified = v;
                  c.setStatus(c.statusLine);
                },
              ),
              const Expanded(
                child: Text(
                  '中文转简体（识别结果繁体自动转简体，内嵌歌词保持原文）',
                  style: TextStyle(fontSize: 13, color: Colors.white70),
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
                  value: c.model,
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
                    if (v != null) c.selectModel(v);
                  },
                ),
              ),
            ],
          ),
          Text(
            c.model.hint,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Switch(
                value: c.useMirror,
                onChanged: (v) {
                  c.useMirror = v;
                  c.setStatus(c.statusLine);
                },
              ),
              const Expanded(
                child: Text(
                  '用 hf-mirror 镜像下载（国内推荐）',
                  style: TextStyle(fontSize: 13, color: Colors.white70),
                ),
              ),
            ],
          ),
          if (c.downloading) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: c.downloadProgress > 0 ? c.downloadProgress : null,
              borderRadius: BorderRadius.circular(8),
            ),
            const SizedBox(height: 6),
            Text(
              '下载中 ${(c.downloadProgress * 100).toStringAsFixed(0)}%',
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: c.downloading ? null : c.downloadModel,
                  icon: const Icon(Icons.download_rounded),
                  label: Text(c.modelReady ? '重新下载模型' : '下载模型'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: c.busy ? null : c.runQueue,
                  icon: c.busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded),
                  label: Text(c.busy ? '识别中…' : '开始识别'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _queueCard() {
    return LiquidGlass(
      radius: 24,
      blur: 18,
      tintAlpha: 0.07,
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
              if (c.jobs.isNotEmpty)
                TextButton(
                  onPressed: c.busy ? null : c.clearQueue,
                  child: const Text('清空'),
                ),
            ],
          ),
          Expanded(
            child: c.jobs.isEmpty
                ? const Center(
                    child: Text(
                      '还没有文件',
                      style: TextStyle(color: Colors.white38),
                    ),
                  )
                : ListView.builder(
                    itemCount: c.jobs.length,
                    itemBuilder: (context, i) => _jobTile(c.jobs[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _jobTile(Job job) {
    final selected = identical(job, c.selected);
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
        onTap: () => c.selectJob(job),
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
    final job = c.selected;
    return LiquidGlass(
      radius: 24,
      blur: 18,
      tintAlpha: 0.07,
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
                  onPressed: c.busy ? null : () => c.rerunJobWithWhisper(job),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('重新识别'),
                ),
                TextButton.icon(
                  onPressed: () => c.copyAll(job),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('复制全文'),
                ),
                PopupMenuButton<String>(
                  tooltip: '导出',
                  onSelected: (kind) => c.exportJob(job, kind),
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
          if (job != null && job.sourceLabel != null) ...[
            const SizedBox(height: 6),
            Text(
              '来源：${job.sourceLabel}',
              style: const TextStyle(
                color: Color(0xFF7DD3FC),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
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
        final controller = c.controllers.putIfAbsent(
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
                  fmtLrc(s.startMs),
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
            c.statusLine,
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
