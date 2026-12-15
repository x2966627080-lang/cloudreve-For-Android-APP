/// 视频播放手势的数值换算（纯函数，便于单元测试）。
///
/// 三件事，和常见视频 App（哔哩哔哩等）一致：
/// - 画面左右滑：快进 / 快退，滑得越远跳得越多
/// - 右半屏上下滑：音量
/// - 左半屏上下滑：亮度
///
/// 这里只算「滑了多少像素 → 值变成多少」，手势识别与界面反馈在
/// `VideoGestureArea` 里。
class VideoGesture {
  VideoGesture._();

  /// 纵向手势满量程（0 → 1）需要滑过的屏高比例：
  /// 向上滑 60% 屏高就把音量 / 亮度从 0 拉到满。
  static const double verticalSpan = 0.6;

  /// 横向滑满一屏宽对应的快进秒数。
  ///
  /// 取视频总时长的 1/4，限定在 15~90 秒：
  /// - 长片（10 分钟以上）：满屏 90 秒，够用又不至于一滑飞出去
  /// - 短片（1 分钟以内）：满屏 15 秒，不会因为总长太短而几乎滑不动
  static double fullWidthSeconds(Duration total) {
    final s = total.inMilliseconds / 1000.0;
    return (s * 0.25).clamp(15.0, 90.0);
  }

  /// 横向拖动 [dx] 像素对应的 seek 偏移秒数（正 = 快进，负 = 快退）。
  ///
  /// 超过一屏按一屏算（最多 ±[fullWidthSeconds] 秒），避免一滑就冲到结尾。
  static double seekSeconds(double dx, double width, Duration total) {
    if (width <= 0) return 0;
    final frac = (dx / width).clamp(-1.0, 1.0);
    return frac * fullWidthSeconds(total);
  }

  /// 起始进度 + 偏移秒数 → 目标进度，夹在 [0, total] 之内。
  static Duration seekTarget(Duration start, double seconds, Duration total) {
    final totalMs = total.inMilliseconds;
    final ms = start.inMilliseconds + (seconds * 1000).round();
    final clamped = ms.clamp(0, totalMs).toInt();
    return Duration(milliseconds: totalMs > 0 ? clamped : 0);
  }

  /// 纵向滑动：从 [start]（0~1）向上滑（dy < 0）增大、下滑减小，
  /// 结果夹在 0~1。音量、亮度共用这一套换算。
  static double verticalValue(double start, double dy, double height) {
    final base = start.clamp(0.0, 1.0).toDouble();
    if (height <= 0) return base;
    final delta = -dy / (height * verticalSpan);
    return (base + delta).clamp(0.0, 1.0).toDouble();
  }

  /// 手指按下位置在左半边 → 亮度；右半边 → 音量。
  static bool isLeftHalf(double x, double width) => x < width / 2;
}
