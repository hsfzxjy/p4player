import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:screen_brightness/screen_brightness.dart';

import 'controls.dart';
import 'instant_tap_pair.dart';
import 'playback_bar.dart';
import 'playback_cache.dart';
import 'player_chrome.dart';
import 'app_theme.dart';
import 'app_motion.dart';
import 'touch_seek_drag.dart';

class PlaybackView extends StatefulWidget {
  const PlaybackView({
    super.key,
    required this.player,
    this.active = true,
    required this.controller,
    required this.settings,
    required this.focusNode,
    required this.title,
    required this.hasSource,
    required this.remoteSource,
    required this.opening,
    required this.full,
    required this.inline,
    required this.locked,
    this.onToggleLock,
    this.onPlaybackIntent,
    required this.error,
    required this.favorite,
    this.privateFavorite = false,
    required this.onFullscreen,
    required this.onFavorite,
    this.onSavePrivate,
  });

  final Player player;
  final bool privateFavorite;
  final VideoController controller;
  final ControlSettings settings;
  final FocusNode focusNode;
  final String title;
  final String? error, remoteSource;
  final bool hasSource, opening, full, inline, locked, favorite, active;
  final Future<void> Function()? onToggleLock;
  final VoidCallback onFullscreen;
  final Future<String?> Function()? onFavorite;
  final Future<String?> Function()? onSavePrivate;
  final ValueChanged<bool>? onPlaybackIntent;

  @override
  State<PlaybackView> createState() => _PlaybackViewState();
}

class _PlaybackViewState extends State<PlaybackView> {
  final subscriptions = <StreamSubscription<dynamic>>[];
  Timer? hintTimer, controlsTimer, cacheTimer;
  PlaybackCache cache = const PlaybackCache();
  int cacheGeneration = 0;
  bool readingCache = false;
  final controlsClock = Stopwatch()..start();
  Duration lastControlActivity = Duration.zero;
  String? hint;
  Duration? preview;
  bool visible = true, hovering = false;
  double? speedBeforeHold;
  double volumeBeforeMute = 100, brightness = 0.5;
  late double dragVolume, dragBrightness;
  TouchSeekDrag? touchSeek;
  Offset? dragStart;
  int? lastDragLevel;
  Offset drag = Offset.zero;
  Axis? dragAxis;
  double doubleTapX = 0;
  final instantTaps = InstantTapPair();
  bool visibleBeforeTap = true;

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
      player.stream.position.listen((_) {
        if (visible && preview == null) refresh();
      }),
      player.stream.duration.listen((_) {
        if (visible) refresh();
      }),
      player.stream.volume.listen((_) {
        if (visible) refresh();
      }),
      player.stream.rate.listen((_) {
        if (visible) refresh();
      }),
      player.stream.buffering.listen((_) => refresh()),
    ]);
    watchCache();
    if (Platform.isAndroid) unawaited(readBrightness());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) revealControls();
    });
  }

  @override
  void didUpdateWidget(covariant PlaybackView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active ||
        widget.remoteSource != oldWidget.remoteSource ||
        widget.opening != oldWidget.opening) {
      watchCache();
    }
    if (!widget.active) {
      cancelControlsTimer();
      instantTaps.clear();
    }
    if (widget.locked != oldWidget.locked) {
      if (widget.locked) {
        cancelControlsTimer();
        stopHold();
        hintTimer?.cancel();
        instantTaps.clear();
        hovering = false;
        hint = null;
        preview = null;
        dragStart = null;
        dragAxis = null;
        touchSeek = null;
        visible = false;
      } else {
        visible = true;
        revealControls();
      }
    }
  }

  void watchCache() {
    final generation = ++cacheGeneration;
    cacheTimer?.cancel();
    cache = const PlaybackCache();
    if (!widget.active || widget.remoteSource == null || widget.opening) return;
    cacheTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(updateCache(generation)),
    );
  }

  Future<void> updateCache(int generation) async {
    final source = widget.remoteSource;
    final native = player.platform;
    final buffering = player.state.buffering;
    if (!mounted ||
        !widget.active ||
        source == null ||
        widget.opening ||
        generation != cacheGeneration ||
        readingCache ||
        (!visible && !buffering && cache.seekable != null) ||
        native is! NativePlayer) {
      return;
    }

    bool current() => mounted && widget.active && generation == cacheGeneration;
    try {
      final values = await readCacheProperties(
        Future.wait([
          native.getProperty('demuxer-cache-state'),
          native.getProperty('seekable'),
        ]),
      );
      if (!current()) return;
      final seekable = switch (values[1]) {
        'yes' => true,
        'no' => false,
        _ => cache.seekable,
      };
      var next = PlaybackCache.read(values[0], seekable: seekable);
      if (buffering && next.bytesPerSecond == null) {
        final speed = await readCacheProperties(
          native.getProperty('cache-speed'),
        );
        if (!current()) return;
        next = PlaybackCache(
          ranges: next.ranges,
          seekable: seekable,
          bytesPerSecond: double.tryParse(speed),
        );
      }
      final changed =
          next.seekable != cache.seekable ||
          (visible && !listEquals(next.ranges, cache.ranges)) ||
          (player.state.buffering &&
              bufferSpeedText(next.bytesPerSecond) !=
                  bufferSpeedText(cache.bytesPerSecond));
      if (changed) {
        setState(() => cache = next);
      } else {
        cache = next;
      }
    } on TimeoutException {
      // A wedged decoder may still own the request. Don't queue more reads
      // behind it; a new source or activation starts a fresh sampling session.
      if (current()) cacheTimer?.cancel();
    } catch (_) {
      // Playback and gestures continue even if cache telemetry is unavailable.
    }
  }

  Future<T> readCacheProperties<T>(Future<T> pending) {
    readingCache = true;
    // A Dart timeout stops waiting, not the native request. Keep the
    // single-flight guard until the underlying call actually settles.
    return pending
        .whenComplete(() => readingCache = false)
        .timeout(const Duration(seconds: 2));
  }

  bool get canSeek =>
      player.state.duration > Duration.zero && cache.seekable != false;

  void refresh() {
    if (mounted && widget.active) setState(() {});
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
    instantTaps.clear();
    hintTimer?.cancel();
    controlsTimer?.cancel();
    cacheTimer?.cancel();
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }

  void cancelControlsTimer() {
    controlsTimer?.cancel();
    controlsTimer = null;
  }

  void revealControls() {
    if (!mounted || !widget.active || widget.locked) return;
    if (!visible) setState(() => visible = true);
    lastControlActivity = controlsClock.elapsed;
    if (player.state.playing && !hovering) {
      controlsTimer ??= Timer(const Duration(seconds: 3), hideControlsIfIdle);
    } else {
      cancelControlsTimer();
    }
  }

  void hideControlsIfIdle() {
    controlsTimer = null;
    if (!mounted ||
        !widget.active ||
        !player.state.playing ||
        hovering ||
        preview != null) {
      return;
    }
    final remaining =
        const Duration(seconds: 3) -
        (controlsClock.elapsed - lastControlActivity);
    if (remaining > Duration.zero) {
      controlsTimer = Timer(remaining, hideControlsIfIdle);
    } else if (visible) {
      setState(() => visible = false);
    }
  }

  VoidCallback? _favoriteAction(Future<String?> Function()? action) {
    if (action == null) return null;
    return () async {
      final feedback = await action();
      if (feedback != null && mounted && widget.active) {
        notify(feedback, duration: const Duration(seconds: 4));
      }
    };
  }

  void notify(
    String text, {
    Duration duration = const Duration(milliseconds: 850),
  }) {
    if (!mounted) return;
    hintTimer?.cancel();
    setState(() => hint = text);
    hintTimer = Timer(duration, () {
      if (mounted) setState(() => hint = null);
    });
  }

  void seekTo(Duration target) {
    final duration = player.state.duration;
    if (canSeek) {
      unawaited(
        player.seek(clampSeek(target, duration)).catchError((Object _) {
          notify('Unable to seek here.');
        }),
      );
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
        widget.onPlaybackIntent?.call(!player.state.playing);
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
    if (widget.locked || event is KeyUpEvent) return KeyEventResult.ignored;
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
    lastDragLevel = null;
    dragAxis = null;
    touchSeek = TouchSeekDrag(
      player.state.position,
      details.sourceTimeStamp,
      accelerated: settings.nonlinearTouchScrub,
    );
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
    if (dragAxis == Axis.horizontal && settings.touchScrub && canSeek) {
      final target = touchSeek!.update(
        dx: drag.dx,
        width: size.width,
        duration: player.state.duration,
        time: details.sourceTimeStamp,
      );
      if (target != preview) setState(() => preview = target);
    } else if (dragAxis == Axis.vertical) {
      final mode = start.dx < size.width / 2
          ? settings.leftSlide
          : settings.rightSlide;
      final fraction = -drag.dy / math.max(size.height, 1);
      switch (mode) {
        case SlideAction.volume:
          final level = (dragVolume + fraction * 100).clamp(0, 100).round();
          if (level == lastDragLevel) return;
          lastDragLevel = level;
          volumeTo(level.toDouble());
        case SlideAction.brightness:
          final level = ((dragBrightness + fraction) * 100)
              .clamp(0, 100)
              .round();
          if (level == lastDragLevel) return;
          lastDragLevel = level;
          brightness = level / 100;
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
    touchSeek = null;
    if (target != null) {
      setState(() => preview = null);
      if (commit) seekTo(target);
      revealControls();
    }
  }

  void toggleControls() {
    if (visible) {
      cancelControlsTimer();
      setState(() => visible = false);
    } else {
      revealControls();
    }
  }

  void instantTouch(TapUpDetails details, Size size) {
    if (settings.hasTouchDoubleTap && instantTaps.add(details.localPosition)) {
      if (visibleBeforeTap) {
        revealControls();
      } else if (visible) {
        toggleControls();
      }
      invokeDoubleTap(details.localPosition.dx, size.width);
      return;
    }
    if (!settings.hasTouchDoubleTap) instantTaps.clear();
    visibleBeforeTap = visible;
    toggleControls();
  }

  void invokeDoubleTap(double x, double width) {
    if (!widget.active || widget.locked) return;
    if (settings.doubleTapActionAt(x, width) case final action?) invoke(action);
  }

  Widget inputSurface(Size size) {
    final instant = MediaQuery.disableAnimationsOf(context);
    return Listener(
      onPointerSignal: wheel,
      onPointerHover: (_) => revealControls(),
      child: Platform.isAndroid
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: instant ? null : toggleControls,
              onTapUp: instant
                  ? (details) => instantTouch(details, size)
                  : null,
              onDoubleTapDown: !instant && settings.hasTouchDoubleTap
                  ? (details) => doubleTapX = details.localPosition.dx
                  : null,
              onDoubleTap: !instant && settings.hasTouchDoubleTap
                  ? () => invokeDoubleTap(doubleTapX, size.width)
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
  }

  Widget fullscreenLockButton(Future<void> Function() toggle) => SafeArea(
    minimum: const EdgeInsets.symmetric(horizontal: 12),
    child: Align(
      alignment: Alignment.centerRight,
      child: AppTooltip(
        message: widget.locked ? 'Unlock fullscreen' : 'Lock fullscreen',
        child: DecoratedBox(
          decoration: const BoxDecoration(
            color: Color(0x99000000),
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(
            dimension: 48,
            child: IconButton(
              key: const ValueKey('fullscreen-lock'),
              icon: Icon(
                widget.locked
                    ? system.FluentIcons.lock_closed_20_regular
                    : system.FluentIcons.lock_open_20_regular,
                size: 22,
                color: Colors.white,
              ),
              onPressed: () async {
                try {
                  await toggle();
                } catch (_) {
                  notify('Unable to change fullscreen lock.');
                }
              },
            ),
          ),
        ),
      ),
    ),
  );

  Widget overlay(double width) {
    final state = player.state;
    return Align(
      alignment: Alignment.bottomCenter,
      // The hover region also participates in hit testing. When hidden,
      // ignore the whole bar so taps can reach the video underneath.
      child: IgnorePointer(
        ignoring: !visible,
        child: MouseRegion(
          onEnter: (_) {
            hovering = visible;
            if (hovering) cancelControlsTimer();
          },
          onExit: (_) {
            if (!hovering) return;
            hovering = false;
            revealControls();
          },
          child: AnimatedOpacity(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            opacity: visible ? 1 : 0,
            child: PlaybackBar(
              width: width,
              title: widget.title,
              position: preview ?? state.position,
              duration: state.duration,
              canSeek: canSeek,
              buffered: cache.ranges,
              playing: state.playing,
              rate: state.rate,
              volume: state.volume,
              favorite: widget.favorite,
              privateFavorite: widget.privateFavorite,
              full: widget.full,
              onAction: invoke,
              onFavorite: _favoriteAction(widget.onFavorite),
              onSavePrivate: _favoriteAction(widget.onSavePrivate),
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
      borderRadius: widget.inline && !widget.full
          ? const BorderRadius.all(Radius.circular(9))
          : BorderRadius.zero,
      child: ColoredBox(
        color: widget.hasSource
            ? const Color(0xff090b0e)
            : AppPalette.of(context).surface,
        child: LayoutBuilder(
          builder: (context, space) {
            final size = Size(space.maxWidth, space.maxHeight);
            if (!widget.hasSource) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      system.FluentIcons.play_circle_48_regular,
                      size: 48,
                      color: AppPalette.of(context).accent,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Open a video to start',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Local files, video links, and webpages',
                      style: TextStyle(color: AppPalette.of(context).muted),
                    ),
                  ],
                ),
              );
            }
            return FluentTheme(
              data: AppPalette.night.theme,
              child: AppMotion(
                enabled: true,
                child: DefaultTextStyle.merge(
                  style: const TextStyle(color: Colors.white),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Video(
                        controller: widget.controller,
                        controls: NoVideoControls,
                      ),
                      if (!widget.locked) inputSurface(size),
                      if (widget.error == null &&
                          (widget.opening || player.state.buffering))
                        Center(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xdd111418),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (MediaQuery.disableAnimationsOf(context))
                                      const Text('Loading…')
                                    else
                                      const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: ProgressRing(),
                                      ),
                                    if (widget.remoteSource != null) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        bufferSpeedText(cache.bytesPerSecond),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (preview != null || hint != null)
                        Center(
                          child: IgnorePointer(
                            child: Container(
                              decoration: BoxDecoration(
                                color: const Color(0xdd111418),
                                border: Border.all(
                                  color: AppPalette.night.separator,
                                ),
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
                          child: IgnorePointer(
                            child: Text(
                              message,
                              style: const TextStyle(color: Color(0xffffaaa7)),
                            ),
                          ),
                        ),
                      if (!widget.locked) overlay(size.width),
                      if (visible || widget.locked)
                        if (widget.onToggleLock case final toggle?)
                          fullscreenLockButton(toggle),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
