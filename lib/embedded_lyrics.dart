import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// 文件内嵌歌词。segments 在 core.dart 中定义，为避免循环依赖，这里只返回
/// (startMs, endMs, text) 记录，由 core.dart 转换。
typedef EmbeddedLyricLine = ({int startMs, int endMs, String text});

class EmbeddedLyrics {
  const EmbeddedLyrics(this.lines, this.tagType);
  final List<EmbeddedLyricLine> lines;

  /// 例如 ID3 SYLT、ID3 USLT、Vorbis LYRICS、MP4 ©lyr、APE Lyrics。
  final String tagType;
}

/// 平台版权加密格式。只识别并提示，绝不尝试解密。
const encryptedExtensions = {
  'ncm',
  'mflac',
  'mgg',
  'kgm',
  'kgg',
  'qmc',
  'qmc0',
  'qmc2',
  'qmc3',
  'qmcflac',
  'qmcogg',
  'bkcmp3',
  'bkcflac',
  'tkm',
  'x2m',
  'x3m',
};

String fileExtension(String path) {
  final name = path.split(RegExp(r'[/\\]')).last.toLowerCase();
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1);
}

/// 返回加密/伪装格式的不支持原因；普通文件返回 null。
/// .kgg.flac 等双后缀会先按完整文件名判断，.flac 还会校验 fLaC 文件头。
String? encryptedFormatReason(String path) {
  final name = path.split(RegExp(r'[/\\]')).last.toLowerCase();
  for (final ext in encryptedExtensions) {
    if (name.endsWith('.$ext') || name.contains('.$ext.')) {
      return '这是平台版权加密格式（.$ext），musicBox 不支持解密或识别；'
          '请使用同首歌的普通音频文件（如 MP3 / FLAC）';
    }
  }
  if (name.endsWith('.flac')) {
    try {
      final raf = File(path).openSync();
      try {
        final head = raf.readSync(4);
        // FLAC 可能带 ID3v2 前缀；有 ID3 时不能仅凭前 4 字节判伪装。
        final isFlac = head.length == 4 &&
            head[0] == 0x66 && // f
            head[1] == 0x4c && // L
            head[2] == 0x61 && // a
            head[3] == 0x43; // C
        final hasId3 = head.length >= 3 &&
            head[0] == 0x49 &&
            head[1] == 0x44 &&
            head[2] == 0x33;
        if (!isFlac && !hasId3) {
          return '这个 .flac 文件头不是标准 FLAC，可能是平台加密文件改了后缀，'
              'musicBox 不支持解密或识别';
        }
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      // 读不到文件时交给后续解码流程报具体错误。
    }
  }
  return null;
}

/// 解析 LRC 或纯文本歌词。LRC 支持一行多个时间标签与 [offset:]。
List<EmbeddedLyricLine> parseLyricText(String raw) {
  final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (text.isEmpty) return const [];
  final tagRe = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  final offsetMatch =
      RegExp(r'\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false)
          .firstMatch(text);
  final offset = int.tryParse(offsetMatch?.group(1) ?? '') ?? 0;
  final timed = <({int startMs, String text})>[];
  final plain = <String>[];

  for (final rawLine in text.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final matches = tagRe.allMatches(line).toList();
    if (matches.isNotEmpty) {
      final lyric = line.replaceAll(tagRe, '').trim();
      if (lyric.isEmpty) continue;
      for (final m in matches) {
        final minutes = int.parse(m.group(1)!);
        final seconds = int.parse(m.group(2)!);
        var fraction = m.group(3) ?? '0';
        if (fraction.length == 1) fraction = '${fraction}00';
        if (fraction.length == 2) fraction = '${fraction}0';
        final ms = math.max(
          0,
          (minutes * 60 + seconds) * 1000 + int.parse(fraction) + offset,
        );
        timed.add((startMs: ms, text: lyric));
      }
    } else if (!RegExp(r'^\[(ti|ar|al|by|offset|re|ve):', caseSensitive: false)
        .hasMatch(line)) {
      plain.add(line);
    }
  }

  if (timed.isNotEmpty) {
    timed.sort((a, b) => a.startMs.compareTo(b.startMs));
    return [
      for (var i = 0; i < timed.length; i++)
        (
          startMs: timed[i].startMs,
          endMs: i + 1 < timed.length
              ? math.max(timed[i].startMs, timed[i + 1].startMs)
              : timed[i].startMs + 4000,
          text: timed[i].text,
        ),
    ];
  }
  return [
    for (final line in plain) (startMs: 0, endMs: 0, text: line),
  ];
}

/// 本地标签解析：ID3v2 USLT/SYLT、FLAC/Ogg/Opus Vorbis Comment、
/// MP4 ©lyr、APE Lyrics。解析失败返回 null，再由 ffprobe 兜底。
Future<EmbeddedLyrics?> readEmbeddedLyricsFromTags(String path) async {
  try {
    final file = File(path);
    final length = await file.length();
    if (length <= 0) return null;
    // 标签通常在文件头/尾。完整读入大文件会占内存，因此只读头尾各 16MB；
    // MP4 的 moov 可能在尾部，APE 标签也在尾部。
    const chunk = 16 * 1024 * 1024;
    final headLength = math.min(length, chunk);
    final raf = await file.open();
    try {
      final head = await raf.read(headLength);
      Uint8List tail = head;
      var tailOffset = 0;
      if (length > chunk) {
        tailOffset = length - chunk;
        await raf.setPosition(tailOffset);
        tail = await raf.read(chunk);
      }
      return _parseId3(head) ??
          _parseFlac(head) ??
          _parseOgg(head) ??
          _parseMp4(head, 0) ??
          (tailOffset == 0 ? null : _parseMp4(tail, tailOffset)) ??
          _parseApe(tail);
    } finally {
      await raf.close();
    }
  } catch (_) {
    return null;
  }
}

EmbeddedLyrics? _fromText(String? text, String tagType) {
  if (text == null) return null;
  final lines = parseLyricText(text);
  return lines.isEmpty ? null : EmbeddedLyrics(lines, tagType);
}

String _decodeText(List<int> bytes, int encoding) {
  try {
    switch (encoding) {
      case 0: // ISO-8859-1；部分中文标签实际为 GBK，Latin1 至少不丢字节结构
        return latin1.decode(bytes);
      case 1: // UTF-16 with BOM
        return _decodeUtf16(bytes, null);
      case 2: // UTF-16BE
        return _decodeUtf16(bytes, Endian.big);
      case 3:
      default:
        return utf8.decode(bytes, allowMalformed: true);
    }
  } catch (_) {
    return utf8.decode(bytes, allowMalformed: true);
  }
}

String _decodeUtf16(List<int> bytes, Endian? endian) {
  var offset = 0;
  var order = endian ?? Endian.big;
  if (bytes.length >= 2) {
    if (bytes[0] == 0xff && bytes[1] == 0xfe) {
      order = Endian.little;
      offset = 2;
    } else if (bytes[0] == 0xfe && bytes[1] == 0xff) {
      order = Endian.big;
      offset = 2;
    }
  }
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  final units = <int>[];
  for (var i = offset; i + 1 < bytes.length; i += 2) {
    units.add(data.getUint16(i, order));
  }
  return String.fromCharCodes(units);
}

int _terminatorLength(int encoding) => (encoding == 1 || encoding == 2) ? 2 : 1;

int _findTerminator(List<int> bytes, int start, int encoding) {
  final step = _terminatorLength(encoding);
  for (var i = start; i + step <= bytes.length; i += step) {
    if (step == 1 && bytes[i] == 0) return i;
    if (step == 2 && bytes[i] == 0 && bytes[i + 1] == 0) return i;
  }
  return bytes.length;
}

EmbeddedLyrics? _parseId3(Uint8List bytes) {
  if (bytes.length < 10 ||
      bytes[0] != 0x49 ||
      bytes[1] != 0x44 ||
      bytes[2] != 0x33) {
    return null;
  }
  final major = bytes[3];
  final flags = bytes[5];
  final tagSize = ((bytes[6] & 0x7f) << 21) |
      ((bytes[7] & 0x7f) << 14) |
      ((bytes[8] & 0x7f) << 7) |
      (bytes[9] & 0x7f);
  var pos = 10;
  final end = math.min(bytes.length, 10 + tagSize);
  if ((flags & 0x40) != 0 && pos + 4 <= end) {
    // Extended header: v2.3 为普通 32 位大小，v2.4 为 syncsafe。
    final extSize = major == 4
        ? ((bytes[pos] & 0x7f) << 21) |
            ((bytes[pos + 1] & 0x7f) << 14) |
            ((bytes[pos + 2] & 0x7f) << 7) |
            (bytes[pos + 3] & 0x7f)
        : ByteData.sublistView(bytes).getUint32(pos, Endian.big);
    pos += major == 4 ? extSize : extSize + 4;
  }

  String? uslt;
  List<EmbeddedLyricLine>? sylt;
  while (pos < end) {
    String id;
    int frameSize;
    int headerSize;
    if (major == 2) {
      if (pos + 6 > end) break;
      id = ascii.decode(bytes.sublist(pos, pos + 3), allowInvalid: true);
      frameSize =
          (bytes[pos + 3] << 16) | (bytes[pos + 4] << 8) | bytes[pos + 5];
      headerSize = 6;
    } else {
      if (pos + 10 > end) break;
      id = ascii.decode(bytes.sublist(pos, pos + 4), allowInvalid: true);
      if (major == 4) {
        frameSize = ((bytes[pos + 4] & 0x7f) << 21) |
            ((bytes[pos + 5] & 0x7f) << 14) |
            ((bytes[pos + 6] & 0x7f) << 7) |
            (bytes[pos + 7] & 0x7f);
      } else {
        frameSize = ByteData.sublistView(bytes).getUint32(pos + 4, Endian.big);
      }
      headerSize = 10;
    }
    if (id.trim().isEmpty || frameSize <= 0) break;
    final frameStart = pos + headerSize;
    final frameEnd = math.min(end, frameStart + frameSize);
    if (frameStart >= frameEnd) break;
    final payload = bytes.sublist(frameStart, frameEnd);
    if (id == 'SYLT' || id == 'SLT') {
      sylt = _parseSylt(payload);
    } else if (id == 'USLT' || id == 'ULT') {
      uslt = _parseUslt(payload);
    } else if (id == 'TXXX' && uslt == null) {
      // 部分工具把歌词写成 TXXX 描述为 USLT/lyrics/unsyncedlyrics。
      uslt = _parseTxxxLyrics(payload);
    }
    pos = frameStart + frameSize;
  }
  if (sylt != null && sylt.isNotEmpty) {
    return EmbeddedLyrics(sylt, 'ID3 SYLT');
  }
  return _fromText(uslt, 'ID3 USLT');
}

String? _parseUslt(Uint8List payload) {
  if (payload.length < 5) return null;
  final encoding = payload[0];
  final descEnd = _findTerminator(payload, 4, encoding);
  final textStart =
      math.min(payload.length, descEnd + _terminatorLength(encoding));
  if (textStart >= payload.length) return null;
  return _decodeText(payload.sublist(textStart), encoding).trim();
}

List<EmbeddedLyricLine>? _parseSylt(Uint8List payload) {
  if (payload.length < 7) return null;
  final encoding = payload[0];
  final timestampFormat = payload[4]; // 1=MPEG frames, 2=milliseconds
  var pos = _findTerminator(payload, 6, encoding);
  pos += _terminatorLength(encoding);
  final timed = <({int startMs, String text})>[];
  while (pos < payload.length) {
    final textEnd = _findTerminator(payload, pos, encoding);
    if (textEnd + _terminatorLength(encoding) + 4 > payload.length) break;
    final text = _decodeText(payload.sublist(pos, textEnd), encoding).trim();
    final stampPos = textEnd + _terminatorLength(encoding);
    final stamp = ByteData.sublistView(payload).getUint32(stampPos, Endian.big);
    // MPEG frame 时间戳无法在不解码时准确换算；常见文件多为毫秒格式。
    final startMs = timestampFormat == 2 ? stamp : stamp * 26;
    if (text.isNotEmpty) timed.add((startMs: startMs, text: text));
    pos = stampPos + 4;
  }
  if (timed.isEmpty) return null;
  timed.sort((a, b) => a.startMs.compareTo(b.startMs));
  return [
    for (var i = 0; i < timed.length; i++)
      (
        startMs: timed[i].startMs,
        endMs: i + 1 < timed.length
            ? math.max(timed[i].startMs, timed[i + 1].startMs)
            : timed[i].startMs + 4000,
        text: timed[i].text,
      ),
  ];
}

Map<String, String> _parseVorbisComment(Uint8List bytes, int offset) {
  final result = <String, String>{};
  if (offset + 8 > bytes.length) return result;
  final data = ByteData.sublistView(bytes);
  var pos = offset;
  final vendorLength = data.getUint32(pos, Endian.little);
  pos += 4 + vendorLength;
  if (pos + 4 > bytes.length) return result;
  final count = data.getUint32(pos, Endian.little);
  pos += 4;
  for (var i = 0; i < count && pos + 4 <= bytes.length; i++) {
    final len = data.getUint32(pos, Endian.little);
    pos += 4;
    if (len < 0 || pos + len > bytes.length) break;
    final entry = utf8.decode(
      bytes.sublist(pos, pos + len),
      allowMalformed: true,
    );
    pos += len;
    final eq = entry.indexOf('=');
    if (eq > 0) {
      result[entry.substring(0, eq).toLowerCase()] = entry.substring(eq + 1);
    }
  }
  return result;
}

EmbeddedLyrics? _lyricsFromCommentMap(Map<String, String> tags, String type) {
  for (final key in const [
    'lyrics',
    'unsyncedlyrics',
    'unsynced lyrics',
    'syncedlyrics',
    'synced lyrics',
  ]) {
    final value = tags[key];
    if (value != null && value.trim().isNotEmpty) {
      return _fromText(value, type);
    }
  }
  return null;
}

EmbeddedLyrics? _parseFlac(Uint8List bytes) {
  var pos = 0;
  // 跳过可能存在的 ID3v2 前缀。
  if (bytes.length >= 10 &&
      bytes[0] == 0x49 &&
      bytes[1] == 0x44 &&
      bytes[2] == 0x33) {
    pos = 10 +
        (((bytes[6] & 0x7f) << 21) |
            ((bytes[7] & 0x7f) << 14) |
            ((bytes[8] & 0x7f) << 7) |
            (bytes[9] & 0x7f));
  }
  if (pos + 4 > bytes.length ||
      ascii.decode(bytes.sublist(pos, pos + 4), allowInvalid: true) != 'fLaC') {
    return null;
  }
  pos += 4;
  while (pos + 4 <= bytes.length) {
    final header = bytes[pos];
    final isLast = (header & 0x80) != 0;
    final type = header & 0x7f;
    final size =
        (bytes[pos + 1] << 16) | (bytes[pos + 2] << 8) | bytes[pos + 3];
    pos += 4;
    if (pos + size > bytes.length) break;
    if (type == 4) {
      final tags = _parseVorbisComment(bytes, pos);
      return _lyricsFromCommentMap(tags, 'Vorbis LYRICS');
    }
    pos += size;
    if (isLast) break;
  }
  return null;
}

EmbeddedLyrics? _parseOgg(Uint8List bytes) {
  if (bytes.length < 27 ||
      ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'OggS') {
    return null;
  }
  // 拼接前若干 Ogg page 的 packet，足以拿到 Vorbis/Opus comment header。
  final packets = <int>[];
  var pos = 0;
  while (pos + 27 <= bytes.length && packets.length < 1024 * 1024) {
    if (ascii.decode(bytes.sublist(pos, pos + 4), allowInvalid: true) !=
        'OggS') {
      break;
    }
    final segmentCount = bytes[pos + 26];
    if (pos + 27 + segmentCount > bytes.length) break;
    var dataPos = pos + 27 + segmentCount;
    for (var i = 0; i < segmentCount; i++) {
      final len = bytes[pos + 27 + i];
      if (dataPos + len > bytes.length) return null;
      packets.addAll(bytes.sublist(dataPos, dataPos + len));
      dataPos += len;
    }
    pos = dataPos;
    // comment header 通常在前几页；找到后即可停止。
    final joined = Uint8List.fromList(packets);
    final parsed = _parseOggCommentPacket(joined);
    if (parsed != null) return parsed;
    if (pos > 2 * 1024 * 1024) break;
  }
  return _parseOggCommentPacket(Uint8List.fromList(packets));
}

EmbeddedLyrics? _parseOggCommentPacket(Uint8List bytes) {
  // Vorbis: \x03vorbis + vendor/count/comments + framing bit
  for (var i = 0; i + 7 <= bytes.length; i++) {
    if (bytes[i] == 3 &&
        ascii.decode(bytes.sublist(i + 1, i + 7), allowInvalid: true) ==
            'vorbis') {
      final tags = _parseVorbisComment(bytes, i + 7);
      return _lyricsFromCommentMap(tags, 'Vorbis LYRICS');
    }
    if (i + 8 <= bytes.length &&
        ascii.decode(bytes.sublist(i, i + 8), allowInvalid: true) ==
            'OpusTags') {
      final tags = _parseVorbisComment(bytes, i + 8);
      return _lyricsFromCommentMap(tags, 'Opus LYRICS');
    }
  }
  return null;
}

EmbeddedLyrics? _parseMp4(Uint8List bytes, int baseOffset) {
  // 递归遍历 atom，寻找 ©lyr。© 在 Latin1 中为 0xA9。
  EmbeddedLyrics? walk(int start, int end, int depth) {
    var pos = start;
    while (pos + 8 <= end && depth < 12) {
      final data = ByteData.sublistView(bytes);
      var size = data.getUint32(pos, Endian.big);
      final typeBytes = bytes.sublist(pos + 4, pos + 8);
      var header = 8;
      if (size == 1) {
        if (pos + 16 > end) break;
        size = data.getUint64(pos + 8, Endian.big);
        header = 16;
      } else if (size == 0) {
        size = end - pos;
      }
      if (size < header || pos + size > end + header) {
        // 头尾截断读取时，顶层 mdat 可能不完整；跳过即可。
        if (depth == 0) {
          pos += 8;
          continue;
        }
        break;
      }
      final atomEnd = math.min(end, pos + size);
      final isLyrics = typeBytes.length == 4 &&
          typeBytes[0] == 0xa9 &&
          typeBytes[1] == 0x6c && // l
          typeBytes[2] == 0x79 && // y
          typeBytes[3] == 0x72; // r
      if (isLyrics) {
        // ©lyr 内含 data atom：type flags(4) + locale(4) + UTF-8 文本。
        var inner = pos + header;
        while (inner + 8 <= atomEnd) {
          final innerSize = data.getUint32(inner, Endian.big);
          final innerType = ascii.decode(bytes.sublist(inner + 4, inner + 8),
              allowInvalid: true);
          if (innerSize < 8 || inner + innerSize > atomEnd) break;
          if (innerType == 'data' && inner + 16 <= inner + innerSize) {
            final text = utf8.decode(
              bytes.sublist(inner + 16, inner + innerSize),
              allowMalformed: true,
            );
            return _fromText(text, 'MP4 ©lyr');
          }
          inner += innerSize;
        }
      }
      final type = ascii.decode(typeBytes, allowInvalid: true);
      if (const {'moov', 'udta', 'meta', 'ilst', 'trak', 'mdia'}
          .contains(type)) {
        final childStart = pos + header + (type == 'meta' ? 4 : 0);
        final found = walk(childStart, atomEnd, depth + 1);
        if (found != null) return found;
      }
      pos += size;
    }
    return null;
  }

  return walk(0, bytes.length, 0);
}

EmbeddedLyrics? _parseApe(Uint8List bytes) {
  // APEv2 footer/header: "APETAGEX" + version/size/count/flags/reserved。
  final marker = ascii.encode('APETAGEX');
  for (var i = bytes.length - 32; i >= 0; i--) {
    var matched = true;
    for (var j = 0; j < marker.length; j++) {
      if (bytes[i + j] != marker[j]) {
        matched = false;
        break;
      }
    }
    if (!matched) continue;
    final data = ByteData.sublistView(bytes);
    final tagSize = data.getUint32(i + 12, Endian.little);
    final itemCount = data.getUint32(i + 16, Endian.little);
    final flags = data.getUint32(i + 20, Endian.little);
    final isHeader = (flags & (1 << 29)) != 0;
    var pos = isHeader ? i + 32 : i - (tagSize - 32);
    if (pos < 0) continue;
    for (var item = 0; item < itemCount && pos + 8 <= bytes.length; item++) {
      final valueSize = data.getUint32(pos, Endian.little);
      pos += 8; // size + flags
      final keyEnd = bytes.indexOf(0, pos);
      if (keyEnd < 0 || keyEnd + 1 + valueSize > bytes.length) break;
      final key = ascii
          .decode(bytes.sublist(pos, keyEnd), allowInvalid: true)
          .toLowerCase();
      final valueBytes = bytes.sublist(keyEnd + 1, keyEnd + 1 + valueSize);
      if (key == 'lyrics' || key == 'unsyncedlyrics') {
        return _fromText(
          utf8.decode(valueBytes, allowMalformed: true),
          'APE Lyrics',
        );
      }
      pos = keyEnd + 1 + valueSize;
    }
  }
  return null;
}

String? _parseTxxxLyrics(Uint8List payload) {
  if (payload.length < 3) return null;
  final encoding = payload[0];
  final descEnd = _findTerminator(payload, 1, encoding);
  final description =
      _decodeText(payload.sublist(1, descEnd), encoding).trim().toLowerCase();
  if (!const {'lyrics', 'uslt', 'unsyncedlyrics', 'unsynced lyrics'}
      .contains(description)) {
    return null;
  }
  final textStart =
      math.min(payload.length, descEnd + _terminatorLength(encoding));
  if (textStart >= payload.length) return null;
  return _decodeText(payload.sublist(textStart), encoding).trim();
}
