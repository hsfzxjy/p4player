import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/embedded_browser.dart';
import 'package:p4player/main.dart';
import 'package:p4player/playback_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _enabled = bool.fromEnvironment('P4PLAYER_NATIVE_RECOVERY_TEST');

Future<T> _waitFor<T extends Object>(
  WidgetTester tester,
  T? Function() read,
  String label, {
  Duration timeout = const Duration(seconds: 25),
}) async {
  final clock = Stopwatch()..start();
  while (clock.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
    if (read() case final value?) return value;
    await Future<void>.delayed(const Duration(milliseconds: 75));
  }
  fail('Timed out waiting for $label');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'native HTTP failure retains takeover and manual retry recovers',
    skip: !_enabled || !Platform.isWindows,
    (tester) async {
      // The fixture is generated locally; no downloads or stored binary.
      final directory = await Directory.systemTemp.createTemp('p4p-recovery-');
      final clip = File('${directory.path}/clip.mp4');
      addTearDown(() async {
        if (await clip.exists()) await clip.delete();
        await directory.delete();
      });
      final encode = await Process.run('ffmpeg.exe', [
        '-hide_banner',
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        'testsrc2=size=320x180:rate=24',
        '-t',
        '25',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-pix_fmt',
        'yuv420p',
        '-movflags',
        '+faststart',
        clip.path,
      ]).timeout(const Duration(seconds: 20));
      expect(encode.exitCode, 0, reason: '${encode.stderr}');
      final bytes = await clip.readAsBytes();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final root = 'http://127.0.0.1:${server.port}';
      var unavailable = false;
      var successfulRequests = 0, refusedRequests = 0;
      server.listen((request) async {
        final response = request.response;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        try {
          if (request.uri.path == '/watch') {
            response.headers.contentType = ContentType.html;
            response.write('''
<!doctype html><title>Native recovery fixture</title>
<video preload="none" src="/clip.mp4" style="width:340px;max-width:100%;height:190px"></video>
''');
          } else if (request.uri.path != '/clip.mp4') {
            response.statusCode = HttpStatus.notFound;
          } else if (unavailable) {
            refusedRequests++;
            response.statusCode = HttpStatus.serviceUnavailable;
            response.contentLength = 0;
          } else {
            successfulRequests++;
            _writeVideo(request, bytes);
          }
          await response.close();
        } on IOException {
          // The native probe may close a buffered range after rendering a frame.
        }
      });

      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        P4PlayerApp(settings: settings, initialAddress: '$root/watch'),
      );
      try {
        final browserFinder = find.byType(EmbeddedBrowser);
        final browser = await _waitFor(
          tester,
          () => browserFinder.evaluate().isEmpty
              ? null
              : tester.state<EmbeddedBrowserState>(browserFinder),
          'embedded browser',
        );
        final source = await _waitFor(
          tester,
          () => browser.discovered.values
              .where(
                (video) =>
                    video.uri.path == '/clip.mp4' && video.anchor != null,
              )
              .firstOrNull,
          'anchored local MP4',
        );
        bool? handedOff;
        unawaited(browser.chooseVideo([source]).then((ok) => handedOff = ok));
        expect(
          await _waitFor(tester, () => handedOff, 'real decoder handoff'),
          isTrue,
          reason: browser.error,
        );
        final originalToken = browser.handoffToken;
        expect(originalToken, isNotNull);
        final overlay = find.byKey(const ValueKey('inline-browser-player'));
        final playerFinder = find.byType(PlaybackView);
        PlaybackView? playback() => playerFinder.evaluate().isEmpty
            ? null
            : tester.widget<PlaybackView>(playerFinder);
        final original = await _waitFor(tester, () {
          final view = playback();
          return (view?.player.state.position ?? Duration.zero) >
                  const Duration(milliseconds: 600)
              ? view
              : null;
        }, 'actual playback advancement');
        expect(original.player.platform, isA<NativePlayer>());

        unavailable = true;
        final successfulBefore = successfulRequests;
        final errors = <String>[];
        final subscription = original.player.stream.error.listen(errors.add);
        addTearDown(subscription.cancel);
        // A small VOD file may be completely cached by mpv. Ask that already
        // running native decoder to reconnect to the very same URL so the 503
        // must reach the real media_kit error stream. The app still performs
        // its own normal debouncing, reopen attempts and UI recovery.
        await (original.player.platform as NativePlayer)
            .command(['loadfile', source.uri.toString(), 'replace'])
            .timeout(const Duration(seconds: 5));
        await _waitFor(
          tester,
          () => errors.firstOrNull,
          'native error on HTTP 503',
        );
        final retry = find.text('Retry');
        await _waitFor(
          tester,
          () => retry.evaluate().isNotEmpty ? true : null,
          'manual retry after bounded automatic attempts',
          timeout: const Duration(seconds: 75),
        );
        expect(refusedRequests, greaterThanOrEqualTo(4));
        expect(browser.handoffToken, originalToken);
        expect(overlay, findsOneWidget);
        expect(find.text('Refresh page'), findsOneWidget);
        expect(
          await browser.controller!.evaluateJavascript(
            source: "document.querySelector('video').muted && document.querySelector('video').paused",
          ),
          isTrue,
        );

        unavailable = false;
        await tester.tap(retry);
        final manuallyRecovered = await _waitFor(tester, () {
          final view = playback();
          if (view == null ||
              identical(view.player, original.player) ||
              !view.player.state.playing ||
              view.player.state.position < const Duration(milliseconds: 350)) {
            return null;
          }
          return view;
        }, 'native playback after manual retry');
        expect(successfulRequests, greaterThan(successfulBefore));
        expect(browser.handoffToken, originalToken);
        expect(overlay, findsOneWidget);
        expect(retry, findsNothing);

        unavailable = true;
        final secondErrors = <String>[];
        final secondSubscription = manuallyRecovered.player.stream.error.listen(
          secondErrors.add,
        );
        addTearDown(secondSubscription.cancel);
        await (manuallyRecovered.player.platform as NativePlayer)
            .command(['loadfile', source.uri.toString(), 'replace'])
            .timeout(const Duration(seconds: 5));
        await _waitFor(
          tester,
          () => secondErrors.firstOrNull,
          'second real HTTP failure',
        );
        unavailable = false;
        await _waitFor(tester, () {
          final view = playback();
          if (view == null ||
              identical(view.player, manuallyRecovered.player) ||
              !view.player.state.playing ||
              view.player.state.position < const Duration(milliseconds: 350)) {
            return null;
          }
          return view;
        }, 'automatic recovery once HTTP becomes available');
        expect(browser.handoffToken, originalToken);
        expect(overlay, findsOneWidget);
        expect(retry, findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

void _writeVideo(HttpRequest request, List<int> bytes) {
  final response = request.response;
  final range = request.headers.value(HttpHeaders.rangeHeader);
  final match = range == null
      ? null
      : RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range);
  final start = match == null ? 0 : int.parse(match.group(1)!);
  final end = switch (match?.group(2)) {
    final String value when value.isNotEmpty => int.parse(
      value,
    ).clamp(0, bytes.length - 1),
    _ => bytes.length - 1,
  };
  if (start > end) {
    response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes */${bytes.length}',
    );
    return;
  }
  response.headers.contentType = ContentType('video', 'mp4');
  response.headers.set('Accept-Ranges', 'bytes');
  response.contentLength = end - start + 1;
  if (match != null) {
    response.statusCode = HttpStatus.partialContent;
    response.headers.set(
      HttpHeaders.contentRangeHeader,
      'bytes $start-$end/${bytes.length}',
    );
  }
  if (request.method != 'HEAD') response.add(bytes.sublist(start, end + 1));
}
