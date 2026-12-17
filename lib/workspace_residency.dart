import 'dart:async';

import 'workspace_navigation.dart';

class WorkspaceResidency {
  WorkspaceResidency(
    this.onExpire, {
    this.linger = const Duration(seconds: 45),
    this.maxWarm = 2,
  });

  final void Function() onExpire;
  final Duration linger;
  final int maxWarm;
  final _warm = <PageEntry, Timer>{};
  PageEntry? _active;

  Iterable<PageEntry> get pages sync* {
    yield* _warm.keys;
    if (_active case final page?) yield page;
  }

  void update(PageEntry active, Set<PageEntry> reachable) {
    for (final page
        in _warm.keys.where((page) => !reachable.contains(page)).toList()) {
      _warm.remove(page)?.cancel();
    }
    _warm.remove(active)?.cancel();
    final previous = _active;
    _active = active;
    if (previous == null ||
        previous == active ||
        !previous.definition.retainsResources ||
        !reachable.contains(previous)) {
      return;
    }
    _warm[previous] = Timer(linger, () {
      _warm.remove(previous);
      onExpire();
    });
    while (_warm.length > maxWarm) {
      _warm.remove(_warm.keys.first)?.cancel();
    }
  }

  void dispose() {
    for (final timer in _warm.values) {
      timer.cancel();
    }
    _warm.clear();
  }
}
