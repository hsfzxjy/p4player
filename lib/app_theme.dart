import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import 'app_typography.dart';

const windowsUiFontFamily = 'P4Player Noto Sans SC';
const windowsUiFontAsset = 'fonts/NotoSansSC.ttf';

String? get appUiFontFamily => defaultTargetPlatform == TargetPlatform.windows
    ? windowsUiFontFamily
    : null;

Future<void> loadWindowsUiFont() async {
  final loader = FontLoader(windowsUiFontFamily)
    ..addFont(rootBundle.load(windowsUiFontAsset));
  await loader.load();
}

class AppPalette {
  const AppPalette._({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.chrome,
    required this.separator,
    required this.addressIdle,
    required this.addressFocused,
    required this.accent,
    required this.muted,
    required this.error,
  });

  static const day = AppPalette._(
    brightness: Brightness.light,
    background: Color(0xfff2f5f8),
    surface: Color(0xffffffff),
    chrome: Color(0xffe9eff5),
    separator: Color(0xffcbd6e1),
    addressIdle: Color(0xfff2f5f8),
    addressFocused: Color.fromARGB(255, 234, 241, 249),
    accent: Color(0xff185c99),
    muted: Color(0xff4d6070),
    error: Color(0xffa12628),
  );

  static const night = AppPalette._(
    brightness: Brightness.dark,
    background: Color(0xff111418),
    surface: Color(0xff1a1f25),
    chrome: Color(0xff1a1f25),
    separator: Color(0xff313840),
    addressIdle: Color(0xff303943),
    addressFocused: Color(0xff3d4d60),
    accent: Color(0xff83c5ed),
    muted: Color(0xffa4afbc),
    error: Color(0xffffaaa7),
  );

  static AppPalette of(BuildContext context) =>
      FluentTheme.of(context).brightness == Brightness.dark ? night : day;

  final Brightness brightness;
  final Color background, surface, chrome, separator, accent, muted, error;
  final Color addressIdle, addressFocused;

  Color get desktopToolbar =>
      brightness == Brightness.dark ? const Color(0xff252d36) : surface;

  FluentThemeData get theme => FluentThemeData(
    brightness: brightness,
    fontFamily: appUiFontFamily,
    typography: AppType.windows ? AppType.fluent(brightness) : null,
    accentColor: Colors.blue,
    scaffoldBackgroundColor: background,
  );

  SystemUiOverlayStyle get systemUiStyle => SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: brightness == Brightness.light
        ? Brightness.dark
        : Brightness.light,
    statusBarBrightness: brightness,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: brightness == Brightness.light
        ? Brightness.dark
        : Brightness.light,
    systemNavigationBarContrastEnforced: false,
  );
}
