import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/embedded_lyrics.dart';

Uint8List u32be(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.big)).buffer.asUint8List();
Uint8List u32le(int value) =>
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();
Uint8List syncsafe(int value) => Uint8List.fromList([
      (value >> 21) & 0x7f,
      (value >> 14) & 0x7f,
      (value >> 7) & 0x7f,
      value & 0x7f,
    ]);

Future<File> writeTemp(String name, List<int> bytes) async {
  final dir = await Directory.systemTemp.createTemp('musicbox_test_');
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  return file;
}

void main() {
  test('parse LRC with offset and multiple timestamps', () {
    final lines = parseLyricText(
      '[offset:500]\n[00:01.00][00:03.50]第一行\n[00:02.25]第二行',
    );
    expect(lines.map((e) => e.startMs), [1500, 2750, 4000]);
    expect(lines.map((e) => e.text), ['第一行', '第二行', '第一行']);
  });

  test('encrypted and disguised formats are rejected', () async {
    expect(encryptedFormatReason('/tmp/a.ncm'), contains('加密'));
    expect(encryptedFormatReason('/tmp/a.kgg.flac'), contains('加密'));
    final fake = await writeTemp('fake.flac', [1, 2, 3, 4, 5]);
    expect(encryptedFormatReason(fake.path), contains('文件头'));
    final real = await writeTemp('real.flac', ascii.encode('fLaCxxxx'));
    expect(encryptedFormatReason(real.path), isNull);
  });

  test('ID3 SYLT takes priority over USLT', () async {
    List<int> frame(String id, List<int> payload) => [
          ...ascii.encode(id),
          ...u32be(payload.length),
          0,
          0,
          ...payload,
        ];
    final uslt = [3, ...ascii.encode('eng'), 0, ...utf8.encode('纯文本')];
    final sylt = [
      3,
      ...ascii.encode('eng'),
      2,
      1,
      0,
      ...utf8.encode('同步第一行'),
      0,
      ...u32be(1000),
      ...utf8.encode('同步第二行'),
      0,
      ...u32be(2500),
    ];
    final frames = [...frame('USLT', uslt), ...frame('SYLT', sylt)];
    final bytes = [
      ...ascii.encode('ID3'),
      3,
      0,
      0,
      ...syncsafe(frames.length),
      ...frames,
      0xff,
      0xfb,
    ];
    final file = await writeTemp('song.mp3', bytes);
    final result = await readEmbeddedLyricsFromTags(file.path);
    expect(result?.tagType, 'ID3 SYLT');
    expect(result?.lines.map((e) => e.startMs), [1000, 2500]);
    expect(result?.lines.map((e) => e.text), ['同步第一行', '同步第二行']);
  });

  test('FLAC Vorbis LYRICS', () async {
    final vendor = ascii.encode('musicBox');
    final comment = utf8.encode('LYRICS=[00:01.20]FLAC歌词');
    final block = [
      ...u32le(vendor.length),
      ...vendor,
      ...u32le(1),
      ...u32le(comment.length),
      ...comment,
    ];
    final bytes = [
      ...ascii.encode('fLaC'),
      0x84,
      (block.length >> 16) & 0xff,
      (block.length >> 8) & 0xff,
      block.length & 0xff,
      ...block,
    ];
    final file = await writeTemp('song.flac', bytes);
    final result = await readEmbeddedLyricsFromTags(file.path);
    expect(result?.tagType, 'Vorbis LYRICS');
    expect(result?.lines.single.startMs, 1200);
    expect(result?.lines.single.text, 'FLAC歌词');
  });

  test('MP4 ©lyr', () async {
    List<int> atom(String type, List<int> payload) => [
          ...u32be(payload.length + 8),
          ...ascii.encode(type),
          ...payload,
        ];
    final data =
        atom('data', [0, 0, 0, 1, 0, 0, 0, 0, ...utf8.encode('M4A歌词')]);
    final lyr = [
      ...u32be(data.length + 8),
      0xa9,
      ...ascii.encode('lyr'),
      ...data,
    ];
    final bytes = atom(
        'moov', atom('udta', atom('meta', [0, 0, 0, 0, ...atom('ilst', lyr)])));
    final file = await writeTemp('song.m4a', bytes);
    final result = await readEmbeddedLyricsFromTags(file.path);
    expect(result?.tagType, 'MP4 ©lyr');
    expect(result?.lines.single.text, 'M4A歌词');
  });

  test('APE Lyrics', () async {
    final value = utf8.encode('APE歌词');
    final item = [
      ...u32le(value.length),
      ...u32le(0),
      ...ascii.encode('Lyrics'),
      0,
      ...value,
    ];
    final footer = [
      ...ascii.encode('APETAGEX'),
      ...u32le(2000),
      ...u32le(item.length + 32),
      ...u32le(1),
      ...u32le(0),
      ...List.filled(8, 0),
    ];
    final file = await writeTemp('song.ape', [...item, ...footer]);
    final result = await readEmbeddedLyricsFromTags(file.path);
    expect(result?.tagType, 'APE Lyrics');
    expect(result?.lines.single.text, 'APE歌词');
  });
}
