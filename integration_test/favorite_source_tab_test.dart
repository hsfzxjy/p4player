import 'dart:convert';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/main.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:p4player/workspace_tab_chrome.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('favorite source opens a new tab in the real app', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final page = Uri.parse('http://127.0.0.1:${server.port}/article');
    const title = 'Favorite source fixture';
    server.listen((request) {
      request.response.headers.contentType = ContentType.html;
      request.response.write('<!doctype html><title>$title</title>');
      request.response.close();
    });

    SharedPreferences.setMockInitialValues({
      'favorites': [
        jsonEncode({
          'source': page.replace(path: '/video.mp4').toString(),
          'title': 'Saved clip',
          'page': page.toString(),
          'details': {
            'context': ['Fixture description'],
          },
        }),
      ],
    });
    final preferences = await SharedPreferences.getInstance();
    final settings = AppSettings(preferences);
    await tester.pumpWidget(
      P4PlayerApp(
        settings: settings,
        initialAddress: favoritesAddress.toString(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Video actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Video details'));
    await tester.pumpAndSettle();
    expect(find.text('Fixture description'), findsOneWidget);
    await tester.tap(find.widgetWithText(HyperlinkButton, page.toString()));
    await tester.pumpAndSettle();

    if (Platform.isAndroid) {
      final bar = tester.widget<MobileWorkspaceBar>(
        find.byType(MobileWorkspaceBar),
      );
      expect(bar.count, 2);
      await tester.tap(find.byKey(const ValueKey('mobile-Tabs')));
      await tester.pumpAndSettle();
      final tabs = tester
          .widget<TabListPanel>(find.byType(TabListPanel))
          .navigation;
      expect(tabs.tabs.first.page.address, favoritesAddress);
      expect(tabs.active.page.address, page);
      await tester.tap(find.byKey(const ValueKey('mobile-Tabs')));
    } else {
      final tabs = tester
          .widget<DesktopTabStrip>(find.byType(DesktopTabStrip))
          .navigation;
      expect(tabs.tabs.length, 2);
      expect(tabs.tabs.first.page.address, favoritesAddress);
      expect(tabs.active.page.address, page);
    }

    final clock = Stopwatch()..start();
    while (BrowserHistory(preferences).titleFor(page) != title &&
        clock.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 75));
      await tester.pump();
    }
    expect(BrowserHistory(preferences).titleFor(page), title);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
