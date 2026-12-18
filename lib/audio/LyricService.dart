import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/audio/ArtworkParser.dart';
import 'package:cloudpavilion/audio/EmbeddedLyricParser.dart';
import 'package:cloudpavilion/audio/Lyric.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/thumb/FolderRevision.dart';
import 'package:cloudpavilion/txt/TxtCodec.dart';

/// 歌词加载：优先**同目录同名 `.lrc`**（国内音乐收藏最常见的形式），
/// 没有就再读音频文件**内嵌的歌词**（MP3 ID3 的 USLT / SYLT 帧，
/// FLAC / OGG 的 LYRICS 注释，M4A 的 ©lyr）；都没有返回 null，
/// 界面显示「暂无歌词」。
///
/// 为什么不做在线歌词搜索：这是个自建网盘的播放器，不联外网歌词库；
/// 用户把 `.lrc` 放一起、或直接往 MP3 标签里塞歌词都能用，简单且不泄露听歌记录。
class LyricService {
  LyricService._();

  static final LyricService instance = LyricService._();

  /// 找不到歌词的缓存有效期：用户随时可能补一个 .lrc 进来
  static const Duration ttl = Duration(minutes: 5);

  /// 目录列表来源（测试里可替换）
  static Future<List<FileItemModel>> Function(String dirUri) lister =
      _defaultLister;

  /// 内嵌歌词的音频字节来源（测试里可替换；默认走 HTTP Range 只取文件头）
  static Future<Uint8List?> Function(String audioUri) embeddedReader =
      _defaultEmbeddedReader;

  /// 内嵌标签最多读到 8MB（封面大的文件标签会更长）
  static const int _maxTagBytes = 8 * 1024 * 1024;

  /// 首段读取大小：绝大多数 ID3 标签 + 歌词都在前 512KB
  static const int _firstBytes = 512 * 1024;

  static Future<List<FileItemModel>> _defaultLister(String dirUri) async {
    final data = await FileApi.listFiles(dirUri, pageSize: 200);
    return FileListPage.fromData(data).items;
  }

  final Map<String, Lyric?> _cache = <String, Lyric?>{};
  final Map<String, DateTime> _cacheAt = <String, DateTime>{};
  final Map<String, Future<Lyric?>> _inflight = <String, Future<Lyric?>>{};

  /// 已经加载好的歌词（没有则 null）。界面可同步读，避免闪烁。
  Lyric? peek(String uri) => _cache[uri];

  Future<Lyric?> load(String uri) {
    if (uri.isEmpty) return Future<Lyric?>.value(null);
    final at = _cacheAt[uri];
    if (at != null && DateTime.now().difference(at) <= ttl) {
      return Future<Lyric?>.value(_cache[uri]);
    }
    final running = _inflight[uri];
    if (running != null) return running;
    final f = _load(uri);
    _inflight[uri] = f;
    return f.whenComplete(() => _inflight.remove(uri));
  }

  Future<Lyric?> _load(String uri) async {
    Lyric? lyric;
    try {
      final lrcUri = await _findLrc(uri);
      if (lrcUri != null) {
        final text = await _downloadText(lrcUri);
        if (text != null) lyric = Lyric.parse(text);
      }
    } catch (_) {
      lyric = null;
    }
    // 同目录没有 .lrc（或 lrc 解析不出东西）→ 读音频内嵌的歌词
    if (lyric == null) {
      try {
        final text = await _loadEmbedded(uri);
        if (text != null && text.isNotEmpty) lyric = Lyric.parse(text);
      } catch (_) {
        lyric = null;
      }
    }
    _cache[uri] = lyric;
    _cacheAt[uri] = DateTime.now();
    return lyric;
  }

  /// 读音频元数据里的内嵌歌词；没有返回 null。
  Future<String?> _loadEmbedded(String audioUri) async {
    final bytes = await embeddedReader(audioUri);
    if (bytes == null || bytes.length < 16) return null;
    // 中文 MP3 的 USLT 经常是 encoding=0 的 GBK 字节：把 GBK 解码器挂上
    // （码表加载失败就退回 latin1，不影响其它编码）
    if (await TxtCodec.ensureTable()) {
      EmbeddedLyricParser.gbkDecoder = TxtCodec.gbkSync;
    }
    return EmbeddedLyricParser.parse(bytes);
  }

  /// 默认的音频头读取：HTTP Range 只取开头一段，不够再按标签声明长度补取
  static Future<Uint8List?> _defaultEmbeddedReader(String audioUri) async {
    final url = await FileApi.getDownloadUrl(audioUri, download: false);
    if (url.isEmpty) return null;
    var got = await _fetchBytes(url, _firstBytes);
    if (got == null || got.length < 16) return null;
    final total = ArtworkParser.totalTagSize(got);
    if (total != null && total > got.length && total <= _maxTagBytes) {
      final more = await _fetchBytes(url, total);
      if (more != null && more.length > got.length) got = more;
    }
    return got;
  }

  /// 取文件开头 [len] 字节：先 Range，服务器不支持就退回普通 GET 截断读取
  static Future<Uint8List?> _fetchBytes(String url, int len) async {
    final ranged = await _getHead(url, len, range: true);
    if (ranged != null) return ranged;
    return _getHead(url, len, range: false);
  }

  static Future<Uint8List?> _getHead(String url, int len,
      {required bool range}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      if (range) req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${len - 1}');
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final resp = await req.close();
      if (resp.statusCode >= 400) return null;
      final out = BytesBuilder(copy: false);
      var got = 0;
      await for (final chunk in resp) {
        out.add(chunk);
        got += chunk.length;
        if (got >= len) break;
      }
      final bytes = out.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 在音频所在目录里找同名 .lrc
  Future<String?> _findLrc(String audioUri) async {
    final dir = FolderRevision.parentOf(audioUri);
    if (dir == audioUri) return null;
    final files = await lister(dir);
    final base = _baseName(audioUri);
    if (base.isEmpty) return null;

    String? contains;
    for (final f in files) {
      if (f.isDir) continue;
      final name = f.name.toLowerCase();
      if (!name.endsWith('.lrc')) continue;
      final lb = _baseName(f.name);
      if (lb == base) return f.path; // 同名：最准确
      if (contains == null && (lb.contains(base) || base.contains(lb))) {
        contains = f.path;
      }
    }
    return contains;
  }

  /// 去掉扩展名并小写：`晴天.MP3` → `晴天`
  static String _baseName(String name) {
    var n = name;
    final slash = n.lastIndexOf('/');
    if (slash >= 0) n = n.substring(slash + 1);
    final dot = n.lastIndexOf('.');
    if (dot > 0) n = n.substring(0, dot);
    return n.trim().toLowerCase();
  }

  Future<String?> _downloadText(String uri) async {
    // 走直链：自建网盘的下载地址本身带签名，不需要额外鉴权头
    final url = await FileApi.getDownloadUrl(uri, download: false);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode >= 400) return null;
      final out = BytesBuilder(copy: false);
      const max = 1024 * 1024; // 歌词不会超过 1MB
      var got = 0;
      await for (final chunk in resp) {
        out.add(chunk);
        got += chunk.length;
        if (got >= max) break;
      }
      // LRC 绝大多数是 UTF-8；带 GBK 的会显示成乱码，
      // 但至少不会崩溃（allowMalformed）
      return utf8.decode(out.takeBytes(), allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void clear() {
    _cache.clear();
    _cacheAt.clear();
  }
}
