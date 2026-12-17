import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/touch_seek_drag.dart';

const start = Duration(minutes: 5);
const duration = Duration(minutes: 10);

void main() {
  Duration swipe(double dx, int milliseconds, {bool accelerated = true}) {
    return TouchSeekDrag(start, Duration.zero, accelerated: accelerated).update(
      dx: dx,
      width: 400,
      duration: duration,
      time: Duration(milliseconds: milliseconds),
    );
  }

  test(
    'equal-distance swipes seek farther when faster only in nonlinear mode',
    () {
      expect(swipe(100, 1000), start + const Duration(milliseconds: 10500));
      expect(swipe(100, 250), start + const Duration(seconds: 30));
      expect(swipe(100, 100), start + const Duration(seconds: 75));
      expect(swipe(-100, 100), start - const Duration(seconds: 75));
      expect(swipe(100, 10), start + const Duration(seconds: 90));
      expect(
        swipe(100, 1000, accelerated: false),
        swipe(100, 10, accelerated: false),
      );
      expect(
        swipe(100, 10, accelerated: false),
        start + const Duration(seconds: 30),
      );
    },
  );

  test('changes in speed and direction apply only to new movement', () {
    final drag = TouchSeekDrag(start, Duration.zero, accelerated: true);
    Duration move(double dx, int ms) => drag.update(
      dx: dx,
      width: 400,
      duration: duration,
      time: Duration(milliseconds: ms),
    );
    final fast = move(100, 100);
    expect(move(100, 600), fast);
    expect(move(90, 800), fast - const Duration(milliseconds: 1050));
    expect(move(100, 1000), fast);
  });

  test('clamps at the end and reverses without dragging through overshoot', () {
    final drag = TouchSeekDrag(
      duration - const Duration(seconds: 1),
      Duration.zero,
      accelerated: true,
    );
    Duration move(double dx, int ms) => drag.update(
      dx: dx,
      width: 400,
      duration: duration,
      time: Duration(milliseconds: ms),
    );
    expect(move(100, 100), duration);
    expect(move(90, 300), duration - const Duration(milliseconds: 1050));
    expect(swipe(-1000, 100), Duration.zero);
  });

  test('missing or duplicate event timestamps use linear sensitivity', () {
    final drag = TouchSeekDrag(start, Duration.zero, accelerated: true);
    Duration move(double dx, Duration? time) =>
        drag.update(dx: dx, width: 400, duration: duration, time: time);
    expect(move(100, Duration.zero), start + const Duration(seconds: 30));
    expect(move(200, null), start + const Duration(seconds: 60));
  });
}
