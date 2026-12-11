import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'core.dart';
import 'engine_android.dart';
import 'widgets.dart';

/// 安卓界面：iOS 26 液态玻璃风格。
/// 视觉参考 LeiBox liquid-glass-navigation（玻璃折射导航、弹簧变形、高光滑动）、
/// glass-folder（玻璃卡片）、dot-status（胶囊状态）、点阵加载，转译为 Flutter 实现。
class MobileHome extends StatefulWidget {
  const MobileHome({super.key, required this.controller});

  final AppController controller;

  @override
  State<MobileHome> createState() => _MobileHomeState();
}

class _MobileHomeState extends State<MobileHome>
    with SingleTickerProviderStateMixin {
  int _tab = 0;
  // 胶囊位置以 tab 索引为单位（0/1/2），必须放宽 AnimationController
  // 默认的 0~1 取值范围，否则目标值 2 会被钳在 1，胶囊滑不到「设置」。
  // 上下各留 1 的余量，让欠阻尼弹簧的过冲能显出来（容器有 ClipRRect 裁剪）。
  late final AnimationController _navAnim = AnimationController(
    vsync: this,
    value: 0,
    lowerBound: -1,
    upperBound: 3,
  );

  AppController get c => widget.controller;

  @override
  void dispose() {
    _navAnim.dispose();
    super.dispose();
  }

  void _goTab(int i) {
    setState(() => _tab = i);
    // 弹簧感滑动：欠阻尼弹簧，高光胶囊带一点过冲落位。
    // 带上当前速度，快速连点切换时胶囊动量连续、不顿挫；
    // 点当前 tab 时目标不变、速度为 0，不产生多余动画，
    // 万一胶囊位置与选中态不一致也能借此重新对齐。
    _navAnim.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 260, damping: 19),
        _navAnim.value,
        i.toDouble(),
        _navAnim.velocity,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        body: Stack(
          children: [
            const _AuroraBackground(),
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  _header(),
                  Expanded(
                    child: IndexedStack(
                      index: _tab,
                      children: [_homeTab(), _lyricsTab(), _settingsTab()],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 22,
              child: SafeArea(top: false, child: _capsuleNav()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 22, 6),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(15),
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF8B6CFF), Color(0xFF38BDF8)],
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF7C5CFF).withValues(alpha: 0.55),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: const Icon(Icons.music_note_rounded, color: Colors.white),
          ),
          const SizedBox(width: 13),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'musicBox',
                  style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800),
                ),
                Text(
                  '本地离线识别 · 音乐提取歌词',
                  style: TextStyle(color: Colors.white60, fontSize: 12.5),
                ),
              ],
            ),
          ),
          StatusPill(
            c.modelReady ? '模型就绪' : '未下模型',
            c.modelReady ? const Color(0xFF34D399) : const Color(0xFFFBBF24),
          ),
        ],
      ),
    );
  }

  // ---------- 首页：添加 + 队列 + 开始识别 ----------

  Widget _homeTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 120),
      children: [
        _addCard(),
        const SizedBox(height: 16),
        _startButton(),
        const SizedBox(height: 18),
        Row(
          children: [
            const Text(
              '识别队列',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 8),
            Text(
              '${c.jobs.length} 个文件',
              style: const TextStyle(color: Colors.white54, fontSize: 12.5),
            ),
            const Spacer(),
            if (c.jobs.isNotEmpty)
              TextButton(
                onPressed: c.busy ? null : c.clearQueue,
                child: const Text('清空'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (c.jobs.isEmpty)
          const LiquidGlass(
            padding: EdgeInsets.symmetric(vertical: 34, horizontal: 20),
            child: Column(
              children: [
                Icon(
                  Icons.queue_music_rounded,
                  size: 38,
                  color: Colors.white38,
                ),
                SizedBox(height: 12),
                Text(
                  '队列是空的\n添加音乐文件，或在其他 App 里把音频分享到 musicBox',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white54, height: 1.6),
                ),
              ],
            ),
          )
        else
          for (final job in c.jobs) ...[
            _jobCard(job),
            const SizedBox(height: 12),
          ],
        const SizedBox(height: 4),
        _statusLine(),
      ],
    );
  }

  Widget _addCard() {
    return LiquidGlass(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: Column(
        children: [
          const Icon(
            Icons.library_music_rounded,
            size: 42,
            color: Colors.white,
          ),
          const SizedBox(height: 12),
          const Text(
            '添加音乐文件',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 5),
          const Text(
            'MP3 / FLAC / M4A / WAV / OGG / WMA / AIFF / APE 等\n可多选排队，也支持从其他 App 分享进来',
            textAlign: TextAlign.center,
            style:
                TextStyle(color: Colors.white60, fontSize: 12.5, height: 1.55),
          ),
          const SizedBox(height: 16),
          _glassButton(
            icon: Icons.add_rounded,
            label: '选择音频文件',
            onPressed: c.pickFiles,
          ),
        ],
      ),
    );
  }

  Widget _startButton() {
    final enabled = !c.busy;
    return GestureDetector(
      onTap: enabled ? c.runQueue : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 200),
        opacity: enabled ? 1 : 0.65,
        child: Container(
          height: 58,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: const LinearGradient(
              colors: [Color(0xFF8B6CFF), Color(0xFF38BDF8)],
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF7C5CFF).withValues(alpha: 0.5),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
            border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (c.busy)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              else
                const Icon(Icons.play_arrow_rounded, color: Colors.white),
              const SizedBox(width: 8),
              Text(
                c.busy ? '识别中…' : '开始识别',
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _jobCard(Job job) {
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
          const Color(0xFFC4B5FD),
          '识别中 ${(job.progress * 100).toStringAsFixed(0)}%',
        ),
      JobStatus.done => (
          Icons.check_circle_rounded,
          const Color(0xFF34D399),
          '完成 · ${job.segments.length} 行',
        ),
      JobStatus.error => (Icons.error_rounded, const Color(0xFFF87171), '失败'),
    };
    return GestureDetector(
      onTap: () {
        c.selectJob(job);
        if (job.segments.isNotEmpty) _goTab(1);
      },
      child: LiquidGlass(
        radius: 24,
        blur: 16,
        tintAlpha: selected ? 0.16 : 0.09,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: 0.18),
                border: Border.all(color: color.withValues(alpha: 0.45)),
              ),
              child: Icon(icon, color: color, size: 21),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(label, style: TextStyle(color: color, fontSize: 12.5)),
                  if (job.status == JobStatus.recognizing ||
                      job.status == JobStatus.converting)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: job.progress > 0 ? job.progress : null,
                          minHeight: 5,
                          backgroundColor: Colors.white.withValues(alpha: 0.14),
                          valueColor: const AlwaysStoppedAnimation(
                            Color(0xFFA78BFA),
                          ),
                        ),
                      ),
                    ),
                  if (job.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        job.error!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFFCA5A5),
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (job.segments.isNotEmpty)
              const Icon(Icons.chevron_right_rounded, color: Colors.white38),
          ],
        ),
      ),
    );
  }

  Widget _statusLine() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.info_outline_rounded, size: 16, color: Colors.white54),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            c.statusLine,
            style: const TextStyle(
                color: Colors.white70, fontSize: 13, height: 1.45),
          ),
        ),
      ],
    );
  }

  // ---------- 歌词页 ----------

  Widget _lyricsTab() {
    final job = c.selected;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: LiquidGlass(
            radius: 24,
            blur: 16,
            padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '歌词结果',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        job?.name ?? '尚未选择文件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
                if (job != null && job.sourceLabel != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '来源：${job.sourceLabel}',
                    style: const TextStyle(
                      color: Color(0xFF7DD3FC),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (job != null && job.segments.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _chipButton(
                        Icons.copy_rounded,
                        '复制全文',
                        () => c.copyAll(job),
                      ),
                      _chipButton(
                        Icons.download_rounded,
                        '导出 LRC',
                        () => c.exportJob(job, 'lrc'),
                      ),
                      _chipButton(
                        Icons.download_rounded,
                        '导出 TXT',
                        () => c.exportJob(job, 'txt'),
                      ),
                      _chipButton(
                        Icons.download_rounded,
                        '导出 SRT',
                        () => c.exportJob(job, 'srt'),
                      ),
                      _chipButton(
                        Icons.ios_share_rounded,
                        '分享',
                        () => _shareSheet(job),
                      ),
                      _chipButton(
                        Icons.refresh_rounded,
                        '重新识别',
                        c.busy ? null : () => c.rerunJobWithWhisper(job),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '每行可直接点击修改，导出到「下载/musicBox」',
                    style: TextStyle(color: Colors.white38, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
        Expanded(child: _lyricsBody(job)),
      ],
    );
  }

  void _shareSheet(Job job) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 26),
        child: LiquidGlass(
          radius: 30,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '分享歌词文件',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              for (final (kind, label) in const [
                ('lrc', 'LRC 歌词'),
                ('txt', 'TXT 文本'),
                ('srt', 'SRT 字幕'),
              ])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.ios_share_rounded,
                    color: Colors.white70,
                  ),
                  title: Text(label),
                  onTap: () {
                    Navigator.pop(context);
                    c.shareJob(job, kind);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _lyricsBody(Job? job) {
    if (job == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            '识别完成后，带时间戳的歌词会出现在这里',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white38, height: 1.6),
          ),
        ),
      );
    }
    if (job.status == JobStatus.recognizing ||
        job.status == JobStatus.converting) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const DotGridLoader(size: 110),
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
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            job.status == JobStatus.done
                ? '没识别出歌词。纯音乐、伴奏太强或人声太弱时会出现这种情况，可以换更大的模型再试。'
                : '在首页添加文件并点「开始识别」，结果会显示在这里',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white38, height: 1.65),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 120),
      itemCount: job.segments.length,
      itemBuilder: (context, i) {
        final s = job.segments[i];
        final controller = c.controllers.putIfAbsent(
          s,
          () => TextEditingController(text: s.text),
        );
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: LiquidGlass(
            radius: 20,
            blur: 12,
            tintAlpha: 0.08,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0xFF38BDF8).withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    fmtLrc(s.startMs),
                    style: const TextStyle(
                      color: Color(0xFF7DD3FC),
                      fontSize: 11.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: controller,
                    maxLines: null,
                    style: const TextStyle(fontSize: 15.5, height: 1.4),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 6),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ---------- 设置页 ----------

  Widget _settingsTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 120),
      children: [
        LiquidGlass(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '识别语言',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  for (final (value, label) in languageOptions)
                    _selectChip(label, c.language == value, () {
                      c.language = value;
                      c.setStatus(c.statusLine);
                    }),
                ],
              ),
              const SizedBox(height: 6),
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
                      style: TextStyle(fontSize: 13.5, color: Colors.white70),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        LiquidGlass(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '识别模型',
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  StatusPill(
                    c.modelReady ? '已就绪' : '未下载',
                    c.modelReady
                        ? const Color(0xFF34D399)
                        : const Color(0xFFFBBF24),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              for (final m in whisperModels) ...[
                _modelRow(m),
                const SizedBox(height: 10),
              ],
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
                      style: TextStyle(fontSize: 13.5, color: Colors.white70),
                    ),
                  ),
                ],
              ),
              if (c.downloading) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: c.downloadProgress > 0 ? c.downloadProgress : null,
                    minHeight: 7,
                    backgroundColor: Colors.white.withValues(alpha: 0.14),
                    valueColor: const AlwaysStoppedAnimation(
                      Color(0xFF38BDF8),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '下载中 ${(c.downloadProgress * 100).toStringAsFixed(0)}% · 建议在 Wi-Fi 下下载',
                  style: const TextStyle(color: Colors.white60, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 14),
              _glassButton(
                icon: Icons.download_rounded,
                label: c.modelReady ? '重新下载模型' : '下载模型',
                onPressed: c.downloading ? null : c.downloadModel,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        LiquidGlass(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '诊断日志',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                '识别闪退或失败时，把日志发给开发者就能定位问题。'
                '日志只含设备型号、CPU 特性和识别步骤，不含音频与歌词内容。',
                style: TextStyle(color: Colors.white60, fontSize: 13, height: 1.6),
              ),
              const SizedBox(height: 14),
              const SizedBox(height: 6),
              _ExperimentalFastToggle(),
              const SizedBox(height: 14),
              _glassButton(
                icon: Icons.bug_report_rounded,
                label: '导出诊断日志',
                onPressed: () async {
                  final ok = await AndroidPlatform.shareLog();
                  if (!ok) c.setStatus('暂无日志，先识别一次再导出');
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const LiquidGlass(
          padding: EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '关于',
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              SizedBox(height: 10),
              Text(
                'musicBox v1.2.4 · 本地离线识别，音频不上传。\n'
                '引擎 whisper.cpp，模型与 Windows 版通用。\n'
                '安卓内置 FFmpeg，支持 MP3 / FLAC / M4A / WAV / OGG / AAC / WMA / OPUS / AIFF / APE / AMR / TTA / WV / SPX 等格式；'
                '有内嵌歌词时优先直接读取，也可重新用 whisper 识别覆盖。平台版权加密格式不支持。\n'
                '伴奏越强、人声越弱，准确率越低；纯音乐可能无结果或出现幻觉文本，导出前请人工检查。',
                style: TextStyle(
                  color: Colors.white60,
                  fontSize: 13,
                  height: 1.65,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _statusLine(),
      ],
    );
  }

  Widget _modelRow(WhisperModel m) {
    final selected = m == c.model;
    return GestureDetector(
      onTap: () => c.selectModel(m),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: selected
              ? const Color(0xFF7C5CFF).withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.06),
          border: Border.all(
            color: selected
                ? const Color(0xFFA78BFA).withValues(alpha: 0.8)
                : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected ? const Color(0xFFC4B5FD) : Colors.white38,
              size: 21,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${m.label} · 约 ${m.sizeMb} MB',
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    m.hint,
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 通用小组件 ----------

  Widget _glassButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    return GestureDetector(
      onTap: onPressed,
      child: Opacity(
        opacity: onPressed == null ? 0.5 : 1,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
            child: Container(
              height: 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: Colors.white.withValues(alpha: 0.16),
                border: Border.all(color: Colors.white.withValues(alpha: 0.4)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: Colors.white),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chipButton(IconData icon, String label, VoidCallback? onPressed) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: Colors.white.withValues(alpha: 0.13),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: Colors.white),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
  }

  Widget _selectChip(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected
              ? const Color(0xFF7C5CFF).withValues(alpha: 0.4)
              : Colors.white.withValues(alpha: 0.08),
          border: Border.all(
            color: selected
                ? const Color(0xFFA78BFA)
                : Colors.white.withValues(alpha: 0.18),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }

  // ---------- 悬浮胶囊导航 ----------

  Widget _capsuleNav() {
    const tabs = [
      (Icons.home_rounded, '首页'),
      (Icons.lyrics_rounded, '歌词'),
      (Icons.tune_rounded, '设置'),
    ];
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
        child: Container(
          height: 68,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.white.withValues(alpha: 0.20),
                Colors.white.withValues(alpha: 0.08),
              ],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 30,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final slot = constraints.maxWidth / tabs.length;
              return Stack(
                children: [
                  AnimatedBuilder(
                    animation: _navAnim,
                    builder: (context, _) {
                      // 滑动时高光胶囊轻微拉伸，模拟液态形变。
                      final stretch = 1 +
                          0.18 *
                              math.sin(_navAnim.value * math.pi).abs() *
                              ((_navAnim.value - _tab).abs().clamp(0, 1));
                      return Positioned(
                        left: slot * _navAnim.value + 6,
                        top: 7,
                        bottom: 7,
                        width: (slot - 12) * stretch.clamp(1, 1.18),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Colors.white.withValues(alpha: 0.34),
                                Colors.white.withValues(alpha: 0.14),
                              ],
                            ),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.45),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < tabs.length; i++)
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _goTab(i),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  tabs[i].$1,
                                  size: 23,
                                  color:
                                      _tab == i ? Colors.white : Colors.white54,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  tabs[i].$2,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: _tab == i
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                    color: _tab == i
                                        ? Colors.white
                                        : Colors.white54,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 彩色氛围背景：深色渐变 + 缓慢漂移的彩色光晕，衬托液态玻璃。
class _AuroraBackground extends StatefulWidget {
  const _AuroraBackground();

  @override
  State<_AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<_AuroraBackground>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        return Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF140F2E), Color(0xFF241447), Color(0xFF0A2436)],
            ),
          ),
          child: Stack(
            children: [
              _blob(
                const Color(0xFF7C5CFF),
                Alignment(-1.1 + 0.5 * t, -0.9 + 0.3 * t),
                340,
              ),
              _blob(
                const Color(0xFF0EA5E9),
                Alignment(1.15 - 0.4 * t, -0.35 + 0.45 * t),
                300,
              ),
              _blob(
                const Color(0xFFEC4899),
                Alignment(-0.9 + 0.35 * t, 1.05 - 0.3 * t),
                280,
              ),
              _blob(
                const Color(0xFF14B8A6),
                Alignment(1.05 - 0.3 * t, 1.1 - 0.4 * t),
                260,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _blob(Color color, Alignment alignment, double size) {
    return Align(
      alignment: alignment,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: 0.5),
              color.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
  }
}


/// 实验性 FP16 引擎开关（默认关）。fast 引擎在部分机型模型加载阶段
/// 闪退（v1.2.2 真机日志），默认用已验证的基线引擎；此开关仅供
/// 愿意尝鲜的用户手动开启，重启 App 后生效。
class _ExperimentalFastToggle extends StatefulWidget {
  @override
  State<_ExperimentalFastToggle> createState() =>
      _ExperimentalFastToggleState();
}

class _ExperimentalFastToggleState extends State<_ExperimentalFastToggle> {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    AndroidPlatform.experimentalFast().then((v) {
      if (mounted) setState(() => _enabled = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Expanded(
          child: Text(
            '实验性 FP16 加速引擎（默认关，开启后重启 App 生效，'
            '部分机型可能闪退）',
            style: TextStyle(color: Colors.white60, fontSize: 13, height: 1.6),
          ),
        ),
        Switch(
          value: _enabled ?? false,
          onChanged: _enabled == null
              ? null
              : (v) async {
                  setState(() => _enabled = v);
                  await AndroidPlatform.setExperimentalFast(v);
                },
        ),
      ],
    );
  }
}
