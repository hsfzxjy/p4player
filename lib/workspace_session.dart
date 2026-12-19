import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'browser_history.dart';
import 'browser_page_memory.dart';
import 'workspace_navigation.dart';

/// A local snapshot of navigation only; never serializes active view state.
class WorkspaceSession {
  WorkspaceSession(this.preferences);

  static const storageKey = 'workspaceSessionV1';
  final SharedPreferences preferences;
  late final WorkspaceNavigation navigation;
  Timer? _saveTimer;
  Future<void> _writes = Future.value();
  String? _lastQueued;

  WorkspaceNavigation restore(PageRegistry registry, {Uri? initial}) {
    final saved = _read();
    final stack = saved == null
        ? null
        : _decodeStack(
            saved['tabs'],
            saved['active'],
            (raw) => _decodeTab(registry, raw),
          );
    return navigation = WorkspaceNavigation(
      registry,
      restored: stack?.items ?? const [],
      activeIndex: stack?.index ?? 0,
      initial: initial,
    );
  }

  Map? _read() {
    try {
      final text = preferences.getString(storageKey);
      if (text == null) return null;
      final value = jsonDecode(text);
      if (value is Map && value['version'] == 1) {
        _lastQueued = text;
        return value;
      }
    } on FormatException {
      // A damaged or incompatible snapshot must not prevent startup.
    } on TypeError {
      // Older or corrupt local preferences may have the wrong value type.
    }
    return null;
  }

  void historyChanged() {
    // WebView navigation may emit address, history, and title in succession.
    _saveTimer ??= Timer(const Duration(milliseconds: 130), () {
      _saveTimer = null;
      unawaited(flush());
    });
  }

  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final publicTabs = navigation.tabs.where((tab) => !tab.isPrivate).toList();
    final active = publicTabs.indexOf(navigation.active);
    final payload = jsonEncode({
      'version': 1,
      'active': active < 0 ? publicTabs.length - 1 : active,
      'tabs': [
        for (final tab in publicTabs)
          {
            'index': tab.index,
            'pages': [for (final page in tab.entries) _encodePage(page)],
          },
      ],
    });
    if (payload == _lastQueued) return _writes;
    _lastQueued = payload;
    return _writes = _writes.then((_) async {
      var saved = false;
      try {
        saved = await preferences.setString(storageKey, payload);
      } catch (_) {
        // The current session is still usable when local storage is unavailable.
      }
      if (!saved && _lastQueued == payload) _lastQueued = null;
    });
  }

  Map<String, Object?> _encodePage(PageEntry page) {
    final memory = page.browserMemory;
    return {
      'address': (memory?.address ?? page.address).toString(),
      if (memory == null || memory.address == page.address)
        'title': _title(page.title),
      if (page.referer case final referer?) 'referer': referer.toString(),
      'favoriteId': ?page.favoriteId,
      if (memory != null)
        'web': {
          'index': memory.index,
          'urls': [for (final url in memory.history) url.toString()],
        },
    };
  }
}

typedef _Stack<T> = ({List<T> items, int index});

_Stack<T>? _decodeStack<T>(
  Object? raw,
  Object? cursor,
  T? Function(Object?) decode,
) {
  if (raw is! List || raw.isEmpty) return null;
  final index = cursor is int ? cursor.clamp(0, raw.length - 1) : 0;
  final items = <T>[];
  var selected = 0;
  for (final (offset, value) in raw.indexed) {
    final item = decode(value);
    if (item == null) continue;
    if (offset <= index) selected = items.length;
    items.add(item);
  }
  return items.isEmpty ? null : (items: items, index: selected);
}

WorkspaceTab? _decodeTab(PageRegistry registry, Object? raw) {
  if (raw is! Map) return null;
  final pages = _decodeStack(
    raw['pages'],
    raw['index'],
    (value) => _decodePage(registry, value),
  );
  return pages == null ? null : WorkspaceTab.restored(pages.items, pages.index);
}

Uri? _webAddress(Object? raw) => raw is String ? browserAddress(raw) : null;

PageEntry? _decodePage(PageRegistry registry, Object? raw) {
  if (raw is! Map || raw['address'] is! String) return null;
  final text = raw['address'] as String;
  // Stored entries are complete URLs, not input needing address-bar inference.
  if (Uri.tryParse(text)?.hasScheme != true) return null;
  Uri? address;
  try {
    address = workspaceAddress(text);
  } on ArgumentError {
    return null;
  }
  if (address == null) return null;
  BrowserPageMemory? memory;
  final web = raw['web'];
  if (_webAddress(text) != null && web is Map) {
    final stack = _decodeStack(web['urls'], web['index'], _webAddress);
    if (stack != null) {
      memory = BrowserPageMemory.restored(stack.items, stack.index);
      address = memory.address;
    }
  }
  return PageEntry(
    registry.resolve(address),
    address,
    title: _title(raw['title']),
    referer: _webAddress(raw['referer']),
    favoriteId: switch (raw['favoriteId']) {
      final String id
          when RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
              .hasMatch(id) =>
        id,
      _ => null,
    },
    browserMemory: memory,
    restored: true,
  );
}

String? _title(Object? raw) => raw is String && raw.trim().isNotEmpty
    ? String.fromCharCodes(raw.trim().runes.take(256))
    : null;
