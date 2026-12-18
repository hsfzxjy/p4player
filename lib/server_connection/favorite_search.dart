import '../video_details.dart';

/// Positive terms only. AND binds more tightly than OR, as in the wire grammar.
List<VideoRecord> matchingFavorites(
  Iterable<VideoRecord> videos,
  String input,
) {
  final terms = input
      .trim()
      .split(RegExp(r'\s+'))
      .where((x) => x.isNotEmpty)
      .toList();
  if (input.runes.length > 256) {
    throw const FormatException('Search is too long.');
  }
  if (!terms.any((x) => x == 'AND' || x == 'OR')) {
    return videos
        .where((v) => v.matches(terms.map((x) => x.toLowerCase())))
        .toList();
  }
  final groups = <List<String>>[[]];
  var expectTerm = true;
  for (final term in terms) {
    final operator = term == 'AND' || term == 'OR';
    if (expectTerm == operator ||
        (!operator && RegExp(r'^-|[()]').hasMatch(term))) {
      throw const FormatException(
        'Use uppercase AND or OR between positive terms.',
      );
    }
    if (term == 'OR') {
      groups.add([]);
    } else if (!operator) {
      groups.last.add(term.toLowerCase());
    }
    expectTerm = !expectTerm;
  }
  if (expectTerm) throw const FormatException('Search is missing a term.');
  return videos.where((video) => groups.any(video.matches)).toList();
}
