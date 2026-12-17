import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/main.dart';
import 'package:p4player/page_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'defaults to day, recolors the live workspace, and remembers the choice',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final settings = AppSettings(preferences);
      await tester.pumpWidget(
        P4PlayerApp(settings: settings, initialAddress: 'p4p://settings'),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('night-mode'));
      final workspace = tester.state(find.byType(PageWorkspace));

      void expectTheme(AppPalette palette) {
        final context = tester.element(toggle);
        expect(FluentTheme.of(context).brightness, palette.brightness);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is ColoredBox && widget.color == palette.desktopToolbar,
          ),
          findsWidgets,
        );
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is AnnotatedRegion<SystemUiOverlayStyle> &&
                widget.value == palette.systemUiStyle,
          ),
          findsWidgets,
        );
        expect(tester.state(find.byType(PageWorkspace)), same(workspace));
      }

      expect(tester.widget<ToggleSwitch>(toggle).checked, isFalse);
      expectTheme(AppPalette.day);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<ToggleSwitch>(toggle).checked, isTrue);
      expectTheme(AppPalette.night);
      final reopened = AppSettings(preferences);
      expect(reopened.nightMode, isTrue);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expectTheme(AppPalette.day);
      expect(preferences.getBool('nightMode'), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
      reopened.dispose();
    },
  );
}
