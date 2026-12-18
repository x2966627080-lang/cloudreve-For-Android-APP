import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/audio/EmbeddedLyricParser.dart';
import 'package:cloudpavilion/audio/Lyric.dart';
import 'package:cloudpavilion/audio/LyricService.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';

Uint8List _syncsafe(int v) => Uint8List.fromList(
    [(v >> 21) & 0x7f, (v >> 14) & 0x7f, (v >> 7) & 0x7f, v & 0x7f]);

Uint8List _be32(int v) => Uint8List.fromList(
    [(v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]);

Uint8List _le32(int v) => Uint8List.fromList(
    [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);

Uint8List _frame(String id, List<int> payload, {int ver = 3}) {
  final b = BytesBuilder();
  b.add(ascii.encode(id));
  if (ver == 2) {
    // v2.2：3 字节 id + 3 字节 size，没有 flags
    b.add([(payload.length >> 16) & 0xff, (payload.length >> 8) & 0xff,
      payload.length & 0xff]);
  } else {
    b.add(ver == 4 ? _syncsafe(payload.length) : _be32(payload.length));
    b.add([0, 0]); // flags
  }
  b.add(payload);
  return b.toBytes();
}

Uint8List _id3(List<int> body, {int ver = 3, int flags = 0}) {
  final b = BytesBuilder();
  b.add(ascii.encode('ID3'));
  b.add([ver, 0, flags]);
  b.add(_syncsafe(body.length));
  b.add(body);
  return b.toBytes();
}

/// 把 0xFF 都转义成 0xFF 0x00（模拟标签级 unsynchronisation）
Uint8List _unsync(List<int> b) {
  final out = BytesBuilder();
  for (final c in b) {
    out.addByte(c);
    if (c == 0xFF) out.addByte(0);
  }
  return out.toBytes();
}

/// ID3v2.4 帧但大小写成普通 32 位（某些写入器的 bug）
Uint8List _frameRaw4(String id, List<int> payload) {
  final b = BytesBuilder();
  b.add(ascii.encode(id));
  b.add(_be32(payload.length));
  b.add([0, 0]);
  b.add(payload);
  return b.toBytes();
}

Uint8List _usltPayload(String text,
    {int enc = 3, String lang = 'chi'}) {
  final b = BytesBuilder();
  b.addByte(enc);
  b.add(ascii.encode(lang));
  switch (enc) {
    case 1:
      // 空描述（UTF-16 双字节 0）+ 文本（UTF-16LE 带 BOM）
      b.add([0, 0]);
      b.add([0xFF, 0xFE]);
      for (final cu in text.codeUnits) {
        b.addByte(cu & 0xFF);
        b.addByte((cu >> 8) & 0xFF);
      }
      break;
    case 0:
      b.add([0]);
      b.add(latin1.encode(text));
      break;
    default:
      b.add([0]);
      b.add(utf8.encode(text));
  }
  return b.toBytes();
}

Uint8List _syltPayload(List<(String, int)> rows) {
  final b = BytesBuilder();
  b.addByte(3); // UTF-8
  b.add(ascii.encode('chi'));
  b.add([2, 1]); // 时间格式=毫秒, 内容类型=歌词
  b.add([0]); // 空描述
  for (final (text, ms) in rows) {
    b.add(utf8.encode(text));
    b.add([0]);
    b.add(_be32(ms));
  }
  return b.toBytes();
}

Uint8List _flacWithComment(String lyric) {
  final comment = BytesBuilder();
  final vendor = utf8.encode('test');
  comment.add(_le32(vendor.length));
  comment.add(vendor);
  comment.add(_le32(1));
  final entry = utf8.encode('LYRICS=$lyric');
  comment.add(_le32(entry.length));
  comment.add(entry);
  final data = comment.toBytes();

  final b = BytesBuilder();
  b.add(ascii.encode('fLaC'));
  // 最后一个块（0x80）| type 4（VORBIS_COMMENT）
  b.add([0x84, (data.length >> 16) & 0xff, (data.length >> 8) & 0xff,
    data.length & 0xff]);
  b.add(data);
  return b.toBytes();
}

Uint8List _m4aWithLyric(String lyric) {
  final text = utf8.encode(lyric);
  final dataBox = BytesBuilder();
  dataBox.add(_be32(16 + text.length)); // size
  dataBox.add(ascii.encode('data'));
  dataBox.add([0, 0, 0, 1]); // 版本标志
  dataBox.add([0, 0, 0, 0]); // 语言
  dataBox.add(text);
  final dataBytes = dataBox.toBytes();

  final lyrBox = BytesBuilder();
  lyrBox.add(_be32(8 + dataBytes.length));
  lyrBox.add([0xA9, 0x6C, 0x79, 0x72]); // ©lyr
  lyrBox.add(dataBytes);

  final ftyp = <int>[
    0, 0, 0, 0x14, ...ascii.encode('ftyp'), ...ascii.encode('M4A '),
    0, 0, 0, 0, ...ascii.encode('isom'),
  ];
  return Uint8List.fromList([...ftyp, ...lyrBox.toBytes()]);
}

void main() {
  tearDown(() {
    EmbeddedLyricParser.gbkDecoder = null;
  });

  group('MP3 ID3 内嵌歌词', () {
    test('ID3v2.3 USLT（UTF-8 的 LRC 文本）能解析出带时间的歌词', () {
      const lrc = '[00:01.00]第一句\n[00:05.50]第二句';
      final mp3 = _id3(_frame('USLT', _usltPayload(lrc)));

      final text = EmbeddedLyricParser.parse(mp3);
      expect(text, lrc);

      final lyric = Lyric.parse(text!)!;
      expect(lyric.hasTimestamps, isTrue);
      expect(lyric.lines.length, 2);
      expect(lyric.lines.first.time, const Duration(seconds: 1));
      expect(lyric.lines.first.text, '第一句');
      expect(lyric.lines.last.time, const Duration(milliseconds: 5500));
    });

    test('ID3v2.3 USLT（UTF-16 带 BOM）', () {
      const lyric = '纯文本歌词\n第二行';
      final mp3 = _id3(_frame('USLT', _usltPayload(lyric, enc: 1)));
      expect(EmbeddedLyricParser.parse(mp3), lyric);
    });

    test('encoding=0 但内容其实是 UTF-8 字节', () {
      final payload = BytesBuilder();
      payload.addByte(0); // encoding 0（声明 ISO-8859-1）
      payload.add(ascii.encode('chi'));
      payload.add([0]); // 空描述
      payload.add(utf8.encode('中文')); // 实际写的是 UTF-8
      final mp3 = _id3(_frame('USLT', payload.toBytes()));
      expect(EmbeddedLyricParser.parse(mp3), '中文');
    });

    test('encoding=0 的 GBK 字节走注入的 GBK 解码器', () {
      final payload = BytesBuilder();
      payload.addByte(0); // encoding 0
      payload.add(ascii.encode('chi'));
      payload.add([0]); // 空描述
      payload.add([0xD6, 0xD0, 0xCE, 0xC4]); // GBK "中文"
      final mp3 = _id3(_frame('USLT', payload.toBytes()));

      var called = 0;
      EmbeddedLyricParser.gbkDecoder = (b) {
        called++;
        expect(b, [0xD6, 0xD0, 0xCE, 0xC4]);
        return '中文';
      };
      expect(EmbeddedLyricParser.parse(mp3), '中文');
      expect(called, 1);
    });

    test('SYLT 同步歌词转成 LRC（逐行时间）', () {
      final mp3 = _id3(
          _frame('SYLT', _syltPayload([('甲', 1000), ('乙', 3500)])));
      final text = EmbeddedLyricParser.parse(mp3);
      expect(text, isNotNull);
      expect(text, contains('[00:01.000]甲'));
      expect(text, contains('[00:03.500]乙'));
      final lyric = Lyric.parse(text!)!;
      expect(lyric.hasTimestamps, isTrue);
      expect(lyric.lines.map((e) => e.text).toList(), ['甲', '乙']);
      expect(lyric.lines[1].time, const Duration(milliseconds: 3500));
    });

    test('ID3v2.2 的 ULT 帧', () {
      const lrc = '[00:02.00]老版本标签';
      final mp3 = _id3(_frame('ULT', _usltPayload(lrc), ver: 2), ver: 2);
      expect(EmbeddedLyricParser.parse(mp3), lrc);
    });

    test('ID3v2.4 的 syncsafe 帧长', () {
      const lrc = '[00:03.00]v2.4';
      final mp3 = _id3(_frame('USLT', _usltPayload(lrc), ver: 4), ver: 4);
      expect(EmbeddedLyricParser.parse(mp3), lrc);
    });

    test('带时间戳的 USLT 优先于纯文本，SYLT 优于纯文本', () {
      final timed = _frame('USLT', _usltPayload('[00:01.00]带时间'));
      final plain = _frame('USLT', _usltPayload('只有文字'));
      final mp3 = _id3([...plain, ...timed]);
      expect(EmbeddedLyricParser.parse(mp3), '[00:01.00]带时间');

      final sylt = _frame('SYLT', _syltPayload([('同步', 1000)]));
      final mp3b = _id3([...plain, ...sylt]);
      expect(EmbeddedLyricParser.parse(mp3b), contains('同步'));
    });

    test('标签级 unsynchronisation（flags 0x80）也能解析', () {
      final uslt = _frame('USLT', _usltPayload('中文歌词', enc: 1));
      final mp3 = _id3(_unsync(uslt).toList(), flags: 0x80);
      expect(EmbeddedLyricParser.parse(mp3), '中文歌词');
    });

    test('ID3v2.4 帧大小写成普通 32 位时回退', () {
      final pad = _frameRaw4('TIT2', List<int>.filled(200, 0x20));
      final uslt = _frame('USLT', _usltPayload('[00:01.00]v2.4 raw'), ver: 4);
      final mp3 = _id3([...pad, ...uslt], ver: 4);
      expect(EmbeddedLyricParser.parse(mp3), '[00:01.00]v2.4 raw');
    });

    test('TXXX（描述含 LYRICS）里的歌词', () {
      final payload = BytesBuilder();
      payload.addByte(3);
      payload.add(utf8.encode('LYRICS'));
      payload.addByte(0);
      payload.add(utf8.encode('[00:02.00]TXXX 歌词'));
      final mp3 = _id3(_frame('TXXX', payload.toBytes()));
      expect(EmbeddedLyricParser.parse(mp3), '[00:02.00]TXXX 歌词');
    });

    test('只有标题帧没有歌词 → null', () {
      final mp3 = _id3(_frame('TIT2', utf8.encode('歌名')));
      expect(EmbeddedLyricParser.parse(mp3), isNull);
    });

    test('不是音频字节 → null', () {
      expect(EmbeddedLyricParser.parse(Uint8List.fromList([1, 2, 3])), isNull);
      expect(EmbeddedLyricParser.parse(Uint8List.fromList(utf8.encode('<html>404</html>'))), isNull);
    });
  });

  group('其它容器', () {
    test('FLAC 的 VORBIS_COMMENT LYRICS', () {
      const lrc = '[00:01.00]FLAC 歌词';
      final flac = _flacWithComment(lrc);
      expect(EmbeddedLyricParser.parse(flac), lrc);
    });

    test('M4A 的 ©lyr', () {
      const lrc = '[00:01.00]M4A 歌词';
      final m4a = _m4aWithLyric(lrc);
      expect(EmbeddedLyricParser.parse(m4a), lrc);
    });
  });

  group('LyricService 集成', () {
    late Future<List<FileItemModel>> Function(String) oldLister;
    late Future<Uint8List?> Function(String) oldReader;

    setUp(() {
      oldLister = LyricService.lister;
      oldReader = LyricService.embeddedReader;
      LyricService.instance.clear();
    });

    tearDown(() {
      LyricService.lister = oldLister;
      LyricService.embeddedReader = oldReader;
      LyricService.instance.clear();
    });

    test('同目录没有 .lrc 时改用 MP3 内嵌歌词', () async {
      const uri = 'cloudreve://my/music/晴天.mp3';
      LyricService.lister = (dir) async => <FileItemModel>[];
      LyricService.embeddedReader =
          (u) async => _id3(_frame('USLT', _usltPayload('[00:01.00]故事的小黄花')));

      final lyric = await LyricService.instance.load(uri);
      expect(lyric, isNotNull);
      expect(lyric!.hasTimestamps, isTrue);
      expect(lyric.lines.single.text, '故事的小黄花');
    });

    test('内嵌歌词也没有 → null', () async {
      const uri = 'cloudreve://my/music/无歌词.mp3';
      LyricService.lister = (dir) async => <FileItemModel>[];
      LyricService.embeddedReader = (u) async => _id3(<int>[]);

      final lyric = await LyricService.instance.load(uri);
      expect(lyric, isNull);
    });
  });
}
