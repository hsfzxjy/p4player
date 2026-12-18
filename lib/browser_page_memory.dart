import 'package:flutter/widgets.dart';

/// Keeps URL history separate from the lifetime of a platform WebView.
class BrowserPageMemory {
  BrowserPageMemory(Uri address) : this.restored([address], 0);
  BrowserPageMemory.restored(List<Uri> addresses, this.index)
    : history = List.of(addresses),
      lastAddress = addresses[index];

  final List<Uri> history;
  Uri lastAddress;
  int index;
  Object viewIdentity = Object();
  final _scroll = <Uri, Offset>{};

  Uri get address => history[index];
  bool canStep(int delta) =>
      index + delta >= 0 && index + delta < history.length;

  void setScroll(Uri uri, Offset offset) {
    _scroll.remove(uri);
    _scroll[uri] = offset;
    if (_scroll.length > 64) _scroll.remove(_scroll.keys.first);
  }

  Offset? scrollFor(Uri uri) => _scroll[uri];

  void restoreStep(int delta) {
    index += delta;
    lastAddress = address;
    viewIdentity = Object();
  }
}

/// A native history segment grows as this particular WebView navigates.
/// Entries beyond it survive reclamation and can be reopened by URL.
class BrowserLiveHistory {
  BrowserLiveHistory(this.memory) : _start = memory.index;

  final BrowserPageMemory memory;
  final int _start;
  int _length = 1;
  int _index = 0;

  bool canStep(int delta) => _index + delta >= 0 && _index + delta < _length;

  bool update(List<Uri> urls, int index) {
    if (urls.isEmpty || index < 0 || index >= urls.length) return false;
    final branched =
        urls.length > _length ||
        (_index < _length - 1 &&
            index == _index + 1 &&
            memory.history[_start + index] != urls[index]);
    final end = branched ? memory.history.length : _start + _length;
    final next = _start + index;
    var changed = memory.index != next || end - _start != urls.length;
    if (!changed) {
      for (var i = 0; i < urls.length; i++) {
        if (memory.history[_start + i] != urls[i]) {
          changed = true;
          break;
        }
      }
    }
    if (changed) memory.history.replaceRange(_start, end, urls);
    memory.index = next;
    _index = index;
    _length = urls.length;
    return changed;
  }
}
