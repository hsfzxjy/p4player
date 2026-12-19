import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_wire.dart';
import 'package:p4player/server_connection/favorite_search.dart';
import 'package:p4player/server_connection/favorite_sync.dart';
import 'package:p4player/server_connection/sync_engine.dart';
import 'package:p4player/server_connection/sync_records.dart';
import 'package:p4player/video_details.dart';

const id = 'a04d4f89-50dd-4b19-95ea-f8764bcf5bdd';
const source = 'https://media.example.test/library/demo.mp4';

WireObject record({String? generation}) => {
  'video_id': id,
  'title': 'Alpha clip',
  'contexts': <Object?>[],
  'title_revisions': <Object?>[],
  'favorite_generation': ?generation,
};

void main() {
  test(
    'batch edits queue each cached favorite once and persist once per action',
    () async {
      const otherId = 'a04d4f89-50dd-4b19-95ea-f8764bcf5bde';
      final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final state = blank.state
        ..['records'] = {
          id: {
            ...record(generation: 'g1'),
            'playback_sources': [
              {'kind': 'direct_media', 'url': source},
            ],
          },
          otherId: {...record(generation: 'g2'), 'video_id': otherId},
        };
      var writes = 0;
      final sync = FavoriteSync(
        SyncEngine(
          call: (_, _) async => fail('Batch staging must be offline'),
          initialState: state,
          save: (_) async {
            writes++;
          },
        ),
      );
      final targets = sync.serverIdsForCards([
        VideoRecord(source, 'Local match'),
        serverCard(otherId, 'Cached only'),
        serverCard(id, 'Duplicate identity'),
        VideoRecord('file:///not-synced.mp4', 'Local only'),
      ]).toList();
      expect(targets, [id, otherId, id]);
      await sync.stageVisibilityAll(targets, true);
      expect(writes, 1);
      expect(sync.visible([]), isEmpty);
      expect(sync.visible([], private: true), hasLength(2));
      await sync.stageRemoteRemovals([id, otherId, otherId]);
      expect(writes, 2);
      expect(sync.visible([], private: true), isEmpty);
      expect(sync.engine.pending.map((op) => op['kind']), [
        'video.visibility.set',
        'video.visibility.set',
        'favorite.remove',
        'favorite.remove',
      ]);
    },
  );

  test('an applied move stays hidden across failed pull and restart', () async {
    WireObject? saved;
    final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
    final state = blank.state..['records'] = {id: record(generation: 'g1')};
    final before = FavoriteSync(
      SyncEngine(
        initialState: state,
        save: (value) async {
          saved = value;
        },
        call: (route, body) async {
          if (route.endsWith('/pull')) {
            throw const SyncRemoteException('timeout');
          }
          final op = ((body['operations'] as List).single as WireObject);
          return {
            'high_water_mark': '1',
            'receipts': [
              {
                'op_id': op['op_id'],
                'status': 'applied',
                'commit_seq': '1',
                'canonical_video_id': id,
              },
            ],
          };
        },
      ),
    );
    await before.stageVisibilityAll([id], true);
    await expectLater(
      before.engine.sync(),
      throwsA(isA<SyncRemoteException>()),
    );
    expect(before.engine.pending, isEmpty);
    final after = FavoriteSync(
      SyncEngine(
        initialState: saved,
        save: (_) async {},
        call: (_, _) async => {
          'high_water_mark': '1',
          'changes': [
            {
              'kind': 'video.upsert',
              'commit_seq': '1',
              'video': {...record(generation: 'g1'), 'visibility': 'private'},
            },
          ],
          'next_cursor': 'cursor',
          'has_more': false,
        },
      ),
    );
    expect(after.visible([]), isEmpty);
    await after.engine.sync();
    await after.reconcile();
    expect(after.visible([]), isEmpty);
    expect(after.engine.metadata['visibility_moves'], isEmpty);
    expect(after.visible([], private: true), hasLength(1));
  });

  test('private scope excludes remote and matching local cards from ordinary playback', () {
    final local = VideoRecord(source, 'Local copy');
    final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
    final state = blank.state
      ..['records'] = {
        id: {
          ...record(generation: 'g1'),
          'visibility': 'private',
          'playback_sources': [
            {'kind': 'direct_media', 'url': source},
          ],
        },
      };
    final sync = FavoriteSync(
      SyncEngine(
        call: (_, _) async => {},
        save: (_) async {},
        initialState: state,
      ),
    );
    expect(sync.visible([local]), isEmpty);
    expect(sync.activePlaybackRecords(), isEmpty);
    expect(sync.activePlaybackRecords(includePrivate: true).single.videoId, id);
    expect(sync.visible([local], private: true).single.isPrivate, isTrue);
    expect(
      sync.visible([], private: true).single.source,
      'p4p://server-video/$id',
    );
  });

  test(
    'visibility edit persists through restart and is hidden until pull',
    () async {
      WireObject? saved;
      final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final state = blank.state..['records'] = {id: record(generation: 'g1')};
      final before = FavoriteSync(
        SyncEngine(
          call: (_, _) async => {},
          save: (value) async {
            saved = value;
          },
          initialState: state,
        ),
      );
      await before.stageVisibilityAll([id], true);
      expect(before.visible([]), isEmpty);
      final after = FavoriteSync(
        SyncEngine(
          call: (_, _) async => {},
          save: (_) async {},
          initialState: saved,
        ),
      );
      expect(after.visible([]), isEmpty);
      expect(after.visible([], private: true).single.isPrivate, isTrue);
      expect(after.engine.pending.single['kind'], 'video.visibility.set');
      expect(after.engine.pending.single['payload'], {'visibility': 'private'});
    },
  );

  test(
    'private drafts set the creation visibility and can stay local',
    () async {
      final local = VideoRecord(source, 'Private clip', isPrivate: true);
      final engine = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final sync = FavoriteSync(engine);
      final unshareable = VideoRecord(
        'file:///local.mp4',
        'Private offline clip',
        isPrivate: true,
      );
      expect(await sync.stageLocal([local, unshareable]), 1);
      expect(
        engine.pending.first['payload'],
        containsPair('visibility', 'private'),
      );
      expect(sync.visible([local, unshareable]), isEmpty);
      expect(sync.visible([local, unshareable], private: true), [
        local,
        unshareable,
      ]);
    },
  );

  test('local Boolean search retains single and supplementary Han terms', () {
    final a = VideoRecord(
      source,
      'Alpha',
      details: const VideoDetails(context: ['海𠮷 Beta']),
    );
    final b = VideoRecord('https://media.example.test/other.mp4', 'Gamma');
    final c = VideoRecord('https://media.example.test/other-2.mp4', 'Alpha');
    expect(matchingFavorites([a, b, c], 'Alpha AND 𠮷 OR Gamma'), [a, b]);
    expect(matchingFavorites([a, b, c], '海'), [a]);
    expect(
      () => matchingFavorites([a], 'Alpha AND OR Gamma'),
      throwsFormatException,
    );
  });

  test(
    'a server tombstone hides an acknowledged local copy, not a local draft',
    () {
      final video = VideoRecord(source, 'Alpha clip');
      final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final state = blank.state
        ..['records'] = {id: record()}
        ..['metadata'] = {
          'favorites': {
            FavoriteSync.localKey(source): {
              'video_id': id,
              'generation': 'g1',
              'present': true,
              'synced': true,
              'fingerprint': favoriteSyncFingerprint(video),
            },
          },
        };
      final view = FavoriteSync(
        SyncEngine(
          call: (_, _) async => {},
          save: (_) async {},
          initialState: state,
        ),
      );
      expect(view.visible([video]), isEmpty);
      final edited = VideoRecord(source, 'An unsynced local edit');
      expect(view.visible([edited]), [edited]);
    },
  );

  test(
    'a rejected optimistic removal reveals its still-live favorite',
    () async {
      final blank = SyncEngine(call: (_, _) async => {}, save: (_) async {});
      final state = blank.state..['records'] = {id: record(generation: 'g1')};
      final engine = SyncEngine(
        initialState: state,
        save: (_) async {},
        call: (route, body) async {
          if (route.endsWith('push')) {
            final op = ((body['operations'] as List).single as WireObject);
            return {
              'high_water_mark': '0',
              'receipts': [
                {
                  'op_id': op['op_id'],
                  'status': 'conflict',
                  'code': 'favorite_conflict',
                },
              ],
            };
          }
          return {
            'high_water_mark': '0',
            'changes': <Object?>[],
            'next_cursor': 'latest',
            'has_more': false,
          };
        },
      );
      final view = FavoriteSync(engine);
      expect(view.visible([]), hasLength(1));
      await view.stageRemoteRemoval(id);
      expect(view.visible([]), isEmpty);
      await engine.sync();
      await view.reconcile();
      expect(view.visible([]), hasLength(1));
    },
  );
}
