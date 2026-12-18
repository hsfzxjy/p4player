import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'app_motion.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'app_text_size.dart';
import 'page_workspace.dart';
import 'server_connection/connection_protocol.dart';
import 'server_connection/connection_storage.dart';
import 'windows_window_chrome.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isWindows) await loadWindowsUiFont();

  final settings = AppSettings(await SharedPreferences.getInstance());
  runApp(
    P4PlayerApp(
      settings: settings,
      desktopWindow: prepareWindowsChrome(),
      initialAddress: args.firstOrNull,
      serverStorage: const LocalConnectionStorage(),
    ),
  );
}

class P4PlayerApp extends StatelessWidget {
  const P4PlayerApp({
    super.key,
    required this.settings,
    this.desktopWindow,
    this.initialAddress,
    this.serverProtocol,
    this.serverStorage,
  });

  final AppSettings settings;
  final Window? desktopWindow;
  final String? initialAddress;
  final ConnectionProtocol? serverProtocol;
  final ConnectionStorage? serverStorage;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, home) => FluentApp(
      title: 'P4Player',
      debugShowCheckedModeBanner: false,
      themeMode: settings.nightMode ? ThemeMode.dark : ThemeMode.light,
      theme: AppPalette.day.theme,
      darkTheme: AppPalette.night.theme,
      builder: (context, child) {
        final body = AnnotatedRegion<SystemUiOverlayStyle>(
          value: AppPalette.of(context).systemUiStyle,
          child: AppTextSize(
            child: AppMotion(
              enabled: settings.animationsEnabled,
              child: child!,
            ),
          ),
        );
        final font = appUiFontFamily;
        if (font == null) return body;
        return m.Theme(
          data: m.ThemeData(
            brightness: FluentTheme.of(context).brightness,
            fontFamily: font,
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(fontFamily: font),
            child: body,
          ),
        );
      },
      home: home!,
    ),
    child: PageWorkspace(
      settings: settings,
      desktopWindow: desktopWindow,
      initialAddress: initialAddress,
      serverProtocol: serverProtocol,
      serverStorage: serverStorage,
    ),
  );
}
