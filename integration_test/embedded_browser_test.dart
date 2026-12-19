import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/browser_manifest_probe_script.dart';
import 'package:p4player/browser_page_memory.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/web_video_resolver.dart';
import 'package:p4player/video_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> waitFor(
  WidgetTester tester,
  bool Function() check,
  String action,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  do {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await tester.pump();
    if (check()) return;
  } while (DateTime.now().isBefore(deadline));
  fail('Timed out: $action');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('browser notices overlay a narrow native WebView', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final initialAddress = Uri.parse('about:blank');
    final browserKey = GlobalKey<EmbeddedBrowserState>();
    late StateSetter rebuild;
    await tester.pumpWidget(
      FluentApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return Center(
              child: SizedBox(
                width: 300,
                height: 320,
                child: EmbeddedBrowser(
                  key: browserKey,
                  history: BrowserHistory(preferences),
                  memory: BrowserPageMemory(initialAddress),
                  visible: true,
                  onChanged: () {},
                  onRestoreHistory: (_) {},
                  onPrepare: (_) async => false,
                  onPlay: (_, _, _) async {},
                  onStop: () async {},
                  inlinePlayer: const SizedBox.shrink(),
                ),
              ),
            );
          },
        ),
      ),
    );
    await waitFor(
      tester,
      () => browserKey.currentState?.controller != null,
      'native WebView creation',
    );
    final browser = browserKey.currentState!;
    final webView = find.byType(InAppWebView);
    final viewport = tester.getRect(webView);
    final background = find.byKey(const ValueKey('browser-notice-background'));

    void expectFloatingNotice(String label) {
      expect(find.text(label), findsOneWidget);
      expect(tester.getRect(webView), viewport);
      expect(
        tester.getTopLeft(background),
        viewport.topLeft + const Offset(8, 8),
      );
      final decoration =
          tester.widget<DecoratedBox>(background).decoration as BoxDecoration;
      expect(decoration.color!.a, allOf(greaterThan(0), lessThan(1)));
    }

    rebuild(() {
      // The blank fixture has no tracked HTTP(S) address. A late initial
      // history notification must not look like a navigation during the test.
      browser.current = null;
      browser.handoffToken = 'fixture-token';
    });
    await tester.pump();
    expectFloatingNotice('Opening in P4Player...');
    await tester.tap(find.byKey(const ValueKey('cancel-browser-opening')));
    await waitFor(
      tester,
      () => background.evaluate().isEmpty,
      'cancel removes preparation notice',
    );

    const failure = 'No source produced a playable frame.';
    rebuild(() => browser.error = failure);
    await tester.pump();
    expectFloatingNotice(failure);
    await tester.tap(find.byKey(const ValueKey('dismiss-browser-notice')));
    await tester.pump();
    expect(background, findsNothing);
    expect(tester.getRect(webView), viewport);
  });

  testWidgets('titles use media identity and scope, not player vocabulary', (
    tester,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final root = 'http://127.0.0.1:${server.port}';
    final fixtures = <String, (String, Map<String, String?>)>{
      '/collection': (
        '''
          <title>Archive | Studio</title><main><h1>Archive</h1>
          <section><h2>雾</h2><video src="/mist.mp4" aria-label="動画" preload="none"></video></section>
          <section><figure><video src="/lenses.mp4" aria-label="Player" preload="none"></video>
          <figcaption>如何制作一个播放器</figcaption></figure></section>
          <section><button id="control">Bekijk de video</button>
          <video src="/unknown.mp4" aria-labelledby="control" preload="none"></video></section>
          <aside><h1>Obchod s reklamou</h1></aside></main>
        ''',
        {'/mist.mp4': '雾', '/lenses.mp4': '如何制作一个播放器', '/unknown.mp4': null},
      ),
      '/structured': (
        '''
          <title>Portal</title><main><h1>From the archive</h1>
          <script type="application/ld+json">
            {"@type":"VideoObject","name":"Different episode"}
          </script>
          <script type="application/ld+json">
            {"@graph":[{"@type":"Article","video":[{"@type":"VideoObject",
              "contentUrl":"/episode.mp4","name":"Épisode 4 : Le vent"}]}]}
          </script>
          <video src="/episode.mp4" aria-label="Player" preload="none"></video></main>
        ''',
        {'/episode.mp4': 'Épisode 4 : Le vent'},
      ),
      '/publisher': (
        '''
          <title>Watch | Studio</title>
          <meta property="og:title" content="石桥 · 第 3 集 | Studio">
          <meta property="og:site_name" content="Studio">
          <video src="/bridge.mp4" aria-label="Ver" preload="none"></video>
        ''',
        {'/bridge.mp4': '石桥 · 第 3 集'},
      ),
      '/bootstrap': (
        '''
          <title>Rivers of Basalt | Bonus footage | Archive</title>
          <meta name="description" content="Rivers of Basalt documents the spring flood.">
          <main><h1></h1>
          <script>
            const unrelated = {"src":"/preview.mp4","headline":"Bonus footage"};
          </script>
          <script>
            const state = {"mediaUrl":"/rivers.mp4","metadata":{"display_name":"Rivers of Basalt"}};
          </script>
          <video src="/rivers.mp4" aria-label="Viewer" preload="none"></video></main>
        ''',
        {'/rivers.mp4': 'Rivers of Basalt'},
      ),
      '/page-bootstrap': (
        '''
          <title>春潮</title>
          <meta name="description" content="春潮">
          <main><h1></h1><script type="application/json">
            {"pageUrl":"/page-bootstrap","url":"/original.m3u8","details":{"workTitle":"春潮"}}
          </script>
          <video src="/variant.mp4" preload="none"></video></main>
        ''',
        {'/variant.mp4': '春潮'},
      ),
      '/document-title-only': (
        '''
          <title>夜间渡船为什么改线？</title>
          <main><video src="/ferry.mp4" preload="none"></video></main>
          <aside><h2>Reader comments</h2></aside>
        ''',
        {'/ferry.mp4': '夜间渡船为什么改线？'},
      ),
      '/controls': (
        '''
          <title>Visualizador</title>
          <video src="/bare.mp4" aria-label="Visualizador" preload="none"></video>
        ''',
        {'/bare.mp4': 'Visualizador'},
      ),
    };
    server.listen((request) async {
      final fixture = fixtures[request.uri.path];
      final response = request.response;
      if (fixture == null) {
        response.statusCode = HttpStatus.notFound;
      } else {
        response.headers.contentType = ContentType.html;
        response.write('<!doctype html><meta charset="utf-8">${fixture.$1}');
      }
      await response.close();
    });

    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final key = GlobalKey<EmbeddedBrowserState>();
    await tester.pumpWidget(
      FluentApp(
        home: EmbeddedBrowser(
          key: key,
          history: BrowserHistory(preferences),
          memory: BrowserPageMemory(Uri.parse('$root/collection')),
          visible: true,
          onChanged: () {},
          onRestoreHistory: (_) {},
          onPrepare: (_) async => false,
          onPlay: (_, _, _) async {},
          onStop: () async {},
          inlinePlayer: const SizedBox.shrink(),
        ),
      ),
    );
    for (final (index, entry) in fixtures.entries.indexed) {
      final expected = entry.value.$2;
      if (index > 0) {
        await key.currentState!.navigate(Uri.parse('$root${entry.key}'));
      }
      await waitFor(
        tester,
        () =>
            key.currentState?.progress == 100 &&
            (key.currentState?.discovered.values
                    .map((v) => v.uri.path)
                    .toSet()
                    .containsAll(expected.keys) ??
                false),
        'video discovery for ${entry.key}',
      );
      final browser = key.currentState!;
      final result = await browser.controller!.callAsyncJavaScript(
        functionBody: 'return window.__p4playerReadVideoDetails(ids);',
        arguments: {
          'ids': expected.keys
              .map(
                (path) => browser.discovered[Uri.parse('$root$path')]!.anchor!,
              )
              .toList(),
        },
      );
      expect(result?.error, isNull);
      final details = result?.value as List;
      expect(details.every((value) => value is Map), isTrue);
      expect(
        details.map((item) => VideoDetails.decode(item, fromPage: true).title),
        orderedEquals(expected.values),
        reason: entry.key,
      );
    }
  });

  testWidgets(
    'embedded WebView sees dynamic videos and navigates its own history',
    (tester) async {
      final counts = <String, int>{};
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final root = 'http://127.0.0.1:${server.port}';
      final childPage = const HtmlEscape(HtmlEscapeMode.attribute)
          .convert(r"""<!doctype html>
          <title>Reproductor</title>
          <video src="/child.mp4" title="Lecteur" aria-label="Reproduire" preload="none" style="width:300px;height:150px"></video>
          <script>
            addEventListener('message', (event) => {
              if (event.data === 'fixture-ping') {
                parent.postMessage({fixtureReady: true}, '*');
                return;
              }
              if (event.data !== 'simulate-site-volume') return;
              const video = document.querySelector('video');
              video.muted = false;
              video.dispatchEvent(new Event('play'));
              parent.postMessage({fixtureQuiet: video.muted && video.paused}, '*');
            });
          </script>""");
      server.listen((request) async {
        final path = request.uri.path;
        counts.update(path, (value) => value + 1, ifAbsent: () => 1);
        final response = request.response;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.headers.contentType = ContentType.html;
        if (path == '/watch') {
          response.write(r'''
          <!doctype html><html><head><title>Fixture player</title></head>
          <body style="min-height:2400px"><div style="height:80px"></div><script>
            setTimeout(() => {
              for (const [name, url] of [['First fixture', '/first.mp4'],
                                         ['Second fixture', '/second.mp4']]) {
                const video = document.createElement('video');
                video.preload = 'none';
                video.src = url;
                video.title = name;
                const player = document.createElement('div');
                player.style.cssText = 'width:300px;height:150px;position:relative';
                const chrome = document.createElement('button');
                chrome.style.cssText = 'position:absolute;left:0;bottom:0';
                chrome.textContent = 'site custom control';
                player.append(video, chrome);
                const section = document.createElement('section');
                section.innerHTML = '<p>A detailed recording of the stone bridge and nearby cliffs.</p><aside>Unrelated advertisement about scratch tickets.</aside>';
                section.append(player);
                document.body.append(section);
              }
            }, 120);
          </script></body></html>''');
        } else if (path == '/opaque-hls' || path == '/opaque-mp4') {
          final urls = path == '/opaque-hls'
              ? ['/variant', '/master', '/not-a-playlist', '/protected-hls']
              : ['/init-only', '/fragment-only', '/secure-file', '/whole-file'];
          response.write('''
            <!doctype html><title>Opaque video fixture</title>
            <video style="width: 300px; height: 150px"></video>
            <script>
              const video = document.querySelector('video');
              video.src = URL.createObjectURL(new MediaSource());
              Promise.all(${jsonEncode(urls)}.map(url => fetch(url).then(r => r.arrayBuffer())))
                .catch(() => {});
            </script>
          ''');
        } else if ([
          '/master',
          '/variant',
          '/not-a-playlist',
          '/protected-hls',
        ].contains(path)) {
          response.headers.contentType = ContentType('audio', 'mpegurl');
          response.write(switch (path) {
            '/master' =>
              '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200000\n/variant\n',
            '/variant' =>
              '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\n/chunk\n',
            '/protected-hls' => '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="/key"\n#EXTINF:5,\n/chunk\n',
            _ => 'Not a manifest',
          });
        } else if ([
          '/init-only',
          '/fragment-only',
          '/secure-file',
          '/whole-file',
        ].contains(path)) {
          List<int> box(String tag, List<int> data) => [
            0,
            0,
            0,
            data.length + 8,
            ...ascii.encode(tag),
            ...data,
          ];
          final ftyp = box('ftyp', ascii.encode('isom'));
          final moov = box(
            'moov',
            path == '/secure-file' ? box('pssh', [1]) : [1],
          );
          final moof = box('moof', [1]);
          final mdat = box('mdat', [1, 2, 3]);
          final bytes = switch (path) {
            '/init-only' => [...ftyp, ...moov],
            '/fragment-only' => [...moof, ...mdat],
            _ => [...ftyp, ...moov, ...moof, ...mdat],
          };
          response.headers.contentType = ContentType('video', 'mp4');
          if (request.headers.value(HttpHeaders.rangeHeader) ==
              'bytes=0-65535') {
            response.statusCode = HttpStatus.partialContent;
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${bytes.length - 1}/${bytes.length}',
            );
          }
          response.add(bytes);
        } else if (path == '/shadow-media') {
          response.write(r'''
          <!doctype html><title>Open shadow media fixture</title>
          <div id="component"></div>
          <script>
            setTimeout(() => {
              const root = document.querySelector('#component').attachShadow({mode:'open'});
              const video = document.createElement('video');
              video.style.cssText = 'width:320px;height:180px;display:block';
              root.append(video);
              video.src = URL.createObjectURL(new MediaSource());
              for (const path of ['/plain-xml', '/protected-xml', '/typed-protected', '/adaptive-stream']) {
                fetch(path).then(r => r.text()).catch(() => {});
              }
            }, 120);
          </script>''');
        } else if (path == '/plain-xml' ||
            path == '/protected-xml' ||
            path == '/typed-protected' ||
            path == '/adaptive-stream') {
          response.headers.contentType = ContentType(
            'application',
            path == '/typed-protected' || path == '/adaptive-stream'
                ? 'dash+xml'
                : 'xml',
          );
          response.write(switch (path) {
            '/plain-xml' => '<catalog/>',
            '/protected-xml' || '/typed-protected' =>
              '<MPD><Period><ContentProtection/></Period></MPD>',
            _ => '<MPD><Period/></MPD>',
          });
        } else if (path == '/with-missing-resource') {
          response.write('''
            <!doctype html><title>Healthy main document</title>
            <p>Healthy main document</p><img src="/missing-image.png">
          ''');
        } else if (path == '/missing-image.png') {
          response.statusCode = HttpStatus.notFound;
        } else if (path == '/spa') {
          response.write(r'''
          <!doctype html><title>Same-document fixture</title>
          <main><video title="Old route" src="/spa-old.mp4" preload="none"></video></main>
          <script>
            const render = () => {
              const names = location.hash === '#second' ? ['new-a', 'new-b'] :
                location.hash === '#empty' ? [] : ['old'];
              document.querySelector('main').replaceChildren(...names.map(name => {
                const video = document.createElement('video');
                video.title = name;
                video.preload = 'none';
                video.src = '/spa-' + name + '.' + 'mp4';
                return video;
              }));
            };
            window.switchFixtureRoute = (hash, replace) => {
              history[replace ? 'replaceState' : 'pushState']({}, '', hash);
              render();
            };
            addEventListener('popstate', render);
          </script>''');
        } else if (path == '/framed') {
          response.write(
            '''<!doctype html><title>Les ponts de pierre du Jura | Archive</title>
            <main><h1></h1>
            <div style="width:364px;height:204px">
              <script>window.watchData = {"url":"/child.mp4","details":{"name":"Les ponts de pierre du Jura"}};</script>
              <iframe srcdoc="$childPage" style="width:360px;height:200px"></iframe>
              <script type="application/json">{"source":"$root/child.mp4"}</script>
            </div></main>
            <script>
              addEventListener('message', (event) => {
                if (event.source === document.querySelector('iframe').contentWindow &&
                    event.data && typeof event.data === 'object') {
                  if (event.data.fixtureReady === true) window.fixtureReady = true;
                  if (typeof event.data.fixtureQuiet === 'boolean') window.fixtureQuiet = event.data.fixtureQuiet;
                }
              });
            </script>''',
          );
        } else {
          response.write(
            '<!doctype html><title>Other page</title><p>Other page</p>',
          );
        }
        await response.close();
      });

      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      WebVideo? selected;
      VideoDetails? selectedDetails;
      String? failedProbe;
      final browserKey = GlobalKey<EmbeddedBrowserState>();
      var returns = 0;
      Completer<void>? stopGate;
      Completer<void>? prepareGate;
      final history = BrowserHistory(preferences);
      final memory = BrowserPageMemory(Uri.parse('$root/home'));
      await tester.pumpWidget(
        FluentApp(
          home: StatefulBuilder(
            builder: (context, update) {
              final browser = browserKey.currentState;
              final count = browser?.discovered.length ?? 0;
              return Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        key: const ValueKey('browser-back'),
                        onPressed: browser?.canBack == true
                            ? () => browser!.step(-1)
                            : null,
                        icon: const Icon(FluentIcons.back),
                      ),
                      IconButton(
                        key: const ValueKey('browser-forward'),
                        onPressed: browser?.canForward == true
                            ? () => browser!.step(1)
                            : null,
                        icon: const Icon(FluentIcons.forward),
                      ),
                      IconButton(
                        key: const ValueKey('browser-refresh'),
                        onPressed: browser?.canReload == true
                            ? browser!.refresh
                            : null,
                        icon: const Icon(FluentIcons.refresh),
                      ),
                      Button(
                        onPressed: browser?.canPlayHere == true
                            ? browser!.playHere
                            : null,
                        child: Text('Play here ($count)'),
                      ),
                      Text(browser?.current?.toString() ?? ''),
                    ],
                  ),
                  Expanded(
                    child: EmbeddedBrowser(
                      key: browserKey,
                      history: history,
                      memory: memory,
                      visible: true,
                      onChanged: () => update(() {}),
                      onRestoreHistory: (_) {},
                      onPrepare: (candidate) async {
                        await prepareGate?.future;
                        return candidate.uri.path != failedProbe;
                      },
                      onPlay: (video, _, details) async {
                        selected = video;
                        selectedDetails = details;
                      },
                      onStop: () async {
                        returns++;
                        await stopGate?.future;
                      },
                      inlinePlayer: const Text('Inline fixture playback'),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );

      Future<void> go(String path) async {
        await browserKey.currentState!.navigate(Uri.parse('$root$path'));
        await tester.pump();
      }

      await waitFor(
        tester,
        () =>
            browserKey.currentState?.canReload == true &&
            browserKey.currentState?.progress == 100 &&
            counts.containsKey('/home'),
        'WebView initialization',
      );
      await go('/watch');
      await waitFor(
        tester,
        () => find.text('Play here (2)').evaluate().isNotEmpty,
        'dynamic video discovery',
      );
      final firstChoice = find.textContaining(RegExp(r'^\d+\. First fixture$'));
      final secondChoice = find.textContaining(
        RegExp(r'^\d+\. Second fixture$'),
      );
      await tester.tap(find.text('Play here (2)'));
      await waitFor(
        tester,
        () =>
            firstChoice.evaluate().isNotEmpty &&
            secondChoice.evaluate().isNotEmpty,
        'both named video choices appear',
      );
      final initialViewport = tester.getRect(find.byType(InAppWebView));
      final openingGate = prepareGate = Completer<void>();
      await tester.tap(secondChoice);
      await waitFor(
        tester,
        () => find.textContaining('Opening in P4Player').evaluate().isNotEmpty,
        'opening notice remains visible while preparing playback',
      );
      expect(tester.getRect(find.byType(InAppWebView)), initialViewport);
      expect(
        find.byKey(const ValueKey('cancel-browser-opening')),
        findsOneWidget,
      );
      final noticeBackground = find.byKey(
        const ValueKey('browser-notice-background'),
      );
      void expectTranslucentNotice() {
        final decoration =
            tester.widget<DecoratedBox>(noticeBackground).decoration
                as BoxDecoration;
        expect(decoration.color!.a, allOf(greaterThan(0), lessThan(1)));
      }

      expectTranslucentNotice();
      openingGate.complete();
      prepareGate = null;
      await waitFor(tester, () => selected != null, 'selected video handoff');
      expect(noticeBackground, findsNothing);
      expect(tester.getRect(find.byType(InAppWebView)), initialViewport);
      expect(selected!.uri.path, '/second.mp4');
      expect(selectedDetails?.title, 'Second fixture');
      expect(
        selectedDetails?.context.join(' '),
        contains('stone bridge and nearby cliffs'),
      );
      expect(
        selectedDetails?.context.join(' '),
        isNot(contains('scratch tickets')),
      );
      expect(find.text('Inline fixture playback'), findsOneWidget);
      expect(find.text('P4Player'), findsOneWidget);
      expect(browserKey.currentState!.current!.path, '/watch');
      final originalOpacity = await browserKey.currentState!.controller!
          .evaluateJavascript(
            source: "document.querySelector('video[title=\"Second fixture\"]').parentElement.style.getPropertyValue('opacity')",
          );
      expect(originalOpacity, '0');
      final state = browserKey.currentState!;
      final original = await state.controller!.evaluateJavascript(
        source: r'''(() => {
          const video = document.querySelector('video[title="Second fixture"]');
          video.muted = false;
          video.dispatchEvent(new Event('play'));
          return video.paused && video.muted && video.parentElement.inert;
        })()''',
      );
      expect(original, isTrue);
      final unchangedLayout = await state.controller!
          .callAsyncJavaScript(
            functionBody: """
          const bridge = window.flutter_inappwebview;
          const send = bridge.callHandler;
          let reports = 0;
          bridge.callHandler = function(name, payload, ...rest) {
            if (payload?.kind === 'layout') reports++;
            return send.call(this, name, payload, ...rest);
          };
          try {
            for (let frame = 0; frame < 10; frame++) {
              const item = document.createElement('span');
              item.style.display = 'none';
              document.body.append(item);
              await new Promise(requestAnimationFrame);
              item.remove();
            }
            await new Promise(requestAnimationFrame);
            return reports;
          } finally {
            bridge.callHandler = send;
          }
        """,
          )
          .timeout(const Duration(seconds: 8));
      expect(unchangedLayout?.value, 0);
      final overlay = find.byKey(const ValueKey('inline-browser-player'));
      final beforeScroll = tester.getTopLeft(overlay).dy;
      await browserKey.currentState!.controller!.evaluateJavascript(
        source: 'window.scrollBy(0, 45)',
      );
      await waitFor(
        tester,
        () => tester.getTopLeft(overlay).dy < beforeScroll - 5,
        'inline player follows web scrolling',
      );

      final stalled = stopGate = Completer<void>();
      await state
          .dismissInline(resume: true)
          .timeout(const Duration(seconds: 7));
      stalled.complete();
      stopGate = null;
      final restored = await state.controller!.evaluateJavascript(
        source: r'''(() => {
          const video = document.querySelector('video[title="Second fixture"]');
          return !video.parentElement.inert && video.paused;
        })()''',
      );
      expect(
        restored,
        isTrue,
        reason: 'A stalled native stop cannot hide the website indefinitely',
      );
      expect(state.canPlayHere, isTrue);

      await go('/other');
      await waitFor(
        tester,
        () => counts.containsKey('/other'),
        'second navigation',
      );
      await waitFor(
        tester,
        () => find.text('Play here (0)').evaluate().isNotEmpty,
        'full-page navigation clears the video list',
      );
      expect(returns, 1);
      final back = find.byKey(const ValueKey('browser-back'));
      final forward = find.byKey(const ValueKey('browser-forward'));
      await waitFor(
        tester,
        () => tester.widget<IconButton>(back).onPressed != null,
        'back enabled',
      );
      await tester.tap(back);
      await waitFor(
        tester,
        () => find.text('Play here (2)').evaluate().isNotEmpty,
        'back returns to video page',
      );
      await waitFor(
        tester,
        () => tester.widget<IconButton>(forward).onPressed != null,
        'forward enabled',
      );
      await tester.tap(forward);
      await waitFor(
        tester,
        () => find.text('$root/other').evaluate().isNotEmpty,
        'forward returns to other page',
      );
      final beforeRefresh = counts['/other'] ?? 0;
      await tester.tap(find.byKey(const ValueKey('browser-refresh')));
      await waitFor(
        tester,
        () => (counts['/other'] ?? 0) > beforeRefresh,
        'refresh issues a second request',
      );
      expect(
        preferences.getStringList('embeddedBrowserHistory'),
        contains('$root/watch'),
      );
      await go('/framed');
      await waitFor(
        tester,
        () => find.text('Play here (1)').evaluate().isNotEmpty,
        'iframe video discovery',
      );
      final frameReady = await state.controller!.callAsyncJavaScript(
        functionBody: '''
          const frame = document.querySelector('iframe');
          for (let i = 0; i < 25; i++) {
            if (window.fixtureReady) return true;
            frame.contentWindow.postMessage('fixture-ping', '*');
            await new Promise((resolve) => setTimeout(resolve, 60));
          }
          return false;
        ''',
      );
      expect(
        frameReady?.value,
        isTrue,
        reason: 'The child document can receive messages.',
      );
      selected = null;
      expect(
        await state.chooseVideo(state.discovered.values.toList()),
        isTrue,
        reason: state.error,
      );
      await waitFor(
        tester,
        () => selected != null,
        'iframe pause confirmation',
      );
      expect(selected!.uri.path, '/child.mp4');
      expect(selectedDetails?.title, 'Les ponts de pierre du Jura');
      await state.controller!.evaluateJavascript(
        source: "document.querySelector('iframe').contentWindow.postMessage('simulate-site-volume', '*')",
      );
      final confirmed = await state.controller!.callAsyncJavaScript(
        functionBody: '''
          for (let i = 0; i < 15; i++) {
            if (typeof window.fixtureQuiet === 'boolean') return window.fixtureQuiet;
            await new Promise((resolve) => setTimeout(resolve, 40));
          }
          return false;
        ''',
      );
      expect(confirmed?.value, isTrue);
      final browser = browserKey.currentState!;
      await browser.dismissInline();
      await go('/spa');
      await waitFor(
        tester,
        () =>
            browser.current?.path == '/spa' &&
            find.text('Play here (1)').evaluate().isNotEmpty,
        'initial video on the same-document fixture',
      );
      expect(browser.discovered.keys.single.path, '/spa-old.mp4');
      await browser.controller!.evaluateJavascript(
        source: "switchFixtureRoute('#second', false)",
      );
      await waitFor(
        tester,
        () => find.text('Play here (2)').evaluate().isNotEmpty,
        'same-document pushState replaces the video list',
      );
      expect(browser.current?.fragment, 'second');
      await tester.tap(find.text('Play here (2)'));
      await tester.pumpAndSettle();
      expect(find.textContaining(RegExp(r'^\d+\. new-a$')), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d+\. new-b$')), findsOneWidget);
      expect(find.textContaining('Old route'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await browser.controller!.evaluateJavascript(
        source: "switchFixtureRoute('#empty', true)",
      );
      await waitFor(
        tester,
        () =>
            browser.current?.fragment == 'empty' &&
            find.text('Play here (0)').evaluate().isNotEmpty,
        'same-document replaceState clears the video list',
      );
      await browser.controller!.evaluateJavascript(source: 'history.back()');
      await waitFor(
        tester,
        () =>
            browser.current?.path == '/spa' &&
            browser.current?.fragment == '' &&
            find.text('Play here (1)').evaluate().isNotEmpty,
        'same-document back discovers only the previous route video',
      );
      expect(browser.discovered.keys.single.path, '/spa-old.mp4');
      final button = await browser.controller!.evaluateJavascript(
        source: "document.querySelector('[data-p4p-inline-button]:not([hidden])')?.dataset.p4pInlineButton",
      );
      expect(button, matches(RegExp(r'^media-\d+$')));
      final activation = [
        {
          'kind': 'activate',
          'page': browser.current.toString(),
          'framePath': <String>[],
          'items': [
            {'url': '$root/unavailable.mp4', 'anchor': button},
            {'url': '$root/spa-old.mp4', 'anchor': button},
          ],
        },
      ];
      browser.lastWebPointer = null;
      expect(await browser.receiveVideo(activation), isFalse);
      selected = null;
      failedProbe = '/unavailable.mp4';
      browser.lastWebPointer = DateTime.now();
      expect(await browser.receiveVideo(activation), isTrue);
      await waitFor(
        tester,
        () => selected != null,
        'explicit video activation',
      );
      expect(selected!.uri.path, '/spa-old.mp4');
      await browser.dismissInline();

      await go('/with-missing-resource');
      await waitFor(
        tester,
        () =>
            browser.pageTitle == 'Healthy main document' &&
            browser.progress == 100 &&
            counts.containsKey('/missing-image.png'),
        'a healthy document with a missing image',
      );
      final banner = find.byKey(const ValueKey('browser-notice'));
      expect(banner, findsNothing);

      final webView = find.byType(InAppWebView);
      final callbacks = tester.widget<InAppWebView>(webView).platform.params;
      final native = browser.controller!;
      final healthy = WebUri('$root/with-missing-resource');
      final viewport = tester.getRect(webView);
      final loader = find.byKey(const ValueKey('browser-load-progress'));
      expect(loader, findsNothing);
      callbacks.onLoadStart!(native, healthy);
      callbacks.onProgressChanged!(native, 40);
      await tester.pump();
      expect(loader, findsOneWidget);
      expect(tester.getTopLeft(loader).dy, viewport.top);
      expect(tester.getRect(webView), viewport);
      callbacks.onProgressChanged!(native, 100);
      await tester.pump();
      expect(loader, findsNothing);
      expect(tester.getRect(webView), viewport);
      void report(
        WebUri address,
        WebResourceErrorType type, {
        bool main = true,
      }) {
        callbacks.onReceivedError!(
          native,
          WebResourceRequest(url: address, isForMainFrame: main),
          WebResourceError(type: type, description: 'Fixture error'),
        );
      }

      report(healthy, WebResourceErrorType.CANCELLED);
      report(WebUri('$root/old-request'), WebResourceErrorType.HOST_LOOKUP);
      report(healthy, WebResourceErrorType.HOST_LOOKUP, main: false);
      await tester.pump();
      expect(banner, findsNothing);

      report(healthy, WebResourceErrorType.HOST_LOOKUP);
      await tester.pump();
      expect(banner, findsOneWidget);
      expect(tester.getRect(webView), viewport);
      expectTranslucentNotice();
      expect(tester.getSize(noticeBackground).height, lessThanOrEqualTo(48));
      await tester.tap(find.byKey(const ValueKey('dismiss-browser-notice')));
      await tester.pump();
      expect(banner, findsNothing);
      expect(tester.getRect(webView), viewport);
      report(healthy, WebResourceErrorType.HOST_LOOKUP);
      await tester.pump();
      expect(
        banner,
        findsNothing,
        reason: 'Dismissing does not re-arm the same failure',
      );

      final offline = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final offlineAddress = Uri.parse(
        'http://127.0.0.1:${offline.port}/unreachable',
      );
      await offline.close();
      await browser.navigate(offlineAddress);
      await waitFor(
        tester,
        () => banner.evaluate().isNotEmpty,
        'a real main-document connection failure',
      );
      await go('/with-missing-resource');
      await waitFor(
        tester,
        () =>
            browser.current?.path == '/with-missing-resource' &&
            browser.progress == 100 &&
            banner.evaluate().isEmpty,
        'a successful navigation clears the failure',
      );

      // Run the same parser as the bridge against a synthetic WebM MPD.
      const sample = '''
        <MPD type="static"><Period>
          <AdaptationSet mimeType="video/webm" codecs="vp09.00.31.08">
            <Representation height="480" bandwidth="620000">
              <BaseURL>picture.webm</BaseURL><SegmentBase indexRange="32-127"/>
            </Representation>
          </AdaptationSet>
          <AdaptationSet mimeType="audio/webm; profile=demo" codecs="opus">
            <Representation bandwidth="96000">
              <BaseURL>sound.webm</BaseURL><SegmentBase indexRange="32-127"/>
            </Representation>
          </AdaptationSet>
        </Period></MPD>''';
      Future<Object?> pick(String xml) =>
          browser.controller!.evaluateJavascript(
            source:
                '''
          (() => {
            $browserManifestProbeScript
            const mpd = new DOMParser().parseFromString(${jsonEncode(xml)}, 'application/xml');
            const tracks = singleFileDashTracks(mpd.documentElement, 'https://fixture.example/manifest');
            return JSON.stringify(tracks);
          })()
        ''',
          );
      expect(
        await pick(sample),
        '{"video":"https://fixture.example/picture.webm","audio":"https://fixture.example/sound.webm"}',
      );
      expect(
        await pick(
          sample.replaceFirst(
            'sound.webm',
            'https://elsewhere.example/sound.webm',
          ),
        ),
        'null',
      );
      expect(
        await pick(sample.replaceFirst('codecs="opus"', 'codecs="unknown"')),
        'null',
      );

      await go('/shadow-media');
      await waitFor(
        tester,
        () => browser.discovered.keys.any(
          (uri) => uri.path == '/adaptive-stream',
        ),
        'a DASH manifest without a suffix for a video in an open shadow root',
      );
      expect(browser.discovered.keys.map((uri) => uri.path), [
        '/adaptive-stream',
      ]);
      expect(browser.discovered.values.single.anchor, isNotNull);
      selected = null;
      await tester.tap(find.text('Play here (1)'));
      await waitFor(
        tester,
        () => selected?.uri.path == '/adaptive-stream',
        'in-place open-shadow handoff',
      );
      expect(find.text('Inline fixture playback'), findsOneWidget);
      await browser.dismissInline();

      await go('/opaque-hls');
      await waitFor(
        tester,
        () =>
            browser.discovered.values.any(
              (video) => video.uri.path == '/master',
            ) &&
            [
              '/not-a-playlist',
              '/protected-hls',
            ].every((url) => (counts[url] ?? 0) >= 2),
        'extensionless HLS master and bounded playlist validation',
      );
      expect(browser.discovered.keys.map((uri) => uri.path), ['/master']);
      expect(browser.discovered.values.single.anchor, isNotNull);

      await go('/opaque-mp4');
      await waitFor(
        tester,
        () =>
            browser.discovered.values.any(
              (video) => video.uri.path == '/whole-file',
            ) &&
            [
              '/init-only',
              '/fragment-only',
              '/secure-file',
            ].every((url) => (counts[url] ?? 0) >= 2),
        'standalone fragmented MP4, not initialization, segment, or encrypted file',
      );
      expect(browser.discovered.keys.map((uri) => uri.path), ['/whole-file']);
      expect(browser.discovered.values.single.anchor, isNotNull);
      await browser.controller!.evaluateJavascript(
        source: '''
        document.querySelector('video').src = URL.createObjectURL(new MediaSource());
      ''',
      );
      await waitFor(
        tester,
        () => browser.discovered.isEmpty,
        'verified source expires when the original blob changes in place',
      );

      await browser.controller?.stopLoading();
      await browser.controller?.loadUrl(
        urlRequest: URLRequest(url: WebUri('about:blank')),
      );
      await waitFor(
        tester,
        () => browser.progress == 100,
        'WebView finishes blank-page cleanup',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
  testWidgets('workspace keeps independent tabs and restores cold web history', (
    tester,
  ) async {
    final visits = <String, int>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final root = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
    ).origin;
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
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings(prefs);
    await tester.pumpWidget(FluentApp(home: PageWorkspace(settings: settings)));
    await tester.pumpAndSettle();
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
      if (finder.evaluate().length != 1) return null;
      return tester.state<EmbeddedBrowserState>(finder);
    }

    Future<void> go(String value) async {
      await tester.tap(
        Platform.isAndroid
            ? find.byKey(const ValueKey('workspace-address-title'))
            : address,
      );
      await tester.pump();
      await tester.enterText(address, value);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
    }

    Future<void> waitPage(String path) async {
      await waitFor(
        tester,
        () =>
            browser()?.current?.path == path &&
            browser()?.progress == 100 &&
            browser()?.pageTitle == 'Fixture $path',
        path,
      );
      await tester.pump();
    }

    Future<void> step(Finder button, String to) async {
      await tester.tap(button);
      await tester.pump();
      await waitPage(to);
    }

    Future<void> newBrowser(String path) async {
      await tester.tap(tabs);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tab-list-new')));
      await tester.pumpAndSettle();
      await go('$root$path');
      await waitPage(path);
    }

    await go('$root/alpha');
    await waitPage('/alpha');
    await go('$root/beta');
    await waitPage('/beta');
    await go('p4p://settings');
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    await step(back, '/beta');
    await step(back, '/alpha');
    await step(forward, '/beta');

    await newBrowser('/two');
    await newBrowser('/three');
    await newBrowser('/four');
    expect(find.byType(EmbeddedBrowser, skipOffstage: false), findsNWidgets(3));
    final betaVisits = visits['/beta']!;
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    await tester.tap(find.text('$root/beta'));
    await waitPage('/beta');
    expect(visits['/beta'], greaterThan(betaVisits));
    await waitFor(
      tester,
      () => browser()?.canBack == true,
      'restored browser history',
    );
    await step(back, '/alpha');
    await step(forward, '/beta');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    settings.dispose();
  });
}
