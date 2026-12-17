import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'controls.dart';
import 'playback_bar.dart';
import 'player_chrome.dart';

class PlaybackView extends StatefulWidget {
  const PlaybackView({
    super.key,
    required this.player,
    required this.controller,
    required this.settings,
    required this.focusNode,
    required this.title,
    required this.hasSource,
    required this.opening,
    required this.full,
    required this.error,
    required this.favorite,
    required this.onFullscreen,
    required this.onFavorite,
  });

  final Player player;
  final VideoController controller;
  final ControlSettings settings;
  final FocusNode focusNode;
  final String title;
  final String? error;
  final bool hasSource, opening, full, favorite;
  final VoidCallback onFullscreen, onFavorite;

  @override
  State<PlaybackView> createState() => _PlaybackViewState();
}

class _PlaybackViewState extends State<PlaybackView> {
  final subscriptions = <StreamSubscription<dynamic>>[];
  Timer? hintTimer, controlsTimer;
  String? hint;
  Duration? preview;
  bool visible = true, hovering = false;
  double? speedBeforeHold;
  double volumeBeforeMute = 100, brightness = 0.5;
  late double dragVolume, dragBrightness;
  late Duration dragPosition;
  Offset? dragStart;
  Offset drag = Offset.zero;
  Axis? dragAxis;
  PlayerAction doubleTap = PlayerAction.forward;

  Player get player => widget.player;
  ControlSettings get settings => widget.settings;

  @override
  void initState() {
    super.initState();
    subscriptions.addAll([
      player.stream.playing.listen((_) {
        refresh();
        revealControls();
      }),
      player.stream.position.listen((_) => refresh()),
      player.stream.duration.listen((_) => refresh()),
      player.stream.volume.listen((_) => refresh()),
      player.stream.rate.listen((_) => refresh()),
      player.stream.buffering.listen((_) => refresh()),
    ]);
    if (Platform.isAndroid) unawaited(readBrightness());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) revealControls();
    });
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  Future<void> readBrightness() async {
    try {
      brightness = await ScreenBrightness.instance.application;
    } catch (_) {
      // Keep the initial value if the device does not expose app brightness.
    }
  }

  @override
  void dispose() {
    hintTimer?.cancel();
    controlsTimer?.cancel();
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void revealControls() {
    if (!mounted) return;
    if (!visible) setState(() => visible = true);
    controlsTimer?.cancel();
    if (player.state.playing && !hovering) {
      controlsTimer = Timer(const Duration(seconds: 3), () {
        if (mounted && player.state.playing && !hovering && preview == null) {
          setState(() => visible = false);
        }
      });
    }
  }

  void notify(String text) {
    if (!mounted) return;
    hintTimer?.cancel();
    setState(() => hint = text);
    hintTimer = Timer(const Duration(milliseconds: 850), () {
      if (mounted) setState(() => hint = null);
    });
  }

  void seekTo(Duration target) {
    final duration = player.state.duration;
    if (duration > Duration.zero) {
      unawaited(player.seek(clampSeek(target, duration)));
    }
  }

  void volumeTo(double value) {
    final volume = value.clamp(0.0, 100.0);
    unawaited(player.setVolume(volume));
    notify('Volume ${volume.round()}%');
  }

  void rateTo(double value, {bool message = true}) {
    final rate = value.clamp(0.25, 4.0);
    unawaited(player.setRate(rate));
    if (message) notify('${rate.toStringAsFixed(2)}x');
  }

  void invoke(PlayerAction action) {
    if (!widget.hasSource) return;
    switch (action) {
      case PlayerAction.playPause:
        unawaited(player.playOrPause());
      case PlayerAction.backward:
        seekTo(player.state.position - Duration(seconds: settings.seekSeconds));
        notify('-${settings.seekSeconds} s');
      case PlayerAction.forward:
        seekTo(player.state.position + Duration(seconds: settings.seekSeconds));
        notify('+${settings.seekSeconds} s');
      case PlayerAction.fullscreen:
        widget.onFullscreen();
      case PlayerAction.volumeDown:
        volumeTo(player.state.volume - 5);
      case PlayerAction.volumeUp:
        volumeTo(player.state.volume + 5);
      case PlayerAction.mute:
        if (player.state.volume > 0) {
          volumeBeforeMute = player.state.volume;
          volumeTo(0);
        } else {
          volumeTo(volumeBeforeMute);
        }
    }
  }

  KeyEventResult keyboard(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape && widget.full) {
      if (event is KeyDownEvent) widget.onFullscreen();
      return KeyEventResult.handled;
    }
    final hardware = HardwareKeyboard.instance;
    if (hardware.isControlPressed ||
        hardware.isAltPressed ||
        hardware.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final action = settings.actionFor(event.logicalKey);
    if (action == null || !widget.hasSource) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent &&
        (action == PlayerAction.playPause ||
            action == PlayerAction.fullscreen ||
            action == PlayerAction.mute)) {
      return KeyEventResult.handled;
    }
    revealControls();
    invoke(action);
    return KeyEventResult.handled;
  }

  void wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        !widget.hasSource ||
        event.scrollDelta.dy == 0) {
      return;
    }
    if (settings.wheel == WheelAction.none) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final up = event.scrollDelta.dy < 0;
      switch (settings.wheel) {
        case WheelAction.volume:
          volumeTo(player.state.volume + (up ? 5 : -5));
        case WheelAction.seek:
          invoke(up ? PlayerAction.forward : PlayerAction.backward);
        case WheelAction.speed:
          rateTo(player.state.rate + (up ? 0.25 : -0.25));
        case WheelAction.none:
          break;
      }
    });
  }

  void startHold() {
    if (!player.state.playing ||
        settings.holdSpeed == 1 ||
        speedBeforeHold != null) {
      return;
    }
    speedBeforeHold = player.state.rate;
    rateTo(settings.holdSpeed);
  }

  void stopHold() {
    final speed = speedBeforeHold;
    if (speed != null) {
      speedBeforeHold = null;
      hintTimer?.cancel();
      setState(() => hint = null);
      rateTo(speed, message: false);
    }
  }

  void startPan(DragStartDetails details) {
    dragStart = details.localPosition;
    drag = Offset.zero;
    dragAxis = null;
    dragPosition = player.state.position;
    dragVolume = player.state.volume;
    dragBrightness = brightness;
  }

  void updatePan(DragUpdateDetails details, Size size) {
    final start = dragStart;
    if (start == null) return;
    drag += details.delta;
    if (dragAxis == null && drag.distance >= 10) {
      dragAxis = drag.dx.abs() >= drag.dy.abs()
          ? Axis.horizontal
          : Axis.vertical;
    }
    if (dragAxis == Axis.horizontal &&
        settings.touchScrub &&
        player.state.duration > Duration.zero) {
      final distance = drag.dx / math.max(size.width, 1);
      final span = math.min<double>(
        player.state.duration.inMilliseconds.toDouble(),
        120000,
      );
      setState(
        () => preview = clampSeek(
          dragPosition + Duration(milliseconds: (distance * span).round()),
          player.state.duration,
        ),
      );
    } else if (dragAxis == Axis.vertical) {
      final mode = start.dx < size.width / 2
          ? settings.leftSlide
          : settings.rightSlide;
      final fraction = -drag.dy / math.max(size.height, 1);
      switch (mode) {
        case SlideAction.volume:
          volumeTo(dragVolume + fraction * 100);
        case SlideAction.brightness:
          brightness = (dragBrightness + fraction).clamp(0, 1);
          unawaited(
            ScreenBrightness.instance
                .setApplicationScreenBrightness(brightness)
                .catchError((Object _) {}),
          );
          notify('Brightness ${(brightness * 100).round()}%');
        case SlideAction.none:
          break;
      }
    }
  }

  void endPan({required bool commit}) {
    final target = preview;
    dragStart = null;
    dragAxis = null;
    if (target != null) {
      setState(() => preview = null);
      if (commit) seekTo(target);
      revealControls();
    }
  }

  Widget inputSurface(Size size) => Listener(
    onPointerSignal: wheel,
    onPointerHover: (_) => revealControls(),
    child: Platform.isAndroid
        ? GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (visible && player.state.playing) {
                controlsTimer?.cancel();
                setState(() => visible = false);
              } else {
                revealControls();
              }
            },
            onDoubleTapDown: settings.touchDoubleTap
                ? (details) {
                    doubleTap = details.localPosition.dx < size.width / 2
                        ? PlayerAction.backward
                        : PlayerAction.forward;
                  }
                : null,
            onDoubleTap: settings.touchDoubleTap
                ? () => invoke(doubleTap)
                : null,
            onLongPressStart: (_) => startHold(),
            onLongPressEnd: (_) => stopHold(),
            onLongPressCancel: stopHold,
            onPanStart: startPan,
            onPanUpdate: (event) => updatePan(event, size),
            onPanEnd: (_) => endPan(commit: true),
            onPanCancel: () => endPan(commit: false),
          )
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              widget.focusNode.requestFocus();
              invoke(PlayerAction.playPause);
            },
            onDoubleTap: settings.mouseDoubleTap ? widget.onFullscreen : null,
          ),
  );

  Widget overlay(double width) {
    final state = player.state;
    return Align(
      alignment: Alignment.bottomCenter,
      child: MouseRegion(
        onEnter: (_) {
          hovering = visible;
          if (hovering) controlsTimer?.cancel();
        },
        onExit: (_) {
          if (!hovering) return;
          hovering = false;
          revealControls();
        },
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 180),
            opacity: visible ? 1 : 0,
            child: PlaybackBar(
              width: width,
              title: widget.title,
              position: preview ?? state.position,
              duration: state.duration,
              playing: state.playing,
              rate: state.rate,
              volume: state.volume,
              favorite: widget.favorite,
              full: widget.full,
              onAction: invoke,
              onFavorite: widget.onFavorite,
              onRate: (value) => rateTo(value),
              onPreview: (value) => setState(() => preview = value),
              onSeek: (value) {
                setState(() => preview = null);
                seekTo(value);
                widget.focusNode.requestFocus();
                revealControls();
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: widget.focusNode,
    onKeyEvent: keyboard,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(widget.full ? 0 : 9),
      child: ColoredBox(
        color: const Color(0xff090b0e),
        child: LayoutBuilder(
          builder: (context, space) {
            final size = Size(space.maxWidth, space.maxHeight);
            if (!widget.hasSource) {
              return const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(m.Icons.play_circle_outline, size: 48, color: accent),
                    SizedBox(height: 10),
                    Text(
                      'Open a video to start',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Local files and direct media URLs',
                      style: TextStyle(color: muted),
                    ),
                  ],
                ),
              );
            }
            return Stack(
              fit: StackFit.expand,
              children: [
                Video(controller: widget.controller, controls: NoVideoControls),
                inputSurface(size),
                if (widget.opening || player.state.buffering)
                  const Center(child: IgnorePointer(child: ProgressRing())),
                if (preview != null || hint != null)
                  Center(
                    child: IgnorePointer(
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xdd111418),
                          border: Border.all(color: separator),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        child: Text(
                          preview == null ? hint! : clockText(preview!),
                          style: const TextStyle(fontSize: 20),
                        ),
                      ),
                    ),
                  ),
                if (widget.error case final String message)
                  Center(
                    child: Text(
                      message,
                      style: const TextStyle(color: Color(0xffffaaa7)),
                    ),
                  ),
                overlay(size.width),
              ],
            );
          },
        ),
      ),
    ),
  );
}
