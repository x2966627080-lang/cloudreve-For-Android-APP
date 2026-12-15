import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/util/FolderSizeCalculator.dart';

Map<String, dynamic> fileJson(String name, int size) => {
      'type': 0,
      'id': name,
      'name': name,
      'size': size,
      'path': 'cloudreve://my/$name',
    };

Map<String, dynamic> dirJson(String name) => {
      'type': 1,
      'id': name,
      'name': name,
      'size': 0,
      'path': 'cloudreve://my/$name',
    };

Map<String, dynamic> pageOf(List<Map<String, dynamic>> files,
    {String nextToken = '', int totalItems = 0}) {
  return {
    'files': files,
    'pagination': {
      'next_token': nextToken,
      'total_items': totalItems,
    },
  };
}

void main() {
  setUp(() {
    FolderSizeCalculator.clearCache();
    FolderSizeCalculator.maxEntries = 10000;
  });

  tearDown(() {
    FolderSizeCalculator.maxEntries = 10000;
    FolderSizeCalculator.clearCache();
  });

  test('递归统计：多页游标分页 + 子目录，字节和数量都对', () async {
    final requests = <String>[];
    Future<Map<String, dynamic>> lister(
        String uri, int page, String? token) async {
      requests.add('$uri|p$page|t${token ?? ''}');
      if (uri == 'cloudreve://my/root' && token == null) {
        return pageOf([
          fileJson('a', 100),
          dirJson('root/sub'),
          fileJson('b', 200),
        ], nextToken: 't2');
      }
      if (uri == 'cloudreve://my/root' && token == 't2') {
        return pageOf([fileJson('c', 300)]);
      }
      if (uri == 'cloudreve://my/root/sub') {
        return pageOf([fileJson('d', 400), dirJson('root/sub/deep')]);
      }
      if (uri == 'cloudreve://my/root/sub/deep') {
        return pageOf([fileJson('e', 500)]);
      }
      return pageOf([]);
    }

    final progress = <int>[];
    final r = await FolderSizeCalculator.compute(
      'cloudreve://my/root',
      onProgress: (scanned, _) => progress.add(scanned),
      lister: lister,
    );

    expect(r.bytes, 1500);
    expect(r.files, 5);
    expect(r.folders, 2);
    expect(r.scanned, 7);
    expect(r.truncated, isFalse);
    expect(r.cancelled, isFalse);
    expect(progress.last, 7);
    // 第一页带了 next_token，第二页必须把 t2 回传
    expect(requests, contains('cloudreve://my/root|p0|t'));
    expect(requests, contains('cloudreve://my/root|p0|tt2'));
    expect(requests, contains('cloudreve://my/root/sub|p0|t'));
  });

  test('非游标站点：没有 next_token 但 total_items 还有剩，按 offset 翻页', () async {
    final pages = <int>[];
    Future<Map<String, dynamic>> lister(
        String uri, int page, String? token) async {
      pages.add(page);
      if (page == 0) {
        return pageOf([fileJson('a', 10), fileJson('b', 20)], totalItems: 3);
      }
      return pageOf([fileJson('c', 30)], totalItems: 3);
    }

    final r = await FolderSizeCalculator.compute('cloudreve://my/root',
        lister: lister);

    expect(pages, [0, 1]);
    expect(r.bytes, 60);
    expect(r.files, 3);
  });

  test('达到扫描上限就停，标 truncated 且不写缓存', () async {
    FolderSizeCalculator.maxEntries = 2;
    Future<Map<String, dynamic>> lister(
            String uri, int page, String? token) async =>
        pageOf([
          fileJson('a', 100),
          fileJson('b', 200),
          fileJson('c', 300),
        ]);

    final r = await FolderSizeCalculator.compute('cloudreve://my/root',
        lister: lister);

    expect(r.truncated, isTrue);
    expect(r.scanned, 3);
    expect(r.files, 3);
    expect(r.bytes, 600);
    expect(FolderSizeCalculator.cached('cloudreve://my/root'), isNull);
  });

  test('弹窗关闭（取消）时尽快停下', () async {
    var calls = 0;
    Future<Map<String, dynamic>> lister(
        String uri, int page, String? token) async {
      calls++;
      return pageOf([fileJson('a', 10)], nextToken: 'more');
    }

    final r = await FolderSizeCalculator.compute(
      'cloudreve://my/root',
      lister: lister,
      isCancelled: () => calls >= 1,
    );

    expect(r.cancelled, isTrue);
    expect(calls, 1, reason: '第二次请求前就应取消');
    expect(FolderSizeCalculator.cached('cloudreve://my/root'), isNull);
  });

  test('服务端重复给同一个 next_token 时停下，不死循环', () async {
    var calls = 0;
    Future<Map<String, dynamic>> lister(
        String uri, int page, String? token) async {
      calls++;
      return pageOf([fileJson('a', 10)], nextToken: 'same');
    }

    final r = await FolderSizeCalculator.compute('cloudreve://my/root',
        lister: lister);

    expect(calls, 2, reason: '同一个 token 第二次出现就停');
    expect(r.files, 2);
    expect(r.truncated, isFalse);
  });

  test('完整结果写进缓存，第二次直接命中', () async {
    var calls = 0;
    Future<Map<String, dynamic>> lister(
        String uri, int page, String? token) async {
      calls++;
      return pageOf([fileJson('a', 42)]);
    }

    await FolderSizeCalculator.compute('cloudreve://my/root', lister: lister);
    final hit = FolderSizeCalculator.cached('cloudreve://my/root');
    expect(hit, isNotNull);
    expect(hit!.bytes, 42);
    expect(hit.files, 1);
    expect(calls, 1);

    FolderSizeCalculator.clearCache();
    expect(FolderSizeCalculator.cached('cloudreve://my/root'), isNull);
  });

  test('空文件夹返回 0', () async {
    Future<Map<String, dynamic>> lister(
            String uri, int page, String? token) async =>
        pageOf([]);
    final r = await FolderSizeCalculator.compute('cloudreve://my/empty',
        lister: lister);
    expect(r.bytes, 0);
    expect(r.files, 0);
    expect(r.folders, 0);
    expect(r.truncated, isFalse);
  });
}
