import 'dart:math' as math;

import 'browser_history.dart';

typedef AddressSuggestion = ({Uri address, String? title});

final _whitespace = RegExp(r'\s+');
final _urlPrefix = RegExp(r'^https?://(?:www\.)?');
final _wordBreak = RegExp(r'[\s./_?&=:#%+()\[\]@!,-]+');

List<AddressSuggestion> matchAddressHistory(
  BrowserHistory history,
  String input,
) {
  final query = input.trim().toLowerCase();
  if (query.isEmpty || query.length > 8192) return const [];
  final terms = query.split(_whitespace);
  final hits = <({AddressSuggestion suggestion, int score, int index})>[];
  var index = 0;
  for (final address in history.visits) {
    final title = history.titleFor(address);
    final raw = address.toString().toLowerCase();
    var displayUrl = raw.replaceFirst(_urlPrefix, '');
    if (displayUrl.contains('%')) {
      try {
        displayUrl = Uri.decodeFull(displayUrl).toLowerCase();
      } on FormatException {
        // A server can use percent-encoded bytes that are not UTF-8.
      }
    }
    final fields = [
      displayUrl,
      if (title != null) title.toLowerCase(),
      if (displayUrl != raw) raw,
    ];
    var score = 0;
    for (final term in terms) {
      var best = 0;
      for (final field in fields) {
        best = math.max(best, _matchScore(field, term));
      }
      if (best == 0) {
        score = 0;
        break;
      }
      score += best;
    }
    if (score > 0) {
      hits.add((
        suggestion: (address: address, title: title),
        score: score,
        index: index,
      ));
    }
    index++;
  }
  hits.sort((a, b) {
    final score = b.score.compareTo(a.score);
    return score == 0 ? a.index.compareTo(b.index) : score;
  });
  return [for (final hit in hits.take(5)) hit.suggestion];
}

int _matchScore(String field, String term) {
  if (term == field) return 100;
  final contiguous = field.indexOf(term);
  if (contiguous == 0) return 80;
  if (contiguous > 0) return 65 - math.min(contiguous, 20);

  if (term.length < 2 || term.length > 64) return 0;
  if (term.length >= 4 &&
      field.split(_wordBreak).any((word) => _oneEdit(word, term))) {
    return 40;
  }

  // Find ordered letters, then walk backwards from the last letter to
  // score the tightest span ending there. Work stays linear in field size.
  var end = -1;
  for (var i = 0; i < term.length; i++) {
    end = field.indexOf(term[i], end + 1);
    if (end < 0) return 0;
  }
  var start = end;
  for (var i = term.length - 2; i >= 0; i--) {
    start = field.lastIndexOf(term[i], start - 1);
  }
  final gaps = end - start + 1 - term.length;
  return gaps <= 2 * term.length ? 26 - math.min(gaps, 18) : 0;
}

bool _oneEdit(String word, String term) {
  if ((word.length - term.length).abs() > 1) return false;
  final shorter = word.length > term.length ? term : word;
  final longer = word.length > term.length ? word : term;
  var i = 0;
  while (i < shorter.length && shorter[i] == longer[i]) {
    i++;
  }
  if (shorter.length != longer.length) {
    return shorter.substring(i) == longer.substring(i + 1);
  }
  if (i == shorter.length) return true;
  if (shorter.substring(i + 1) == longer.substring(i + 1)) return true;
  return i + 1 < shorter.length &&
      shorter[i] == longer[i + 1] &&
      shorter[i + 1] == longer[i] &&
      shorter.substring(i + 2) == longer.substring(i + 2);
}
