import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_motion.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/controls.dart';
import 'package:p4player/instant_tap_pair.dart';
import 'package:p4player/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('settings preserve controls and disable motion on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({
        'controls': '{"seekSeconds":15}',
      });
      final preferences = await SharedPreferences.getInstance();
      final settings = AppSettings(preferences);

      await tester.pumpWidget(
        FluentApp(
          builder: (_, child) => ListenableBuilder(
            listenable: settings,
            builder: (_, _) =>
                AppMotion(enabled: settings.animationsEnabled, child: child!),
          ),
          home: SettingsPage(settings: settings),
        ),
      );
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Playback'), findsOneWidget);
      expect(find.text('15 s'), findsOneWidget);
      expect(
        find.text(
          platform == TargetPlatform.windows
              ? 'Keyboard shortcuts'
              : 'Touch gestures',
        ),
        findsOneWidget,
      );

      final toggle = find.byKey(const ValueKey('enable-animations'));
      expect(tester.widget<ToggleSwitch>(toggle).checked, isTrue);
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.widget<ToggleSwitch>(toggle).checked, isFalse);
      expect(MediaQuery.disableAnimationsOf(tester.element(toggle)), isTrue);
      expect(
        FluentTheme.of(tester.element(toggle)).fastAnimationDuration,
        Duration.zero,
      );
      expect(preferences.getBool('animationsEnabled'), isFalse);

      await tester.tap(find.text('15 s'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10 s'));
      await tester.pumpAndSettle();
      final reopened = AppSettings(preferences);
      expect(reopened.controls.seekSeconds, 10);
      expect(reopened.animationsEnabled, isFalse);
      const nonlinearLabel = 'Nonlinear swipe seeking';
      if (platform == TargetPlatform.android) {
        Finder touchToggle(String label) => find.descendant(
          of: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.label == label,
          ),
          matching: find.byType(ToggleSwitch),
        );
        Finder assignment(String label) => find.descendant(
          of: find
              .ancestor(of: find.text(label), matching: find.byType(Row))
              .first,
          matching: find.byType(Button),
        );

        final center = assignment('Center double-tap');
        await tester.ensureVisible(center);
        await tester.pumpAndSettle();
        await tester.tap(center);
        await tester.pumpAndSettle();
        final disableCenter = find.descendant(
          of: find.byType(ContentDialog),
          matching: find.text('Disabled'),
        );
        await tester.tap(disableCenter);
        await tester.pumpAndSettle();
        final tapSettings = AppSettings(preferences);
        expect(tapSettings.controls.touchDoubleTapActions, {
          TapZone.left: DoubleTapAction.backward,
          TapZone.center: DoubleTapAction.none,
          TapZone.right: DoubleTapAction.forward,
        });
        tapSettings.dispose();

        final masterTap = touchToggle('Double-tap gestures');
        await tester.ensureVisible(masterTap);
        await tester.pumpAndSettle();
        await tester.tap(masterTap);
        await tester.pumpAndSettle();
        expect(tester.widget<Button>(center).onPressed, isNull);

        final nonlinear = touchToggle(nonlinearLabel);
        await tester.ensureVisible(find.text(nonlinearLabel));
        await tester.pumpAndSettle();
        expect(tester.widget<ToggleSwitch>(nonlinear).checked, isFalse);
        await tester.tap(nonlinear);
        await tester.pumpAndSettle();
        expect(tester.widget<ToggleSwitch>(nonlinear).checked, isTrue);
        final reopenedControls = AppSettings(preferences);
        expect(reopenedControls.controls.nonlinearTouchScrub, isTrue);
        reopenedControls.dispose();

        final scrub = touchToggle('Swipe horizontally to seek');
        await tester.ensureVisible(find.text('Swipe horizontally to seek'));
        await tester.pumpAndSettle();
        await tester.tap(scrub);
        await tester.pumpAndSettle();
        expect(tester.widget<ToggleSwitch>(nonlinear).onChanged, isNull);
        expect(tester.widget<ToggleSwitch>(nonlinear).checked, isTrue);
      } else {
        expect(find.text(nonlinearLabel), findsNothing);
        expect(find.text('Center double-tap'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
      reopened.dispose();
    });
  }

  testWidgets('instant touch still recognizes a nearby second tap', (
    tester,
  ) async {
    final taps = InstantTapPair();
    expect(taps.add(const Offset(10, 10)), isFalse);
    expect(taps.add(const Offset(12, 12)), isTrue);
    expect(taps.add(const Offset(10, 10)), isFalse);
    expect(taps.add(const Offset(300, 10)), isFalse);
    await tester.pump(const Duration(milliseconds: 350));
    expect(taps.add(const Offset(300, 10)), isFalse);
    taps.clear();
  });
}
