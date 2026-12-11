import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'core.dart';
import 'widgets.dart';

/// 平台加密下载格式：只列出并标注不支持，绝不尝试解密（版权保护）。
const encryptedExtensions = {
  'kgg',
  'ncm',
  'mflac',
  'mgg',
  'kgm',
  'kgma',
  'qmc',
  'qmc0',
  'qmc2',
  'qmc3',
  'qmcflac',
  'qmcogg',
};

enum SongSource {
  netease('网易云'),
  qq('QQ音乐'),
  kugou('酷狗'),
  local('本地');

  const SongSource(this.label);
  final String label;
}

class LibrarySong {
  LibrarySong({
    required this.uri,
    required this.name,
    required this.title,
    required this.artist,
    required this.durationMs,
    required this.sizeBytes,
    required this.folder,
    required this.path,
    this.badHeader = false,
  });

  final String uri;
  final String name;
  final String title;
  final String artist;
  final int durationMs;
  final int sizeBytes;
  final String folder;
  final String path;

  /// 原生侧文件头校验结果：扩展名像普通格式但魔数不对（如酷狗
  /// .kgg.flac 伪装成 FLAC、真 FLAC 头应为 fLaC），按加密/不支持处理。
  final bool badHeader;

  String get ext =>
      p.extension(name).replaceFirst('.', '').toLowerCase();
  bool get encrypted =>
      badHeader ||
      encryptedExtensions.contains(ext) ||
      name.toLowerCase().endsWith('.kgg.flac');
  bool get supported => supportedExtensions.contains(ext) && !encrypted;

  String get displayTitle =>
      title.trim().isNotEmpty ? title.trim() : p.basenameWithoutExtension(name);

  SongSource get source {
    final hay = '${folder.toLowerCase()}/${path.toLowerCase()}';
    if (hay.contains('netease') || hay.contains('cloudmusic')) {
      return SongSource.netease;
    }
    if (hay.contains('qqmusic')) return SongSource.qq;
    if (hay.contains('kgmusic') || hay.contains('kugou')) {
      return SongSource.kugou;
    }
    return SongSource.local;
  }

  factory LibrarySong.fromMap(Map<dynamic, dynamic> m) => LibrarySong(
        uri: '${m['uri'] ?? ''}',
        name: '${m['name'] ?? ''}',
        title: '${m['title'] ?? ''}',
        artist: '${m['artist'] ?? ''}',
        durationMs: (m['durationMs'] as num? ?? 0).toInt(),
        sizeBytes: (m['sizeBytes'] as num? ?? 0).toInt(),
        folder: '${m['folder'] ?? ''}',
        path: '${m['path'] ?? ''}',
        badHeader: m['badHeader'] == true,
      );
}

/// 本地曲库的安卓原生通道（与 MainActivity 的 musicbox/platform 共用）。
class LibraryChannel {
  static const _channel = MethodChannel('musicbox/platform');

  static Future<bool> hasPermission() async {
    try {
      return await _channel.invokeMethod<bool>('hasAudioPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestAudioPermission') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<List<LibrarySong>> scanMediaStore() async {
    final list = await _channel.invokeListMethod<dynamic>('scanMediaStore');
    return [
      for (final it in list ?? const [])
        if (it is Map) LibrarySong.fromMap(it),
    ];
  }

  /// SAF 选择文件夹并扫描；用户取消返回 null。
  static Future<List<LibrarySong>?> pickFolder() async {
    final list = await _channel.invokeListMethod<dynamic>('pickFolder');
    if (list == null) return null;
    return [
      for (final it in list)
        if (it is Map) LibrarySong.fromMap(it),
    ];
  }

  /// 把选中的曲库文件复制到应用缓存，返回可直接识别的文件路径。
  static Future<List<String>> materialize(List<LibrarySong> songs) async {
    final paths = await _channel.invokeListMethod<String>(
      'materializeFiles',
      {
        'items': [
          for (final s in songs) {'uri': s.uri, 'name': s.name},
        ],
      },
    );
    return paths ?? const [];
  }
}

String _fmtDuration(int ms) {
  if (ms <= 0) return '';
  final d = Duration(milliseconds: ms);
  final mm = d.inMinutes.toString().padLeft(2, '0');
  final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$mm:$ss';
}

String _fmtSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

/// 本地曲库页：扫描手机已下载歌曲，按来源筛选、多选后加入识别队列。
class LibraryTab extends StatefulWidget {
  const LibraryTab({
    super.key,
    required this.controller,
    required this.onAddedToQueue,
  });

  final AppController controller;

  /// 加入队列后切回首页。
  final VoidCallback onAddedToQueue;

  @override
  State<LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends State<LibraryTab> {
  bool _permissionChecked = false;
  bool _hasPermission = false;
  bool _scanning = false;
  bool _adding = false;
  bool _scannedOnce = false;
  String? _error;
  List<LibrarySong> _songs = [];
  final Set<String> _selectedUris = {};
  SongSource? _filter; // null = 全部
  String _query = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final has = await LibraryChannel.hasPermission();
    if (!mounted) return;
    setState(() {
      _permissionChecked = true;
      _hasPermission = has;
    });
    if (has) _scan();
  }

  Future<void> _requestAndScan() async {
    final granted = await LibraryChannel.requestPermission();
    if (!mounted) return;
    setState(() => _hasPermission = granted);
    if (granted) {
      _scan();
    } else {
      setState(() => _error = '没有音频读取权限，无法扫描曲库。'
          '点「授权并扫描」重新授权，或在系统设置里给 musicBox 开启「音乐和音频」权限；'
          '也可以用下面的「选择文件夹导入」，不需要这个权限。');
    }
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      final songs = await LibraryChannel.scanMediaStore();
      if (!mounted) return;
      setState(() {
        _songs = songs;
        _scannedOnce = true;
        _selectedUris.removeWhere(
          (uri) => !songs.any((s) => s.uri == uri && s.supported),
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '扫描失败：$e。可以改用「选择文件夹导入」。');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _pickFolder() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      final songs = await LibraryChannel.pickFolder();
      if (!mounted) return;
      if (songs != null) {
        // 合并进列表（按 uri 去重），文件夹里找到的排在前面方便勾选
        final existing = _songs.map((s) => s.uri).toSet();
        setState(() {
          _songs = [
            ...songs.where((s) => !existing.contains(s.uri)),
            ..._songs,
          ];
          _scannedOnce = true;
        });
        widget.controller.setStatus(
          songs.isEmpty
              ? '所选文件夹里没有找到音频文件'
              : '从文件夹找到 ${songs.length} 个音频文件，勾选后加入队列',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '文件夹扫描失败：$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  List<LibrarySong> get _visible {
    final q = _query.trim().toLowerCase();
    return _songs.where((s) {
      if (_filter != null && s.source != _filter) return false;
      if (q.isEmpty) return true;
      return s.displayTitle.toLowerCase().contains(q) ||
          s.artist.toLowerCase().contains(q) ||
          s.name.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _addSelected() async {
    final chosen = _songs
        .where((s) => s.supported && _selectedUris.contains(s.uri))
        .toList();
    if (chosen.isEmpty || _adding) return;
    setState(() => _adding = true);
    try {
      final paths = await LibraryChannel.materialize(chosen);
      if (!mounted) return;
      widget.controller.addFiles(paths);
      if (paths.length < chosen.length) {
        widget.controller.setStatus(
          '已加入 ${paths.length} 首，${chosen.length - paths.length} 首读取失败'
          '（文件可能已被移动或删除）',
        );
      }
      setState(() => _selectedUris.clear());
      widget.onAddedToQueue();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '加入队列失败：$e');
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final selectable = visible.where((s) => s.supported).toList();
    final allSelected = selectable.isNotEmpty &&
        selectable.every((s) => _selectedUris.contains(s.uri));
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
          child: LiquidGlass(
            radius: 24,
            blur: 16,
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '本地曲库',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _scannedOnce
                            ? '共 ${_songs.length} 首 · 已选 ${_selectedUris.length} 首'
                            : '扫描手机已下载的歌曲，批量识别',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                    if (_scanning)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white70,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                _searchField(),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _filterChip('全部', _filter == null,
                          () => setState(() => _filter = null)),
                      for (final src in SongSource.values) ...[
                        const SizedBox(width: 8),
                        _filterChip(
                          src.label,
                          _filter == src,
                          () => setState(() => _filter = src),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _smallButton(
                      allSelected
                          ? Icons.deselect_rounded
                          : Icons.select_all_rounded,
                      allSelected ? '取消全选' : '全选当前',
                      selectable.isEmpty
                          ? null
                          : () => setState(() {
                                if (allSelected) {
                                  _selectedUris.removeAll(
                                    selectable.map((s) => s.uri),
                                  );
                                } else {
                                  _selectedUris
                                      .addAll(selectable.map((s) => s.uri));
                                }
                              }),
                    ),
                    const SizedBox(width: 8),
                    _smallButton(
                      Icons.refresh_rounded,
                      '重新扫描',
                      _scanning
                          ? null
                          : (_hasPermission ? _scan : _requestAndScan),
                    ),
                    const SizedBox(width: 8),
                    _smallButton(
                      Icons.folder_open_rounded,
                      '选择文件夹',
                      _scanning ? null : _pickFolder,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: LiquidGlass(
              radius: 20,
              blur: 12,
              tintAlpha: 0.12,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: Color(0xFFFCA5A5),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        color: Color(0xFFFECACA),
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(child: _body(visible)),
        if (_selectedUris.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 108),
            child: GestureDetector(
              onTap: _adding ? null : _addSelected,
              child: Opacity(
                opacity: _adding ? 0.65 : 1,
                child: Container(
                  height: 54,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    gradient: const LinearGradient(
                      colors: [Color(0xFF8B6CFF), Color(0xFF38BDF8)],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF7C5CFF).withValues(alpha: 0.5),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_adding)
                        const SizedBox(
                          width: 19,
                          height: 19,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        )
                      else
                        const Icon(
                          Icons.playlist_add_rounded,
                          color: Colors.white,
                        ),
                      const SizedBox(width: 8),
                      Text(
                        _adding
                            ? '正在加入…'
                            : '加入识别队列（${_selectedUris.length} 首）',
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _body(List<LibrarySong> visible) {
    if (!_permissionChecked || (_scanning && _songs.isEmpty)) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DotGridLoader(size: 100),
            SizedBox(height: 16),
            Text('正在扫描手机曲库…', style: TextStyle(color: Colors.white70)),
          ],
        ),
      );
    }
    if (!_hasPermission && _songs.isEmpty) {
      return _emptyCard(
        icon: Icons.lock_outline_rounded,
        text: '需要「音乐和音频」读取权限，才能扫描酷狗 / 网易云 / QQ音乐'
            '已下载到手机的歌曲。\n授权后只在本机读取，不上传任何文件。',
        buttonLabel: '授权并扫描',
        onPressed: _requestAndScan,
      );
    }
    if (visible.isEmpty) {
      return _emptyCard(
        icon: Icons.library_music_outlined,
        text: _songs.isEmpty
            ? '没扫描到歌曲。有些 App 的下载目录系统没收录，'
                '可以点「选择文件夹」手动找：\n'
                '网易云常见目录 netease/cloudmusic/Music\n'
                'QQ音乐常见目录 qqmusic/song\n'
                '酷狗常见目录 kgmusic/download\n'
                '加密格式（ncm/mflac/kgm/kgg 等）为平台版权保护，无法识别；'
                '普通 MP3/FLAC 文件可以正常批量识别。'
            : '当前筛选下没有歌曲，换个来源或清空搜索试试。',
        buttonLabel: '选择文件夹导入',
        onPressed: _pickFolder,
      );
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        20,
        2,
        20,
        _selectedUris.isNotEmpty ? 16 : 120,
      ),
      itemCount: visible.length,
      itemBuilder: (context, i) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _songCard(visible[i]),
      ),
    );
  }

  Widget _emptyCard({
    required IconData icon,
    required String text,
    required String buttonLabel,
    required VoidCallback onPressed,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 110),
        child: LiquidGlass(
          padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 38, color: Colors.white38),
              const SizedBox(height: 14),
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white60,
                  fontSize: 13,
                  height: 1.65,
                ),
              ),
              const SizedBox(height: 18),
              GestureDetector(
                onTap: onPressed,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                    child: Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 26),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: Colors.white.withValues(alpha: 0.16),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Center(
                        child: Text(
                          buttonLabel,
                          style: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _songCard(LibrarySong song) {
    final selected = _selectedUris.contains(song.uri);
    final dim = !song.supported;
    final meta = [
      song.source.label,
      song.ext.toUpperCase(),
      _fmtDuration(song.durationMs),
      _fmtSize(song.sizeBytes),
    ].where((s) => s.isNotEmpty).join(' · ');
    return GestureDetector(
      onTap: song.supported
          ? () => setState(() {
                if (selected) {
                  _selectedUris.remove(song.uri);
                } else {
                  _selectedUris.add(song.uri);
                }
              })
          : null,
      child: Opacity(
        opacity: dim ? 0.45 : 1,
        child: LiquidGlass(
          radius: 22,
          blur: 14,
          tintAlpha: selected ? 0.17 : 0.09,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (selected
                          ? const Color(0xFF7C5CFF)
                          : Colors.white)
                      .withValues(alpha: selected ? 0.45 : 0.12),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: selected ? 0.6 : 0.3),
                  ),
                ),
                child: Icon(
                  dim
                      ? Icons.lock_rounded
                      : (selected
                          ? Icons.check_rounded
                          : Icons.music_note_rounded),
                  size: 20,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (song.artist.trim().isNotEmpty &&
                            song.artist.trim() != '<unknown>')
                          song.artist.trim(),
                        meta,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                      ),
                    ),
                    if (song.folder.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          song.folder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white30,
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (song.encrypted)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Text(
                    '加密格式，不支持',
                    style: TextStyle(color: Color(0xFFFCD34D), fontSize: 11),
                  ),
                )
              else if (!song.supported)
                const Text(
                  '格式不支持',
                  style: TextStyle(color: Colors.white38, fontSize: 11.5),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _searchField() {
    return Container(
      height: 44,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: Colors.white.withValues(alpha: 0.10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
      ),
      child: TextField(
        onChanged: (v) => setState(() => _query = v),
        style: const TextStyle(fontSize: 14),
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 19,
            color: Colors.white54,
          ),
          hintText: '搜索歌名 / 歌手',
          hintStyle: TextStyle(color: Colors.white38, fontSize: 13.5),
          contentPadding: EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }

  Widget _filterChip(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected
              ? const Color(0xFF7C5CFF).withValues(alpha: 0.42)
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
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
            color: selected ? Colors.white : Colors.white70,
          ),
        ),
      ),
    );
  }

  Widget _smallButton(IconData icon, String label, VoidCallback? onPressed) {
    return GestureDetector(
      onTap: onPressed,
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: Colors.white.withValues(alpha: 0.12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Colors.white),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
      ),
    );
  }
}
