import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class FavoriteStore {
  FavoriteStore(this._preferences) {
    for (final raw in _preferences.getStringList('favorites') ?? <String>[]) {
      try {
        final value = jsonDecode(raw);
        if (value is List &&
            value.length == 2 &&
            value[0] is String &&
            value[1] is String) {
          _items[value[0] as String] = value[1] as String;
        }
      } on FormatException {
        continue;
      }
    }
  }

  final SharedPreferences _preferences;
  final Map<String, String> _items = {};
  Map<String, String> get items => Map.unmodifiable(_items);
  bool contains(String? source) => _items.containsKey(source);

  void toggle(String source, String title) {
    if (contains(source)) {
      _items.remove(source);
    } else {
      _items[source] = title;
    }
    _save();
  }

  void remove(String source) {
    _items.remove(source);
    _save();
  }

  void _save() {
    unawaited(
      _preferences.setStringList('favorites', [
        for (final entry in _items.entries)
          jsonEncode([entry.key, entry.value]),
      ]),
    );
  }
}
