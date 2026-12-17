import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/main.dart';
import 'package:p4player/playback_view.dart';
import 'package:p4player/web_video_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

// These pages are external publisher-authorized demos, not CI dependencies.
// Use --dart-define=P4PLAYER_PUBLIC_WEB_TESTS=true to run against the live sites.
const _enabled = bool.fromEnvironment('P4PLAYER_PUBLIC_WEB_TESTS');

const _cases = <_PublicCase>[
  _PublicCase(
    'MDN direct MP4 or WebM',
    'https://mdn.github.io/learning-area/html/multimedia-and-embedding/'
        'video-and-audio-content/multiple-video-formats.html',
    {'rabbit320.mp4', 'rabbit320.webm'},
    'mdn.github.io',
  ),
  // Big Buck Bunny: (c) 2008 Blender Foundation, CC BY 3.0.
  // https://peach.blender.org/about/
  _PublicCase(
    'hls.js MSE HLS master',
    'https://hlsjs.video-dev.org/demo/basic-usage.html',
    {'x36xhzz.m3u8'},
    'test-streams.mux.dev',
  ),
  _PublicCase(
    'DASH-IF MSE segmented DASH manifest',
    'https://reference.dashif.org/dash.js/latest/samples/'
        'dash-if-reference-player/index.html',
    {'bbb_30fps.mpd'},
    'dash.akamaized.net',
    loadButton: '#btn-load',
  ),
  _PublicCase(
    'MDN SourceBuffer manifest-free fragmented MP4',
    'https://mdn.github.io/dom-examples/sourcebuffer/',
    {'frag_bunny.mp4'},
    'mdn.github.io',
    loadButton: '#load',
  ),
];

class _PublicCase {
  const _PublicCase(
    this.name,
    this.page,
    this.mediaFiles,
    this.mediaHost, {
    this.loadButton,
  });

  final String name, page, mediaHost;
  final Set<String> mediaFiles;
  final String? loadButton;

  bool isSource(WebVideo video) =>
      video.uri.host == mediaHost &&
      mediaFiles.contains(video.uri.pathSegments.lastOrNull);
}

Future<T> _waitFor<T extends Object>(
  WidgetTester tester,
  FutureOr<T?> Function() read,
  String phase, {
  Duration timeout = const Duration(seconds: 25),
  String Function()? details,
}) async {
  final deadline = Stopwatch()..start();
  while (deadline.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
    final result = await read();
    if (result != null) return result;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('Timed out waiting for $phase. ${details?.call() ?? ''}');
}

Future<dynamic> _js(InAppWebViewController web, String script) =>
    web.evaluateJavascript(source: script).timeout(const Duration(seconds: 5));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final sample in _cases) {
    testWidgets(
      '${sample.name}: discover and play inline',
      skip: !_enabled || (!Platform.isWindows && !Platform.isAndroid),
      (tester) async {
        MediaKit.ensureInitialized();
        SharedPreferences.setMockInitialValues({});
        final settings = AppSettings(await SharedPreferences.getInstance());
        await tester.pumpWidget(
          P4PlayerApp(settings: settings, initialAddress: sample.page),
        );
        try {
          final finder = find.byType(EmbeddedBrowser);
          final browser = await _waitFor(
            tester,
            () => finder.evaluate().isEmpty
                ? null
                : tester.state<EmbeddedBrowserState>(finder),
            'the browser tab',
          );
          final web = await _waitFor(
            tester,
            () => browser.progress == 100 && browser.pageTitle != null
                ? browser.controller
                : null,
            'the public example page',
            details: () =>
                'Page: ${browser.current}; title: ${browser.pageTitle}; '
                'notice: ${browser.error}; failed: ${browser.failedAddress}',
          );
          expect(browser.failedAddress, isNull);
          final address = browser.current;
          expect(address?.host, Uri.parse(sample.page).host);

          if (sample.loadButton case final selector?) {
            // Operate the publisher's ordinary Load control. Do not inject a
            // stream URL, replace the page player, or fake discovery.
            final clicked = await _js(web, '''
              (() => {
                const button = document.querySelector(${jsonEncode(selector)});
                if (!button) return false;
                button.click();
                return true;
              })()
            ''');
            expect(clicked, isTrue, reason: 'Public page Load control changed');
          }

          final source = await _waitFor(
            tester,
            () => browser.discovered.values
                .where(
                  (video) => sample.isSource(video) && video.anchor != null,
                )
                .firstOrNull,
            'an anchored source from the expected public media',
            details: () =>
                'Seen: ${browser.discovered.values.map((video) => '${video.uri.host}${video.uri.path}'
                    ' (format=${video.format}, anchored=${video.anchor != null})').join(', ')}',
          );

          await _js(
            web,
            "document.querySelector('video')?.scrollIntoView({block: 'center'})",
          );
          // Use the real source selection, decoder, WebView lock, and player.
          // Selecting one real candidate avoids opening a UI selection dialog.
          bool? handedOff;
          unawaited(
            browser.chooseVideo([source]).then((value) {
              handedOff = value;
            }),
          );
          final succeeded = await _waitFor(
            tester,
            () => handedOff,
            'the real native handoff',
            timeout: const Duration(seconds: 45),
            details: () => 'Browser notice: ${browser.error}',
          );
          expect(succeeded, isTrue, reason: browser.error);
          expect(browser.current, address, reason: 'Keep the original page');
          expect(browser.inlineUri, source.uri);
          expect(browser.inlineBounds, isNotNull);
          final overlay = find.byKey(const ValueKey('inline-browser-player'));
          expect(overlay, findsOneWidget);
          expect(tester.getRect(overlay).width, greaterThan(0));
          expect(tester.getRect(overlay).height, greaterThan(0));
          final playback = tester.widget<PlaybackView>(
            find.byType(PlaybackView),
          );
          expect(playback.error, isNull);
          expect(playback.player.state.width ?? 0, greaterThan(0));
          expect(playback.player.state.height ?? 0, greaterThan(0));
          final previousPosition = playback.player.state.position;
          await _waitFor(
            tester,
            () =>
                playback.player.state.position >
                    previousPosition + const Duration(milliseconds: 250)
                ? true
                : null,
            'native playback to advance',
            details: () => 'Browser notice: ${browser.error}',
          );
          expect(
            await _js(web, '''
              (() => {
                const original = document.querySelector('video');
                return !!original && original.paused && original.muted;
              })()
            '''),
            isTrue,
            reason: 'The site video must not play underneath the native player',
          );

          final player = playback.player;
          final target = player.state.duration ~/ 2;
          expect(target, greaterThan(const Duration(seconds: 1)));
          await player.pause().timeout(const Duration(seconds: 5));
          await player.seek(target).timeout(const Duration(seconds: 10));
          await _waitFor(
            tester,
            () => (player.state.position - target).inMilliseconds.abs() < 900
                ? true
                : null,
            'native playback to seek to the middle of the sample',
          );
          await player.play().timeout(const Duration(seconds: 5));
          await _waitFor(
            tester,
            () =>
                player.state.position >
                    target + const Duration(milliseconds: 250)
                ? true
                : null,
            'native playback to continue after seeking',
          );

          await browser.dismissInline().timeout(const Duration(seconds: 10));
          await tester.pump();
          expect(overlay, findsNothing);
          expect(browser.current, address);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  }
}
