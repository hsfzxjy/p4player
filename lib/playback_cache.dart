import 'dart:convert';

class BufferedRange {
  const BufferedRange(this.start, this.end);

  final Duration start, end;

  @override
  bool operator ==(Object other) =>
      other is BufferedRange && start == other.start && end == other.end;

  @override
  int get hashCode => Object.hash(start, end);
}

class PlaybackCache {
  const PlaybackCache({
    this.ranges = const [],
    this.bytesPerSecond,
    this.seekable,
  });

  final List<BufferedRange> ranges;
  final double? bytesPerSecond;
  final bool? seekable;

  factory PlaybackCache.read(String state, {double? speed, bool? seekable}) {
    Map<String, dynamic> data = const {};
    try {
      final decoded = jsonDecode(state);
      if (decoded is Map<String, dynamic>) data = decoded;
    } on FormatException {
      // libmpv has no cache state before the input opens.
    }

    final ranges = <BufferedRange>[];
    void add(Object? start, Object? end) {
      if (start is! num ||
          end is! num ||
          !start.isFinite ||
          !end.isFinite ||
          end <= start) {
        return;
      }
      ranges.add(
        BufferedRange(
          Duration(
            microseconds: (start * Duration.microsecondsPerSecond).round(),
          ),
          Duration(
            microseconds: (end * Duration.microsecondsPerSecond).round(),
          ),
        ),
      );
    }

    if (data['seekable-ranges'] case final List<dynamic> values) {
      for (final value in values) {
        if (value is Map<String, dynamic>) add(value['start'], value['end']);
      }
    }
    if (ranges.isEmpty) add(data['reader-pts'], data['cache-end']);

    final rate = data['raw-input-rate'];
    final measured = rate is num && rate.isFinite && rate >= 0
        ? rate.toDouble()
        : speed;
    return PlaybackCache(
      ranges: ranges,
      bytesPerSecond: measured,
      seekable: seekable,
    );
  }
}

String bufferSpeedText(double? bytesPerSecond) {
  if (bytesPerSecond == null ||
      bytesPerSecond < 0 ||
      !bytesPerSecond.isFinite) {
    return 'Buffering… measuring speed';
  }
  if (bytesPerSecond >= 1024 * 1024) {
    return 'Buffering… ${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MiB/s';
  }
  if (bytesPerSecond >= 1024) {
    return 'Buffering… ${(bytesPerSecond / 1024).toStringAsFixed(1)} KiB/s';
  }
  return 'Buffering… ${bytesPerSecond.round()} B/s';
}
