import 'sync_records.dart';

/// Identifies saved items without using a webpage as a global asset identity.
class FavoritePlaybackIndex {
  FavoritePlaybackIndex(Iterable<RemoteFavorite> records) {
    for (final record in records) {
      if (record.favoriteGeneration == null) continue;
      for (final link in record.playbackSources.where(
        (source) => !source.isPage,
      )) {
        (_direct[link.uri] ??= []).add(record);
      }
      final page = record.sourcePage;
      if (page != null) (_pages[page] ??= []).add(record);
    }
  }

  final _direct = <Uri, List<RemoteFavorite>>{};
  final _pages = <Uri, List<RemoteFavorite>>{};

  String? match({
    required String source,
    required Uri? page,
    required String title,
    required Duration? duration,
    String? openedFavoriteId,
    bool isOnlyWebVideo = false,
  }) {
    bool wasOpened(RemoteFavorite record) =>
        record.videoId == openedFavoriteId ||
        record.aliases.contains(openedFavoriteId);
    final direct = _direct[Uri.tryParse(source)] ?? const [];
    if (direct.length == 1) return direct.single.videoId;
    if (direct.length > 1) return direct.where(wasOpened).firstOrNull?.videoId;

    final samePage = _pages[page] ?? const [];
    final actualTitle = _meaningfulTitle(title);
    final named = samePage
        .where((record) {
          final expected = _meaningfulTitle(record.title);
          if (actualTitle == null || actualTitle != expected) return false;
          final comparison = _durationMatch(duration, record.details.duration);
          // Title alone is insufficient on a potentially multi-video page.
          return comparison == true ||
              (wasOpened(record) && isOnlyWebVideo && comparison == null);
        })
        .toList(growable: false);
    if (named.length == 1) return named.single.videoId;
    if (named.isNotEmpty || !isOnlyWebVideo || samePage.length != 1) {
      return null;
    }

    final only = samePage.single;
    final expected = _meaningfulTitle(only.title);
    if (!wasOpened(only) ||
        (actualTitle != null && expected != null && actualTitle != expected) ||
        _durationMatch(duration, only.details.duration) == false) {
      return null;
    }
    return only.videoId;
  }
}

String? _meaningfulTitle(String value) {
  final text = value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  return text.isEmpty ||
          const {
            'untitled video',
            'untitled',
            'video',
            'player',
            'video player',
            '播放器',
            '视频',
            '视频播放器',
            '未命名视频',
            '无标题视频',
          }.contains(text)
      ? null
      : text;
}

// Unknown duration is not a mismatch. Allow small discrepancies from
// container timestamps or differently rounded durations on another device.
bool? _durationMatch(Duration? a, Duration? b) {
  if (a == null || b == null || a <= Duration.zero || b <= Duration.zero) {
    return null;
  }
  return (a - b).abs() <= const Duration(seconds: 2) ||
      (a - b).abs().inMilliseconds / b.inMilliseconds <= 0.02;
}
