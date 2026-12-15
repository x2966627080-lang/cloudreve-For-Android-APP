import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/page/preview/VideoGesture.dart';

void main() {
  group('横向快进换算', () {
    test('满屏快进秒数：时长的 1/4，限定 15~90 秒', () {
      expect(VideoGesture.fullWidthSeconds(const Duration(seconds: 20)), 15);
      expect(VideoGesture.fullWidthSeconds(const Duration(minutes: 2)), 30);
      expect(VideoGesture.fullWidthSeconds(const Duration(minutes: 10)), 90);
      expect(VideoGesture.fullWidthSeconds(const Duration(hours: 2)), 90);
    });

    test('滑动距离按屏宽比例换算，正快进负快退', () {
      const total = Duration(minutes: 4); // 240s → 满屏 60s
      expect(VideoGesture.seekSeconds(360, 360, total), closeTo(60, 0.001));
      expect(VideoGesture.seekSeconds(-180, 360, total), closeTo(-30, 0.001));
      expect(VideoGesture.seekSeconds(0, 360, total), 0);
    });

    test('滑超过一屏按一屏算', () {
      const total = Duration(minutes: 4);
      expect(VideoGesture.seekSeconds(9999, 360, total), closeTo(60, 0.001));
      expect(VideoGesture.seekSeconds(-9999, 360, total), closeTo(-60, 0.001));
    });

    test('宽度未知时不偏移', () {
      expect(VideoGesture.seekSeconds(120, 0, const Duration(minutes: 1)), 0);
    });

    test('目标进度夹在 0 与总时长之间', () {
      const total = Duration(seconds: 100);
      const start = Duration(seconds: 5);
      expect(VideoGesture.seekTarget(start, -30, total), Duration.zero);
      expect(VideoGesture.seekTarget(start, 30, total),
          const Duration(seconds: 35));
      expect(
          VideoGesture.seekTarget(const Duration(seconds: 95), 60, total),
          total);
      // 小数秒四舍五入到毫秒
      expect(VideoGesture.seekTarget(start, 1.5, total),
          const Duration(milliseconds: 6500));
    });
  });

  group('纵向音量 / 亮度换算', () {
    test('上滑增大、下滑减小（滑 60% 屏高 = 100%）', () {
      // 屏高 1000，满量程 600px
      expect(VideoGesture.verticalValue(0.5, -300, 1000), closeTo(1.0, 0.001));
      expect(VideoGesture.verticalValue(0.5, 300, 1000), closeTo(0.0, 0.001));
      expect(VideoGesture.verticalValue(0.5, -150, 1000), closeTo(0.75, 0.001));
      expect(VideoGesture.verticalValue(0.2, -150, 1000), closeTo(0.45, 0.001));
    });

    test('结果夹在 0~1', () {
      expect(VideoGesture.verticalValue(0.9, -1000, 1000), 1.0);
      expect(VideoGesture.verticalValue(0.1, 1000, 1000), 0.0);
    });

    test('高度未知时保持起始值', () {
      expect(VideoGesture.verticalValue(0.7, -100, 0), 0.7);
      expect(VideoGesture.verticalValue(1.5, 0, 0), 1.0);
    });
  });

  group('左右半屏判定', () {
    test('左半边调亮度，右半边调音量', () {
      expect(VideoGesture.isLeftHalf(10, 400), isTrue);
      expect(VideoGesture.isLeftHalf(199, 400), isTrue);
      expect(VideoGesture.isLeftHalf(200, 400), isFalse);
      expect(VideoGesture.isLeftHalf(399, 400), isFalse);
      // 横屏时宽度是 1600
      expect(VideoGesture.isLeftHalf(500, 1600), isTrue);
      expect(VideoGesture.isLeftHalf(1200, 1600), isFalse);
    });
  });
}
