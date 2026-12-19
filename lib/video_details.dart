import 'browser_history.dart';

class VideoDetails {
  const VideoDetails({
    this.title,
    this.width,
    this.height,
    this.duration,
    this.thumbnail,
    this.context = const [],
  });

  final String? title;
  final int? width, height;
  final Duration? duration;
  final Uri? thumbnail;
  final List<String> context;

  factory VideoDetails.decode(Object? raw, {bool fromPage = false}) {
    if (raw is! Map) return const VideoDetails();
    String? clean(Object? input, int limit) {
      if (input is! String) return null;
      final text = input.trim().replaceAll(RegExp(r'\s+'), ' ');
      return text.isEmpty ? null : String.fromCharCodes(text.runes.take(limit));
    }

    int? positive(Object? n, int max) =>
        n is num && n.isFinite && n >= 1 && n <= max ? n.round() : null;
    final ms = positive(raw['durationMs'], 31 * 86400000);
    final image = raw['thumbnail'];
    final paragraphs = raw['context'];
    return VideoDetails(
      title: clean(raw['title'], 240),
      width: positive(raw['width'], 32768),
      height: positive(raw['height'], 32768),
      duration: ms == null ? null : Duration(milliseconds: ms),
      thumbnail: image is String ? browserAddress(image) : null,
      context: paragraphs is! List
          ? const []
          : fromPage
          ? paragraphs
                .take(24)
                .map((part) => clean(part, 600))
                .whereType<String>()
                .toSet()
                .toList(growable: false)
          : paragraphs.whereType<String>().toList(growable: false),
    );
  }

  Map<String, Object?> encode() => {
    'title': title,
    'width': width,
    'height': height,
    'durationMs': duration?.inMilliseconds,
    'thumbnail': thumbnail?.toString(),
    'context': context,
  };
}

class VideoRecord {
  VideoRecord(
    this.source,
    this.title, {
    this.page,
    this.details = const VideoDetails(),
    this.thumbnailFile,
    this.mediaVerified = false,
    this.isPrivate = false,
  }) : _searchText = [title, ...details.context].join('\n').toLowerCase();

  final String source, title;
  final Uri? page;
  final VideoDetails details;
  final String? thumbnailFile;
  final bool mediaVerified, isPrivate;
  final String _searchText;

  VideoRecord withPrivacy(bool value) => value == isPrivate
      ? this
      : VideoRecord(
          source,
          title,
          page: page,
          details: details,
          thumbnailFile: thumbnailFile,
          mediaVerified: mediaVerified,
          isPrivate: value,
        );

  bool matches(Iterable<String> terms) => terms.every(_searchText.contains);
}
