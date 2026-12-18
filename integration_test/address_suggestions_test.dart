import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a real WebView title becomes a selectable address suggestion', (
    tester,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final first = Uri.parse('http://127.0.0.1:${server.port}/one');
    final second = first.replace(path: '/two');
    var pageRequests = 0;
    server.listen((request) {
      pageRequests++;
      final title = request.uri.path == '/one'
          ? 'Wildlife Documentary'
          : 'Next Page';
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        '<!doctype html><title>$title</title><p>Fixture page</p>',
      );
      unawaited(request.response.close());
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings(prefs);
    final field = find.byKey(const ValueKey('workspace-address'));
    final titleButton = find.byKey(const ValueKey('workspace-address-title'));
    final panel = find.byKey(const ValueKey('workspace-address-suggestions'));
    final browser = find.byType(EmbeddedBrowser);

    Future<void> waitFor(bool Function() check, String description) async {
      final clock = Stopwatch()..start();
      while (!check() && clock.elapsed < const Duration(seconds: 15)) {
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final state = browser.evaluate().isEmpty
          ? null
          : tester.state<EmbeddedBrowserState>(browser);
      expect(
        check(),
        isTrue,
        reason:
            '$description: requests=$pageRequests '
            'current=${state?.current}, title=${state?.pageTitle}, '
            'error=${state?.error}, failed=${state?.failedAddress}, '
            'history=${BrowserHistory(prefs).visits}',
      );
    }

    Future<void> type(String text) async {
      await tester.tap(titleButton.evaluate().isNotEmpty ? titleButton : field);
      await tester.pump();
      await tester.enterText(field, text);
      await tester.pump();
    }

    await tester.pumpWidget(
      P4PlayerApp(settings: settings, initialAddress: first.toString()),
    );
    await waitFor(
      () => BrowserHistory(prefs).titleFor(first) == 'Wildlife Documentary',
      'records the real page title',
    );
    await type(second.toString());
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await waitFor(
      () => BrowserHistory(prefs).titleFor(second) == 'Next Page',
      'visits a different web page',
    );
    await type('wildlfie');
    final match = find.descendant(
      of: panel,
      matching: find.text('Wildlife Documentary'),
    );
    await waitFor(
      () => match.evaluate().isNotEmpty,
      "matching suggestion appears",
    );
    if (Platform.isAndroid) {
      expect(
        tester.getRect(panel).width,
        tester.view.physicalSize.width / tester.view.devicePixelRatio,
      );
    } else {
      expect(tester.getRect(panel).width, tester.getRect(field).width);
    }
    await tester.tap(match);
    await waitFor(() {
      final state = tester.state<EmbeddedBrowserState>(browser);
      return state.current == first &&
          state.pageTitle == 'Wildlife Documentary';
    }, 'selecting the suggestion opens its URL');
    expect(panel, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
