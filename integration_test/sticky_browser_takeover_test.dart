import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/browser_page_memory.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'embedded_browser_test.dart' show waitFor;

const _watchPage = r'''
<!doctype html><title>Sticky takeover fixture</title>
<style>
  body { margin: 0; }
  main { padding-top: 36px; }
  video { display: block; width: 280px; height: 158px; }
  #same { margin-left: 64px; margin-top: 24px; }
</style>
<main id="fixture"><video id="original" preload="none" src="/clip.mp4"></video></main>
<script>
  window.addFixtureVideo = (id, path) => {
    const video = document.createElement('video');
    video.id = id;
    video.preload = 'none';
    video.src = path;
    document.getElementById('fixture').append(video);
  };
</script>
''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'takeover survives a missing anchor and reattaches to the same source',
    (tester) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final response = request.response;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        switch (request.uri.path) {
          case '/watch':
            response.headers.contentType = ContentType.html;
            response.write(_watchPage);
          case '/left':
            response.headers.contentType = ContentType.html;
            response.write('<!doctype html><title>Other document</title>');
          default:
            // The host substitutes test callbacks for the native decoder:
            // WebView layout, discovery and the media lock run unchanged.
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      final root = 'http://127.0.0.1:${server.port}';

      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final key = GlobalKey<EmbeddedBrowserState>();
      final history = BrowserHistory(preferences);
      final memory = BrowserPageMemory(Uri.parse('$root/watch'));
      var plays = 0, stops = 0;
      await tester.pumpWidget(
        FluentApp(
          home: EmbeddedBrowser(
            key: key,
            history: history,
            memory: memory,
            visible: true,
            onChanged: () {},
            onRestoreHistory: (_) {},
            onPrepare: (_) async => true,
            onPlay: (_, _, _) async {
              plays++;
            },
            onStop: () async {
              stops++;
            },
            inlinePlayer: const Text('Sticky takeover playback'),
          ),
        ),
      );
      await waitFor(tester, () {
        final browser = key.currentState;
        return browser != null &&
            browser.controller != null &&
            browser.discovered.containsKey(Uri.parse('$root/clip.mp4'));
      }, 'discover the original video location');

      final browser = key.currentState!;
      final controller = browser.controller!;
      Future<dynamic> script(String source) => controller
          .evaluateJavascript(source: source)
          .timeout(const Duration(seconds: 5));
      final clip = browser.discovered[Uri.parse('$root/clip.mp4')]!;
      expect(
        await browser.chooseVideo([clip]).timeout(const Duration(seconds: 10)),
        isTrue,
      );
      final overlay = find.byKey(const ValueKey('inline-browser-player'));
      await waitFor(
        tester,
        () => overlay.evaluate().isNotEmpty,
        'initial overlay appears',
      );
      final initialX = browser.inlineBounds!.x;
      final dockLabel = find.byKey(const ValueKey('inline-browser-dock-label'));
      final takeoverToken = browser.handoffToken;

      await script("document.querySelector('#original').remove();");
      await waitFor(tester, () {
        return overlay.evaluate().isNotEmpty && dockLabel.evaluate().isNotEmpty;
      }, 'missing target moves the overlay instead of removing it');
      final docked = tester.getRect(overlay);
      final viewport = tester.getRect(find.byType(InAppWebView));
      expect(docked.width, greaterThan(0));
      expect(docked.height, greaterThan(0));
      expect(docked.left, greaterThanOrEqualTo(viewport.left));
      expect(docked.top, greaterThanOrEqualTo(viewport.top));
      expect(docked.right, lessThanOrEqualTo(viewport.right + 1));
      expect(docked.bottom, lessThanOrEqualTo(viewport.bottom + 1));
      expect(browser.handoffToken, takeoverToken);
      expect(plays, 1);
      expect(stops, 0);

      final unrelated = await controller
          .callAsyncJavaScript(
            functionBody: """
          window.addFixtureVideo('other', '/other.mp4');
          await new Promise(requestAnimationFrame);
          await new Promise(requestAnimationFrame);
          return document.querySelector('#other').closest('[inert]') !== null;
        """,
          )
          .timeout(const Duration(seconds: 5));
      await tester.pump();
      expect(
        unrelated?.value,
        isFalse,
        reason: 'An unrelated replacement must not become the inline target.',
      );
      expect(tester.getRect(overlay), docked);

      await script("window.addFixtureVideo('same', '/clip.mp4');");
      await waitFor(tester, () {
        final bounds = browser.inlineBounds;
        return overlay.evaluate().isNotEmpty &&
            dockLabel.evaluate().isEmpty &&
            bounds != null &&
            (bounds.x - initialX - 64).abs() < 4;
      }, 'same source rebinds at the replacement video');
      expect(browser.handoffToken, takeoverToken);
      expect(
        plays,
        1,
        reason: 'Rebinding must not restart the backing player.',
      );
      expect(stops, 0);
      expect(
        await script(r'''(() => {
        const video = document.querySelector('#same');
        video.muted = false;
        video.dispatchEvent(new Event('play'));
        return video.muted && video.paused;
      })()'''),
        isTrue,
        reason: 'The video at the replacement anchor remains suppressed.',
      );

      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri('$root/left')),
      );
      await waitFor(
        tester,
        () =>
            browser.current?.path == '/left' &&
            browser.handoffToken == null &&
            overlay.evaluate().isEmpty,
        'navigation stops the active takeover',
      );
      expect(stops, 1);
    },
  );
}
