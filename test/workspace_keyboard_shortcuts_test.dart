import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReloadController extends Fake implements InAppWebViewController {
  int reloads = 0;

  @override
  Future<void> reload() async => reloads++;
}

void main() {
  testWidgets('desktop refresh keys call the current WebView reload', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      FluentApp(
        home: PageWorkspace(
          settings: AppSettings(prefs),
          initialAddress: 'https://fixture.example.test/page',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final browser = tester.state<EmbeddedBrowserState>(
      find.byType(EmbeddedBrowser),
    );
    final controller = _ReloadController();
    browser.controller = controller;
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    expect(controller.reloads, 1);

    final field = find.byKey(const ValueKey('workspace-address'));
    await tester.tap(field);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(controller.reloads, 2);
    browser.controller = null;
  });

  testWidgets('desktop previous and next shortcuts wrap in tab order', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      FluentApp(home: PageWorkspace(settings: AppSettings(prefs))),
    );
    await tester.pumpAndSettle();

    WorkspaceAddressBar bar() =>
        tester.widget<WorkspaceAddressBar>(find.byType(WorkspaceAddressBar));
    Future<void> chord(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    expect(bar().address.host, 'home');
    await chord(LogicalKeyboardKey.pageUp);
    expect(bar().address.host, 'home');
    await chord(LogicalKeyboardKey.keyT);
    await tester.enterText(
      find.byKey(const ValueKey('workspace-address')),
      'p4p://settings',
    );
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(bar().address.host, 'settings');

    await chord(LogicalKeyboardKey.keyL);
    expect(bar().focus.hasFocus, isTrue);
    await chord(LogicalKeyboardKey.pageDown);
    expect(bar().address.host, 'home');
    expect(bar().focus.hasFocus, isFalse);
    await chord(LogicalKeyboardKey.pageUp);
    expect(bar().address.host, 'settings');
    await chord(LogicalKeyboardKey.pageUp);
    expect(bar().address.host, 'home');
    await chord(LogicalKeyboardKey.pageDown);
    expect(bar().address.host, 'settings');
  });
}
