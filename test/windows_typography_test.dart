import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_typography.dart';
import 'package:p4player/main.dart';
import 'package:p4player/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Windows uses semantic styles and preserves OS text scaling', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      P4PlayerApp(settings: settings, initialAddress: 'p4p://settings'),
    );
    await tester.pumpAndSettle();

    final page = find.byType(SettingsPage);
    final title = find.descendant(of: page, matching: find.text('Settings'));
    final section = find.text('Appearance');
    expect(tester.widget<Text>(title).style, AppType.page);
    expect(tester.widget<Text>(section).style, AppType.section);
    expect(AppType.page.fontSize, greaterThan(AppType.section.fontSize!));
    expect(AppType.section.fontSize, greaterThan(AppType.label.fontSize!));
    expect(AppType.label.fontWeight, FontWeight.w600);
    expect(AppType.body.fontWeight, FontWeight.w400);
    final font = tester
        .widget<EditableText>(
          find.descendant(
            of: find.byKey(const ValueKey('workspace-address')),
            matching: find.byType(EditableText),
          ),
        )
        .style;
    expect(font.fontSize, AppType.desktopAddress.fontSize);
    final textScaler = MediaQuery.textScalerOf(tester.element(title));
    expect(textScaler.scale(24), 36);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
