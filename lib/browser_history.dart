import 'dart:async';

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
          .toList();

  static const _key = 'embeddedBrowserHistory';
  static const _limit = 100;

  final SharedPreferences preferences;
  final List<Uri> _visits;
  List<Uri> get visits => List.unmodifiable(_visits);

  void record(Uri uri) {
    if (_visits.firstOrNull == uri) return;
    _visits
      ..remove(uri)
      ..insert(0, uri);
    if (_visits.length > _limit) _visits.removeLast();
    _save();
  }

  void clear() {
    _visits.clear();
    _save();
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
