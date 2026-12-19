import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'browser_history.dart';
import 'browser_notice.dart';
import 'browser_page_memory.dart';
import 'browser_video_bridge.dart';
import 'media_url_dialog.dart';
import 'player_chrome.dart';
import 'private_favorite_route.dart';
import 'app_theme.dart';
import 'web_video_resolver.dart';
import 'video_details.dart';

class EmbeddedBrowser extends StatefulWidget {
  const EmbeddedBrowser({
    super.key,
    required this.history,
    required this.memory,
    required this.visible,
    required this.onChanged,
    required this.onRestoreHistory,
    this.onHistoryChanged,
    required this.onPrepare,
    required this.onPlay,
    required this.onStop,
    required this.inlinePlayer,
    this.fullscreen = false,
    this.recordVisits = true,
    this.privateAccess,
  });

  final BrowserHistory history;
  final BrowserPageMemory memory;
  final bool visible;
  final VoidCallback onChanged;
  final VoidCallback? onHistoryChanged;
  final ValueChanged<Uri> onRestoreHistory;
  final Future<bool> Function(WebVideo) onPrepare;
  final Future<void> Function(WebVideo, Duration, VideoDetails) onPlay;
  final Future<void> Function() onStop;
  final Widget inlinePlayer;
  final bool fullscreen, recordVisits;
  final ValueNotifier<bool>? privateAccess;

  @override
  State<EmbeddedBrowser> createState() => EmbeddedBrowserState();
}

class EmbeddedBrowserState extends State<EmbeddedBrowser> {
  late final BrowserLiveHistory liveHistory;
  late final initialAddress = widget.memory.lastAddress;
  Offset? restoreScroll;
  String? pageTitle;
  int historyRequest = 0;
  bool get canBack => widget.memory.canStep(-1);
  bool get canForward => widget.memory.canStep(1);
  bool get canReload => controller != null;
  bool get canPlayHere =>
      discovered.isNotEmpty && handoffToken == null && !dismissing;

  final discovered = <Uri, WebVideo>{};

  bool isOnlyKnownVideo(WebVideo video) =>
      video.anchor != null &&
      discovered.isNotEmpty &&
      discovered.values.every((candidate) => candidate.anchor == video.anchor);

  InAppWebViewController? controller;
  static Future<WebViewEnvironment>? windowsProfile;
  WebViewEnvironment? environment;
  Uri? current;
  String? inlineAnchor, handoffToken;
  Uri? restoredVideo, inlineUri;
  int handoffSerial = 0, probeIndex = 0, probeCount = 0;
  BrowserVideoBounds? inlineBounds;
  Timer? _inlineDockTimer;
  bool _inlineDocked = false;

  void _updateInlineBounds(BrowserVideoBounds? bounds) {
    _inlineDockTimer?.cancel();
    _inlineDockTimer = null;
    if (bounds != null) {
      if (_inlineDocked || bounds != inlineBounds) {
        setState(() {
          inlineBounds = bounds;
          _inlineDocked = false;
        });
      }
      return;
    }
    if (_inlineDocked) return;
    final token = handoffToken;
    _inlineDockTimer = Timer(const Duration(milliseconds: 350), () {
      _inlineDockTimer = null;
      if (!mounted || handoffToken != token || inlineAnchor == null) return;
      setState(() => _inlineDocked = true);
    });
  }

  String? error;
  Uri? loadDestination, failedAddress;
  bool loadFinished = false, loadNoticeDismissed = false;
  static const _pageLoadError =
      'Unable to open this page. Refresh or check the address.';
  bool ready = false, offering = false, dismissing = false;
  final _progress = ValueNotifier<int>(100);
  int get progress => _progress.value;
  int navigation = 0;
  DateTime? lastWebPointer;

  @override
  void initState() {
    super.initState();
    current = initialAddress;
    restoreScroll = widget.memory.scrollFor(initialAddress);
    liveHistory = BrowserLiveHistory(widget.memory);
    unawaited(prepare());
  }

  @override
  void dispose() {
    _inlineDockTimer?.cancel();
    _progress.dispose();
    super.dispose();
  }

  Future<void> prepare() async {
    try {
      if (Platform.isWindows) {
        if (await WebViewEnvironment.getAvailableVersion().timeout(
              const Duration(seconds: 5),
            ) ==
            null) {
          if (mounted) {
            setState(
              () => error = 'Microsoft Edge WebView2 Runtime is required.',
            );
          }
          return;
        }
        final pendingProfile = windowsProfile ??= createWindowsProfile();
        final WebViewEnvironment profile;
        try {
          profile = await pendingProfile.timeout(const Duration(seconds: 10));
        } on TimeoutException {
          // The platform may still be creating the shared environment.
          // Keep that in-flight request instead of starting one per new tab.
          rethrow;
        } catch (_) {
          if (identical(windowsProfile, pendingProfile)) windowsProfile = null;
          rethrow;
        }
        if (!mounted) return;
        environment = profile;
      }
      if (mounted) setState(() => ready = true);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Unable to start the isolated browser.');
      }
    }
  }

  static Future<WebViewEnvironment> createWindowsProfile() async {
    final localData = Platform.environment['LOCALAPPDATA'];
    if (localData == null || localData.isEmpty) {
      throw StateError('No local application data directory');
    }
    final directory = await Directory(
      [localData, 'p4player', 'embedded-webview2'].join(Platform.pathSeparator),
    ).create(recursive: true);
    return WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: directory.path),
    );
  }

  @override
  void didUpdateWidget(covariant EmbeddedBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      lastWebPointer = null;
      unawaited(setPageVisibility(widget.visible));
    }
  }

  void updateAddress(WebUri? url, {bool record = false}) {
    final uri = browserAddress(url?.toString() ?? '');
    if (!mounted || uri == null) return;
    if (current != uri) {
      pageTitle = null;
      current = uri;
      widget.memory.lastAddress = uri;
      widget.onChanged();
    }
    if (record && widget.recordVisits) {
      widget.history.record(uri, title: pageTitle);
    }
    unawaited(updateNavigation());
  }

  void _updatePageTitle(String? title) {
    if (!mounted) return;
    if (current case final address?) {
      if (failedAddress == null && widget.recordVisits) {
        widget.history.updateTitle(address, title);
      }
    }
    if (pageTitle == title) return;
    pageTitle = title;
    widget.onChanged();
  }

  Future<void> _capturePageTitle(InAppWebViewController browser) async {
    final address = current;
    final generation = navigation;
    if (address == null || failedAddress != null) return;
    try {
      final title = await browser.getTitle();
      if (mounted &&
          current == address &&
          navigation == generation &&
          failedAddress == null &&
          title != null &&
          title.isNotEmpty) {
        _updatePageTitle(title);
      }
    } catch (_) {
      // The WebView can be disposed before the platform returns its title.
    }
  }

  void resetPageVideos({required bool restore}) {
    navigation++;
    lastWebPointer = null;
    restoredVideo = null;
    if (handoffToken != null) unawaited(dismissInline(restore: restore));
    if (discovered.isNotEmpty) {
      discovered.clear();
      widget.onChanged();
    }
  }

  Future<void> updateNavigation() async {
    final browser = controller;
    final request = ++historyRequest;
    final uri = current;
    if (browser == null || uri == null) return;
    try {
      final snapshot = await browser.getCopyBackForwardList().timeout(
        const Duration(seconds: 3),
      );
      if (!mounted || request != historyRequest || current != uri) return;
      final urls = <Uri>[];
      var index = -1;
      final items = snapshot?.list ?? const <WebHistoryItem>[];
      for (var i = 0; i < items.length; i++) {
        final address = browserAddress(items[i].url?.toString() ?? '');
        if (address == null) continue;
        if (i == snapshot?.currentIndex) index = urls.length;
        urls.add(address);
      }
      if (index >= 0 && urls[index] == uri) {
        final back = canBack, forward = canForward, title = pageTitle;
        final changed = liveHistory.update(urls, index);
        pageTitle ??= items[snapshot!.currentIndex!].title;
        if (changed) widget.onHistoryChanged?.call();
        if (back != canBack || forward != canForward || title != pageTitle) {
          widget.onChanged();
        }
      }
    } catch (_) {
      // Keep the last usable history snapshot while the WebView navigates.
    }
  }

  Future<void> navigate(Uri uri) async {
    try {
      await controller?.loadUrl(
        urlRequest: URLRequest(url: WebUri(uri.toString())),
      );
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to load this address.');
    }
  }

  Future<void> step(int delta) async {
    final browser = controller;
    if (browser == null || !widget.memory.canStep(delta)) return;
    try {
      if (liveHistory.canStep(delta)) {
        if (delta < 0) {
          await browser.goBack();
        } else {
          await browser.goForward();
        }
        return;
      }
      await dismissInline();
      if (!mounted) return;
      historyRequest++;
      widget.memory.restoreStep(delta);
      widget.onRestoreHistory(widget.memory.address);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Unable to restore this browser entry.');
      }
    }
  }

  Future<void> refresh() async {
    try {
      await controller?.reload();
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to refresh this page.');
    }
  }

  Future<void> playHere() async {
    if (canPlayHere) await chooseVideo(discovered.values.toList());
  }

  Future<bool> receiveVideo(List<dynamic> args) async {
    final page = current;
    if (!mounted || page == null) return false;
    final data = args.firstOrNull;
    if (data is Map && data['kind'] == 'lock-lost') {
      if (handoffToken != null && data['token'] == handoffToken) {
        unawaited(dismissInline(resume: true));
      }
      return false;
    }
    if (data is Map && data['kind'] == 'layout') {
      if (inlineAnchor != null &&
          data['anchor'] == inlineAnchor &&
          data['token'] == handoffToken) {
        _updateInlineBounds(BrowserVideoBounds.decode(data['bounds']));
      }
      return false;
    }
    if (data is! Map ||
        browserAddress(data['page'] is String ? data['page'] : '') != page) {
      return false;
    }
    final pointer = lastWebPointer;
    final canTakeOver =
        widget.visible &&
        !offering &&
        !dismissing &&
        handoffToken == null &&
        pointer != null &&
        DateTime.now().difference(pointer) <= const Duration(seconds: 8);
    if ((data['kind'] == 'offer' || data['kind'] == 'activate') &&
        !canTakeOver) {
      return false;
    }
    final message = BrowserVideoMessage.decode(args, page);
    if (message == null) return false;
    if (message.isActivation) {
      lastWebPointer = null;
      final videos = message.videos
          .where((video) => video.anchor != null)
          .toList();
      if (videos.isEmpty) {
        setState(
          () => error = message.isProtected
              ? 'This video uses the website player. Use the play button on the page.'
              : 'No playable source for this video yet. The webpage player was left alone.',
        );
        return false;
      }
      unawaited(
        chooseVideo(videos, framePath: message.framePath, alternatives: true),
      );
      return true;
    }
    if (!message.offer) {
      final previousCount = discovered.length;
      discovered
        ..clear()
        ..addEntries(message.videos.map((video) => MapEntry(video.uri, video)));
      if (discovered.length != previousCount) widget.onChanged();
      return false;
    }
    if (message.videos.isEmpty) return false;
    final first = message.videos.first;
    if (first.uri == restoredVideo || first.anchor == null) return false;
    lastWebPointer = null;
    unawaited(
      chooseVideo(
        message.videos.where((video) => video.anchor == first.anchor).toList(),
        alternatives: true,
      ),
    );
    return true;
  }

  Future<List<VideoDetails>> _pickerDetails(List<WebVideo> videos) async {
    try {
      final result = await controller
          ?.callAsyncJavaScript(
            functionBody:
                'return window.__p4playerReadVideoDetails?.(ids, sources);',
            arguments: {
              'ids': videos.take(100).map((v) => v.anchor).toList(),
              'sources': videos.take(100).map((v) => v.uri.toString()).toList(),
            },
          )
          .timeout(const Duration(milliseconds: 650));
      final payload = result?.value;
      return payload is List
          ? payload
                .take(100)
                .map((item) => VideoDetails.decode(item, fromPage: true))
                .toList(growable: false)
          : const [];
    } catch (_) {
      return const [];
    }
  }

  Future<bool> chooseVideo(
    List<WebVideo> videos, {
    List<String>? framePath,
    bool alternatives = false,
  }) async {
    if (offering || dismissing || handoffToken != null || videos.isEmpty) {
      return false;
    }
    offering = true;
    final epoch = navigation;
    String? token;
    var completed = false;
    try {
      final previewDetails = !alternatives && videos.length > 1
          ? await _pickerDetails(videos)
          : const <VideoDetails>[];
      if (!mounted || !widget.visible || epoch != navigation) return false;
      final chosen = alternatives || videos.length == 1
          ? videos.first
          : await showDialog<WebVideo>(
              context: context,
              barrierDismissible: true,
              builder: (_) => PrivateFavoriteRoute(
                access: widget.privateAccess,
                child: WebVideoPicker(videos: videos, details: previewDetails),
              ),
            );
      if (!mounted ||
          !widget.visible ||
          epoch != navigation ||
          chosen == null) {
        return false;
      }
      WebVideo video = chosen;
      final browser = controller;
      final anchor = chosen.anchor ?? discovered[chosen.uri]?.anchor;
      if (browser == null || anchor == null) {
        setState(
          () =>
              error = 'The video has no visible player area on this page yet.',
        );
        return false;
      }
      handoffSerial++;
      token = 'handoff-$epoch-$handoffSerial';
      setState(() {
        handoffToken = token;
        error = null;
      });
      widget.onChanged();
      var ready = false;
      final group = chosen.renditionGroup;
      final choices = alternatives
          ? videos.take(3).toList(growable: false)
          : [
              chosen,
              if (group != null)
                ...videos
                    .where(
                      (other) =>
                          other.uri != chosen.uri &&
                          other.renditionGroup == group &&
                          other.anchor == anchor,
                    )
                    .take(2),
            ];
      final eligible = choices
          .where(
            (candidate) =>
                candidate.anchor == null || candidate.anchor == anchor,
          )
          .toList(growable: false);
      for (final (index, candidate) in eligible.indexed) {
        if (!mounted ||
            !widget.visible ||
            epoch != navigation ||
            handoffToken != token) {
          return false;
        }
        setState(() {
          probeIndex = index + 1;
          probeCount = eligible.length;
        });
        if (await widget.onPrepare(candidate)) {
          video = candidate;
          ready = true;
          break;
        }
      }
      if (!ready) {
        if (mounted && handoffToken == token) {
          setState(
            () => error = 'No source produced a playable frame. The webpage player was left alone.',
          );
        }
        return false;
      }
      if (!mounted ||
          !widget.visible ||
          epoch != navigation ||
          handoffToken != token) {
        return false;
      }
      final result = await browser
          .callAsyncJavaScript(
            functionBody: 'return await window.__p4playerMount?.(anchor, token, framePath, source);',
            arguments: {
              'anchor': anchor,
              'token': token,
              'framePath': framePath,
              'source': video.uri.toString(),
            },
          )
          .timeout(const Duration(seconds: 5));
      if (!mounted ||
          !widget.visible ||
          epoch != navigation ||
          handoffToken != token) {
        return false;
      }
      final bounds = BrowserVideoBounds.decode(result?.value);
      if (bounds == null) {
        setState(
          () => error = 'Could not confirm the webpage player stopped. No second player was started.',
        );
        return false;
      }
      setState(() {
        error = null;
        inlineAnchor = anchor;
        inlineBounds = bounds;
        inlineUri = video.uri;
      });
      final payload = result?.value;
      final seconds = payload is Map ? payload['position'] : null;
      final position =
          seconds is num && seconds.isFinite && seconds > 0 && seconds < 864000
          ? Duration(milliseconds: (seconds * 1000).round())
          : Duration.zero;
      final details = VideoDetails.decode(
        payload is Map ? payload['details'] : null,
        fromPage: true,
      );
      await widget
          .onPlay(video, position, details)
          .timeout(const Duration(seconds: 6));
      if (handoffToken != token) return false;
      completed = true;
      return true;
    } catch (_) {
      if (mounted && handoffToken == token) {
        setState(() => error = 'Unable to finish the playback handoff.');
      }
      return false;
    } finally {
      if (!completed && token != null && handoffToken == token) {
        await dismissInline(resume: true);
      }
      offering = false;
    }
  }

  Future<void> dismissInline({bool restore = true, bool resume = false}) async {
    final token = handoffToken;
    if (token == null) return;
    dismissing = true;
    handoffToken = null;
    _inlineDockTimer?.cancel();
    _inlineDockTimer = null;
    _inlineDocked = false;
    if (inlineUri != null && restore) restoredVideo = inlineUri;
    if (mounted) {
      setState(() {
        inlineAnchor = null;
        inlineBounds = null;
        inlineUri = null;
      });
    }
    widget.onChanged();
    var stopped = false;
    try {
      await widget.onStop().timeout(const Duration(seconds: 3));
      stopped = true;
    } catch (_) {
      // Restore the website controls even when the decoder stalls, but don't
      // start the website again unless native playback confirmed it stopped.
    } finally {
      if (restore) await restorePagePlayer(token, resume: resume && stopped);
      dismissing = false;
      if (mounted) widget.onChanged();
    }
  }

  Future<void> restorePagePlayer(String token, {required bool resume}) async {
    try {
      await controller
          ?.evaluateJavascript(
            source: 'window.__p4playerUnmount?.(${jsonEncode(token)}, $resume)',
          )
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Old documents disappear during navigation.
    }
  }

  Widget browserViewport() => LayoutBuilder(
    builder: (context, space) {
      final bounds = inlineBounds;
      final inline = inlineAnchor != null;
      final full = widget.fullscreen && inline;
      final dockWidth = (space.maxWidth * .52).clamp(220.0, 420.0).toDouble();
      final dockHeight = (dockWidth * 9 / 16)
          .clamp(0.0, space.maxHeight * .46)
          .toDouble();
      final dock = Rect.fromLTWH(
        (space.maxWidth - dockWidth - 12).clamp(0.0, space.maxWidth).toDouble(),
        (space.maxHeight - dockHeight - 12)
            .clamp(0.0, space.maxHeight)
            .toDouble(),
        dockWidth.clamp(0.0, space.maxWidth).toDouble(),
        dockHeight,
      );
      final rect = _inlineDocked || bounds == null
          ? dock
          : Rect.fromLTWH(
              bounds.x * space.maxWidth / bounds.viewportWidth,
              bounds.y * space.maxHeight / bounds.viewportHeight,
              bounds.width * space.maxWidth / bounds.viewportWidth,
              bounds.height * space.maxHeight / bounds.viewportHeight,
            );
      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: full,
              child: Listener(
                onPointerDown: (event) {
                  if (event.buttons == kPrimaryButton) {
                    lastWebPointer = DateTime.now();
                  }
                },
                child: browser(),
              ),
            ),
            if (inline)
              Positioned.fromRect(
                rect: full
                    ? Offset.zero & Size(space.maxWidth, space.maxHeight)
                    : rect,
                child: Stack(
                  key: const ValueKey('inline-browser-player'),
                  fit: StackFit.expand,
                  children: [
                    widget.inlinePlayer,
                    if (!full)
                      Positioned(
                        top: 8,
                        left: 8,
                        child: IgnorePointer(
                          key: _inlineDocked
                              ? const ValueKey('inline-browser-dock-label')
                              : null,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              color: Color(0xcc111418),
                              borderRadius: BorderRadius.all(
                                Radius.circular(4),
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Text(
                                _inlineDocked
                                    ? 'P4Player · Floating'
                                    : 'P4Player',
                                style: const TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (!full)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: actionIcon(
                          system.FluentIcons.dismiss_16_regular,
                          'Restore webpage player',
                          () => unawaited(dismissInline()),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );

  Future<void> setPageVisibility(bool visible) async {
    try {
      await controller?.evaluateJavascript(
        source:
            "window.dispatchEvent(new Event('p4playerPageVisibility-$visible'));",
      );
    } catch (_) {
      // The previous document may already be gone.
    }
  }

  Future<void> rescanPage(InAppWebViewController browser) async {
    try {
      await browser.evaluateJavascript(source: browserVideoScript);
    } catch (_) {
      // The document may have been replaced before late injection.
    }
  }

  Widget browser() => InAppWebView(
    webViewEnvironment: environment,
    initialUrlRequest: URLRequest(url: WebUri(initialAddress.toString())),
    initialSettings: InAppWebViewSettings(
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: false,
      allowFileAccess: false,
      allowContentAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      mediaPlaybackRequiresUserGesture: true,
      allowsInlineMediaPlayback: true,
      useShouldOverrideUrlLoading: true,
      supportMultipleWindows: false,
      useHybridComposition: false,
      isInspectable: false,
    ),
    initialUserScripts: UnmodifiableListView([
      UserScript(
        groupName: 'p4player-inline-media',
        source: browserVideoScript,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        forMainFrameOnly: false,
      ),
    ]),
    onWebViewCreated: (browser) {
      controller = browser;
      browser.addJavaScriptHandler(
        handlerName: browserVideoHandler,
        callback: receiveVideo,
      );
      widget.onChanged();
    },
    shouldOverrideUrlLoading: (_, action) async {
      if (action.isForMainFrame == false) return NavigationActionPolicy.ALLOW;
      final uri = action.request.url?.toString() ?? '';
      return uri == 'about:blank' || browserAddress(uri) != null
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL;
    },
    onLoadStart: (_, url) {
      final destination = browserAddress(url?.toString() ?? '');
      if (!mounted || destination == null) return;
      loadDestination = destination.removeFragment();
      loadFinished = false;
      resetPageVideos(restore: false);
      setState(() {
        failedAddress = null;
        loadNoticeDismissed = false;
        pageTitle = null;
        error = null;
        _progress.value = 0;
      });
      updateAddress(url);
    },
    onLoadStop: (browser, url) async {
      if (!mounted) return;
      final address = browserAddress(url?.toString() ?? '')?.removeFragment();
      if (address != null) {
        loadFinished = true;
        // WebView2 signals this only on a successful navigation. On Android,
        // onPageFinished may also follow an error for the same document.
        if (failedAddress != null &&
            (Platform.isWindows || failedAddress != address)) {
          setState(() => failedAddress = null);
        }
      }
      _progress.value = 100;
      updateAddress(url, record: failedAddress == null);
      unawaited(_capturePageTitle(browser));
      if (!widget.visible) unawaited(setPageVisibility(false));
      final saved = restoreScroll;
      restoreScroll = null;
      if (saved != null && current == initialAddress) {
        try {
          await browser.scrollTo(x: saved.dx.round(), y: saved.dy.round());
        } catch (_) {
          // The page can replace its document before scroll is restored.
        }
      }
      if (mounted) await rescanPage(browser);
    },
    onUpdateVisitedHistory: (browser, url, _) {
      if (!mounted) return;
      final next = browserAddress(url?.toString() ?? '');
      final changed = next != current;
      if (changed) resetPageVideos(restore: true);
      updateAddress(url, record: failedAddress == null);
      if (changed && next != null) {
        unawaited(rescanPage(browser));
      }
    },
    onTitleChanged: (_, title) => _updatePageTitle(title),
    onScrollChanged: (_, x, y) {
      final address = current;
      if (mounted && address != null && restoreScroll == null) {
        widget.memory.setScroll(address, Offset(x.toDouble(), y.toDouble()));
      }
    },
    onProgressChanged: (_, value) {
      if (mounted) _progress.value = value;
    },
    onReceivedError: (_, request, errorInfo) {
      if (!mounted ||
          request.isForMainFrame != true ||
          loadFinished ||
          errorInfo.type == WebResourceErrorType.CANCELLED ||
          errorInfo.description == 'net::ERR_ABORTED') {
        return;
      }
      final address = browserAddress(request.url.toString())?.removeFragment();
      if (address == null ||
          address == failedAddress ||
          (address != loadDestination &&
              address != current?.removeFragment())) {
        return;
      }
      _progress.value = 100;
      setState(() => failedAddress = address);
    },
  );

  bool get showLoadNotice => failedAddress != null && !loadNoticeDismissed;

  @override
  Widget build(BuildContext context) {
    final openingVideo = handoffToken != null && inlineAnchor == null;
    final openingBrowser =
        !ready && error == null && MediaQuery.disableAnimationsOf(context);
    final noticeError = showLoadNotice ? _pageLoadError : error;
    return ColoredBox(
      color: AppPalette.of(context).background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (ready)
            browserViewport()
          else if (error == null && !openingBrowser)
            const Center(child: ProgressRing()),
          if (!widget.fullscreen)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: ValueListenableBuilder<int>(
                  valueListenable: _progress,
                  builder: (context, value, _) {
                    if (value >= 100) return const SizedBox.shrink();
                    return KeyedSubtree(
                      key: const ValueKey('browser-load-progress'),
                      child: MediaQuery.disableAnimationsOf(context)
                          ? FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: value.clamp(0, 100) / 100,
                              child: SizedBox(
                                height: 2,
                                child: ColoredBox(
                                  color: AppPalette.of(context).accent,
                                ),
                              ),
                            )
                          : ProgressBar(value: value.toDouble()),
                    );
                  },
                ),
              ),
            ),
          if (!widget.fullscreen &&
              (noticeError != null || openingVideo || openingBrowser))
            Positioned(
              top: 8,
              left: 8,
              right: 8,
              child: BrowserNotice(
                key: const ValueKey('browser-notice'),
                message:
                    noticeError ??
                    (openingVideo
                        ? probeCount > 1
                              ? 'Opening in P4Player ($probeIndex/$probeCount)...'
                              : 'Opening in P4Player...'
                        : 'Opening browser...'),
                isError: noticeError != null,
                actionLabel: noticeError != null
                    ? 'Dismiss notice'
                    : openingVideo
                    ? 'Cancel opening'
                    : null,
                onAction: noticeError != null
                    ? ready
                          ? () => setState(() {
                              if (showLoadNotice) {
                                loadNoticeDismissed = true;
                              } else {
                                error = null;
                              }
                            })
                          : null
                    : openingVideo
                    ? () => unawaited(dismissInline(resume: true))
                    : null,
              ),
            ),
        ],
      ),
    );
  }
}

class BrowserHistoryDialog extends StatefulWidget {
  const BrowserHistoryDialog({super.key, required this.history});

  final BrowserHistory history;

  @override
  State<BrowserHistoryDialog> createState() => _BrowserHistoryDialogState();
}

class _BrowserHistoryDialogState extends State<BrowserHistoryDialog> {
  @override
  Widget build(BuildContext context) {
    final visits = widget.history.visits;
    return ContentDialog(
      title: const Text('Browser history'),
      content: visits.isEmpty
          ? const Text('No pages visited.')
          : ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: visits.length,
                itemBuilder: (context, index) {
                  final uri = visits[index];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Button(
                      onPressed: () => Navigator.of(context).pop(uri),
                      child: Text(
                        uri.toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  );
                },
              ),
            ),
      actions: [
        Button(
          onPressed: visits.isEmpty
              ? null
              : () => setState(widget.history.clear),
          child: const Text('Clear history'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
