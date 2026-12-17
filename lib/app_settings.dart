import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'controls.dart';

class AppSettings extends ChangeNotifier {
  AppSettings(this.preferences)
    : controls = ControlSettings.decode(preferences.getString('controls')),
      animationsEnabled = preferences.getBool('animationsEnabled') ?? true,
      _nightMode = preferences.getBool('nightMode') ?? false;

  final SharedPreferences preferences;
  final ControlSettings controls;
  bool animationsEnabled;
  bool _nightMode;

  bool get nightMode => _nightMode;

  void setNightMode(bool value) {
    if (_nightMode == value) return;
    _nightMode = value;
    unawaited(preferences.setBool('nightMode', value));
    notifyListeners();
  }

  void setAnimations(bool value) {
    if (animationsEnabled == value) return;
    animationsEnabled = value;
    unawaited(preferences.setBool('animationsEnabled', value));
    notifyListeners();
  }

  void saveControls() {
    unawaited(preferences.setString('controls', controls.encode()));
    notifyListeners();
  }
}
