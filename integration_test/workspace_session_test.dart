import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/workspace_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a fresh workspace reopens all tabs with independent URL histories',
    (tester) async {
      final visits = <String, int>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final root = 'http://127.0.0.1:${server.port}';
      server.listen((request) async {
        final path = request.uri.path;
        visits.update(path, (count) => count + 1, ifAbsent: () => 1);
        request.response
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
          ..headers.contentType = ContentType.html
          ..write(
            '<!doctype html><title>Fixture $path</title><body>Fixture $path</body>',
          );
        await request.response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      var settings = AppSettings(preferences);
      Future<void> mount() async {
        await tester.pumpWidget(
          FluentApp(home: PageWorkspace(settings: settings)),
        );
        await tester.pumpAndSettle();
      }

      Future<void> waitFor(bool Function() ready, String label) async {
        final watch = Stopwatch()..start();
        while (watch.elapsed < const Duration(seconds: 18)) {
          await tester.pump();
          if (ready()) return;
          await Future<void>.delayed(const Duration(milliseconds: 65));
        }
        fail('Timed out: $label');
      }

      final address = find.byKey(const ValueKey('workspace-address'));
      final back = find.byKey(
        ValueKey(Platform.isAndroid ? 'mobile-Back' : 'workspace-back'),
      );
      final forward = find.byKey(
        ValueKey(Platform.isAndroid ? 'mobile-Forward' : 'workspace-forward'),
      );
      final tabs = Platform.isAndroid
          ? find.byKey(const ValueKey('mobile-Tabs'))
          : find.byTooltip('Show all tabs');

      EmbeddedBrowserState? browser() {
        final finder = find.byType(EmbeddedBrowser);
        return finder.evaluate().length == 1
            ? tester.state<EmbeddedBrowserState>(finder)
            : null;
      }

      Future<void> waitPage(
        String path, {
        bool forward = false,
        bool back = true,
      }) => waitFor(() {
        final state = browser();
        return state?.current?.path == path &&
            state?.progress == 100 &&
            state?.pageTitle == 'Fixture $path' &&
            state?.canBack == back &&
            state?.canForward == forward;
      }, path);

      Future<void> go(String path) async {
        await tester.tap(
          Platform.isAndroid
              ? find.byKey(const ValueKey('workspace-address-title'))
              : address,
        );
        await tester.pump();
        await tester.enterText(
          address,
          path.startsWith('/') ? '$root$path' : path,
        );
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await tester.pump();
      }

      Future<void> openTabs() async {
        await tester.tap(tabs);
        await tester.pumpAndSettle();
      }

      Future<void> newTab() async {
        await openTabs();
        await tester.tap(find.byKey(const ValueKey('tab-list-new')));
        await tester.pumpAndSettle();
      }

      await mount();
      await go('/a1');
      await waitPage('/a1', back: false);
      await go('/a2');
      await waitPage('/a2');
      await go('/a3');
      await waitPage('/a3');
      await tester.tap(back);
      await waitPage('/a2', forward: true);

      await newTab();
      await go('/b1');
      await waitPage('/b1', back: false);
      await go('/b2');
      await waitPage('/b2');
      await tester.tap(back);
      await waitPage('/b1', back: false, forward: true);

      await newTab();
      await go('p4p://settings');
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await waitFor(
        () => preferences.getString(WorkspaceSession.storageKey) != null,
        'saved session',
      );
      final before = Map.of(visits);

      settings.dispose();
      await preferences.reload();
      settings = AppSettings(preferences);
      await mount();
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.byType(EmbeddedBrowser, skipOffstage: false), findsNothing);
      expect(visits, before);

      await openTabs();
      Finder tabLink(String url) => find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.key == const ValueKey('tab-list-link') &&
            widget.data == url,
      );
      final first = tabLink('$root/a2');
      final second = tabLink('$root/b1');
      expect(
        tester.getTopLeft(first).dy,
        lessThan(tester.getTopLeft(second).dy),
      );
      expect(tabLink('p4p://settings'), findsOneWidget);
      await tester.tap(first);
      await waitPage('/a2', forward: true);
      expect(visits['/b1'], before['/b1']);
      await tester.tap(back);
      await waitPage('/a1', back: false, forward: true);
      await tester.tap(forward);
      await waitPage('/a2', forward: true);
      await tester.tap(forward);
      await waitPage('/a3');

      await openTabs();
      await tester.tap(second);
      await waitPage('/b1', back: false, forward: true);
      await tester.tap(forward);
      await waitPage('/b2');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      settings.dispose();
    },
  );
}
