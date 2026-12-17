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

  test('seek targets stay within the video and URLs require HTTP(S)', () {
    const end = Duration(seconds: 10);
    expect(clampSeek(const Duration(seconds: -2), end), Duration.zero);
    expect(clampSeek(const Duration(seconds: 12), end), end);
    expect(isMediaUrl('https://example.com/video.mp4'), isTrue);
    expect(isMediaUrl('file:///video.mp4'), isFalse);
  });
}
