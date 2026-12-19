import 'dart:collection';
import 'dart:io';

import 'package:flutter/widgets.dart';

import 'browser_history.dart';
import 'browser_page_memory.dart';

final homeAddress = Uri.parse('p4p://home');
final settingsAddress = Uri.parse('p4p://settings');
final favoritesAddress = Uri.parse('p4p://favorites');

Uri? workspaceAddress(String input) {
  final value = input.trim();
  if (value.isEmpty || value.length > 8192) return null;
  if (RegExp(r'^(?:[A-Za-z]:[/\\]|\\\\|/)').hasMatch(value)) {
    return Uri.file(value, windows: Platform.isWindows);
  }
  final uri = Uri.tryParse(value);
  if (uri == null) return null;
  if (uri.scheme == 'file') {
    if (uri.path.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    try {
      uri.toFilePath(windows: Platform.isWindows);
      return uri;
    } on UnsupportedError {
      return null;
    }
  }
  if (value.contains('://')) {
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return browserAddress(value);
    }
    return uri.host.isEmpty || uri.userInfo.isNotEmpty ? null : uri;
  }
  if (value.contains(RegExp(r'\s'))) return null;
  return browserAddress(value, inferHttps: true);
}

typedef PageViewBuilder = Widget Function(PageEntry entry, bool active);

class PageDefinition {
  const PageDefinition({
    required this.matches,
    required this.title,
    required this.build,
    this.retainsResources = false,
  });

  final bool Function(Uri) matches;
  final String Function(Uri) title;
  final PageViewBuilder build;
  final bool retainsResources;
}

class PageRegistry {
  PageRegistry(Iterable<PageDefinition> definitions, this.unknown)
    : _definitions = List.of(definitions);

  final List<PageDefinition> _definitions;
  final PageDefinition unknown;

  PageDefinition resolve(Uri address) =>
      _definitions
          .where((definition) => definition.matches(address))
          .firstOrNull ??
      unknown;
}

class PageEntry {
  PageEntry(
    this.definition,
    this.address, {
    String? title,
    this.referer,
    this.favoriteId,
    this.browserMemory,
    this.restored = false,
    this.isPrivate = false,
  }) : title = title ?? definition.title(address);

  final PageDefinition definition;
  final Uri? referer;
  final String? favoriteId;
  Uri address;
  String title;
  final bool restored, isPrivate;
  BrowserPageMemory? browserMemory;
  Object? memo;
  bool fullscreen = false;
}

class WorkspaceTab {
  WorkspaceTab(PageEntry start) : this.restored([start], 0);
  WorkspaceTab.restored(List<PageEntry> entries, this._index)
    : _entries = List.of(entries);

  final List<PageEntry> _entries;
  int _index;
  int get index => _index;
  List<PageEntry> get entries => UnmodifiableListView(_entries);

  bool get isPrivate => _entries.first.isPrivate;
  PageEntry get page => _entries[_index];
  bool get canBack => _index > 0;
  bool get canForward => _index < _entries.length - 1;
}

class WorkspaceNavigation extends ChangeNotifier {
  WorkspaceNavigation(
    this.registry, {
    Uri? initial,
    List<WorkspaceTab> restored = const [],
    int activeIndex = 0,
  }) {
    if (restored.isEmpty) {
      newTab(initial ?? homeAddress);
    } else {
      _tabs.addAll(restored);
      active = _tabs[activeIndex];
      if (initial != null && active.page.address != initial) newTab(initial);
    }
  }

  final PageRegistry registry;
  final _tabs = <WorkspaceTab>[];
  late WorkspaceTab active;
  List<WorkspaceTab> get tabs => UnmodifiableListView(_tabs);

  PageEntry _entry(
    Uri address, {
    String? title,
    Uri? referer,
    String? favoriteId,
    bool isPrivate = false,
  }) => PageEntry(
    registry.resolve(address),
    address,
    title: title,
    referer: referer,
    favoriteId: favoriteId,
    isPrivate: isPrivate,
  );

  void newTab([Uri? address]) {
    active = WorkspaceTab(_entry(address ?? homeAddress));
    _tabs.add(active);
    notifyListeners();
  }

  void newPrivateTab(Uri address) {
    active = WorkspaceTab(_entry(address, isPrivate: true));
    _tabs.add(active);
    notifyListeners();
  }

  void closePrivateTabs() {
    final activeWasPrivate = active.isPrivate;
    final previousCount = _tabs.length;
    _tabs.removeWhere((tab) => tab.isPrivate);
    if (_tabs.length == previousCount) return;
    if (_tabs.isEmpty) {
      newTab();
      return;
    }
    if (activeWasPrivate) active = _tabs.last;
    notifyListeners();
  }

  void activate(WorkspaceTab tab) {
    if (active == tab || !_tabs.contains(tab)) return;
    active = tab;
    notifyListeners();
  }

  void close(WorkspaceTab tab) {
    final index = _tabs.indexOf(tab);
    if (index < 0) return;
    _tabs.removeAt(index);
    if (_tabs.isEmpty) {
      newTab();
      return;
    }
    if (active == tab) {
      active = _tabs[index < _tabs.length ? index : _tabs.length - 1];
    }
    notifyListeners();
  }

  void open(Uri address, {String? title, Uri? referer, String? favoriteId}) {
    if (active.page.address == address &&
        active.page.favoriteId == favoriteId) {
      return;
    }
    final entries = active._entries;
    entries
      ..removeRange(active._index + 1, entries.length)
      ..add(
        _entry(
          address,
          title: title,
          referer: referer,
          favoriteId: favoriteId,
          isPrivate: active.isPrivate,
        ),
      );
    if (entries.length > 64) entries.removeAt(0);
    active._index = entries.length - 1;
    notifyListeners();
  }

  // Replace only the failed attempt, without adding a broken Back entry.
  PageEntry? replaceCurrent(PageEntry expected, Uri address, {String? title}) {
    final tab = _tabs.where((tab) => identical(tab.page, expected)).firstOrNull;
    if (tab == null) return null;
    final next = _entry(
      address,
      title: title,
      favoriteId: expected.favoriteId,
      isPrivate: tab.isPrivate,
    );
    tab._entries[tab._index] = next;
    notifyListeners();
    return next;
  }

  void discardForward() {
    if (!active.canForward) return;
    active._entries.removeRange(active._index + 1, active._entries.length);
    notifyListeners();
  }

  void openInternal(Uri address) {
    if (active.page.address == address) return;
    for (final tab in _tabs) {
      if (tab.page.address == address) {
        activate(tab);
        return;
      }
    }
    // Settings and favorites should not replace a playing page.
    if (active.page.address != homeAddress) {
      newTab(address);
    } else {
      open(address);
    }
  }

  void step(int delta) {
    final next = active._index + delta;
    if (next < 0 || next >= active._entries.length) return;
    active._index = next;
    notifyListeners();
  }

  Set<PageEntry> get entries => {for (final tab in _tabs) ...tab._entries};
}
