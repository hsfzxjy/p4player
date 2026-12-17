import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart' as m;

import 'playback_cache.dart';

class BufferedSliderTrack extends m.RoundedRectSliderTrackShape {
  const BufferedSliderTrack(this.ranges, this.duration);

  final List<BufferedRange> ranges;
  final Duration duration;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required m.SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );
    if (ranges.isEmpty || duration <= Duration.zero) return;
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
    );
    final isLtr = textDirection == TextDirection.ltr;
    double x(Duration time) {
      final fraction = (time.inMicroseconds / duration.inMicroseconds).clamp(
        0.0,
        1.0,
      );
      return rect.left + (isLtr ? fraction : 1 - fraction) * rect.width;
    }

    final paint = Paint()..color = const Color(0xffa6bbcb);
    final canvas = context.canvas;
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)),
    );
    for (final range in ranges) {
      final start = x(range.start);
      final end = x(range.end);
      final left = isLtr ? math.max(start, thumbCenter.dx) : end;
      final right = isLtr ? end : math.min(start, thumbCenter.dx);
      if (right > left) {
        canvas.drawRect(
          Rect.fromLTRB(left, rect.top, right, rect.bottom),
          paint,
        );
      }
    }
    canvas.restore();
  }
}
