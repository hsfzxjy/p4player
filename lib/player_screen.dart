import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'controls.dart';
import 'dialogs.dart';
import 'favorites.dart';
import 'favorites_panel.dart';
import 'playback_view.dart';
import 'player_chrome.dart';

class PlayerHome extends StatefulWidget {
  const PlayerHome({super.key, required this.preferences, this.initialSource});
  final SharedPreferences preferences;
  final String? initialSource;

  @override
  State<PlayerHome> createState() => _PlayerHomeState();
}

class _PlayerHomeState extends State<PlayerHome> {
  final player = Player();
  late final video = VideoController(player);
  late final settings = ControlSettings.decode(
    widget.preferences.getString('controls'),
  );
  late final favorites = FavoriteStore(widget.preferences);
  final videoFocus = FocusNode();
  late final StreamSubscription<String> errorSubscription;
  String? source, error;
  String title = '';
  bool opening = false,
      full = false,
      showLibrary = false,
      switchingMode = false;

  @override
  void initState() {
    super.initState();
    errorSubscription = player.stream.error.listen((_) {
      if (mounted && source != null) {
        setState(
          () => error =
              'Playback failed. Check the file or use a direct media URL.',
        );
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      videoFocus.requestFocus();
      if (widget.initialSource case final String value) {
        unawaited(openMedia(value));
      }
    });
  }

  @override
  void dispose() {
    unawaited(errorSubscription.cancel());
    videoFocus.dispose();
    unawaited(player.dispose());
    super.dispose();
  }

  Future<void> openMedia(String value, {String? displayName}) async {
    if (opening) return;
    final remote = isMediaUrl(value);
    if (!remote &&
        !value.startsWith('content://') &&
        !await File(value).exists()) {
      if (mounted) {
        setState(
          () => error = 'File unavailable. Open it from its current location.',
        );
      }
      return;
    }
    if (!mounted) return;
    final uri = Uri.tryParse(value);
    final label =
        displayName ??
        (remote
            ? (uri!.pathSegments.isEmpty ? uri.host : uri.pathSegments.last)
            : value.split(RegExp(r'[/\\]')).last);
    setState(() {
      source = value;
      title = label.isEmpty ? 'Untitled video' : label;
      opening = true;
      error = null;
      showLibrary = false;
    });
    try {
      await player.open(Media(value));
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to open this video.');
    } finally {
      if (mounted) {
        setState(() => opening = false);
        videoFocus.requestFocus();
      }
    }
  }

  Future<void> pickFile() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.video);
      if (result.isNotEmpty && result.first.path != null) {
        await openMedia(result.first.path!, displayName: result.first.name);
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Unable to open the file picker.');
    }
  }

  Future<void> promptUrl() async {
    final url = await showDialog<String>(
      context: context,
      builder: (_) => const MediaUrlDialog(),
    );
    if (url != null) await openMedia(url);
    if (mounted && source != null) videoFocus.requestFocus();
  }

  Future<void> showSettings() async {
    await showDialog<void>(
      context: context,
      builder: (_) => ControlDialog(
        settings: settings,
        onChange: () => unawaited(
          widget.preferences.setString('controls', settings.encode()),
        ),
      ),
    );
    if (mounted) {
      setState(() {});
      if (source != null) videoFocus.requestFocus();
    }
  }

  Future<void> fullscreen() async {
    if (switchingMode) return;
    switchingMode = true;
    try {
      if (Platform.isWindows) {
        final window = WindowManager.instance.getCurrent();
        if (window == null) throw StateError('No active player window');
        window.isFullScreen = !full;
      } else {
        await SystemChrome.setEnabledSystemUIMode(
          full ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
        );
      }
      if (mounted) {
        setState(() => full = !full);
        videoFocus.requestFocus();
      }
    } catch (_) {
      if (mounted) setState(() => error = 'Fullscreen is unavailable.');
    } finally {
      switchingMode = false;
    }
  }

  Widget toolbar(bool wide) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
    child: Row(
      children: [
        if (wide)
          const Padding(
            padding: EdgeInsets.only(right: 20),
            child: Text(
              'p4player',
              style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
            ),
          ),
        FilledButton(
          onPressed: opening ? null : pickFile,
          child: const Text('Open file'),
        ),
        const SizedBox(width: 7),
        Button(
          onPressed: opening ? null : promptUrl,
          child: const Text('Open URL'),
        ),
        const Spacer(),
        if (!wide)
          actionIcon(
            m.Icons.video_library_outlined,
            showLibrary ? 'Back to player' : 'Favorites',
            () {
              setState(() => showLibrary = !showLibrary);
            },
          ),
        actionIcon(m.Icons.tune, 'Control settings', showSettings),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: full ? const Color(0xff000000) : background,
    child: SafeArea(
      child: LayoutBuilder(
        builder: (context, space) {
          final wide = space.maxWidth >= 900;
          final library = FavoritesPanel(
            items: favorites.items,
            opening: opening,
            onOpen: (uri, name) => openMedia(uri, displayName: name),
            onRemove: (uri) => setState(() => favorites.remove(uri)),
          );
          return Column(
            children: [
              if (!full) toolbar(wide),
              if (!full && error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Text(
                    error!,
                    style: const TextStyle(color: Color(0xffffaaa7)),
                  ),
                ),
              Expanded(
                child: !full && !wide && showLibrary
                    ? library
                    : Row(
                        children: [
                          if (wide && !full)
                            SizedBox(width: 260, child: library),
                          Expanded(
                            child: Padding(
                              padding: full
                                  ? EdgeInsets.zero
                                  : const EdgeInsets.fromLTRB(10, 0, 10, 12),
                              child: PlaybackView(
                                player: player,
                                controller: video,
                                settings: settings,
                                focusNode: videoFocus,
                                title: title,
                                hasSource: source != null,
                                opening: opening,
                                full: full,
                                error: full ? error : null,
                                favorite: favorites.contains(source),
                                onFullscreen: fullscreen,
                                onFavorite: () {
                                  if (source case final String value) {
                                    setState(
                                      () => favorites.toggle(value, title),
                                    );
                                  }
                                },
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
