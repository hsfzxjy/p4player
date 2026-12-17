import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/android_fullscreen_orientation.dart';

void main() {
  test('uses the display aspect ratio instead of the encoded pixel size', () {
    expect(
      fullscreenOrientationFor(const VideoParams(w: 720, h: 720, aspect: 1.5)),
      FullscreenOrientation.landscape,
    );
    expect(
      fullscreenOrientationFor(const VideoParams(dw: 360, dh: 640)),
      FullscreenOrientation.portrait,
    );
  });

  test('accounts for quarter-turn display metadata', () {
    expect(
      fullscreenOrientationFor(const VideoParams(aspect: 16 / 9, rotate: 90)),
      FullscreenOrientation.portrait,
    );
    expect(
      fullscreenOrientationFor(const VideoParams(aspect: 9 / 16, rotate: 270)),
      FullscreenOrientation.landscape,
    );
  });

  test('square clips use portrait; missing dimensions defer rotation', () {
    expect(
      fullscreenOrientationFor(const VideoParams(aspect: 1)),
      FullscreenOrientation.portrait,
    );
    expect(fullscreenOrientationFor(const VideoParams()), isNull);
  });
}
