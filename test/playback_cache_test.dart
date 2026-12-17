import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/playback_cache.dart';

void main() {
  test('keeps separate seekable ranges without inventing a buffered gap', () {
    final cache = PlaybackCache.read(
      '{"raw-input-rate":65536,"seekable-ranges":['
      '{"start":0,"end":13},{"start":40,"end":53.5},'
      '{"start":60,"end":59}]}',
      seekable: true,
    );
    expect(cache.ranges.length, 2);
    expect(cache.ranges.last.start, const Duration(seconds: 40));
    expect(cache.ranges.last.end, const Duration(milliseconds: 53500));
    expect(cache.seekable, true);
    expect(bufferSpeedText(cache.bytesPerSecond), 'Buffering… 64.0 KiB/s');
  });

  test('uses only the reported read-ahead window when cached seeks are unavailable', () {
    final cache = PlaybackCache.read(
      '{"reader-pts":10,"cache-end":16.5,"seekable-ranges":[]}',
      speed: 1200,
      seekable: false,
    );
    expect(cache.ranges.single.start, const Duration(seconds: 10));
    expect(cache.ranges.single.end, const Duration(milliseconds: 16500));
    expect(cache.bytesPerSecond, 1200);
    expect(cache.seekable, false);
  });

  test('missing telemetry does not masquerade as a real speed or range', () {
    final cache = PlaybackCache.read('');
    expect(cache.ranges, isEmpty);
    expect(cache.seekable, isNull);
    expect(bufferSpeedText(cache.bytesPerSecond), 'Buffering… measuring speed');
    expect(bufferSpeedText(0), 'Buffering… 0 B/s');
  });
}
