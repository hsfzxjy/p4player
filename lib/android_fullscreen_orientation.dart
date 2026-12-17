import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

enum FullscreenOrientation { portrait, landscape }

FullscreenOrientation? fullscreenOrientationFor(VideoParams params) {
  var aspect = params.aspect;
  if (aspect == null || !aspect.isFinite || aspect <= 0) {
    final width = params.dw ?? params.w;
    final height = params.dh ?? params.h;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    aspect = width / height;
  }

  final quarterTurn = (params.rotate ?? 0) % 180 == 90;
  final landscape = quarterTurn ? aspect < 1 : aspect > 1;
  return landscape
      ? FullscreenOrientation.landscape
      : FullscreenOrientation.portrait;
}

class AndroidFullscreenOrientation {
  static const _channel = MethodChannel('p4player/fullscreen_orientation');

  bool active = false;
  FullscreenOrientation? _applied;

  Future<void> update(VideoParams params) async {
    if (!active) return;
    final orientation = fullscreenOrientationFor(params);
    if (orientation == null || orientation == _applied) return;

    _applied = orientation;
    try {
      await _channel.invokeMethod<void>('setOrientation', orientation.name);
    } catch (_) {
      if (_applied == orientation) _applied = null;
      rethrow;
    }
  }

  Future<void> setRotationLocked(bool locked) =>
      _channel.invokeMethod<void>('setRotationLocked', locked);

  Future<void> restore() async {
    active = false;
    _applied = null;
    await _channel.invokeMethod<void>('restoreOrientation');
  }
}
