import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_wire.dart';
import 'package:p4player/server_connection/sync_records.dart';
import 'package:p4player/video_details.dart';

const videoId = '9bf751cc-032c-448d-9558-7d3099724abe';
const watchPage = 'https://publisher.example.test/watch?v=123';

String Function() sequence(String prefix) {
  var n = 0;
  return () => '$prefix-${++n}';
}

WireObject payload(WireObject operation) => operation['payload']! as WireObject;

List<WireObject> draft(
  VideoRecord record, {
  bool direct = false,
  bool includeFavorite = true,
}) => buildFavoriteOperations(
  record,
  videoId: videoId,
  newId: sequence('op'),
  directMediaIsDurable: direct,
  includeFavorite: includeFavorite,
);

void main() {
  test(
    'a signed stream becomes a durable browser fallback without secret data',
    () {
      final record = VideoRecord(
        'https://cdn.example.test/video.m3u8?X-Amz-Signature=DoNotSend',
        '  A useful title  ',
        page: Uri.parse(watchPage),
        details: VideoDetails(
          width: 1920,
          height: 1080,
          duration: const Duration(seconds: 16),
          thumbnail: Uri.parse('https://publisher.example.test/private-image'),
          context: const [
            '森林中的𠮷野家 documentary',
            '森林中的𠮷野家 documentary',
            r'Windows file C:\Users\me\private-folder\clip.mp4',
            r'Unix file /home/me/secret-folder/movie.mp4',
            'Authorization: DoNotSend',
            'A useful link https://example.test/signed?token=DoNotSend',
          ],
        ),
        thumbnailFile: r'C:\private-thumbnail.png',
      );
      final ops = draft(record, direct: true);
      expect(ops.map((op) => op['kind']), [
        'video.upsert',
        'playback_source.set',
        'context.add',
        'context.add',
        'favorite.add',
      ]);
      expect(payload(ops.first), {
        'title': 'A useful title',
        'page_url': watchPage,
        'duration_ms': '16000',
        'resolution': {'width': 1920, 'height': 1080},
      });
      final source = payload(ops[1])['source']! as WireObject;
      expect(source['kind'], 'web_page');
      expect(source['url'], watchPage);
      expect(source['parents'], isEmpty);
      expect(payload(ops.last)['generation'], ops.last['op_id']);
      final serialized = jsonEncode(ops);
      for (final secret in [
        'DoNotSend',
        'private-folder',
        'secret-folder',
        'private-thumbnail',
        'private-image',
        'video.m3u8',
      ]) {
        expect(serialized, isNot(contains(secret)));
      }
      expect(serialized, contains('森林中的𠮷野家'));
    },
  );

  test('local-only and credentialed records never create draft operations', () {
    for (final url in [
      r'C:\Users\me\Video.mp4',
      'file:///C:/Users/me/Video.mp4',
      'content://local.example.test/provider/movie.mp4',
      'https://alice:secret@cdn.example.test/movie.mp4',
      'https://cdn.example.test/movie.mp4#access_token=do-not-send',
      'https://cdn.example.test/movie.mp4?access-token=do-not-send',
      'https://cdn.example.test/movie.mp4?file=%2Fhome%2Fme%2Fsecret',
      'https://cdn.example.test/token/do-not-send/movie.mp4',
      'http://127.0.0.1/movie.mp4',
      'http://[::1]/movie.mp4',
      'http://192.168.1.5/movie.mp4',
      'http://0177.0.0.1/video.mp4',
      'http://127.0.0.0x1/video.mp4',
      'http://[fec0::1]/video.mp4',
      'http://watch.home.arpa/video.mp4',
      'https://cdn.example.test/video.mp4?%2574oken=do-not-send',
      'https://cdn.example.test/video.mp4#?%2574oken=do-not-send',
      'https://cdn.example.test/video.mp4?query=foo%26cookie%3Dprivate',
      'https://cdn.example.test/video.mp4?wsSecret=do-not-send',
      'https://cdn.example.test/video.mp4?outer=https%3A%2F%2Flocalhost%2Fvideo',
      'https://cdn.example.test/download;session=do-not-send/video.mp4',
      'https://cdn.example.test/video.mp4#%74oken%3Ddo-not-send',
    ]) {
      final record = VideoRecord(url, 'local title');
      expect(draft(record, direct: true), isEmpty, reason: url);
      expect(
        favoriteSyncFingerprint(record, directMediaIsDurable: true),
        isNull,
        reason: url,
      );
    }
  });

  test(
    'wildcard DNS private literals do not make a remote video shareable',
    () {
      for (final host in [
        '127.0.0.1.sslip.io',
        '127-0-0-1.nip.io',
        'app.10-15-20-25.test.nip.io.',
        'app-192-168-1-2.sslip.io',
        '123.169.254.4.16.sslip.io',
      ]) {
        expect(
          draft(VideoRecord('https://$host/video.mp4', 'Video')),
          isEmpty,
          reason: host,
        );
      }
      for (final host in [
        '127-0-0-1.cdn.example.test',
        '2026.1.2.3.cdn.example.test',
        '8-8-8-8.sslip.io',
        '1.1.1.1.nip.io',
        'catalog.nip.io.example.test',
        '999.0.0.1.sslip.io',
      ]) {
        final url = 'https://$host/video.mp4';
        expect(favoriteSyncDirectIdentity(VideoRecord(url, 'Video')), url);
      }
    },
  );

  test('a provenance page never opts a local-file favorite into sync', () {
    final file = VideoRecord(
      'file:///C:/Private/Video.mp4',
      'Local-only file',
      page: Uri.parse(watchPage),
    );
    expect(draft(file), isEmpty);
    expect(favoriteSyncFingerprint(file), isNull);
  });

  test(
    'the draft fingerprint and fragment IDs ignore order and local pixels',
    () {
      VideoRecord input(String token, String image, List<String> context) =>
          VideoRecord(
            'https://cdn.example.test/movie.mp4?token=$token',
            'Record',
            page: Uri.parse(watchPage),
            details: VideoDetails(context: context),
            thumbnailFile: image,
          );
      final one = input('first', 'local-A.png', ['Beta', 'Alpha', 'Beta']);
      final two = input('other', 'local-B.png', ['Alpha', 'Beta']);
      expect(favoriteSyncFingerprint(one), favoriteSyncFingerprint(two));
      final a = draft(one);
      final b = buildFavoriteOperations(
        two,
        videoId: videoId,
        newId: sequence('different'),
        includeFavorite: false,
      );
      expect(a.take(a.length - 1).map(payload), b.map(payload));
      expect(a.first['op_id'], isNot(b.first['op_id']));
      expect(b.any((op) => op['kind'] == 'favorite.add'), isFalse);
    },
  );

  test('normalizes direct host but never rewrites path/query identity', () {
    final explicit = VideoRecord(
      'https://CDN.example.test:443/a/%2FClip.mp4?q=A%2fb',
      'Record',
      page: Uri.parse(watchPage),
    );
    expect(
      favoriteSyncDirectIdentity(explicit),
      'https://cdn.example.test/a/%2FClip.mp4?q=A%2fb',
    );
    for (final name in ['movie.webm', 'current.m3u8', 'current.mpd']) {
      final record = VideoRecord(
        'https://cdn.example.test/$name?quality=hd&lang=zh',
        'Fixture',
      );
      expect(favoriteSyncDirectIdentity(record), record.source);
    }
    final endpoint = 'https://cdn.example.test/play?id=123&track=5';
    expect(
      favoriteSyncDirectIdentity(VideoRecord(endpoint, 'Unknown')),
      isNull,
    );
    final recognized = VideoRecord(
      endpoint,
      'Recognized extensionless video',
      mediaVerified: true,
    );
    expect(favoriteSyncDirectIdentity(recognized), endpoint);
    expect(
      (payload(draft(recognized)[1])['source']! as WireObject)['url'],
      endpoint,
    );

    final four = draft(explicit);
    expect((payload(four[1])['source']! as WireObject)['kind'], 'direct_media');
    expect((payload(four[2])['source']! as WireObject)['kind'], 'web_page');
  });

  test('opaque query, path and duplicate fragment values are not uploaded', () {
    final token = 'AaBb0123456789CcDdEeFfGgHhIiJjKkLlMmNnOoPpQqRrSsTtUuVvWwXx';
    for (final url in [
      'https://cdn.example.test/clip.mp4?ref=$token',
      'https://cdn.example.test/$token.mp4?quality=hd',
      'https://cdn.example.test/clip.mp4#ref=$token&ref=ordinary',
      'https://cdn.example.test/clip.mp4#access_token=secret',
    ]) {
      final record = VideoRecord(
        url,
        'Fixture',
        mediaVerified: true,
        page: Uri.parse(watchPage),
      );
      expect(favoriteSyncDirectIdentity(record), isNull, reason: url);
      expect(
        draft(record)
            .where((op) => op['kind'] == 'playback_source.set')
            .map((op) => (payload(op)['source']! as WireObject)['url']),
        [watchPage],
        reason: url,
      );
    }
  });

  test(
    're-add uses a new generation and removal uses the observed generation',
    () {
      final ordinary = VideoRecord(
        'https://cdn.example.test/movie.mp4',
        'Movie',
      );
      final ops = buildFavoriteOperations(
        ordinary,
        videoId: videoId.toUpperCase(),
        newId: sequence('new'),
        generation: 'generation-2',
        observedTombstone: 'generation-1',
      );
      expect(ops.last['video_id'], videoId);
      expect(payload(ops.last), {
        'generation': 'generation-2',
        'observed_tombstone': 'generation-1',
      });
      expect(
        buildFavoriteRemoval(
          videoId: videoId,
          generation: 'generation-2',
          newId: () => 'remove-op',
        ),
        {
          'kind': 'favorite.remove',
          'video_id': videoId,
          'op_id': 'remove-op',
          'payload': {'generation': 'generation-2'},
        },
      );
      expect(
        () => buildFavoriteOperations(
          ordinary,
          videoId: videoId,
          newId: sequence('invalid'),
          generation: 'same',
          observedTombstone: 'same',
        ),
        throwsArgumentError,
      );
    },
  );

  test(
    'an imported record prefers direct playback with a safe explicit fallback',
    () {
      final remote = RemoteFavorite.tryParse({
        'video_id': videoId,
        'title': 'Video',
        'favorite_generation': 'existing-generation',
        'page_url': watchPage,
        'playback_sources': [
          {'kind': 'web_page', 'url': watchPage},
          {'kind': 'future_kind', 'url': 'https://example.test/unknown'},
          {'kind': 'direct_media', 'url': 'https://cdn.example.test/file.mp4'},
          {'kind': 'direct_media', 'url': 'https://cdn.example.test/file.mp4'},
          {'kind': 'direct_media', 'url': 'file:///C:/Private/file.mp4'},
        ],
        'duration_ms': '2501',
        'resolution': {'width': 1080, 'height': 720},
        'contexts': [
          {'text': 'One context'},
          {'text': 'Two contexts'},
        ],
        'thumbnail': 'https://example.test/not-a-wire-image',
      })!;
      expect(remote.openKind, 'direct_media');
      expect(remote.playbackSources.map((s) => s.kind), [
        'direct_media',
        'web_page',
      ]);
      expect(remote.favoriteGeneration, 'existing-generation');
      expect(remote.details.duration!.inMilliseconds, 2501);
      expect(remote.details.width, 1080);
      expect(remote.details.context, ['One context', 'Two contexts']);
      expect(remote.toVideoRecord()!.page.toString(), watchPage);
      expect(remote.toVideoRecord()!.thumbnailFile, isNull);
      expect(remote.details.thumbnail, isNull);

      final browserOnly = RemoteFavorite.tryParse({
        'video_id': videoId,
        'title': 'Browser only',
        'playback_sources': [
          {
            'kind': 'direct_media',
            'url': 'https://cdn.example.test/a?sig=secret',
          },
          {'kind': 'web_page', 'url': watchPage},
        ],
      })!;
      expect(browserOnly.openKind, 'web_page');
      expect(browserOnly.openUri.toString(), watchPage);
      expect(browserOnly.toVideoRecord()!.source, watchPage);
      final metadataOnly = RemoteFavorite.tryParse({
        'video_id': videoId,
        'title': 'Metadata only',
        'page_url': watchPage,
      })!;
      expect(metadataOnly.page.toString(), watchPage);
      expect(metadataOnly.openUri, isNull);
      expect(metadataOnly.toVideoRecord(), isNull);
    },
  );

  test('Unicode byte limits and context count bound each durable draft', () {
    final raw = '𠮷' * 2200;
    final record = VideoRecord(
      'https://cdn.example.test/movie.mp4',
      'A $raw',
      details: VideoDetails(context: [for (var i = 0; i < 55; i++) '$i $raw']),
    );
    final ops = draft(record);
    final contexts = ops.where((o) => o['kind'] == 'context.add');
    expect(contexts.length, 24);
    expect(ops.length, lessThan(100));
    for (final item in contexts) {
      expect(
        utf8.encode(payload(item)['text']! as String).length,
        lessThanOrEqualTo(8192),
      );
    }
    expect(
      (payload(ops.first)['title']! as String).runes.length,
      lessThanOrEqualTo(1024),
    );
    expect(utf8.encode(jsonEncode(ops)).length, lessThan(512 * 1024));
  });
}
