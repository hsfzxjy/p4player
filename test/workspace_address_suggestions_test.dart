import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final mobile in [false, true]) {
    testWidgets(
      'address suggestions stay compact and are selectable (mobile=$mobile)',
      (tester) async {
        debugDefaultTargetPlatformOverride = mobile
            ? TargetPlatform.android
            : TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = mobile
            ? const Size(360, 700)
            : const Size(800, 600);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        if (mobile) {
          tester.view.padding = const FakeViewPadding(
            left: 14,
            right: 18,
            top: 28,
          );
          addTearDown(tester.view.resetPadding);
        }
        SharedPreferences.setMockInitialValues({});
        final history = BrowserHistory(await SharedPreferences.getInstance());
        for (var i = 0; i < 7; i++) {
          history.record(
            Uri.parse('https://sample.example/$i'),
            title: 'Live Concert $i',
          );
        }
        final focus = FocusNode();
        final submitted = <String>[];
        await tester.pumpWidget(
          FluentApp(
            theme: AppPalette.day.theme,
            home: SafeArea(
              child: Column(
                children: [
                  WorkspaceAddressBar(
                    address: Uri.parse('p4p://home'),
                    title: 'Start',
                    owner: history,
                    focus: focus,
                    history: history,
                    mobile: mobile,
                    onSubmit: (address) {
                      submitted.add(address);
                      return true;
                    },
                    onOpenFile: () {},
                    onHome: () {},
                    onSettings: () {},
                    onFavorites: () {},
                    onHistory: () {},
                  ),
                  const Expanded(child: Center(child: Text('Page content'))),
                ],
              ),
            ),
          ),
        );
        final panel = find.byKey(
          const ValueKey('workspace-address-suggestions'),
        );
        final field = find.byKey(const ValueKey('workspace-address'));
        final row = find.byKey(const ValueKey('workspace-address-row'));
        final content = find.text('Page content');
        final contentPosition = tester.getCenter(content);
        if (mobile) {
          await tester.tap(
            find.byKey(const ValueKey('workspace-address-title')),
          );
        } else {
          await tester.tap(field);
        }
        await tester.pumpAndSettle();
        expect(panel, findsNothing);
        await tester.enterText(field, 'concrt');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('workspace-address-suggestions')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: panel,
            matching: find.textContaining('Live Concert'),
          ),
          findsNWidgets(5),
        );
        final editable = find.descendant(
          of: field,
          matching: find.byType(EditableText),
        );
        TextStyle styleOf(Finder label) =>
            DefaultTextStyle.of(tester.element(label)).style
                .merge(tester.widget<Text>(label).style);
        for (final style in [
          tester.widget<EditableText>(editable).style,
          styleOf(find.text('Live Concert 6')),
          styleOf(find.text('https://sample.example/6')),
        ]) {
          expect(style.fontFamily, mobile ? isNull : windowsUiFontFamily);
        }
        final bounds = tester.getRect(panel);
        expect(tester.getCenter(content), contentPosition);
        expect(bounds.height, mobile ? 200 : 170);
        if (mobile) {
          expect(bounds.left, 0);
          expect(bounds.right, 360);
          expect(bounds.top, tester.getRect(row).bottom + 1);
          await tester.tap(find.text('Live Concert 6'));
          await tester.pumpAndSettle();
          expect(submitted, ['https://sample.example/6']);
        } else {
          expect(bounds.left, tester.getRect(field).left);
          expect(bounds.right, tester.getRect(field).right);
          expect(bounds.top, tester.getRect(field).bottom);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          expect(focus.hasFocus, isTrue);
          await tester.enterText(field, 'concert');
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(submitted, ['https://sample.example/5']);
        }
        expect(panel, findsNothing);
        expect(focus.hasFocus, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        focus.dispose();
      },
    );
  }
}
