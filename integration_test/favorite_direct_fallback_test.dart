import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/player_screen.dart';
import 'package:p4player/web_video_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a failed synced candidate opens its fallback without credentials',
    (tester) async {
      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final favorites = FavoriteStore(preferences);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      addTearDown(favorites.dispose);
      final headers =
          <({String? cookie, String? authorization, String? referer})>[];
      server.listen((request) {
        headers.add((
          cookie: request.headers.value(HttpHeaders.cookieHeader),
          authorization: request.headers.value(HttpHeaders.authorizationHeader),
          referer: request.headers.value(HttpHeaders.refererHeader),
        ));
        request.response
          ..statusCode = HttpStatus.gone
          ..contentLength = 0;
        request.response.close();
      });

      final source = Uri.http('127.0.0.1:${server.port}', '/expired.m3u8', {
        'quality': '720p',
      });
      final page = Uri.http('127.0.0.1:${server.port}', '/watch');
      var fallbacks = 0;
      final appSettings = AppSettings(preferences);
      final bookmark = PlaybackBookmark();
      await tester.pumpWidget(
        FluentApp(
          home: StatefulBuilder(
            builder: (context, update) => fallbacks > 0
                ? Text(page.toString())
                : PagePlayback(
                    appSettings: appSettings,
                    favorites: favorites,
                    active: true,
                    bookmark: bookmark,
                    onFullscreen: (_) {},
                    media: WebVideo(source, title: 'Saved clip', page: page),
                    openedFavoriteId: '4b13365b-7789-4c31-8dc6-e231853020ae',
                    onFavoriteSourceFailed: () => update(() => fallbacks++),
                  ),
          ),
        ),
      );
      final deadline = DateTime.now().add(const Duration(seconds: 24));
      while (fallbacks == 0 && DateTime.now().isBefore(deadline)) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      await tester.pump();
      expect(fallbacks, 1);
      expect(find.text(page.toString()), findsOneWidget);
      expect(headers, isNotEmpty);
      expect(
        headers.every(
          (h) =>
              h.cookie == null && h.authorization == null && h.referer == null,
        ),
        isTrue,
      );
    },
  );
}
