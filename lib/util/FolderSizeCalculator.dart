import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/model/FileListPage.dart';

/// 文件夹大小统计结果
///
/// 服务端 `/file/info` 对目录返回的 `size` 永远是 0（不统计目录），
/// 所以目录的大小只能自己递归列文件累加。
class FolderSizeResult {
  /// 所有文件字节数之和
  final int bytes;

  /// 文件个数
  final int files;

  /// 子文件夹个数（不含根目录本身）
  final int folders;

  /// 实际扫描过的条目数（文件 + 文件夹）
  final int scanned;

  /// 达到扫描上限提前结束 —— [bytes] 只是下限
  final bool truncated;

  /// 中途被取消（弹窗已关闭）—— [bytes] 只是已扫部分
  final bool cancelled;

  const FolderSizeResult({
    required this.bytes,
    required this.files,
    required this.folders,
    required this.scanned,
    this.truncated = false,
    this.cancelled = false,
  });
}

/// 递归统计文件夹大小（详情弹窗用）。
///
/// - 广度优先：列举每个目录的全部页，文件累加 `size`，子目录入队继续
/// - 分页：优先游标分页（`pagination.next_token`）；没有 token 但有
///   `total_items` 的老站点回退 offset 分页（与列表页的翻页逻辑一致）
/// - 上限：最多扫描 [maxEntries] 个条目，超过就停并标 [FolderSizeResult.truncated]，
///   避免超大目录把流量和等待时间拖爆
/// - 结果按根 URI 缓存（同一会话里反复打开同一文件夹不重复扫描）
class FolderSizeCalculator {
  FolderSizeCalculator._();

  static const int pageSize = 100;

  /// 最多扫描多少个条目（文件 + 文件夹），测试里可调小
  static int maxEntries = 10000;

  static final Map<String, FolderSizeResult> _cache = {};
  static const int _cacheLimit = 40;

  /// 取已统计好的结果（同一会话缓存）；没有返回 null
  static FolderSizeResult? cached(String uri) => _cache[uri];

  static void clearCache() => _cache.clear();

  /// 统计 [rootUri] 的总大小。
  ///
  /// [onProgress] 每列完一页回调一次（已扫描条目数，当前累计字节）。
  /// [isCancelled] 返回 true 时尽快停下（弹窗关闭）。
  /// [lister] 仅测试替换网络用。
  static Future<FolderSizeResult> compute(
    String rootUri, {
    void Function(int scanned, int bytes)? onProgress,
    bool Function()? isCancelled,
    Future<Map<String, dynamic>> Function(String uri, int page, String? token)?
        lister,
  }) async {
    final fetch = lister ?? _fetch;
    var bytes = 0;
    var files = 0;
    var folders = 0;
    var scanned = 0;
    final queue = <String>[rootUri];

    for (var qi = 0; qi < queue.length; qi++) {
      final dir = queue[qi];
      var token = '';
      var page = 0;
      var loadedInDir = 0;
      final seenTokens = <String>{};
      while (true) {
        if (isCancelled?.call() ?? false) {
          return FolderSizeResult(
            bytes: bytes,
            files: files,
            folders: folders,
            scanned: scanned,
            cancelled: true,
          );
        }
        final data = await fetch(dir, page, token.isEmpty ? null : token);
        final p = FileListPage.fromData(data,
            loadedBefore: loadedInDir, hideEmpty: false);
        for (final f in p.items) {
          scanned++;
          if (f.isDir) {
            folders++;
            queue.add(f.path);
          } else {
            files++;
            if (f.size > 0) bytes += f.size;
          }
        }
        loadedInDir += p.items.length;
        onProgress?.call(scanned, bytes);
        if (scanned >= maxEntries) {
          final r = FolderSizeResult(
            bytes: bytes,
            files: files,
            folders: folders,
            scanned: scanned,
            truncated: true,
          );
          return r; // 截断的结果不缓存，下次打开还能继续算
        }
        if (p.nextToken.isNotEmpty) {
          // 游标分页；服务端异常重复给同一个 token 时停下，防止死循环
          if (!seenTokens.add(p.nextToken)) break;
          token = p.nextToken;
          continue;
        }
        if (p.totalItems > 0 && loadedInDir < p.totalItems) {
          page++;
          continue;
        }
        break;
      }
    }

    final r = FolderSizeResult(
      bytes: bytes,
      files: files,
      folders: folders,
      scanned: scanned,
    );
    _remember(rootUri, r);
    return r;
  }

  static Future<Map<String, dynamic>> _fetch(
      String uri, int page, String? token) {
    return FileApi.listFiles(uri,
        page: page, pageSize: pageSize, nextPageToken: token, useCache: false);
  }

  static void _remember(String uri, FolderSizeResult r) {
    if (r.cancelled || r.truncated) return;
    if (_cache.length >= _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
    _cache[uri] = r;
  }
}
