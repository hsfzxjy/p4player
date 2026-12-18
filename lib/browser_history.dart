import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

Uri? browserAddress(String input, {bool inferHttps = false}) {
  var text = input.trim();
  if (text.length > 8192 || text.isEmpty) return null;
  if (inferHttps && !text.contains('://')) text = 'https://$text';
  final uri = Uri.tryParse(text);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

class BrowserHistory {
  BrowserHistory(this.preferences)
    : _visits = (preferences.getStringList(_key) ?? const <String>[])
          .map(browserAddress)
          .whereType<Uri>()
          .take(_limit)
          .toList() {
    try {
      final stored = jsonDecode(preferences.getString(_titlesKey) ?? '{}');
      if (stored is Map<String, dynamic>) {
        for (final url in _visits) {
          if (stored[url.toString()] case final String title) {
            _titles[url] = title;
          }
        }
      }
    } on FormatException {
      // The URL history remains usable if its optional title metadata is bad.
    }
  }

  static const _key = 'embeddedBrowserHistory';
  static const _titlesKey = 'embeddedBrowserHistoryTitles';
  static const _limit = 100;

  final SharedPreferences preferences;
  final List<Uri> _visits;
  final _titles = <Uri, String>{};
  List<Uri> get visits => List.unmodifiable(_visits);

  String? titleFor(Uri uri) => _titles[uri];

  void record(Uri uri, {String? title}) {
    if (_visits.firstOrNull != uri) {
      _visits
        ..remove(uri)
        ..insert(0, uri);
      if (_visits.length > _limit) {
        if (_titles.remove(_visits.removeLast()) != null) _saveTitles();
      }
      _save();
    }
    updateTitle(uri, title);
  }

  void updateTitle(Uri uri, String? title) {
    final trimmed = title?.trim();
    if (trimmed == null || trimmed.isEmpty || !_visits.contains(uri)) return;
    final bounded = String.fromCharCodes(trimmed.runes.take(256));
    if (_titles[uri] == bounded) return;
    _titles[uri] = bounded;
    _saveTitles();
  }

  void clear() {
    _visits.clear();
    _titles.clear();
    _save();
    _saveTitles();
  }

  void _saveTitles() {
    unawaited(
      preferences.setString(
        _titlesKey,
        jsonEncode({
          for (final entry in _titles.entries)
            entry.key.toString(): entry.value,
        }),
      ),
    );
  }

  void _save() {
    unawaited(
      preferences.setStringList(
        _key,
        _visits.map((uri) => uri.toString()).toList(),
      ),
    );
  }
}
