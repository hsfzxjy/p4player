import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> setup(WidgetTester tester, TargetPlatform platform) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    FluentApp(
      theme: AppPalette.day.theme,
      home: PageWorkspace(settings: AppSettings(prefs)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> enterAddress(WidgetTester tester, String address) async {
  final title = find.byKey(const ValueKey('workspace-address-title'));
  if (title.evaluate().isNotEmpty) {
    await tester.tap(title);
    await tester.pumpAndSettle();
  }
  await tester.enterText(
    find.byKey(const ValueKey('workspace-address')),
    address,
  );
  await tester.testTextInput.receiveAction(TextInputAction.go);
  await tester.pumpAndSettle();
}

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final palette in [AppPalette.day, AppPalette.night]) {
      testWidgets(
        'address field is flat in both focus states on $platform, ${palette.brightness}',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(800, 600);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          SharedPreferences.setMockInitialValues({});
          final settings = AppSettings(await SharedPreferences.getInstance());
          final capture = GlobalKey();
          final field = find.byKey(const ValueKey('workspace-address'));
          final title = find.byKey(const ValueKey('workspace-address-title'));
          final row = find.byKey(const ValueKey('workspace-address-row'));
          await tester.pumpWidget(
            RepaintBoundary(
              key: capture,
              child: FluentApp(
                themeMode: palette.brightness == Brightness.dark
                    ? ThemeMode.dark
                    : ThemeMode.light,
                theme: AppPalette.day.theme,
                darkTheme: AppPalette.night.theme,
                home: PageWorkspace(settings: settings),
              ),
            ),
          );
          await tester.pumpAndSettle();

          Future<void> expectFlatFill(Finder visibleField, Color fill) async {
            final bounds = tester.getRect(visibleField);
            final inside = [
              Offset(bounds.center.dx, bounds.center.dy),
              Offset(bounds.center.dx, bounds.bottom - 1),
              Offset(bounds.left + 1, bounds.center.dy),
            ];
            final rowBounds = tester.getRect(row);
            // The desktop row has no left gutter: its left edge is inside Back.
            final outside = platform == TargetPlatform.windows
                ? Offset(bounds.center.dx, rowBounds.top + 1)
                : Offset(rowBounds.left + 2, bounds.center.dy);
            final boundary =
                capture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await tester.runAsync(() async {
              final image = await boundary.toImage();
              try {
                final data = (await image.toByteData())!;
                Color pixel(Offset point) {
                  final index =
                      4 * (point.dy.floor() * image.width + point.dx.floor());
                  return Color.fromARGB(
                    data.getUint8(index + 3),
                    data.getUint8(index),
                    data.getUint8(index + 1),
                    data.getUint8(index + 2),
                  );
                }

                for (final point in inside) {
                  expect(pixel(point), fill, reason: 'field pixel at $point');
                }
                expect(
                  pixel(outside),
                  platform == TargetPlatform.android
                      ? palette.chrome
                      : palette.desktopToolbar,
                );
                expect(pixel(outside), isNot(fill));
              } finally {
                image.dispose();
              }
            });
          }

          expect(palette.addressIdle, isNot(palette.addressFocused));
          final initialField = title.evaluate().isEmpty ? field : title;
          await expectFlatFill(initialField, palette.addressIdle);
          final initialBounds = tester.getRect(initialField);
          await tester.tap(initialField);
          await tester.pumpAndSettle();
          expect(tester.getRect(field), initialBounds);
          await expectFlatFill(field, palette.addressFocused);
          final viewport = find.byKey(const ValueKey('workspace-viewport'));
          await tester.tapAt(tester.getTopLeft(viewport) + const Offset(8, 8));
          await tester.pumpAndSettle();
          await expectFlatFill(initialField, palette.addressIdle);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          settings.dispose();
        },
      );
    }
  }

  testWidgets('mobile tab overlay is above five buttons and clips both lines', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await setup(tester, TargetPlatform.android);
    final tabs = find.byKey(const ValueKey('mobile-Tabs'));
    for (final label in ['Back', 'Forward', 'Tabs', 'Settings', 'Home']) {
      expect(find.byKey(ValueKey('mobile-$label')), findsOneWidget);
    }
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    final title = find.byKey(const ValueKey('tab-list-title'));
    final link = find.byKey(const ValueKey('tab-list-link'));
    expect(tester.getBottomLeft(link).dy, lessThan(tester.getTopLeft(tabs).dy));
    for (final line in [title, link]) {
      final widget = tester.widget<Text>(line);
      expect(widget.maxLines, 1);
      expect(widget.softWrap, isFalse);
      expect(widget.overflow, TextOverflow.ellipsis);
    }
    expect(
      tester.widget<Text>(title).style!.fontSize,
      greaterThan(tester.widget<Text>(link).style!.fontSize!),
    );
    final panel = find.byKey(const ValueKey('workspace-tab-list'));
    expect(tester.getRect(panel).left, 0);
    expect(tester.getRect(panel).right, 360);
    expect(tester.getRect(panel).bottom, tester.getRect(tabs).top);
    final decoration =
        tester.widget<DecoratedBox>(panel).decoration as BoxDecoration;
    expect(decoration.borderRadius, BorderRadius.zero);
    await tester.tap(find.byKey(const ValueKey('tab-list-new')));
    await tester.pumpAndSettle();
    await enterAddress(tester, 'p4p://settings');
    expect(find.text('Appearance'), findsOneWidget);
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    final numbers = find.byKey(const ValueKey('tab-list-number'));
    expect(tester.widgetList<Text>(numbers).map((text) => text.data), [
      '1',
      '2',
    ]);
    expect(find.text('Tabs (2)'), findsNothing);
    await tester.tap(find.text('p4p://home'));
    await tester.pumpAndSettle();
    expect(find.text('Open file'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mobile address title and menu stay aligned below the system status bar',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      const insets = FakeViewPadding(top: 28, left: 14, right: 18);
      tester.view.padding = insets;
      tester.view.viewPadding = insets;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await setup(tester, TargetPlatform.android);
      final title = find.byKey(const ValueKey('workspace-address-title'));
      final field = find.byKey(const ValueKey('workspace-address'));
      expect(
        find.descendant(of: title, matching: find.text('Start')),
        findsOneWidget,
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      final controller = tester.widget<TextBox>(field).controller!;
      expect(controller.selection.textInside(controller.text), 'p4p://home');
      await enterAddress(tester, 'p4p://settings');
      expect(
        find.descendant(of: title, matching: find.text('Settings')),
        findsOneWidget,
      );
      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(
        controller.selection.textInside(controller.text),
        'p4p://settings',
      );
      await tester.tap(find.text('Appearance'));
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      final row = find.byKey(const ValueKey('workspace-address-row'));
      await tester.tap(find.byTooltip('Page actions'));
      await tester.pumpAndSettle();
      final menu = find.byType(MenuFlyout);
      expect(find.text('Browser history'), findsOneWidget);
      expect(
        tester.getTopLeft(menu).dy,
        closeTo(tester.getBottomLeft(row).dy + 1, 0.1),
      );
      expect(find.byType(DropDownButton), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'desktop actions follow the tabs and the address row is compact',
    (tester) async {
      await setup(tester, TargetPlatform.windows);
      final tabs = find.byKey(const ValueKey('desktop-tab-viewport'));
      final add = find.byTooltip('New tab');
      final list = find.byTooltip('Show all tabs');
      final address = find.byType(WorkspaceAddressBar);
      const closeEnough = 0.1;
      void expectAdjacent() {
        expect(
          tester.getRect(add).left,
          closeTo(tester.getRect(tabs).right, closeEnough),
        );
        expect(
          tester.getRect(list).left,
          closeTo(tester.getRect(add).right, closeEnough),
        );
        expect(
          tester.getRect(list).right,
          lessThan(tester.getRect(address).right - 100),
        );
      }

      expectAdjacent();
      final tabTitle = find.descendant(of: tabs, matching: find.text('Start'));
      final effective = DefaultTextStyle.of(tester.element(tabTitle)).style
          .merge(tester.widget<Text>(tabTitle).style);
      expect(effective.fontFamily, windowsUiFontFamily);
      expect(tester.getSize(tabs).height, 34);
      // The compact address row also has 4 px of gutter above and below.
      expect(tester.getSize(address).height, tester.getSize(tabs).height + 8);
      for (final glyph in [
        system.FluentIcons.arrow_left_20_regular,
        system.FluentIcons.arrow_clockwise_20_regular,
        system.FluentIcons.home_20_regular,
        system.FluentIcons.chevron_down_20_regular,
        system.FluentIcons.more_horizontal_20_regular,
      ]) {
        expect(find.byIcon(glyph), findsOneWidget);
      }
      final field = find.byKey(const ValueKey('workspace-address'));
      await tester.tap(field);
      await tester.pumpAndSettle();
      final controller = tester.widget<TextBox>(field).controller!;
      expect(controller.selection.textInside(controller.text), 'p4p://home');
      final before = tester.getRect(add).left;
      await tester.tap(add);
      await tester.pumpAndSettle();
      expectAdjacent();
      expect(tester.getRect(add).left, greaterThan(before));
      final flyout = tester.widget<DropDownButton>(find.byType(DropDownButton));
      expect(flyout.buttonBuilder, isNotNull);
      await tester.tap(find.byTooltip('Page actions'));
      await tester.pumpAndSettle();
      expect(find.text('Browser history'), findsOneWidget);
    },
  );

  testWidgets(
    'desktop overflow lists every tab without shrinking the address bar',
    (tester) async {
      await setup(tester, TargetPlatform.windows);
      final newTab = find.byTooltip('New tab');
      for (var count = 0; count < 9; count++) {
        await tester.tap(newTab);
        await tester.pumpAndSettle();
      }
      await enterAddress(tester, 'p4p://favorites');
      expect(find.text('Star a video to keep it here.'), findsOneWidget);
      await tester.tap(find.byTooltip('Show all tabs'));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('workspace-tab-list'));
      expect(tester.getSize(panel).height, lessThanOrEqualTo(520));
      final list = find.byKey(const ValueKey('workspace-tab-list-scroll'));
      final scrolling = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      expect(
        tester.state<ScrollableState>(scrolling).position.maxScrollExtent,
        greaterThan(0),
      );
      final newItem = find.byKey(const ValueKey('tab-list-new'));
      await tester.scrollUntilVisible(newItem, 80, scrollable: scrolling);
      expect(find.text('10'), findsOneWidget);
      await tester.tap(newItem);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
