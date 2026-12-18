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
