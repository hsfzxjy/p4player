import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/controls.dart';

void main() {
  test('control settings persist and reject conflicting keys', () {
    final settings = ControlSettings()
      ..seekSeconds = 10
      ..holdSpeed = 2.5
      ..leftSlide = SlideAction.volume
      ..wheel = WheelAction.seek;
    expect(
      settings.bind(PlayerAction.forward, LogicalKeyboardKey.keyJ),
      isTrue,
    );
    expect(
      settings.bind(PlayerAction.backward, LogicalKeyboardKey.keyJ),
      isFalse,
    );
    final restored = ControlSettings.decode(settings.encode());
    expect(restored.actionFor(LogicalKeyboardKey.keyJ), PlayerAction.forward);
    expect(restored.seekSeconds, 10);
    expect(restored.holdSpeed, 2.5);
    expect(restored.leftSlide, SlideAction.volume);
    expect(restored.wheel, WheelAction.seek);
  });

  test('double-tap zones default to thirds and retain individual bindings', () {
    final controls = ControlSettings.decode('{"seekSeconds":15}');
    expect(
      [
        0.0,
        99.9,
        100.0,
        199.9,
        200.0,
        300.0,
      ].map((x) => controls.doubleTapActionAt(x, 300)),
      [
        PlayerAction.backward,
        PlayerAction.backward,
        PlayerAction.playPause,
        PlayerAction.playPause,
        PlayerAction.forward,
        PlayerAction.forward,
      ],
    );
    controls.touchDoubleTapActions
      ..[TapZone.left] = DoubleTapAction.playPause
      ..[TapZone.center] = DoubleTapAction.none
      ..[TapZone.right] = DoubleTapAction.backward;
    final restored = ControlSettings.decode(controls.encode());
    expect(restored.doubleTapActionAt(15, 300), PlayerAction.playPause);
    expect(restored.doubleTapActionAt(150, 300), isNull);
    expect(restored.doubleTapActionAt(290, 300), PlayerAction.backward);
    expect(restored.seekSeconds, 15);
    restored.touchDoubleTap = false;
    expect(restored.hasTouchDoubleTap, isFalse);
    expect(restored.doubleTapActionAt(290, 300), isNull);

    final malformed = ControlSettings.decode(
      '{"seekSeconds":10,"touchDoubleTapActions":{"left":"none","center":"futureAction","right":42}}',
    );
    expect(malformed.seekSeconds, 10);
    expect(malformed.touchDoubleTapActions[TapZone.left], DoubleTapAction.none);
    expect(
      malformed.touchDoubleTapActions[TapZone.center],
      DoubleTapAction.playPause,
    );
    expect(
      malformed.touchDoubleTapActions[TapZone.right],
      DoubleTapAction.forward,
    );
  });

  test('seek targets stay within the video and URLs require HTTP(S)', () {
    const end = Duration(seconds: 10);
    expect(clampSeek(const Duration(seconds: -2), end), Duration.zero);
    expect(clampSeek(const Duration(seconds: 12), end), end);
    expect(isMediaUrl('https://example.com/video.mp4'), isTrue);
    expect(isMediaUrl('file:///video.mp4'), isFalse);
  });
}
