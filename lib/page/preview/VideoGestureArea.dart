import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'package:cloudpavilion/page/preview/VideoGesture.dart';
import 'package:cloudpavilion/util/ScreenBrightness.dart';

enum _HudKind { seek, volume, brightness }

/// 视频画面上的手势层（非全屏 / 全屏共用）。
///
/// - 左右滑：快进 / 快退，拖动过程实时预览目标时间，抬手才真正 seek
/// - 右半屏上下滑：音量（实时生效）
/// - 左半屏上下滑：亮度（应用内窗口亮度，实时生效）
/// - 单指点击：回调 [onTap]（切换控制栏显隐 / 沉浸）
///
/// 手势方向由 Flutter 的手势竞技场按「最先明确的方向」锁定，
/// 所以横向快进和纵向音量 / 亮度不会互相误触；双指触摸不参与。
class VideoGestureArea extends StatefulWidget {
  final VideoPlayerController controller;
  final VoidCallback onTap;
  final Widget child;

  const VideoGestureArea({
    super.key,
    required this.controller,
    required this.onTap,
    required this.child,
  });

  @override
  State<VideoGestureArea> createState() => _VideoGestureAreaState();
}

class _VideoGestureAreaState extends State<VideoGestureArea> {
  _HudKind? _hud;
  Timer? _hudTimer;

  /// 手势区域尺寸（LayoutBuilder 每次 build 更新）
  Size _size = Size.zero;

  // ---- 横向快进 ----
  Duration _seekStart = Duration.zero;
  Duration _seekTarget = Duration.zero;
  double _seekDx = 0;

  // ---- 纵向（音量 / 亮度）----
  bool _verticalIsVolume = false;
  double _vStart = 0;
  double _vValue = 0;
  double _vDy = 0;

  /// 当前亮度（窗口亮度，0~1）。进页面时异步读一次，之后的拖动从它起算。
  double _brightness = 0.5;

  @override
  void initState() {
    super.initState();
    _loadBrightness();
  }

  @override
  void dispose() {
    _hudTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadBrightness() async {
    final v = await ScreenBrightness.current();
    if (!mounted) return;
    // 只更新基准值；正在拖的 _vStart 不受影响，避免手感跳一下
    _brightness = v;
  }

  // ---------- 横向：快进 / 快退 ----------

  void _onHorizontalStart(DragStartDetails d) {
    final c = widget.controller;
    if (!c.value.isInitialized) return;
    _hudTimer?.cancel();
    _seekStart = c.value.position;
    _seekTarget = _seekStart;
    _seekDx = 0;
    setState(() => _hud = _HudKind.seek);
  }

  void _onHorizontalUpdate(DragUpdateDetails d) {
    if (_hud != _HudKind.seek) return;
    final total = widget.controller.value.duration;
    _seekDx += d.delta.dx;
    final delta = VideoGesture.seekSeconds(_seekDx, _size.width, total);
    _seekTarget = VideoGesture.seekTarget(_seekStart, delta, total);
    setState(() {});
  }

  void _onHorizontalEnd() {
    if (_hud != _HudKind.seek) return;
    // 抬手才 seek：拖动过程中只预览，避免频繁 seek 卡顿
    widget.controller.seekTo(_seekTarget);
    _scheduleHudHide();
  }

  void _onHorizontalCancel() {
    if (_hud != _HudKind.seek) return;
    _scheduleHudHide();
  }

  // ---------- 纵向：音量（右半屏）/ 亮度（左半屏） ----------

  void _onVerticalStart(DragStartDetails d) {
    final c = widget.controller;
    if (!c.value.isInitialized) return;
    _hudTimer?.cancel();
    _vDy = 0;
    final left = VideoGesture.isLeftHalf(d.localPosition.dx, _size.width);
    _verticalIsVolume = !left;
    _vStart = _verticalIsVolume ? c.value.volume : _brightness;
    _vValue = _vStart;
    setState(() =>
        _hud = _verticalIsVolume ? _HudKind.volume : _HudKind.brightness);
  }

  void _onVerticalUpdate(DragUpdateDetails d) {
    if (_hud != _HudKind.volume && _hud != _HudKind.brightness) return;
    _vDy += d.delta.dy;
    final v = VideoGesture.verticalValue(_vStart, _vDy, _size.height);
    _vValue = v;
    if (_verticalIsVolume) {
      widget.controller.setVolume(v);
    } else {
      _brightness = v;
      ScreenBrightness.set(v);
    }
    setState(() {});
  }

  void _onVerticalEnd() {
    if (_hud != _HudKind.volume && _hud != _HudKind.brightness) return;
    _scheduleHudHide();
  }

  void _onVerticalCancel() {
    if (_hud != _HudKind.volume && _hud != _HudKind.brightness) return;
    _scheduleHudHide();
  }

  void _scheduleHudHide() {
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) setState(() => _hud = null);
    });
  }

  // ---------- 界面 ----------

  static String _fmt(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Widget _buildHud() {
    final hud = _hud;
    if (hud == null) return const SizedBox.shrink();

    if (hud == _HudKind.seek) {
      final total = widget.controller.value.duration;
      final delta =
          VideoGesture.seekSeconds(_seekDx, _size.width, total);
      final secs = delta.round();
      final forward = secs >= 0;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.62),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              color: Colors.white,
              size: 30,
            ),
            const SizedBox(height: 6),
            Text(
              '${_fmt(_seekTarget)} / ${_fmt(total)}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (secs != 0) ...[
              const SizedBox(height: 2),
              Text(
                '${forward ? '+' : '-'}${secs.abs()} 秒',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      );
    }

    // 音量 / 亮度
    final isVolume = hud == _HudKind.volume;
    final pct = (_vValue * 100).round();
    final IconData icon;
    if (isVolume) {
      icon = _vValue <= 0.001
          ? Icons.volume_off_rounded
          : (_vValue < 0.5
              ? Icons.volume_down_rounded
              : Icons.volume_up_rounded);
    } else {
      icon = Icons.wb_sunny_rounded;
    }
    return Container(
      width: 172,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: Colors.white, size: 22),
              const SizedBox(width: 8),
              Text(
                isVolume ? '音量 $pct%' : '亮度 $pct%',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: _vValue,
              minHeight: 4,
              backgroundColor: Colors.white24,
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final mq = MediaQuery.sizeOf(context);
      _size = Size(
        constraints.hasBoundedWidth ? constraints.maxWidth : mq.width,
        constraints.hasBoundedHeight ? constraints.maxHeight : mq.height,
      );
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onHorizontalDragStart: _onHorizontalStart,
        onHorizontalDragUpdate: _onHorizontalUpdate,
        onHorizontalDragEnd: (_) => _onHorizontalEnd(),
        onHorizontalDragCancel: _onHorizontalCancel,
        onVerticalDragStart: _onVerticalStart,
        onVerticalDragUpdate: _onVerticalUpdate,
        onVerticalDragEnd: (_) => _onVerticalEnd(),
        onVerticalDragCancel: _onVerticalCancel,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (_hud != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(child: _buildHud()),
                ),
              ),
          ],
        ),
      );
    });
  }
}
