import 'dart:convert';

import 'package:flutter/services.dart';

enum PlayerAction {
  playPause('Play / pause'),
  backward('Seek backward'),
  forward('Seek forward'),
  fullscreen('Fullscreen'),
  volumeDown('Volume down'),
  volumeUp('Volume up'),
  mute('Mute / unmute');

  const PlayerAction(this.label);
  final String label;
}

enum WheelAction {
  volume('Volume'),
  seek('Seek'),
  speed('Playback speed'),
  none('Disabled');

  const WheelAction(this.label);
  final String label;
}

enum SlideAction {
  brightness('Brightness'),
  volume('Volume'),
  none('Disabled');

  const SlideAction(this.label);
  final String label;
}

class ControlSettings {
  static const defaultKeys = {
    PlayerAction.playPause: LogicalKeyboardKey.space,
    PlayerAction.backward: LogicalKeyboardKey.arrowLeft,
    PlayerAction.forward: LogicalKeyboardKey.arrowRight,
    PlayerAction.fullscreen: LogicalKeyboardKey.keyF,
    PlayerAction.volumeDown: LogicalKeyboardKey.arrowDown,
    PlayerAction.volumeUp: LogicalKeyboardKey.arrowUp,
    PlayerAction.mute: LogicalKeyboardKey.keyM,
  };

  final keys = Map<PlayerAction, LogicalKeyboardKey>.of(defaultKeys);
  int seekSeconds = 5;
  double holdSpeed = 2;
  WheelAction wheel = WheelAction.volume;
  SlideAction leftSlide = SlideAction.brightness;
  SlideAction rightSlide = SlideAction.volume;
  bool touchDoubleTap = true;
  bool touchScrub = true;
  bool nonlinearTouchScrub = false;
  bool mouseDoubleTap = true;

  PlayerAction? actionFor(LogicalKeyboardKey key) {
    for (final binding in keys.entries) {
      if (binding.value == key) return binding.key;
    }
    return null;
  }

  bool bind(PlayerAction action, LogicalKeyboardKey key) {
    final owner = actionFor(key);
    if (key == LogicalKeyboardKey.escape ||
        (owner != null && owner != action)) {
      return false;
    }
    keys[action] = key;
    return true;
  }

  String encode() => jsonEncode({
    'seekSeconds': seekSeconds,
    'holdSpeed': holdSpeed,
    'wheel': wheel.name,
    'leftSlide': leftSlide.name,
    'rightSlide': rightSlide.name,
    'touchDoubleTap': touchDoubleTap,
    'touchScrub': touchScrub,
    'nonlinearTouchScrub': nonlinearTouchScrub,
    'mouseDoubleTap': mouseDoubleTap,
    'keys': {
      for (final binding in keys.entries) binding.key.name: binding.value.keyId,
    },
  });

  static ControlSettings decode(String? input) {
    final output = ControlSettings();
    if (input == null) return output;
    try {
      final map = jsonDecode(input) as Map<String, dynamic>;
      final step = map['seekSeconds'];
      final speed = map['holdSpeed'];
      output
        ..seekSeconds = [3, 5, 10, 15, 30].contains(step) ? step as int : 5
        ..holdSpeed = [1, 1.5, 2, 2.5, 3].contains(speed)
            ? (speed as num).toDouble()
            : 2
        ..wheel = WheelAction.values.byName(
          (map['wheel'] as String?) ?? 'volume',
        )
        ..leftSlide = SlideAction.values.byName(
          (map['leftSlide'] as String?) ?? 'brightness',
        )
        ..rightSlide = SlideAction.values.byName(
          (map['rightSlide'] as String?) ?? 'volume',
        )
        ..touchDoubleTap = (map['touchDoubleTap'] as bool?) ?? true
        ..touchScrub = (map['touchScrub'] as bool?) ?? true
        ..nonlinearTouchScrub = (map['nonlinearTouchScrub'] as bool?) ?? false
        ..mouseDoubleTap = (map['mouseDoubleTap'] as bool?) ?? true;
      final stored = map['keys'] as Map<String, dynamic>?;
      if (stored != null) {
        final decoded = Map<PlayerAction, LogicalKeyboardKey>.of(defaultKeys);
        for (final action in PlayerAction.values) {
          final id = stored[action.name];
          final key = id is int ? LogicalKeyboardKey.findKeyByKeyId(id) : null;
          if (key != null && key != LogicalKeyboardKey.escape) {
            decoded[action] = key;
          }
        }
        if (decoded.values.toSet().length == decoded.length) {
          output.keys.addAll(decoded);
        }
      }
      return output;
    } on FormatException {
      return ControlSettings();
    } on TypeError {
      return ControlSettings();
    } on ArgumentError {
      return ControlSettings();
    }
  }
}

Duration clampSeek(Duration target, Duration duration) {
  if (target < Duration.zero) return Duration.zero;
  if (target > duration) return duration;
  return target;
}

bool isMediaUrl(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.hasAuthority &&
      uri.host.isNotEmpty;
}
