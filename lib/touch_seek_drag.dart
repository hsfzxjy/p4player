import 'dart:math' as math;

import 'controls.dart';

/// Converts cumulative horizontal movement into the preview for one gesture.
class TouchSeekDrag {
  TouchSeekDrag(this.start, this._sampleTime, {required this.accelerated})
    : _positionMs = start.inMicroseconds / 1000;

  final Duration start;
  final bool accelerated;
  double _positionMs;
  double _lastDx = 0;
  Duration? _sampleTime;

  Duration update({
    required double dx,
    required double width,
    required Duration duration,
    required Duration? time,
  }) {
    final viewport = math.max(width, 1.0);
    final spanMs = math.min(duration.inMilliseconds.toDouble(), 120000.0);
    if (!accelerated) {
      return clampSeek(
        start + Duration(milliseconds: (dx / viewport * spanMs).round()),
        duration,
      );
    }

    final fraction = (dx - _lastDx) / viewport;
    final previous = _sampleTime;
    final elapsedUs = previous != null && time != null
        ? (time - previous).inMicroseconds
        : 0;
    _lastDx = dx;
    _sampleTime = time;

    // One viewport per second matches linear seeking. Slow swipes can make
    // finer adjustments; cap the boost so a flick cannot run away.
    final gain = elapsedUs > 0
        ? (fraction.abs() * 1000000 / elapsedUs).clamp(0.35, 3.0)
        : 1.0;
    _positionMs = (_positionMs + fraction * spanMs * gain).clamp(
      0.0,
      duration.inMicroseconds / 1000,
    );
    return clampSeek(Duration(milliseconds: _positionMs.round()), duration);
  }
}
