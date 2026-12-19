import 'dart:async';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import 'android_fullscreen_orientation.dart';
import 'app_settings.dart';
import 'browser_playback_probe.dart';
import 'browser_playback_recovery.dart';
import 'browser_segmented_dash.dart';
import 'browser_video_bridge.dart' show browserMediaReferer;
import 'controls.dart';
import 'favorites.dart';
import 'server_connection/favorite_sync.dart' show serverCard;
import 'playback_view.dart';
import 'server_connection/server_connection.dart';
import 'web_video_resolver.dart';
import 'video_details.dart';
import 'video_thumbnail.dart';

class PlaybackBookmark {
  String? source;
  Uri? page;
  Duration position = Duration.zero;
  double? volume, rate;
}

typedef PlaybackHost = Widget Function(
  Widget playback,
  Future<bool> Function(WebVideo) prepare,
  Future<void> Function(WebVideo, Duration, VideoDetails) play,
  Future<void> Function() stop,
);

/// Owns a native player only once a page actually opens media.
class PagePlayback extends StatefulWidget {
  const PagePlayback({
    super.key,
    required this.appSettings,
    required this.favorites,
    required this.active,
    required this.bookmark,
    required this.onFullscreen,
    this.desktopWindow,
    this.media,
    this.autoplay = true,
    this.host,
    this.onRefreshWebPage,
    this.serverConnection,
    this.openedFavoriteId,
    this.showFavoriteControl = true,
    this.isOnlyWebVideo,
    this.onFavoriteSourceFailed,
  });

  final AppSettings appSettings;
  final FavoriteStore favorites;
  final bool active;
  final PlaybackBookmark bookmark;
  final ValueChanged<bool> onFullscreen;
  final Window? desktopWindow;
  final WebVideo? media;
  final bool autoplay;
  final PlaybackHost? host;
  final VoidCallback? onRefreshWebPage;
  final ServerConnection? serverConnection;
  final String? openedFavoriteId;
  final bool showFavoriteControl;
  final bool Function(WebVideo)? isOnlyWebVideo;
  final VoidCallback? onFavoriteSourceFailed;

  @override
  State<PagePlayback> createState() => PagePlaybackState();
}

class PagePlaybackState extends State<PagePlayback> {
  Player? _player;
  VideoController? _video;
  File? _projectedManifest;
  final _focus = FocusNode();
  final _orientation = AndroidFullscreenOrientation();
  StreamSubscription<String>? _errors;
  StreamSubscription<Duration>? _inlinePosition;
  StreamSubscription<VideoParams>? _videoParams;
  Completer<bool>? _preparing, _cancelProbe, _favoriteProbe;
  String? _source, _error;
  bool _probeMuted = false;
  Uri? _sourcePage;
  var _title = '';
  VideoDetails _details = const VideoDetails();
  var _opening = false, _full = false, _changingFullscreen = false;
  bool _fullscreenLocked = false, _changingFullscreenLock = false;
  var _playingOperation = 0;
  WebVideo? _inlineMedia;
  bool _onlyWebVideo = false;
  BrowserPlaybackCheckpoint? _recovery;
  Timer? _retryTimer;
  int _retryCount = 0;
  Duration? _recoveredAt;
  Duration _lastInlinePosition = Duration.zero;
  bool _retryWorking = false, _wantsPlay = false;

  static const _retryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 3),
    Duration(seconds: 8),
  ];

  @override
  void initState() {
    super.initState();
    if (widget.media case final media?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final old = widget.bookmark;
        final restore = old.source == _mediaSource(media);
        final autoplay = widget.active && widget.autoplay && !restore;
        if (widget.openedFavoriteId != null && autoplay) {
          unawaited(_openFavoriteSource(media));
        } else {
          unawaited(
            _open(
              media,
              play: autoplay,
              start: restore ? old.position : Duration.zero,
            ),
          );
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant PagePlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _remember();
      _wantsPlay = false;
      _retryTimer?.cancel();
      _retryTimer = null;
      _focus.unfocus();
      unawaited(_pause());
    } else if (!oldWidget.active && widget.active && _player != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active && _focus.context != null) {
          _focus.requestFocus();
        }
      });
    }
  }

  Future<void> _openFavoriteSource(WebVideo media) async {
    final failure = _favoriteProbe = Completer<bool>();
    final ok = await Future.any([
      _open(media, play: true, favoriteProbe: failure),
      failure.future,
    ]).timeout(const Duration(seconds: 18), onTimeout: () => false);
    if (!mounted || !identical(_favoriteProbe, failure)) return;
    _favoriteProbe = null;
    if (ok) return;

    // A failed direct candidate must not keep decoding behind its webpage.
    _playingOperation++;
    setState(() {
      _opening = false;
      _error = 'The saved playback link is unavailable.';
    });
    unawaited(_release().catchError((Object _) {}));
    widget.onFavoriteSourceFailed?.call();
  }

  Future<void> _pause() async {
    try {
      await _player?.pause();
    } catch (_) {
      // A backing player can be disposed while an async pause is pending.
    }
  }

  void _remember() {
    final player = _player;
    if (player == null || _source == null || _opening || _probeMuted) return;
    widget.bookmark
      ..source = _source
      ..page = _sourcePage
      ..position = player.state.position
      ..volume = player.state.volume
      ..rate = player.state.rate;
  }

  Future<void> _release() async {
    final oldPlayer = _player;
    final manifest = _projectedManifest;
    _projectedManifest = null;
    final errors = _errors;
    final params = _videoParams;
    final position = _inlinePosition;
    _player = null;
    _video = null;
    _errors = null;
    _videoParams = null;
    _inlinePosition = null;
    await errors?.cancel();
    await params?.cancel();
    await position?.cancel();
    try {
      await oldPlayer?.dispose();
    } finally {
      if (manifest != null) await BrowserSegmentedDash.remove(manifest);
    }
  }

  Player _allocate({bool webCompatibility = false}) {
    // The Android emulator's guest EGL stack can reject mpv's GL context.
    // Opt in only in emulator builds; physical-device playback stays unchanged.
    const emulatorSurface = bool.fromEnvironment('P4PLAYER_EMULATOR_VIDEO');
    final emulatorVideo = Platform.isAndroid && emulatorSurface;
    final player = _player = Player();
    _video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        // Web streams can switch profiles mid-stream. Prefer a stable CPU
        // decode path for handoffs while keeping the GPU texture renderer.
        vo: emulatorVideo ? 'mediacodec_embed' : null,
        hwdec: emulatorVideo
            ? 'mediacodec'
            : webCompatibility
            ? 'no'
            : null,
      ),
    );
    // media_kit initializes each video controller in a post-frame callback.
    // A retry can allocate the controller after the preceding frame ended.
    WidgetsBinding.instance.ensureVisualUpdate();
    _errors = player.stream.error.listen((_) {
      if (mounted && _player == player && _source != null) {
        final direct = _favoriteProbe;
        if (direct != null && !direct.isCompleted) {
          direct.complete(false);
          return;
        }
        final pending = _preparing;
        if (pending != null && !pending.isCompleted) pending.complete(false);
        if (pending == null && !_probeMuted && _inlineMedia != null) {
          _onEngineError(player);
          return;
        }
        setState(
          () => _error =
              'Playback failed. Check that the file or stream is available.',
        );
      }
    });
    if (webCompatibility) {
      _inlinePosition = player.stream.position.listen((position) {
        // Native failures can reset the clock before emitting the error.
        if (identical(_player, player) &&
            _inlineMedia != null &&
            !_probeMuted &&
            !_retryWorking &&
            position > Duration.zero) {
          _lastInlinePosition = position;
        }
      });
    }
    if (Platform.isAndroid) {
      _videoParams = player.stream.videoParams.listen((params) {
        unawaited(_updateOrientation(params));
      });
    }
    return player;
  }

  @override
  void dispose() {
    _clearRecovery();
    _remember();
    _playingOperation++;
    final pending = _preparing;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    final cancel = _cancelProbe;
    if (cancel != null && !cancel.isCompleted) cancel.complete(false);
    final direct = _favoriteProbe;
    if (direct != null && !direct.isCompleted) direct.complete(false);
    unawaited(_release());
    if (_orientation.active) unawaited(_orientation.restore());
    _focus.dispose();
    super.dispose();
  }

  String _mediaSource(WebVideo media) => media.uri.scheme == 'file'
      ? media.uri.toFilePath()
      : media.uri.toString();

  Future<bool> _open(
    WebVideo media, {
    required bool play,
    Duration start = Duration.zero,
    bool handoff = false,
    Completer<bool>? favoriteProbe,
  }) async {
    if (!mounted || _opening) return false;
    final value = _mediaSource(media);
    final operation = ++_playingOperation;
    setState(() {
      _source = value;
      _sourcePage = media.page;
      _title = media.label;
      _details = const VideoDetails();
      _probeMuted = handoff;
      _opening = true;
      _error = null;
    });
    bool current() => mounted && operation == _playingOperation;
    try {
      if (media.uri.scheme == 'file' &&
          !await File.fromUri(media.uri).exists()) {
        if (current()) {
          setState(
            () =>
                _error = 'File unavailable. Open it from its current location.',
          );
        }
        return false;
      }
      // A fresh controller gives each candidate its own first-frame signal.
      if (handoff && _player != null) await _release();
      if (!current()) return false;
      final player = _player ?? _allocate(webCompatibility: handoff);
      if (handoff) setState(() {});
      if (handoff) {
        await player.setVolume(0);
      } else if (widget.bookmark.volume case final value?) {
        await player.setVolume(value);
      }
      if (!current()) return false;
      if (widget.bookmark.rate case final value?) {
        await player.setRate(value);
      }
      if (!current()) return false;
      final referer = !handoff && widget.openedFavoriteId != null
          ? null
          : browserMediaReferer(media.document ?? media.page, media.uri);
      final userAgent = handoff ? media.userAgent : null;
      if (userAgent != null && player.platform is NativePlayer) {
        await (player.platform as NativePlayer).setProperty(
          'user-agent',
          userAgent,
        );
        if (!current()) return false;
      }
      if (handoff && player.platform is NativePlayer) {
        final native = player.platform as NativePlayer;
        if (media.format == 'fmp4') {
          // Prefer the optional footer index; if absent, start with the first
          // fragment instead of scanning the file before producing a frame.
          await native.setProperty(
            'demuxer-lavf-o',
            'use_mfra_for=pts,fflags=+ignidx',
          );
        }
        if (!current()) return false;
      }
      var nativeSource = handoff
          ? media.dashTracks?.mpvSource ?? media.hlsVariant?.toString() ?? value
          : value;
      if (media.projectedDash case final projection? when handoff) {
        File? manifest;
        try {
          manifest = await projection.write();
        } on FileSystemException {
          // A normal manifest can still be passed directly to the decoder.
        }
        if (!current()) {
          if (manifest != null) await BrowserSegmentedDash.remove(manifest);
          return false;
        }
        if (manifest != null) {
          _projectedManifest = manifest;
          nativeSource = manifest.uri.toString();
        }
      }
      await player.open(
        Media(
          nativeSource,
          start: start > Duration.zero ? start : null,
          httpHeaders: referer == null
              ? null
              : {HttpHeaders.refererHeader: referer},
        ),
        play: (play || handoff) && widget.active,
      );
      if (!current()) return false;
      if (!widget.active) await _pause();
      if (!current()) return false;
      if (handoff) {
        final pending = _preparing;
        if (pending == null || _error != null) return false;
        if (!await waitForBrowserVideo(_video!, pending)) {
          if (current()) await player.pause();
          return false;
        }
        if (!current()) return false;
        await player.pause();
      }
      if (favoriteProbe != null &&
          !await waitForBrowserVideo(_video!, favoriteProbe)) {
        return false;
      }
      return current() && _error == null;
    } catch (_) {
      if (current()) setState(() => _error = 'Unable to open this video.');
      return false;
    } finally {
      if (current()) {
        setState(() => _opening = false);
        if (!handoff && widget.active) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && operation == _playingOperation && widget.active) {
              _focus.requestFocus();
            }
          });
        }
      }
    }
  }

  Future<bool> _prepare(WebVideo video) async {
    if (!widget.active || _opening || _preparing != null) return false;
    final ready = _preparing = Completer<bool>();
    final cancel = _cancelProbe = Completer<bool>();
    try {
      return await Future.any([
        _open(video, play: false, handoff: true),
        cancel.future,
      ]).timeout(
        const Duration(seconds: 18),
        onTimeout: () {
          if (_preparing == ready && mounted && !ready.isCompleted) {
            ready.complete(false);
          }
          if (_preparing == ready && mounted) {
            _playingOperation++;
            setState(() => _opening = false);
            // Detach now. A stalled native operation must not block the
            // next rendition, and this player remains muted until disposal.
            unawaited(_release().catchError((Object _) {}));
          }
          return false;
        },
      );
    } finally {
      if (_preparing == ready) _preparing = null;
      if (_cancelProbe == cancel) _cancelProbe = null;
    }
  }

  Future<void> _play(
    WebVideo video,
    Duration position,
    VideoDetails details,
  ) async {
    final player = _player;
    final operation = _playingOperation;
    if (player == null || _source != video.uri.toString() || !widget.active) {
      throw StateError('The prepared browser player is no longer active.');
    }
    _inlineMedia = video;
    _onlyWebVideo = widget.isOnlyWebVideo?.call(video) ?? false;
    _wantsPlay = true;
    setState(() {
      _details = details;
      _title = details.title ?? 'Untitled video';
    });
    final old = widget.bookmark;
    final start = old.source == _source && old.page == _sourcePage
        ? old.position
        : position;
    if (start > Duration.zero && player.state.duration > start) {
      await player.seek(start);
    }
    if (mounted && operation == _playingOperation && widget.active) {
      await player.setVolume(widget.bookmark.volume ?? 100);
      if (!mounted || operation != _playingOperation || !widget.active) return;
      setState(() => _probeMuted = false);
      await player.play();
      if (mounted && operation == _playingOperation && widget.active) {
        _focus.requestFocus();
      }
    }
  }

  Future<void> _stop() async {
    _clearRecovery();
    _remember();
    _playingOperation++;
    final pending = _preparing;
    final wasProbe = _probeMuted;
    if (pending != null && !pending.isCompleted) pending.complete(false);
    final cancel = _cancelProbe;
    if (cancel != null && !cancel.isCompleted) cancel.complete(false);
    if (_full) await toggleFullscreen();
    if (!mounted) return;
    final player = _player;
    setState(() {
      _source = null;
      _sourcePage = null;
      _title = '';
      _probeMuted = false;
      _error = null;
      _opening = false;
    });
    if (wasProbe) {
      // Probes never become audible. Detach rather than waiting on a native
      // queue that may still be trying to open an unresponsive stream.
      unawaited(_release().catchError((Object _) {}));
    } else {
      final manifest = _projectedManifest;
      try {
        await player?.stop().timeout(const Duration(seconds: 2));
        if (manifest != null && identical(_projectedManifest, manifest)) {
          _projectedManifest = null;
          await BrowserSegmentedDash.remove(manifest);
        }
      } on TimeoutException {
        if (identical(_player, player)) {
          unawaited(_release().catchError((Object _) {}));
        }
        rethrow;
      }
    }
  }

  Future<void> _updateOrientation(VideoParams params) async {
    try {
      await _orientation.update(params);
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to rotate the video.');
    }
  }

  Future<void> _toggleFullscreenLock() async {
    if (!_full ||
        !widget.active ||
        _changingFullscreen ||
        _changingFullscreenLock) {
      return;
    }
    _changingFullscreenLock = true;
    try {
      final locked = !_fullscreenLocked;
      await _orientation.setRotationLocked(locked);
      if (mounted && _full && !_changingFullscreen) {
        setState(() => _fullscreenLocked = locked);
      }
    } finally {
      _changingFullscreenLock = false;
    }
  }

  Future<void> toggleFullscreen() async {
    if (_changingFullscreen || !widget.active) return;
    _changingFullscreen = true;
    try {
      final entering = !_full;
      if (Platform.isWindows) {
        final window =
            widget.desktopWindow ?? WindowManager.instance.getCurrent();
        if (window == null) throw StateError('No active player window');
        window.isFullScreen = entering;
      } else {
        await SystemChrome.setEnabledSystemUIMode(
          entering ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
        );
      }
      if (!mounted) return;
      setState(() {
        _full = entering;
        _fullscreenLocked = false;
      });
      widget.onFullscreen(entering);
      _focus.requestFocus();
      if (Platform.isAndroid) {
        if (entering) {
          _orientation.active = true;
          if (_player case final player?) {
            await _updateOrientation(player.state.videoParams);
          }
        } else {
          await _orientation.restore();
        }
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Fullscreen is unavailable.');
    } finally {
      _changingFullscreen = false;
    }
  }

  String? _remoteFavoriteId(String source, Player player) {
    // A muted takeover probe has not established which video the user is watching.
    if (_probeMuted) return null;
    return widget.serverConnection?.favoriteIdForPlayback(
      source: source,
      page: _sourcePage,
      title: _title,
      duration: player.state.duration > Duration.zero
          ? player.state.duration
          : _details.duration,
      openedFavoriteId: widget.openedFavoriteId,
      isOnlyWebVideo: _onlyWebVideo,
    );
  }

  bool _isPrivateFavorite(String source, Player player) {
    if (_probeMuted) return false;
    return widget.favorites.isPrivateFavorite(source) ||
        (widget.serverConnection?.isPrivateFavoriteForPlayback(
              source: source,
              page: _sourcePage,
              title: _title,
              duration: player.state.duration > Duration.zero
                  ? player.state.duration
                  : _details.duration,
              openedFavoriteId: widget.openedFavoriteId,
              isOnlyWebVideo: _onlyWebVideo,
            ) ??
            false);
  }

  Future<String?> _toggleFavorite({bool asPrivate = false}) async {
    final source = _source;
    final player = _player;
    final store = widget.favorites;
    if (source == null || player == null) return null;
    if (_isPrivateFavorite(source, player)) {
      return asPrivate
          ? 'Already saved privately. Manage it in Private favorites.'
          : 'Not added to ordinary favorites. Manage visibility in Private favorites.';
    }
    final connection = widget.serverConnection;
    if (_remoteFavoriteId(source, player) case final id?) {
      if (asPrivate) {
        final local = store.items
            .where((video) => video.source == source)
            .firstOrNull;
        await connection!.setPrivate(local ?? serverCard(id, _title), true);
      } else {
        await connection!.removePlaybackFavorite(id, source);
      }
      return null;
    }
    if (store.contains(source)) {
      if (asPrivate) {
        final local = store.items.firstWhere((video) => video.source == source);
        if (connection != null) {
          await connection.setPrivate(local, true);
        } else {
          store.setPrivate(source, true);
        }
      } else {
        setState(() => store.remove(source));
      }
      return null;
    }
    final state = player.state;
    final details = VideoDetails(
      title: _title,
      width: state.videoParams.w ?? state.videoParams.dw ?? _details.width,
      height: state.videoParams.h ?? state.videoParams.dh ?? _details.height,
      duration: state.duration > Duration.zero
          ? state.duration
          : _details.duration,
      thumbnail: _details.thumbnail,
      context: _details.context,
    );
    final record = VideoRecord(
      source,
      _title,
      page: _sourcePage,
      details: details,
      isPrivate: asPrivate,
      mediaVerified: (state.videoParams.w ?? state.videoParams.dw ?? 0) > 0,
    );
    setState(() => store.add(record));
    final bytes = await captureVideoThumbnail(
      player,
      poster: details.thumbnail,
    );
    final file = bytes == null ? null : await store.saveThumbnail(bytes);
    if (file != null) store.completeThumbnail(record, file);
    return null;
  }

  void _onEngineError(Player player) {
    final candidate = _inlineMedia;
    if (candidate == null || _probeMuted || _preparing != null) return;
    if (_retryWorking) {
      _error = 'Unable to resume this video.';
      return;
    }
    if (_retryTimer != null || _recovery != null) return;

    // Some decoder messages are transient warnings. Give the current player
    // a chance to make progress before touching an already playing stream.
    final position = player.state.position;
    final operation = _playingOperation;
    _retryTimer = Timer(_retryDelays.first, () {
      _retryTimer = null;
      if (!mounted ||
          operation != _playingOperation ||
          !identical(player, _player) ||
          !identical(candidate, _inlineMedia)) {
        return;
      }
      final state = player.state;
      final advanced =
          state.position > position + const Duration(milliseconds: 200);
      if (advanced && state.playing && !state.buffering) return;
      if (state.completed &&
          state.duration > Duration.zero &&
          state.position >=
              state.duration - const Duration(milliseconds: 200)) {
        return;
      }

      final recoveredAt = _recoveredAt;
      if (recoveredAt != null &&
          position >= recoveredAt + const Duration(seconds: 3)) {
        _retryCount = 0;
      }
      setState(() {
        _recovery = BrowserPlaybackCheckpoint(
          position: state.position > Duration.zero
              ? state.position
              : _lastInlinePosition,
          title: _title,
          details: _details,
          volume: state.volume,
          rate: state.rate,
        );
      });
      if (widget.active && _retryCount < _retryDelays.length) {
        unawaited(_retryPlayback());
      }
    });
  }

  Future<void> _retryPlayback({bool manual = false}) async {
    final candidate = _inlineMedia;
    final saved = _recovery;
    if (!mounted ||
        !widget.active ||
        _retryWorking ||
        candidate == null ||
        saved == null) {
      return;
    }
    if (manual) _retryCount = 0;
    if (_retryCount >= _retryDelays.length) return;
    setState(() {
      _retryCount++;
      _retryWorking = true;
    });
    bool current() =>
        mounted &&
        identical(saved, _recovery) &&
        identical(candidate, _inlineMedia);
    var ready = false;
    var canRetry = true;
    try {
      final previous = _player;
      if (previous != null && !_probeMuted) {
        // Never open another audible engine unless the old one has stopped.
        await previous.pause().timeout(const Duration(seconds: 2));
        if (!current()) return;
      }
      if (!widget.active) return;
      ready = await _prepare(candidate);
      if (!current() || !widget.active) return;
      if (ready) {
        final player = _player!;
        final operation = _playingOperation;
        bool valid() =>
            current() &&
            widget.active &&
            _playingOperation == operation &&
            identical(player, _player);
        await (() async {
          _details = saved.details;
          _title = saved.title;
          // Unknown duration generally means a live stream. Rejoin its live
          // position rather than seeking to a stale offset.
          if (saved.position > Duration.zero &&
              saved.position < player.state.duration) {
            await player.seek(saved.position);
          }
          if (!valid()) return;
          await player.setRate(saved.rate);
          if (!valid()) return;
          await player.setVolume(saved.volume);
          if (!valid()) return;
          _probeMuted = false;
          if (_wantsPlay) await player.play();
        })().timeout(const Duration(seconds: 5));
        if (!valid()) return;
        ready = _error == null;
        if (ready) {
          _recoveredAt = player.state.position;
          _lastInlinePosition = player.state.position;
          _focus.requestFocus();
        }
      }
    } catch (_) {
      ready = false;
      // Do not queue more calls behind an engine that failed to pause or
      // restore playback settings. An explicit browser refresh still works.
      canRetry = false;
      if (current()) _playingOperation++;
    } finally {
      if (current()) {
        final recovered = ready && widget.active;
        setState(() {
          _retryWorking = false;
          _title = saved.title;
          _details = saved.details;
          if (recovered) {
            _error = null;
            _recovery = null;
          } else if (canRetry &&
              widget.active &&
              _retryCount < _retryDelays.length) {
            _retryTimer = Timer(_retryDelays[_retryCount], () {
              _retryTimer = null;
              unawaited(_retryPlayback());
            });
          }
        });
      }
    }
  }

  void _clearRecovery() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _inlineMedia = null;
    _onlyWebVideo = false;
    _recovery = null;
    _retryCount = 0;
    _recoveredAt = null;
    _lastInlinePosition = Duration.zero;
    _wantsPlay = false;
    _retryWorking = false;
  }

  Widget _playbackContent() {
    final player = _player;
    final video = _video;
    if (player == null || video == null) {
      return Center(child: Text(_error ?? 'Opening video…'));
    }
    final source = _source;
    final privateFavorite =
        source != null && _isPrivateFavorite(source, player);
    return PlaybackView(
      key: ObjectKey(player),
      active: widget.active,
      player: player,
      controller: video,
      settings: widget.appSettings.controls,
      focusNode: _focus,
      title: _title,
      hasSource: _source != null,
      remoteSource: _source != null && isMediaUrl(_source!) ? _source : null,
      opening: _opening,
      full: _full,
      inline: widget.host != null,
      locked: _fullscreenLocked,
      onToggleLock: Platform.isAndroid && _full ? _toggleFullscreenLock : null,
      error: _error,
      favorite:
          !privateFavorite &&
          (widget.favorites.contains(source) ||
              (source != null && _remoteFavoriteId(source, player) != null)),
      privateFavorite: privateFavorite,
      onFullscreen: toggleFullscreen,
      onPlaybackIntent: _inlineMedia == null
          ? null
          : (play) => _wantsPlay = play,
      onSavePrivate:
          widget.showFavoriteControl && widget.serverConnection?.busy != true
          ? () => _toggleFavorite(asPrivate: true)
          : null,
      onFavorite: widget.showFavoriteControl ? _toggleFavorite : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = ListenableBuilder(
      listenable: widget.serverConnection ?? widget.favorites,
      builder: (context, child) => _playbackContent(),
    );
    final host = widget.host;
    if (host == null) return content;
    final recovering = _recovery != null;
    return host(
      Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: recovering,
            child: IgnorePointer(
              ignoring: recovering && !_fullscreenLocked,
              child: content,
            ),
          ),
          if (recovering)
            BrowserPlaybackRecoveryNotice(
              reconnecting: _retryWorking || _retryTimer != null,
              attempt: _retryCount,
              maxAttempts: _retryDelays.length,
              onRetry: () => unawaited(_retryPlayback(manual: true)),
              onRefresh: widget.onRefreshWebPage,
              locked: _fullscreenLocked,
              onExitFullscreen: _full && !_fullscreenLocked
                  ? toggleFullscreen
                  : null,
            ),
        ],
      ),
      _prepare,
      _play,
      _stop,
    );
  }
}
