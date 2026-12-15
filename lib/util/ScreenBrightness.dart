import 'package:flutter/services.dart';

/// 应用内屏幕亮度（只改当前窗口，不动系统设置）。
///
/// 播放器左半屏上下滑调的就是这个：改 `WindowManager.LayoutParams.screenBrightness`，
/// 只对当前 App 窗口生效（不会改系统亮度、不需要任何权限），
/// 离开预览页时调用 [reset] 还原成跟随系统。
///
/// 原生侧通道在 MainActivity 的 `cloudpavilion/screen`：
/// getBrightness 当前值（0~1，窗口没设过则取系统亮度）/ setBrightness /
/// resetBrightness（还原）。
class ScreenBrightness {
  ScreenBrightness._();

  static const MethodChannel _ch = MethodChannel('cloudpavilion/screen');

  /// 最近一次设过的值（窗口没覆盖时作为兜底）
  static double? _last;

  /// 当前亮度（0~1）。取不到（非 Android / 通道异常）时返回上次设置值或 0.5。
  static Future<double> current() async {
    try {
      final v = await _ch.invokeMethod<num>('getBrightness');
      if (v != null) {
        return v.toDouble().clamp(0.0, 1.0).toDouble();
      }
    } catch (_) {}
    return _last ?? 0.5;
  }

  /// 设置窗口亮度（0~1）。下限留 0.01，避免拖到底把屏幕拖成全黑。
  static Future<void> set(double value) async {
    final v = value.clamp(0.01, 1.0).toDouble();
    _last = v;
    try {
      await _ch.invokeMethod<void>('setBrightness', {'value': v});
    } catch (_) {}
  }

  /// 还原成跟随系统亮度
  static Future<void> reset() async {
    _last = null;
    try {
      await _ch.invokeMethod<void>('resetBrightness');
    } catch (_) {}
  }
}
