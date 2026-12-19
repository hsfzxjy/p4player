import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/playback_view.dart';
import 'package:p4player/player_chrome.dart';
import 'package:p4player/player_screen.dart';
import 'package:p4player/server_connection/connection_profile.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/server_connection.dart';
import 'package:p4player/server_connection/sync_engine.dart';
import 'package:p4player/video_details.dart';
import 'package:p4player/web_video_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FixtureProtocol extends ConnectionProtocol {
  @override
  Future<void> verifyTrustedFederation({
    required WireObject federation,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
    List<WireObject> federationHistory = const [],
  }) async {}
}

const _id = '4b13365b-7789-4c31-8dc6-e231853020ae';
const _title = 'Moonlit station';
const _fixtureB64 = String.fromEnvironment(
  'P4PLAYER_NATIVE_FAVORITE_FIXTURE_B64',
);

Future<List<int>> _generateWindowsFixture() async {
  final folder = await Directory.systemTemp.createTemp('p4p-favorite-');
  final clip = File('${folder.path}/clip.mp4');
  try {
    final ffmpeg = await Process.run('ffmpeg.exe', [
      '-hide_banner',
      '-loglevel',
      'error',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=160x90:rate=24',
      '-t',
      '6',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-movflags',
      '+faststart',
      clip.path,
    ]).timeout(const Duration(seconds: 20));
    expect(ffmpeg.exitCode, 0, reason: '${ffmpeg.stderr}');
    return await clip.readAsBytes();
  } finally {
    if (await clip.exists()) await clip.delete();
    await folder.delete();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'page-only synced favorite is marked after a new native handoff',
    skip:
        !(Platform.isWindows ||
            (Platform.isAndroid && _fixtureB64.isNotEmpty)) ||
        !const bool.fromEnvironment('P4PLAYER_NATIVE_FAVORITE_MARKER_TEST'),
    (tester) async {
      final bytes = _fixtureB64.isEmpty
          ? await _generateWindowsFixture()
          : base64Decode(_fixtureB64);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        final response = request.response
          ..headers.contentType = ContentType('video', 'mp4')
          ..contentLength = bytes.length;
        response.add(bytes);
        unawaited(response.close());
      });

      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final favorites = FavoriteStore(preferences);
      final page = Uri.https('watch.example.test', '/fixture');
      final profile = ConnectionProfile(
        origin: Uri.https('sync.example.test'),
        deviceId: 'fixture-device',
        deviceSeed: 'fixture-only',
        charter: {
          'tenant_id': 'fixture-tenant',
          'library_id': 'fixture-library',
        },
        delegations: [],
        federation: {},
      );
      final cache = SyncEngine(
        call: (_, _) async => {},
        save: (_) async {},
      ).state;
      cache['records'] = {
        _id: {
          'video_id': _id,
          'title': _title,
          'page_url': page.toString(),
          'duration_ms': '6000',
          'title_revisions': <Object?>[],
          'contexts': <Object?>[],
          'favorite_generation': 'fixture-gen',
          'playback_sources': [
            {'kind': 'web_page', 'url': page.toString()},
          ],
        },
      };
      final storage = MemoryConnectionStorage();
      await storage.writeProfile(jsonEncode(profile.toJson()));
      await storage.writeCache(profile.cacheScope, jsonEncode(cache));
      final connection = ServerConnection(
        favorites,
        storage: storage,
        protocol: _FixtureProtocol(),
      );
      addTearDown(connection.dispose);
      addTearDown(favorites.dispose);
      await connection.ready;
      expect(connection.items.map((item) => item.title), [
        _title,
      ], reason: connection.message);
      final refreshed = WebVideo(
        Uri.http('127.0.0.1:${server.port}', '/clip.mp4', {
          'token': 'synthetic-refresh',
        }),
        page: page,
        anchor: 'fixture-player',
      );

      final fullscreenChanges = <bool>[];
      late Future<bool> Function(WebVideo) prepare;
      late Future<void> Function(WebVideo, Duration, VideoDetails) play;
      await tester.pumpWidget(
        FluentApp(
          home: PagePlayback(
            appSettings: AppSettings(preferences),
            favorites: favorites,
            serverConnection: connection,
            openedFavoriteId: _id,
            isOnlyWebVideo: (_) => true,
            active: true,
            bookmark: PlaybackBookmark(),
            onFullscreen: fullscreenChanges.add,
            host: (player, prepareMedia, playMedia, _) {
              prepare = prepareMedia;
              play = playMedia;
              return player;
            },
          ),
        ),
      );
      bool? prepared;
      unawaited(prepare(refreshed).then((value) => prepared = value));
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (prepared == null && DateTime.now().isBefore(deadline)) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 75));
      }
      expect(prepared, isTrue);
      await play(
        refreshed,
        Duration.zero,
        const VideoDetails(title: _title, duration: Duration(seconds: 6)),
      );
      await tester.pump();
      expect(
        tester.widget<PlaybackView>(find.byType(PlaybackView)).favorite,
        isTrue,
      );
      final slider = find.byType(m.Slider);
      final playPause = find.byWidgetPredicate(
        (w) => w is AppTooltip && w.message == 'Play / pause',
      );
      expect(tester.getSize(slider).width, greaterThan(60));
      expect(
        tester.getCenter(slider).dy,
        closeTo(tester.getCenter(playPause).dy, 0.1),
        reason: 'In-page playback uses the same one-row seek controls',
      );
      expect(
        favorites.items,
        isEmpty,
        reason: 'No duplicate local favorite is needed',
      );

      Finder control(String label) =>
          find.byWidgetPredicate((w) => w is AppTooltip && w.message == label);

      Future<void> waitForFullscreen(bool full) async {
        final deadline = Stopwatch()..start();
        while (deadline.elapsed < const Duration(seconds: 5)) {
          await tester.pump(const Duration(milliseconds: 220));
          final view = tester.widget<PlaybackView>(find.byType(PlaybackView));
          if (view.full == full) return;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        fail('Timed out waiting for fullscreen=$full');
      }

      final player = tester
          .widget<PlaybackView>(find.byType(PlaybackView))
          .player;
      final header = find.byType(FullscreenPlaybackBar);
      expect(header, findsNothing);
      await tester.tap(control('Fullscreen'));
      await waitForFullscreen(true);
      expect(header, findsOneWidget);
      expect(
        find.descendant(of: header, matching: find.text(_title)),
        findsOneWidget,
      );
      expect(
        tester.getRect(header).bottom,
        lessThan(tester.getRect(slider).top),
      );
      if (Platform.isAndroid) {
        final lock = find.byKey(const ValueKey('fullscreen-lock'));
        await tester.tap(lock);
        await tester.pump(const Duration(milliseconds: 220));
        expect(header, findsNothing);
        expect(lock, findsOneWidget);
        await tester.tap(lock);
        await tester.pump(const Duration(milliseconds: 220));
        expect(header, findsOneWidget);
      }
      await tester.tap(control('Exit fullscreen'));
      await waitForFullscreen(false);
      expect(header, findsNothing);
      expect(
        tester.widget<PlaybackView>(find.byType(PlaybackView)).player,
        same(player),
      );
      expect(fullscreenChanges, [true, false]);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
