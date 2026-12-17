import 'dart:async';

import 'package:flutter/gestures.dart';

class InstantTapPair {
  Timer? _timer;
  Offset? _first;

  bool add(Offset position) {
    final first = _first;
    clear();
    if (first != null && (position - first).distance <= kDoubleTapSlop) {
      return true;
    }
    _first = position;
    _timer = Timer(kDoubleTapTimeout, clear);
    return false;
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _first = null;
  }
}
