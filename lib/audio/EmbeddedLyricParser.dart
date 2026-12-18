import 'dart:convert';
import 'dart:typed_data';

/// 从音频文件的元数据里提取**内嵌歌词**。
///
/// 支持的容器 / 帧：
/// - MP3 ID3v2.3 / 2.4：`USLT`（非同步歌词）、`SYLT`（同步歌词，逐行时间）
/// - MP3 ID3v2.2：`ULT`、`SLT`
/// - FLAC：Vorbis Comment 的 `LYRICS` / `UNSYNCEDLYRICS`
/// - OGG（Vorbis / Opus）：注释里的 `LYRICS=` / `UNSYNCEDLYRICS=`
/// - M4A / MP4：`©lyr`（`\xA9lyr`）box
///
/// 返回值是「歌词文本」：多数是 LRC 格式（带时间戳），也可能是纯文本，
/// 统一交给 [Lyric.parse] 处理。拿不到返回 null。
class EmbeddedLyricParser {
  EmbeddedLyricParser._();

  /// 可选的同步 GBK 解码器（见 `TxtCodec.gbkSync`）。
  ///
  /// 不少中文 MP3 的 USLT 声明 `encoding = 0`（ISO-8859-1）但里面其实是 GBK
  /// 字节；没有它只能退回 latin1（乱码）。
  static String? Function(Uint8List bytes)? gbkDecoder;

  static final RegExp _lrcStamp = RegExp(r'\[\d{1,3}:\d{1,2}');

  /// 从音频字节（文件头，需包含完整标签）里提取内嵌歌词。
  static String? parse(Uint8List d) {
    if (d.length < 10) return null;
    // ID3v2："ID3"
    if (d[0] == 0x49 && d[1] == 0x44 && d[2] == 0x33) return _fromId3(d);
    final head = _ascii(d, 0, 4);
    if (head == 'fLaC') return _fromFlac(d);
    if (head == 'OggS') return _fromOgg(d);
    // MP4：第 4~8 字节是 "ftyp"
    if (d.length >= 12 && _ascii(d, 4, 4) == 'ftyp') return _fromMp4(d);
    return null;
  }

  // ---------- ID3v2 ----------

  static String? _fromId3(Uint8List d) {
    if (d.length < 10) return null;
    final ver = d[3];
    final flags = d[5];
    var src = d;
    var tagEnd = (10 + _syncsafe(d, 6, 4)).clamp(10, d.length);

    // 标签级 unsynchronisation（头 flags 0x80）：写入时在 0xFF 后插了 0x00，
    // 解析前先还原整段帧数据
    if ((flags & 0x80) != 0 && tagEnd > 10) {
      final body = _deunsync(d.sublist(10, tagEnd));
      final merged = Uint8List(10 + body.length)
        ..setRange(0, 10, d)
        ..setRange(10, 10 + body.length, body);
      src = merged;
      tagEnd = src.length;
    }
    var p = 10;

    // 扩展头（v2.3 / v2.4）
    if ((flags & 0x40) != 0 && ver >= 3) {
      if (ver == 4) {
        final es = _syncsafe(src, p, 4);
        p += es <= 0 ? 6 : es;
      } else {
        final es = _u32(src, p);
        p += 4 + es;
      }
    }

    String? unsynced; // USLT / ULT / TXXX 原文
    String? unsyncedTimed; // 原文且本身带时间戳（LRC）
    String? synced; // SYLT / SLT 转成的 LRC

    void take(String? t) {
      if (t == null) return;
      if (_lrcStamp.hasMatch(t)) {
        unsyncedTimed ??= t;
      } else {
        unsynced ??= t;
      }
    }

    while (p < tagEnd) {
      if (ver == 2) {
        if (p + 6 > tagEnd) break;
        final id = _ascii(src, p, 3);
        if (!_validFrameId(id)) break;
        final size = (src[p + 3] << 16) | (src[p + 4] << 8) | src[p + 5];
        p += 6;
        if (p + size > src.length) break; // 标签没读全
        if (id == 'ULT') {
          take(_uslt(src, p, size));
        } else if (id == 'SLT') {
          final t = _sylt(src, p, size);
          if (t != null) synced ??= t;
        }
        p += size;
      } else {
        if (p + 10 > tagEnd) break;
        final id = _ascii(src, p, 4);
        if (!_validFrameId(id)) break;
        final rawSize = _u32(src, p + 4);
        final size =
            ver == 4 ? _frameSize4(src, p, rawSize, tagEnd) : rawSize;
        p += 10;
        if (size < 0 || p + size > src.length) break;
        if (id == 'USLT') {
          take(_uslt(src, p, size));
        } else if (id == 'SYLT') {
          final t = _sylt(src, p, size);
          if (t != null) synced ??= t;
        } else if (id == 'TXXX') {
          // 有的工具把歌词放在 TXXX（描述含 LYRICS）里
          take(_txxxLyric(src, p, size));
        }
        p += size;
      }
    }
    // 带时间戳的 LRC 文本最有用；其次逐行同步；最后纯文本
    return unsyncedTimed ?? synced ?? unsynced;
  }

  static bool _validFrameId(String id) {
    if (id.isEmpty || id.trim().isEmpty) return false;
    for (final c in id.codeUnits) {
      if (c == 0) return false;
    }
    return true;
  }

  /// 标签级 unsynchronisation 还原：`FF 00` → `FF`
  static Uint8List _deunsync(Uint8List b) {
    final out = BytesBuilder(copy: false);
    var i = 0;
    while (i < b.length) {
      out.addByte(b[i]);
      if (b[i] == 0xFF && i + 1 < b.length && b[i + 1] == 0x00) {
        i += 2;
      } else {
        i++;
      }
    }
    return out.takeBytes();
  }

  /// ID3v2.4 帧大小按规范是 syncsafe；但有些写入器（iTunes 等）写成普通
  /// 32 位。先信 syncsafe，若它指向的下一个位置不像帧头而普通值像，就用普通值。
  static int _frameSize4(Uint8List d, int p, int rawSize, int tagEnd) {
    final sync = _syncsafe(d, p + 4, 4);
    if (p + 10 + sync > tagEnd) return rawSize;
    if (sync == rawSize) return sync;
    final nextSync = p + 10 + sync;
    final nextRaw = p + 10 + rawSize;
    if (!_looksLikeFrameBoundary(d, nextSync, tagEnd) &&
        nextRaw <= tagEnd &&
        _looksLikeFrameBoundary(d, nextRaw, tagEnd)) {
      return rawSize;
    }
    return sync;
  }

  static bool _looksLikeFrameBoundary(Uint8List d, int pos, int tagEnd) {
    if (pos >= tagEnd) return true;
    if (pos + 10 > tagEnd) return true; // 不足一帧：当 padding
    if (d[pos] == 0) return true; // padding
    for (var i = 0; i < 4; i++) {
      final c = d[pos + i];
      final ok = (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39);
      if (!ok) return false;
    }
    return true;
  }

  /// TXXX / TXX：编码(1) 描述(term) 值；描述含 LYRICS 时返回值作为歌词
  static String? _txxxLyric(Uint8List d, int start, int size) {
    final end = (start + size).clamp(0, d.length);
    var p = start;
    if (p + 1 > end) return null;
    final enc = d[p++];
    final descEnd = _findTerminator(d, p, end, enc);
    if (descEnd < 0) return null;
    final desc =
        (_decodeText(d.sublist(p, descEnd), enc) ?? '').toUpperCase();
    p = descEnd + _termLen(enc);
    if (p >= end || !desc.contains('LYRIC')) return null;
    return _decodeText(d.sublist(p, end), enc);
  }

  /// USLT / ULT：编码(1) 语言(3) 描述(terminated) 歌词文本
  static String? _uslt(Uint8List d, int start, int size) {
    final end = (start + size).clamp(0, d.length);
    var p = start;
    if (p + 4 > end) return null;
    final enc = d[p++];
    p += 3; // language
    final descEnd = _findTerminator(d, p, end, enc);
    if (descEnd < 0) return null;
    p = descEnd + _termLen(enc);
    if (p >= end) return null;
    return _decodeText(d.sublist(p, end), enc);
  }

  /// SYLT / SLT：编码(1) 语言(3) 时间格式(1) 内容类型(1) 描述(term)
  /// 之后是若干条「文本(term) + 时间(4 字节大端毫秒)」，转成 LRC 文本。
  static String? _sylt(Uint8List d, int start, int size) {
    final end = (start + size).clamp(0, d.length);
    var p = start;
    if (p + 6 > end) return null;
    final enc = d[p++];
    p += 3; // language
    p++; // time stamp format (2 = 毫秒)
    p++; // content type
    final descEnd = _findTerminator(d, p, end, enc);
    if (descEnd < 0) return null;
    p = descEnd + _termLen(enc);

    final out = StringBuffer();
    var count = 0;
    while (p < end && count < 20000) {
      final textEnd = _findTerminator(d, p, end, enc);
      if (textEnd < 0) break;
      final raw = d.sublist(p, textEnd);
      p = textEnd + _termLen(enc);
      if (p + 4 > end) break;
      final ms = _u32(d, p);
      p += 4;
      final text = _decodeText(raw, enc) ?? '';
      final m = ms ~/ 60000;
      final s = (ms % 60000) ~/ 1000;
      final f = ms % 1000;
      final mm = m.toString().padLeft(2, '0');
      final ss = s.toString().padLeft(2, '0');
      final fff = f.toString().padLeft(3, '0');
      out.writeln('[$mm:$ss.$fff]$text');
      count++;
    }
    final s = out.toString().trim();
    return s.isEmpty ? null : s;
  }

  /// 按 ID3 编码字节解码：0=ISO-8859-1(可能是 UTF-8/GBK)、1=UTF-16+BOM、2=UTF-16BE、3=UTF-8
  static String? _decodeText(Uint8List raw, int enc) {
    if (raw.isEmpty) return null;
    String s;
    switch (enc) {
      case 1:
        // UTF-16 带 BOM
        if (raw.length >= 2 && raw[0] == 0xFE && raw[1] == 0xFF) {
          s = _utf16(raw, 2, little: false);
        } else if (raw.length >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) {
          s = _utf16(raw, 2, little: true);
        } else {
          s = _utf16(raw, 0, little: false);
        }
      case 2:
        s = _utf16(raw, 0, little: false);
      case 3:
        s = utf8.decode(raw, allowMalformed: true);
      default:
        s = _latin1OrGbk(raw);
    }
    s = s.replaceAll('\u0000', '').trim();
    return s.isEmpty ? null : s;
  }

  /// encoding=0 的兜底：纯 ASCII 直接 latin1；有高位字节时先试严格 UTF-8，
  /// 再试 GBK（注入的 [gbkDecoder]），最后退回 latin1。
  static String _latin1OrGbk(Uint8List raw) {
    var hasHigh = false;
    for (final b in raw) {
      if (b >= 0x80) {
        hasHigh = true;
        break;
      }
    }
    if (!hasHigh) return latin1.decode(raw);
    try {
      return const Utf8Decoder(allowMalformed: false).convert(raw);
    } catch (_) {}
    final gbk = gbkDecoder?.call(raw);
    if (gbk != null) return gbk;
    return latin1.decode(raw);
  }

  static String _utf16(Uint8List b, int start, {required bool little}) {
    final sb = StringBuffer();
    var i = start;
    // 截掉末尾不完整的半个码元
    final end = b.length - ((b.length - start) % 2);
    while (i + 1 < end) {
      final cu = little ? (b[i] | (b[i + 1] << 8)) : ((b[i] << 8) | b[i + 1]);
      if (cu != 0) sb.writeCharCode(cu);
      i += 2;
    }
    return sb.toString();
  }

  /// 找编码对应的终止符位置；没有返回 -1
  static int _findTerminator(Uint8List d, int p, int end, int enc) {
    if (enc == 1 || enc == 2) {
      // UTF-16：两字节对齐的 0x00 0x00
      var i = p;
      while (i + 1 < end) {
        if (d[i] == 0 && d[i + 1] == 0) return i;
        i += 2;
      }
      return -1;
    }
    for (var i = p; i < end; i++) {
      if (d[i] == 0) return i;
    }
    return -1;
  }

  static int _termLen(int enc) => (enc == 1 || enc == 2) ? 2 : 1;

  // ---------- FLAC（Vorbis Comment） ----------

  static String? _fromFlac(Uint8List d) {
    var p = 4; // 跳过 "fLaC"
    while (p + 4 <= d.length) {
      final headByte = d[p];
      final isLast = (headByte & 0x80) != 0;
      final type = headByte & 0x7F;
      final len = (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3];
      p += 4;
      if (p + len > d.length) break;
      if (type == 4) {
        final t = _vorbisComments(d, p, p + len);
        if (t != null) return t;
      }
      if (isLast) break;
      p += len;
    }
    return null;
  }

  /// Vorbis Comment 块：vendorLen(LE32) vendor count(LE32)
  /// 之后 count 个 [len(LE32) + "KEY=value" (UTF-8)]。
  static String? _vorbisComments(Uint8List d, int start, int end) {
    var p = start;
    if (p + 4 > end) return null;
    final vendorLen = _le32(d, p);
    p += 4 + vendorLen;
    if (p + 4 > end) return null;
    final count = _le32(d, p);
    p += 4;
    String? hit;
    for (var i = 0; i < count && p + 4 <= end; i++) {
      final len = _le32(d, p);
      p += 4;
      if (len <= 0 || p + len > end) break;
      final entry = utf8.decode(d.sublist(p, p + len), allowMalformed: true);
      p += len;
      final eq = entry.indexOf('=');
      if (eq <= 0) continue;
      final key = entry.substring(0, eq).trim().toUpperCase();
      if (key == 'LYRICS' ||
          key == 'UNSYNCEDLYRICS' ||
          key == 'SYNCEDLYRICS') {
        final v = entry.substring(eq + 1).trim();
        if (v.isNotEmpty) hit ??= v;
      }
    }
    return hit;
  }

  // ---------- OGG ----------

  static String? _fromOgg(Uint8List d) {
    for (final key in const ['UNSYNCEDLYRICS=', 'LYRICS=', 'SYNCEDLYRICS=']) {
      var from = 0;
      while (true) {
        final at = _indexOfAscii(d, key, from);
        if (at < 0) break;
        // 避免命中字符串中间（如 XLRC 之外的东西）：前一个字节应是控制符或可打印分隔
        var p = at + key.length;
        final out = <int>[];
        while (p < d.length && d[p] != 0 && out.length < 200000) {
          out.add(d[p]);
          p++;
        }
        if (out.isNotEmpty) {
          final s = utf8.decode(out, allowMalformed: true).trim();
          if (s.isNotEmpty) return s;
        }
        from = at + key.length;
      }
    }
    return null;
  }

  // ---------- M4A / MP4 ----------

  static String? _fromMp4(Uint8List d) {
    // 扫 '\xA9lyr'（©lyr），后面紧跟着一个 data box
    for (var i = 0; i + 8 <= d.length; i++) {
      if (d[i] == 0xA9 &&
          d[i + 1] == 0x6C &&
          d[i + 2] == 0x79 &&
          d[i + 3] == 0x72) {
        final boxStart = i + 4;
        if (boxStart + 8 > d.length) break;
        if (_ascii(d, boxStart + 4, 4) != 'data') continue;
        final boxSize = _u32(d, boxStart);
        final from = boxStart + 16; // size+type(8) + 版本标志(4) + 语言(4)
        final to = boxSize >= 16
            ? (boxStart + boxSize).clamp(0, d.length)
            : d.length;
        if (from >= to) continue;
        final text =
            utf8.decode(d.sublist(from, to), allowMalformed: true).trim();
        if (text.isNotEmpty) return text;
      }
    }
    return null;
  }

  // ---------- 工具 ----------

  static int _indexOfAscii(Uint8List d, String s, [int from = 0]) {
    final needle = s.codeUnits;
    outer:
    for (var i = from; i + needle.length <= d.length; i++) {
      for (var j = 0; j < needle.length; j++) {
        if (d[i + j] != needle[j]) continue outer;
      }
      return i;
    }
    return -1;
  }

  static int _u32(Uint8List d, int p) {
    if (p + 4 > d.length) return 0;
    return ((d[p] << 24) | (d[p + 1] << 16) | (d[p + 2] << 8) | d[p + 3]) &
        0xFFFFFFFF;
  }

  static int _le32(Uint8List d, int p) {
    if (p + 4 > d.length) return 0;
    return (d[p] | (d[p + 1] << 8) | (d[p + 2] << 16) | (d[p + 3] << 24)) &
        0xFFFFFFFF;
  }

  static int _syncsafe(Uint8List d, int p, int n) {
    var v = 0;
    for (var i = 0; i < n; i++) {
      if (p + i >= d.length) return v;
      v = (v << 7) | (d[p + i] & 0x7F);
    }
    return v;
  }

  static String _ascii(Uint8List d, int p, int n) {
    if (p + n > d.length) return '';
    return String.fromCharCodes(d.sublist(p, p + n));
  }
}
