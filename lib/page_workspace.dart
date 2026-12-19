import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'app_settings.dart';
import 'browser_history.dart';
import 'browser_page_memory.dart';
import 'embedded_browser.dart';
import 'favorites.dart';
import 'favorites_panel.dart';
import 'private_favorite_auth.dart';
import 'app_theme.dart';
import 'app_text_size.dart';
import 'player_screen.dart';
import 'settings_page.dart';
import 'server_connection/connection_protocol.dart';
import 'server_connection/connection_storage.dart';
import 'server_connection/favorite_sync.dart';
import 'server_connection/server_connection.dart';
import 'server_connection/sync_records.dart';
import 'web_video_resolver.dart';
import 'windows_window_chrome.dart';
import 'workspace_address_bar.dart';
import 'workspace_navigation.dart';
import 'workspace_residency.dart';
import 'workspace_session.dart';
import 'workspace_start_page.dart';
import 'workspace_tab_chrome.dart';
import 'video_details.dart';

final _privateFavoritesAddress = Uri.parse('p4p://private-favorites');
final _videoAddress = Uri.parse('p4p://video');

bool _internal(Uri uri, Uri route) =>
    uri.scheme == route.scheme &&
    uri.host == route.host &&
    uri.port == route.port &&
    (uri.path.isEmpty || uri.path == '/');

Uri _streamAddress(Uri source) =>
    _videoAddress.replace(queryParameters: {'source': source.toString()});

Uri? _streamSource(Uri uri) =>
    browserAddress(uri.queryParameters['source'] ?? '');

String _videoName(Uri uri) => uri.pathSegments.lastOrNull ?? uri.host;

class _BrowserMemo {
  _BrowserMemo(this.web);
  final BrowserPageMemory web;
  final bookmark = PlaybackBookmark();

  GlobalObjectKey<EmbeddedBrowserState> get key =>
      GlobalObjectKey(web.viewIdentity);
}

class PageWorkspace extends StatefulWidget {
  const PageWorkspace({
    super.key,
    required this.settings,
    this.desktopWindow,
    this.initialAddress,
    this.serverProtocol,
    this.serverStorage,
    this.authenticatePrivate,
  });

  final AppSettings settings;
  final Window? desktopWindow;
  final String? initialAddress;
  final ConnectionProtocol? serverProtocol;
  final ConnectionStorage? serverStorage;
  final Future<PrivateFavoriteVerification> Function()? authenticatePrivate;

  @override
  State<PageWorkspace> createState() => _PageWorkspaceState();
}

class _PageWorkspaceState extends State<PageWorkspace> {
  late final favorites = FavoriteStore(widget.settings.preferences);
  late final connection = ServerConnection(
    favorites,
    protocol: widget.serverProtocol,
    storage: widget.serverStorage ?? MemoryConnectionStorage(),
  );
  late final history = BrowserHistory(widget.settings.preferences);
  final addressFocus = FocusNode();
  final rootFocus = FocusNode();
  late final WorkspaceNavigation nav;
  late final WorkspaceSession session;
  late final AppLifecycleListener lifecycle;
  late final WorkspaceResidency residency;
  final _privateAccess = ValueNotifier(false);
  bool _unlocking = false;
  bool get _privateUnlocked => _privateAccess.value;
  int _privateEpoch = 0;
  Completer<void>? _privateForeground;
  ListenerId? _privateWindowListener;
  var tabsOpen = false, _browserUpdatePending = false;

  bool get mobile => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    unawaited(connection.ready);
    final initial = widget.initialAddress == null
        ? null
        : workspaceAddress(widget.initialAddress!);
    session = WorkspaceSession(widget.settings.preferences);
    nav = session.restore(
      PageRegistry(
        [
          PageDefinition(
            matches: (uri) => _internal(uri, homeAddress),
            title: (_) => 'Start',
            build: (_, _) => WorkspaceStartPage(
              onOpenFile: _pickFile,
              onEnterAddress: () => addressFocus.requestFocus(),
              onFavorites: _openFavorites,
              onSettings: _openSettings,
            ),
          ),
          PageDefinition(
            matches: (uri) => _internal(uri, settingsAddress),
            title: (_) => 'Settings',
            build: (_, _) =>
                SettingsPage(settings: widget.settings, connection: connection),
          ),
          PageDefinition(
            matches: (uri) => _internal(uri, favoritesAddress),
            title: (_) => 'Favorites',
            build: (_, _) => ListenableBuilder(
              listenable: connection,
              builder: (_, _) => FavoritesPanel(
                items: connection.items,
                onOpen: _openFavorite,
                onRemove: connection.removeFavorite,
                server: connection,
                onOpenRemote: _openRemoteFavorite,
                onPrivacy: () => unawaited(_openPrivateFavorites()),
                onMove: (video) =>
                    unawaited(connection.setPrivate(video, true)),
                onOpenWebPage: (uri) {
                  addressFocus.unfocus();
                  nav.newTab(uri);
                },
              ),
            ),
          ),
          PageDefinition(
            matches: (uri) => _internal(uri, _privateFavoritesAddress),
            title: (_) => 'Private favorites',
            build: (entry, _) => entry.isPrivate && _privateUnlocked
                ? ListenableBuilder(
                    listenable: connection,
                    builder: (_, _) => FavoritesPanel(
                      isPrivate: true,
                      items: connection.privateItems,
                      onOpen: (video) => _openFavorite(video, isPrivate: true),
                      server: connection,
                      onOpenRemote: (video) => unawaited(
                        _openRemote(
                          video.videoId,
                          fallback: video,
                          isPrivate: true,
                        ),
                      ),
                      privateAccess: _privateAccess,
                      onRemove: connection.removeFavorite,
                      onPrivacy: _lockPrivateFavorites,
                      onMove: (video) =>
                          unawaited(connection.setPrivate(video, false)),
                      onOpenWebPage: (uri) {
                        if (!_privateUnlocked || !nav.active.isPrivate) return;
                        addressFocus.unfocus();
                        nav.open(uri);
                      },
                    ),
                  )
                : Center(
                    child: Button(
                      onPressed: () => unawaited(_openPrivateFavorites()),
                      child: const Text('Unlock private favorites'),
                    ),
                  ),
          ),
          PageDefinition(
            matches: (uri) =>
                uri.scheme == 'file' || _internal(uri, _videoAddress),
            title: (uri) => _videoName(_streamSource(uri) ?? uri),
            build: _media,
            retainsResources: true,
          ),
          PageDefinition(
            matches: (uri) => browserAddress(uri.toString()) != null,
            title: (uri) => uri.host,
            build: _web,
            retainsResources: true,
          ),
        ],
        PageDefinition(
          matches: (_) => true,
          title: (_) => 'Unknown page',
          build: (entry, _) => Center(
            child: Text(
              'No page handler is registered for ${entry.address.scheme}://.',
            ),
          ),
        ),
      ),
      initial: initial == null ? null : _preferDirectVideo(initial),
    );
    residency = WorkspaceResidency(() {
      if (mounted) setState(() {});
    })..update(nav.active.page, nav.entries);
    nav.addListener(_navigationChanged);
    _privateWindowListener = widget.desktopWindow?.addListener((event) {
      if (event is WindowMinimizedEvent) {
        _lockPrivateFavorites();
      } else if (event is WindowBlurredEvent &&
          _privateUnlocked &&
          !_ownsPrivateForeground) {
        _lockPrivateFavorites();
      }
    });
    lifecycle = AppLifecycleListener(
      onInactive: () {
        if (!mobile && !_unlocking && !_ownsPrivateForeground) {
          _lockPrivateFavorites();
        }
        unawaited(session.flush());
      },
      onResume: _finishPrivateForegroundWait,
      onHide: _backgrounded,
      onPause: _backgrounded,
      onExitRequested: () async {
        await session.flush().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        return AppExitResponse.exit;
      },
    );
    if (initial != null) unawaited(session.flush());
  }

  @override
  void dispose() {
    lifecycle.dispose();
    if (_privateWindowListener case final listener?) {
      widget.desktopWindow?.removeListener(listener);
    }
    _finishPrivateForegroundWait();
    _privateAccess.dispose();
    unawaited(session.flush());
    nav.removeListener(_navigationChanged);
    nav.dispose();
    residency.dispose();
    connection.dispose();
    addressFocus.dispose();
    rootFocus.dispose();
    super.dispose();
  }

  void _navigationChanged() {
    unawaited(session.flush());
    setState(() {
      residency.update(nav.active.page, nav.entries);
    });
  }

  Uri _preferDirectVideo(Uri uri) =>
      browserAddress(uri.toString()) != null && hasVideoFileExtension(uri)
      ? _streamAddress(uri)
      : uri;

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.video);
      final item = files.firstOrNull;
      if (!mounted || item?.path == null) return;
      final uri = workspaceAddress(item!.path!);
      if (uri == null || uri.scheme != 'file') {
        throw const FormatException('File picker did not return a local path.');
      }
      addressFocus.unfocus();
      nav.open(uri, title: item.name);
    } catch (_) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => ContentDialog(
          title: const Text('Unable to open a local video'),
          actions: [
            Button(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  void _openFavorite(VideoRecord video, {bool isPrivate = false}) {
    if (isPrivate && (!_privateUnlocked || !nav.active.isPrivate)) return;
    if (serverVideoId(video.source) case final id?) {
      unawaited(_openRemote(id, isPrivate: isPrivate));
      return;
    }
    final uri = workspaceAddress(video.source);
    if (uri == null) return;
    final referer = video.page;
    final address = browserAddress(uri.toString()) == null
        ? uri
        : _streamAddress(uri);
    nav.open(address, title: video.title, referer: referer);
  }

  void _openRemoteFavorite(RemoteFavorite video) {
    unawaited(_openRemote(video.videoId, fallback: video));
  }

  Future<void> _openRemote(
    String id, {
    RemoteFavorite? fallback,
    bool isPrivate = false,
  }) async {
    final epoch = _privateEpoch;
    final previous = nav.active.page;
    RemoteFavorite? item;
    try {
      item = await connection.details(id, private: isPrivate) ?? fallback;
    } catch (_) {
      item = fallback;
    }
    if (!mounted || !identical(nav.active.page, previous)) return;
    if (isPrivate && (!_privateUnlocked || epoch != _privateEpoch)) return;
    if (item != null && !connection.canShowFavorite(item, private: isPrivate)) {
      return;
    }
    final page = item?.sourcePage;
    final source = item?.openUri ?? page;
    if (source == null) {
      if (isPrivate) return;
      await showDialog<void>(
        context: context,
        builder: (context) => ContentDialog(
          title: const Text('No playback link available'),
          content: const Text(
            'The server has metadata but no shareable playback link for this video.',
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    final address = item?.openKind == 'direct_media'
        ? _streamAddress(source)
        : source;
    addressFocus.unfocus();
    nav.open(
      address,
      title: item?.title,
      referer: page,
      favoriteId: item?.videoId,
    );
  }

  EmbeddedBrowserState? _browser(PageEntry entry) {
    final memo = entry.memo;
    return memo is _BrowserMemo ? memo.key.currentState : null;
  }

  bool _submit(String text) {
    final input = workspaceAddress(text);
    if (input == null) return false;
    final address = _preferDirectVideo(input);
    final entry = nav.active.page;
    if (entry.address == address) return true;
    final browser = _browser(entry);
    if (browser?.canReload == true &&
        browserAddress(address.toString()) != null) {
      nav.discardForward();
      unawaited(browser!.navigate(address));
    } else {
      nav.open(address);
    }
    return true;
  }

  void _step(int delta) {
    addressFocus.unfocus();
    final browser = _browser(nav.active.page);
    if (browser != null && (delta < 0 ? browser.canBack : browser.canForward)) {
      unawaited(browser.step(delta));
      return;
    }
    nav.step(delta);
  }

  Future<void> _showHistory() async {
    final uri = await showDialog<Uri>(
      context: context,
      builder: (_) => BrowserHistoryDialog(history: history),
    );
    if (mounted && uri != null) _submit(uri.toString());
  }

  void _home() {
    addressFocus.unfocus();
    nav.open(homeAddress);
  }

  void _openSettings() {
    addressFocus.unfocus();
    nav.openInternal(settingsAddress);
  }

  void _openFavorites() {
    addressFocus.unfocus();
    nav.openInternal(favoritesAddress);
  }

  Future<void> _openPrivateFavorites() async {
    if (_unlocking) return;
    if (_privateUnlocked) {
      final current = nav.tabs.where((tab) => tab.isPrivate).firstOrNull;
      if (current != null) {
        _select(current);
        return;
      }
    }
    _unlocking = true;
    final epoch = _privateEpoch;
    try {
      final authenticate =
          widget.authenticatePrivate ?? authenticatePrivateFavorites;
      final result = await authenticate();
      if (!mounted || epoch != _privateEpoch) return;
      if (result != PrivateFavoriteVerification.verified) {
        _showUnlockUnavailable(result);
        return;
      }
      if (!await _waitForPrivateForeground(epoch)) {
        if (mounted && epoch == _privateEpoch) {
          _showUnlockUnavailable(PrivateFavoriteVerification.focusLost);
        }
        return;
      }
      await setPrivateFavoritesPreviewProtected(true);
      if (!_canRevealPrivate(epoch)) {
        await _clearPreviewGuard();
        return;
      }
      _privateAccess.value = true;
      addressFocus.unfocus();
      nav.newPrivateTab(_privateFavoritesAddress);
    } on PlatformException {
      _showUnlockUnavailable();
    } on MissingPluginException {
      _showUnlockUnavailable();
    } finally {
      _unlocking = false;
    }
  }

  bool get _ownsPrivateForeground {
    // The top-level Win32 window is authoritative on desktop. Flutter's child
    // view can stay inactive after the separate Windows Hello window closes.
    final window = widget.desktopWindow;
    return window != null
        ? window.isFocused && !window.isMinimized
        : WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  bool _canRevealPrivate(int epoch) =>
      mounted && _privateEpoch == epoch && _ownsPrivateForeground;

  Future<bool> _waitForPrivateForeground(int epoch) async {
    if (_canRevealPrivate(epoch)) return true;
    if (widget.desktopWindow case final window?) {
      final deadline = Stopwatch()..start();
      while (mounted &&
          epoch == _privateEpoch &&
          !window.isMinimized &&
          deadline.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (_canRevealPrivate(epoch)) return true;
      }
      return false;
    }
    if (!mounted ||
        epoch != _privateEpoch ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.inactive) {
      return false;
    }
    // Windows Hello may deliver its result while the OS sheet still owns focus.
    // Wait for that focus handoff, but never reveal after a full background.
    final wait = _privateForeground = Completer<void>();
    try {
      await wait.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      return _canRevealPrivate(epoch);
    } finally {
      if (identical(_privateForeground, wait)) _privateForeground = null;
    }
  }

  void _finishPrivateForegroundWait() {
    final wait = _privateForeground;
    if (wait != null && !wait.isCompleted) wait.complete();
  }

  void _showUnlockUnavailable([
    PrivateFavoriteVerification result = PrivateFavoriteVerification.failed,
  ]) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!mounted ||
        (!_ownsPrivateForeground &&
            lifecycle != AppLifecycleState.resumed &&
            lifecycle != AppLifecycleState.inactive)) {
      return;
    }
    final windows = defaultTargetPlatform == TargetPlatform.windows;
    final message = switch (result) {
      PrivateFavoriteVerification.unavailable =>
        windows
            ? 'Windows Hello is not available for this account. Set up a PIN under Windows Settings → Accounts → Sign-in options, then try again.'
            : 'Device verification is unavailable. Set up a screen lock in Android settings, then try again.',
      PrivateFavoriteVerification.focusLost => 'Verification finished, but P4Player did not regain focus. Click the P4Player window and try again.',
      PrivateFavoriteVerification.tryAgain => 'Device verification is temporarily unavailable. Try again in a moment.',
      PrivateFavoriteVerification.incomplete =>
        'Verification was not completed. Your private favorites remain locked.',
      _ =>
        windows
            ? 'Windows Hello could not verify you. Check your Windows sign-in options and try again.'
            : 'Device verification failed. Check your screen lock and try again.',
    };
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => ContentDialog(
          title: const Text('Private favorites are locked'),
          content: Text(message),
          actions: [
            Button(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _clearPreviewGuard() async {
    try {
      await setPrivateFavoritesPreviewProtected(false);
    } on PlatformException {
      // If the platform cannot clear the guard, leave previews protected.
    } on MissingPluginException {
      // No platform guard is installed.
    }
  }

  void _backgrounded() {
    // The native authentication sheet may temporarily make Flutter inactive.
    // Once content is visible, the background always locks it.
    if (!_ownsPrivateForeground &&
        (!_unlocking || _privateUnlocked || _privateForeground != null)) {
      _lockPrivateFavorites();
      _finishPrivateForegroundWait();
    }
    unawaited(session.flush());
  }

  void _lockPrivateFavorites() {
    _privateEpoch++;
    if (!_privateUnlocked) return;
    _privateAccess.value = false;
    addressFocus.unfocus();
    tabsOpen = false;
    nav.closePrivateTabs();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_privateUnlocked && !_unlocking) {
        unawaited(_clearPreviewGuard());
      }
    });
  }

  void _closeOverlay() {
    if (tabsOpen) setState(() => tabsOpen = false);
  }

  void _newTab() {
    _closeOverlay();
    addressFocus.unfocus();
    nav.newTab();
    if (!mobile) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) addressFocus.requestFocus();
      });
    }
  }

  void _select(WorkspaceTab tab) {
    _closeOverlay();
    addressFocus.unfocus();
    nav.activate(tab);
  }

  void _close(WorkspaceTab tab) {
    if (tab == nav.active) addressFocus.unfocus();
    nav.close(tab);
    if (tab.isPrivate && !nav.tabs.any((tab) => tab.isPrivate)) {
      _lockPrivateFavorites();
    }
  }

  void _toggleOverlay() {
    addressFocus.unfocus();
    setState(() => tabsOpen = !tabsOpen);
  }

  GlobalObjectKey<PagePlaybackState> _playbackKey(PageEntry entry) =>
      GlobalObjectKey(entry);

  void _fullscreenChanged(PageEntry entry, bool value) {
    if (mounted && entry.fullscreen != value) {
      setState(() {
        tabsOpen = false;
        entry.fullscreen = value;
      });
    }
  }

  Widget _media(PageEntry entry, bool active) {
    final uri = entry.address.scheme == 'file'
        ? entry.address
        : _streamSource(entry.address);
    if (uri == null) {
      return const Center(child: Text('No valid video address was provided.'));
    }
    final bookmark = (entry.memo ??= PlaybackBookmark()) as PlaybackBookmark;
    return PagePlayback(
      key: _playbackKey(entry),
      appSettings: widget.settings,
      desktopWindow: widget.desktopWindow,
      active: active,
      favorites: favorites,
      showFavoriteControl: !entry.isPrivate,
      serverConnection: connection,
      openedFavoriteId: entry.favoriteId,
      onFavoriteSourceFailed: entry.favoriteId != null && entry.referer != null
          ? () => nav.replaceCurrent(entry, entry.referer!, title: entry.title)
          : null,
      bookmark: bookmark,
      onFullscreen: (value) => _fullscreenChanged(entry, value),
      media: WebVideo(uri, title: entry.title, page: entry.referer),
      autoplay: !entry.restored,
    );
  }

  void _browserChanged(PageEntry entry, _BrowserMemo memo) {
    final state = memo.key.currentState;
    if (state == null || !mounted) return;
    if (state.current case final uri?) {
      final title = state.pageTitle?.trim();
      final nextTitle = title == null || title.isEmpty
          ? (entry.address == uri ? entry.title : uri.host)
          : title;
      if (entry.address != uri || entry.title != nextTitle) {
        entry
          ..address = uri
          ..title = nextTitle;
        session.historyChanged();
        _refreshBrowserChrome();
        return;
      }
    }
    if (identical(nav.active.page, entry)) _refreshBrowserChrome();
  }

  void _refreshBrowserChrome() {
    if (_browserUpdatePending) return;
    _browserUpdatePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _browserUpdatePending = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Widget _web(PageEntry entry, bool active) {
    final web = entry.browserMemory ??= BrowserPageMemory(entry.address);
    final memo = (entry.memo ??= _BrowserMemo(web)) as _BrowserMemo;
    return PagePlayback(
      key: _playbackKey(entry),
      appSettings: widget.settings,
      desktopWindow: widget.desktopWindow,
      active: active,
      favorites: favorites,
      showFavoriteControl: !entry.isPrivate,
      serverConnection: connection,
      openedFavoriteId: entry.favoriteId,
      isOnlyWebVideo: (video) =>
          memo.key.currentState?.isOnlyKnownVideo(video) == true,
      bookmark: memo.bookmark,
      onFullscreen: (value) => _fullscreenChanged(entry, value),
      onRefreshWebPage: () {
        final browser = memo.key.currentState;
        if (browser != null) unawaited(browser.refresh());
      },
      host: (player, prepare, play, stop) => EmbeddedBrowser(
        key: memo.key,
        history: history,
        recordVisits: !entry.isPrivate,
        privateAccess: entry.isPrivate ? _privateAccess : null,
        memory: memo.web,
        visible: active,
        onChanged: () => _browserChanged(entry, memo),
        onHistoryChanged: session.historyChanged,
        onRestoreHistory: (address) {
          setState(() {
            entry.address = address;
            entry.title = history.titleFor(address) ?? address.host;
          });
          unawaited(session.flush());
        },
        onPrepare: prepare,
        onPlay: play,
        onStop: stop,
        inlinePlayer: player,
        fullscreen: entry.fullscreen,
      ),
    );
  }

  KeyEventResult _keyboard(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (tabsOpen && key == LogicalKeyboardKey.escape) {
      _closeOverlay();
      return KeyEventResult.handled;
    }
    if (mobile || nav.active.page.fullscreen) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed && !keyboard.isAltPressed) {
      if (key == LogicalKeyboardKey.keyL) {
        addressFocus.requestFocus();
      } else if (key == LogicalKeyboardKey.keyT) {
        _newTab();
      } else if (key == LogicalKeyboardKey.keyW) {
        _close(nav.active);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed) {
      if (key == LogicalKeyboardKey.arrowLeft) {
        _step(-1);
      } else if (key == LogicalKeyboardKey.arrowRight) {
        _step(1);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final entry = nav.active.page;
    final browser = _browser(entry);
    final full = entry.fullscreen;
    final isMobile = mobile;
    final canBack = nav.active.canBack || browser?.canBack == true;
    final canForward = nav.active.canForward || browser?.canForward == true;

    final viewport = Stack(
      fit: StackFit.expand,
      children: [
        for (final page in residency.pages)
          Offstage(
            key: ObjectKey(page),
            offstage: page != entry,
            child: TickerMode(
              enabled: page == entry,
              child: ExcludeFocus(
                excluding: page != entry,
                child: page.definition.build(page, page == entry),
              ),
            ),
          ),
      ],
    );
    final tabList = TabListPanel(
      navigation: nav,
      onNew: _newTab,
      mobile: isMobile,
      onSelect: _select,
      onClose: _close,
    );
    final desktopTabs = DesktopTabStrip(
      navigation: nav,
      onNew: _newTab,
      onSelect: _select,
      onClose: _close,
      onList: _toggleOverlay,
      dragArea: widget.desktopWindow == null
          ? null
          : DragToMoveArea(
              window: widget.desktopWindow!,
              child: const SizedBox.expand(key: ValueKey('window-drag-area')),
            ),
    );

    Widget body = ColoredBox(
      color: AppPalette.of(context).background,
      child: SafeArea(
        left: !full,
        right: !full,
        top: !full,
        bottom: !full,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!isMobile && widget.desktopWindow == null && !full)
              SizedBox(
                height: compactDesktopChromeHeight(context),
                child: desktopTabs,
              ),
            if (!full)
              AppTextSize(
                compact: false,
                child: WorkspaceAddressBar(
                  address: entry.address,
                  title: entry.title,
                  owner: entry,
                  focus: addressFocus,
                  history: history,
                  onSubmit: _submit,
                  mobile: isMobile,
                  onOpenFile: _pickFile,
                  onHome: _home,
                  onSettings: _openSettings,
                  onFavorites: _openFavorites,
                  onHistory: _showHistory,
                  onBack: canBack ? () => _step(-1) : null,
                  onForward: canForward ? () => _step(1) : null,
                  onRefresh: browser?.canReload == true
                      ? browser!.refresh
                      : null,
                  onPlayHere: browser?.canPlayHere == true
                      ? browser!.playHere
                      : null,
                  videoCount: entry.memo is _BrowserMemo
                      ? browser?.discovered.length ?? 0
                      : null,
                ),
              ),
            Expanded(
              key: const ValueKey('workspace-viewport'),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  viewport,
                  if (tabsOpen && !full)
                    Positioned.fill(
                      child: GestureDetector(
                        onTap: _closeOverlay,
                        child: const ColoredBox(color: Color(0x88000000)),
                      ),
                    ),
                  if (tabsOpen && !full)
                    LayoutBuilder(
                      builder: (context, size) => Align(
                        alignment: isMobile
                            ? Alignment.bottomCenter
                            : Alignment.topRight,
                        child: Padding(
                          padding: isMobile
                              ? EdgeInsets.zero
                              : const EdgeInsets.all(8),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: isMobile ? size.maxWidth : 440,
                              maxHeight: (size.maxHeight - (isMobile ? 0 : 16))
                                  .clamp(0.0, 520.0),
                            ),
                            child: tabList,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (isMobile && !full)
              MobileWorkspaceBar(
                onBack: canBack ? () => _step(-1) : null,
                onForward: canForward ? () => _step(1) : null,
                onTabs: _toggleOverlay,
                onHome: _home,
                onSettings: _openSettings,
                count: nav.tabs.length,
                showingTabs: tabsOpen,
              ),
          ],
        ),
      ),
    );
    if (widget.desktopWindow case final window?) {
      body = WindowsWindowChrome(
        window: window,
        header: desktopTabs,
        child: body,
      );
    }

    return PopScope(
      canPop:
          !isMobile || !(full || tabsOpen || canBack || nav.tabs.length > 1),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (tabsOpen) {
          _closeOverlay();
        } else if (full) {
          unawaited(_playbackKey(entry).currentState?.toggleFullscreen());
        } else if (canBack) {
          _step(-1);
        } else if (nav.tabs.length > 1) {
          _close(nav.active);
        }
      },
      child: Focus(
        focusNode: rootFocus,
        autofocus: true,
        onKeyEvent: _keyboard,
        child: body,
      ),
    );
  }
}
