import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class FavoriteStore {
  FavoriteStore(this._preferences) {
    for (final raw in _preferences.getStringList('favorites') ?? <String>[]) {
      try {
        final value = jsonDecode(raw);
        if (value is List &&
            (value.length == 2 || value.length == 3) &&
            value[0] is String &&
            value[1] is String) {
          final source = value[0] as String;
          _items[source] = value[1] as String;
          if (value.length == 3 && value[2] is String) {
            final page = Uri.tryParse(value[2] as String);
            if (page != null &&
                page.host.isNotEmpty &&
                (page.scheme == 'http' || page.scheme == 'https') &&
                page.userInfo.isEmpty) {
              _pages[source] = page;
            }
          }
        }
      } on FormatException {
        continue;
      }
    }
  }

  final SharedPreferences _preferences;
  final Map<String, String> _items = {};
  final Map<String, Uri> _pages = {};
  Uri? pageFor(String source) => _pages[source];
  Map<String, String> get items => Map.unmodifiable(_items);
  bool contains(String? source) => _items.containsKey(source);

  void toggle(String source, String title, {Uri? page}) {
    if (contains(source)) {
      _items.remove(source);
      _pages.remove(source);
    } else {
      _items[source] = title;
      if (page != null) _pages[source] = page;
    }
    _save();
  }

  void remove(String source) {
    _items.remove(source);
    _pages.remove(source);
    _save();
  }

  void _save() {
    unawaited(
      _preferences.setStringList('favorites', [
        for (final entry in _items.entries)
          jsonEncode([
            entry.key,
            entry.value,
            if (_pages[entry.key] case final Uri page) page.toString(),
          ]),
      ]),
    );
  }
}
