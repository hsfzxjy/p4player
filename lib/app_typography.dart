import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';

/// App chrome and content rendered by Flutter, not the embedded webpage.
/// Leave the OS text scaler in charge of accessibility on Windows.
abstract final class AppType {
  static bool get windows => defaultTargetPlatform == TargetPlatform.windows;

  static const _page = TextStyle(
    fontSize: 24,
    height: 1.25,
    fontWeight: FontWeight.w600,
  );
  static const _section = TextStyle(
    fontSize: 16,
    height: 1.375,
    fontWeight: FontWeight.w600,
  );
  static const _body = TextStyle(
    fontSize: 13,
    height: 18 / 13,
    fontWeight: FontWeight.w400,
  );
  static const desktopLabel = TextStyle(
    fontSize: 13,
    height: 18 / 13,
    fontWeight: FontWeight.w600,
  );
  static const desktopAddress = TextStyle(
    fontSize: 14,
    height: 18 / 14,
    fontWeight: FontWeight.w400,
  );
  static const _caption = TextStyle(
    fontSize: 11,
    height: 15 / 11,
    fontWeight: FontWeight.w400,
  );
  static const _badge = TextStyle(
    fontSize: 10,
    height: 1.2,
    fontWeight: FontWeight.w600,
  );
  static const _time = TextStyle(
    fontSize: 12,
    height: 1.25,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static Typography fluent(Brightness brightness) =>
      const Typography.raw(
        display: _page,
        titleLarge: _page,
        title: _page,
        subtitle: _section,
        bodyLarge: desktopAddress,
        bodyStrong: desktopLabel,
        body: _body,
        caption: _caption,
      ).apply(
        displayColor: brightness == Brightness.light
            ? const Color(0xff19242f)
            : const Color(0xffedf1f5),
      );

  static TextStyle get page => windows
      ? _page
      : const TextStyle(fontSize: 23, fontWeight: FontWeight.w600);
  static TextStyle get section => windows
      ? _section
      : const TextStyle(fontSize: 16, fontWeight: FontWeight.w600);
  static TextStyle get body => windows ? _body : const TextStyle();
  static TextStyle get label =>
      windows ? desktopLabel : const TextStyle(fontWeight: FontWeight.w600);
  static TextStyle get address => windows ? desktopAddress : const TextStyle();
  static TextStyle get caption =>
      windows ? _caption : const TextStyle(fontSize: 12);
  static TextStyle get badge => windows
      ? _badge
      : const TextStyle(fontSize: 9, height: 1.2, fontWeight: FontWeight.w600);
  static TextStyle get playbackTime =>
      windows ? _time : const TextStyle(fontSize: 12);
  static TextStyle get playbackHint =>
      windows ? _section : const TextStyle(fontSize: 20);
  static TextStyle get emptyTitle => windows
      ? _section
      : const TextStyle(fontSize: 17, fontWeight: FontWeight.w600);
  static TextStyle get playerEmptyTitle => windows
      ? _section
      : const TextStyle(fontSize: 20, fontWeight: FontWeight.w600);
  static TextStyle get tabListAddress =>
      windows ? _caption : const TextStyle(fontSize: 11);
  static TextStyle get tabListTitle =>
      windows ? desktopLabel : const TextStyle(fontSize: 14);
  static TextStyle get tabCount =>
      windows ? _badge : const TextStyle(fontSize: 11);
  static TextStyle get videoCardTitle => windows
      ? desktopLabel
      : const TextStyle(fontSize: 12, fontWeight: FontWeight.w500);
  static TextStyle get videoCardBadge =>
      windows ? _time : const TextStyle(fontSize: 11);
  static TextStyle get coverTime => windows
      ? _time
      : const TextStyle(fontSize: 12, fontWeight: FontWeight.w600);

  static TextStyle tabTitle(bool active) => windows
      ? (active ? desktopLabel : _body)
      : const TextStyle(fontWeight: FontWeight.w500);
  static TextStyle favoritesHeading(bool compact) => windows
      ? _page
      : TextStyle(fontSize: compact ? 25 : 32, fontWeight: FontWeight.w600);
  static TextStyle favoritesCount(bool compact) =>
      windows ? _caption : TextStyle(fontSize: compact ? 12 : 14);
  static TextStyle favoriteTitle(bool compact) => windows
      ? desktopLabel
      : TextStyle(
          fontSize: compact ? 14 : 17,
          height: 1.22,
          fontWeight: FontWeight.w600,
        );
  static TextStyle favoriteSource(bool compact) =>
      windows ? _caption : TextStyle(fontSize: compact ? 12 : 14, height: 1.2);

  /// Shared with grid layout so text scaling cannot make cards overlap.
  static double lineExtent(TextScaler scaler, TextStyle style) =>
      scaler.scale(style.fontSize!) * style.height!;
}
