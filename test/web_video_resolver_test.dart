import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/web_video_resolver.dart';

void main() {
  late HttpServer server;
  late Uri origin;
  late List<String> requests;

  setUp(() async {
    requests = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      requests.add(request.uri.path);
      final response = request.response;
      response.headers.contentType = ContentType.html;
      switch (request.uri.path) {
        case '/landing':
          await response.redirect(Uri(path: '/watch/index.html'));
          return;
        case '/watch/index.html':
          response.write(r'''
            <video title="Intro"><source src="../intro.mp4?x=1&amp;y=2"></video>
            <video><source src="/serve?id=42" type="video/webm"></video>
            <meta property="og:video" content="../intro.mp4?x=1&amp;y=2">
            <script>const options = {"url":"\/hls\/master.m3u8?token=1\u0026id=4"};</script>
            <script>const path = 'http%3A%2F%2Fexample.com%2Fencoded.m3u8';</script>
            <iframe src="/embedded"></iframe>
            <iframe src="http://example.invalid/no-network"></iframe>
            <script src="/do-not-fetch.js"></script>
          ''');
        case '/embedded':
          response.write(
            '<video src="/embedded.mp4"></video><iframe src="/landing"></iframe>',
          );
        case '/media':
          response.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          response.write(
            '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nvariant.m3u8\n',
          );
        case '/empty':
          response.write('<p>No video</p>');
        default:
          response.statusCode = HttpStatus.notFound;
      }
      await response.close();
    });
  });

  tearDown(() async => server.close(force: true));

  test(
    'combines declared, escaped and embedded sources without duplicate links',
    () async {
      final videos = await WebVideoResolver().resolve(
        origin.resolve('/landing'),
      );
      expect(videos.map((video) => video.uri.toString()), [
        origin.resolve('/intro.mp4?x=1&y=2').toString(),
        origin.resolve('/serve?id=42').toString(),
        origin.resolve('/hls/master.m3u8?token=1&id=4').toString(),
        'http://example.com/encoded.m3u8',
        origin.resolve('/embedded.mp4').toString(),
      ]);
      expect(videos.first.title, 'Intro');
      expect(videos.first.page, origin.resolve('/watch/index.html'));
      expect(videos.last.page, origin.resolve('/embedded'));
      expect(
        requests,
        containsAll(['/landing', '/watch/index.html', '/embedded']),
      );
      expect(requests, isNot(contains('/do-not-fetch.js')));
      expect(requests, isNot(contains('/intro.mp4')));
    },
  );

  test(
    'keeps a direct HLS playlist as one source without probing its variants',
    () async {
      final videos = await WebVideoResolver().resolve(origin.resolve('/media'));
      expect(videos.single.format, 'm3u8');
      expect(videos.single.page, isNull);
      expect(requests, ['/media']);
    },
  );

  test('distinguishes a page with no videos from an HTTP error', () async {
    expect(await WebVideoResolver().resolve(origin.resolve('/empty')), isEmpty);
    await expectLater(
      WebVideoResolver().resolve(origin.resolve('/missing')),
      throwsA(isA<WebVideoException>()),
    );
  });
}
