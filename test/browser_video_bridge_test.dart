import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/browser_video_bridge.dart';
import 'package:p4player/web_video_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('browser address and video handoff reject unsupported URLs', () {
    expect(
      browserAddress('example.com/path', inferHttps: true).toString(),
      'https://example.com/path',
    );
    expect(browserAddress('file:///local'), isNull);
    expect(browserAddress('https://user:secret@example.com'), isNull);
    final message = BrowserVideoMessage.decode([
      {
        'kind': 'offer',
        'items': [
          {'url': 'blob:https://example.com/id'},
          {'url': 'file:///data/private'},
          {'url': 'https://example.com/one.m3u8#fragment'},
          {'url': 'https://example.com/one.m3u8'},
          {'url': 'https://example.com/second.mp4'},
        ],
      },
    ], Uri.parse('https://example.com/watch'));
    expect(message!.offer, true);
    expect(message.videos.map((video) => video.uri.path), [
      '/one.m3u8',
      '/second.mp4',
    ]);
  });

  test(
    'media referrer keeps same-site paths but strips cross-site details',
    () {
      final parent = Uri.parse(
        'https://page.example/frame/player?q=private#video',
      );
      expect(
        browserMediaReferer(parent, Uri.parse('https://page.example/clip.mp4')),
        'https://page.example/frame/player?q=private',
      );
      expect(
        browserMediaReferer(parent, Uri.parse('https://cdn.example/clip.m3u8')),
        'https://page.example/',
      );
      expect(
        browserMediaReferer(parent, Uri.parse('http://cdn.example/clip.m3u8')),
        isNull,
      );
      expect(
        browserMediaReferer(
          Uri.parse('file:///private'),
          Uri.parse('https://cdn.example/video'),
        ),
        isNull,
      );
    },
  );

  test('validates browser context and paired DASH URLs', () {
    final page = Uri.parse('https://page.example/watch');
    const agent = 'Mozilla/5.0 Example Browser';
    const manifest = 'https://cdn.example/manifest';
    const video = 'https://cdn.example/v?x=1;more';
    const audio = 'https://cdn.example/a?x=2';
    final item = {
      'url': manifest,
      'dashTracks': {'video': video, 'audio': audio},
    };
    WebVideo decode(Map<String, dynamic> item, String ua) =>
        BrowserVideoMessage.decode([
          {
            'kind': 'report',
            'items': [item],
            'userAgent': ua,
          },
        ], page)!.videos.single;

    final media = decode(item, agent);
    expect(media.uri.toString(), manifest);
    expect(media.userAgent, agent);
    expect(
      media.dashTracks!.mpvSource,
      'edl://%30%$video;!new_stream;%25%$audio',
    );
    expect(decode(item, 'Bad\r\nCookie: value').userAgent, isNull);
    for (final invalid in [
      'http://cdn.example/a',
      'https://different.example/a',
      'file:///private',
      'https://user:secret@cdn.example/a',
      manifest,
    ]) {
      expect(
        decode({
          ...item,
          'dashTracks': {'video': video, 'audio': invalid},
        }, agent).dashTracks,
        isNull,
      );
    }
  });

  test(
    'validated playlist hints do not change the browser source identity',
    () {
      final page = Uri.parse('https://player.example/watch');
      const master = 'https://cdn.example/master';
      const child = 'https://cdn.example/medium.m3u8';
      WebVideo decode(Map<String, Object?> item) => BrowserVideoMessage.decode([
        {
          'kind': 'report',
          'items': [item],
        },
      ], page)!.videos.single;

      final hls = decode({'url': master, 'format': 'hls', 'hlsVariant': child});
      expect(hls.uri.toString(), master);
      expect(hls.hlsVariant.toString(), child);
      expect(
        decode({
          'url': master,
          'format': 'hls',
          'hlsVariant': 'https://elsewhere.example/medium.m3u8',
        }).hlsVariant,
        isNull,
      );

      final track = <String, Object>{
        'mime': 'video/mp4',
        'codec': 'avc1.64001f',
        'width': 1280,
        'height': 720,
        'bandwidth': 1500000,
        'media': r'https://cdn.example/v-$Number%05d$.m4v',
        'init': 'https://cdn.example/v-init.m4v',
        'timescale': 30,
        'duration': 120,
        'first': 1,
      };
      WebVideo dash(Map<String, Object> video) => decode({
        'url': master,
        'projectedDash': {'duration': 'PT60S', 'video': video},
      });
      final result = dash(track);
      expect(result.uri.toString(), master);
      expect(result.projectedDash!.manifest, contains(track['media']));
      expect(
        result.projectedDash!.manifest,
        contains('mediaPresentationDuration="PT60S"'),
      );
      for (final invalid in [
        r'https://elsewhere.example/v-$Number$.m4v',
        r'https://user@cdn.example/v-$Number$.m4v',
        r'https://cdn.example/v-$Number$.m4v?token=x',
        r'file:///tmp/v-$Number$.m4v',
      ]) {
        expect(dash({...track, 'media': invalid}).projectedDash, isNull);
      }
      expect(
        decode({
          'url': 'https://cdn1.example/manifest',
          'projectedDash': {
            'duration': 'PT60S',
            'video': {
              ...track,
              'init': 'https://cdn1.example/init.m4v',
              'media': r'https://cdn$Number$.example/video.m4v',
            },
          },
        }).projectedDash,
        isNull,
      );
    },
  );

  test('identical WebView layout reports compare equal', () {
    final layout = {
      'x': 10,
      'y': 20,
      'width': 300,
      'height': 140,
      'viewportWidth': 800,
      'viewportHeight': 600,
    };
    expect(
      BrowserVideoBounds.decode(layout),
      BrowserVideoBounds.decode({...layout}),
    );
    expect(
      BrowserVideoBounds.decode(layout),
      isNot(BrowserVideoBounds.decode({...layout, 'y': 19})),
    );
  });

  test('manual activation identifies a target across frames', () {
    final page = Uri.parse('https://example.com/watch');
    final data = {
      'kind': 'activate',
      'framePath': ['media-4', 'media-9'],
      'items': [
        {
          'url': 'https://example.com/test.mp4',
          'anchor': 'media-2',
          'document': 'https://iframe.example/watch#scene',
        },
      ],
    };
    final message = BrowserVideoMessage.decode([data], page)!;
    expect(message.isActivation, isTrue);
    expect(message.framePath, ['media-4', 'media-9']);
    expect(message.videos.single.anchor, 'media-2');
    expect(
      message.videos.single.document.toString(),
      'https://iframe.example/watch',
    );
    expect(
      BrowserVideoMessage.decode([
        {
          ...data,
          'framePath': ['untrusted selector'],
        },
      ], page),
      isNull,
    );
  });

  test('history is app-local, newest first, and clearable', () async {
    SharedPreferences.setMockInitialValues({
      'favorites': ['untouched'],
    });
    final preferences = await SharedPreferences.getInstance();
    final history = BrowserHistory(preferences);
    final first = Uri.parse('https://example.com/one');
    final second = Uri.parse('https://example.com/two');
    history.record(first);
    history.record(second);
    history.record(first);
    expect(BrowserHistory(preferences).visits, [first, second]);
    history.clear();
    expect(BrowserHistory(preferences).visits, isEmpty);
    expect(preferences.getStringList('favorites'), ['untouched']);
  });
}
