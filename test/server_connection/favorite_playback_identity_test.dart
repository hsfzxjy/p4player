import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/favorite_playback_identity.dart';
import 'package:p4player/server_connection/favorite_sync.dart';
import 'package:p4player/server_connection/sync_engine.dart';
import 'package:p4player/server_connection/sync_records.dart';

const _id = 'a04d4f89-50dd-4b19-95ea-f8764bcf5bdd';
const _otherId = 'a04d4f89-50dd-4b19-95ea-f8764bcf5bde';
const _page = 'https://video.example.test/watch/1';
const _direct = 'https://media.example.test/library/clip.m3u8';
const _rotating = 'https://media.example.test/rotating/clip?token=demo';

Map<String, Object?> record({
  String id = _id,
  String? generation = 'g1',
  String title = 'Red panda documentary',
  String? direct,
  String? duration = '120000',
}) => {
  'video_id': id,
  'title': title,
  'favorite_generation': ?generation,
  'contexts': const <Object?>[],
  'title_revisions': const <Object?>[],
  'page_url': _page,
  'duration_ms': ?duration,
  if (direct != null)
    'playback_sources': [
      {'kind': 'direct_media', 'url': direct},
    ],
};

void main() {
  test('same-page takeover restores a synced favorite without its old URL', () {
    final index = FavoritePlaybackIndex([RemoteFavorite.tryParse(record())!]);
    expect(
      index.match(
        source: _rotating,
        page: Uri.parse(_page),
        title: '  RED panda   documentary  ',
        duration: const Duration(seconds: 120),
        openedFavoriteId: _id,
      ),
      _id,
    );
    expect(
      index.match(
        source: _rotating,
        page: Uri.parse(_page),
        title: 'A different clip',
        duration: const Duration(seconds: 120),
        openedFavoriteId: _id,
        isOnlyWebVideo: true,
      ),
      isNull,
    );
    expect(
      index.match(
        source: _rotating,
        page: Uri.parse('$_page/elsewhere'),
        title: 'Red panda documentary',
        duration: const Duration(seconds: 120),
        openedFavoriteId: _id,
        isOnlyWebVideo: true,
      ),
      isNull,
    );
  });

  test(
    'only explicit unambiguous single-video launches can omit title evidence',
    () {
      final favorite = RemoteFavorite.tryParse(
        record(title: 'Untitled video'),
      )!;
      String? match(
        Iterable<RemoteFavorite> records, {
        String? opened,
        bool single = true,
      }) => FavoritePlaybackIndex(records).match(
        source: _rotating,
        page: Uri.parse(_page),
        title: 'Untitled video',
        duration: const Duration(seconds: 120),
        openedFavoriteId: opened,
        isOnlyWebVideo: single,
      );
      expect(match([favorite], opened: _id), _id);
      expect(match([favorite]), isNull);
      expect(match([favorite], opened: _id, single: false), isNull);
      expect(
        match([
          favorite,
          RemoteFavorite.tryParse(record(id: _otherId))!,
        ], opened: _id),
        isNull,
      );
    },
  );

  test(
    'a generic older title can be replaced only on the isolated favorite page',
    () {
      final index = FavoritePlaybackIndex([
        RemoteFavorite.tryParse(record(title: '播放器', duration: null))!,
      ]);
      String? match(bool only) => index.match(
        source: _rotating,
        page: Uri.parse(_page),
        title: 'Red panda documentary',
        duration: const Duration(seconds: 120),
        openedFavoriteId: _id,
        isOnlyWebVideo: only,
      );
      expect(match(true), _id);
      expect(match(false), isNull);
    },
  );

  test(
    'exact direct hit wins and removal hides it from the playback index',
    () async {
      final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final engine = SyncEngine(
        call: (_, _) async => {},
        save: (_) async {},
        initialState: blank.state
          ..['records'] = {
            _id: record(direct: _direct),
            _otherId: record(id: _otherId, generation: null, direct: _direct),
          },
      );
      final sync = FavoriteSync(engine);
      String? match() => FavoritePlaybackIndex(
        sync.activePlaybackRecords(),
      ).match(source: _direct, page: null, title: 'Anything', duration: null);
      expect(match(), _id);
      await sync.stageRemoteRemoval(_id);
      expect(match(), isNull);
      expect(engine.pending.single['video_id'], _id);
    },
  );
}
