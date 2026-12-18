import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/workspace_start_page.dart';

void main() {
  for (final (size, palette) in [
    (const Size(800, 600), AppPalette.day),
    (const Size(280, 400), AppPalette.night),
  ]) {
    testWidgets('start shows four centered square shortcuts at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final activated = <int>[];
      await tester.pumpWidget(
        FluentApp(
          theme: AppPalette.day.theme,
          darkTheme: AppPalette.night.theme,
          themeMode: palette.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: WorkspaceStartPage(
            onOpenFile: () => activated.add(0),
            onEnterAddress: () => activated.add(1),
            onFavorites: () => activated.add(2),
            onSettings: () => activated.add(3),
          ),
        ),
      );
      await tester.pumpAndSettle();

      const items = [
        ('Open file', system.FluentIcons.folder_open_28_regular),
        ('Enter address', system.FluentIcons.globe_28_regular),
        ('Favorites', system.FluentIcons.star_28_regular),
        ('Settings', system.FluentIcons.settings_28_regular),
      ];
      final bounds = <Rect>[];
      for (final (label, glyph) in items) {
        final button = find.widgetWithText(Button, label);
        expect(button, findsOneWidget);
        expect(
          find.descendant(of: button, matching: find.byIcon(glyph)),
          findsOneWidget,
        );
        final rect = tester.getRect(button);
        expect(rect.width, rect.height);
        bounds.add(rect);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }
      final [topLeft, topRight, bottomLeft, bottomRight] = bounds;
      expect(topLeft.top, topRight.top);
      expect(bottomLeft.top, bottomRight.top);
      expect(topLeft.left, bottomLeft.left);
      expect(topRight.left, bottomRight.left);
      expect(topRight.left, greaterThan(topLeft.right));
      expect(bottomLeft.top, greaterThan(topLeft.bottom));
      final grid = topLeft.expandToInclude(bottomRight);
      expect(grid.center, (Offset.zero & size).center);
      expect(activated, [0, 1, 2, 3]);
      expect(tester.takeException(), isNull);
    });
  }
}
