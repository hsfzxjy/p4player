import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_wire.dart';
import 'package:p4player/server_connection/sync_engine.dart';

const _a = '130bc84e-01c7-4074-8e19-87b885d942af';
const _b = 'fa0b0f0f-0c77-41cd-900e-5a56e598f9fc';
final _digest = 'sha256:${List.filled(64, 'a').join()}';

WireObject _operation(String id, {String video = _a}) => {
  'op_id': id,
  'kind': 'favorite.remove',
  'video_id': video,
  'payload': {'generation': 'g0'},
};

WireObject _video(String id, String title, [String? generation]) => {
  'video_id': id,
  'title': title,
  'title_revisions': <Object?>[],
  'contexts': <Object?>[],
  'favorite_generation': ?generation,
};

WireObject _upsert(String seq, WireObject video) => {
  'commit_seq': seq,
  'kind': 'video.upsert',
  'video': video,
};

WireObject _pull(
  List<WireObject> changes,
  String cursor, {
  String high = '7',
  bool more = false,
}) => {
  'high_water_mark': high,
  'changes': changes,
  'next_cursor': cursor,
  'has_more': more,
};

WireObject _snapshot(
  String seq,
  List<WireObject> videos, {
  String? cursor,
  String? digest,
}) => {
  'base_checkpoint': {'commit_seq': seq, 'digest': digest ?? _digest},
  'videos': videos,
  'next_cursor': cursor,
  'has_more': cursor != null,
};

void main() {
  test('a failed save preserves immutable operations across restart', () async {
    WireObject? disk;
    var failSave = false;
    Future<void> save(WireObject v) async {
      if (failSave) throw StateError('disk full');
      disk = v;
    }

    final ops = [_operation('same')];
    WireObject? sent;
    final first = SyncEngine(
      save: save,
      call: (route, body) async {
        expect(route, '/v1/sync/push');
        sent = body;
        return {
          'receipts': [
            {
              'op_id': 'same',
              'status': 'applied',
              'commit_seq': '5',
              'canonical_video_id': _a,
            },
          ],
          'high_water_mark': '5',
        };
      },
    );
    await first.enqueueAll(ops, metadata: {'fingerprint': 'local-only'});
    ops[0]['op_id'] = 'mutated';
    failSave = true;
    await expectLater(first.sync(), throwsStateError);
    expect(first.pending.single['op_id'], 'same');
    expect(first.metadata, {'fingerprint': 'local-only'});

    failSave = false;
    final restored = SyncEngine(
      initialState: disk,
      save: save,
      call: (route, body) async {
        if (route.endsWith('push')) {
          expect(body, sent);
          return {
            'receipts': [
              {
                'op_id': 'same',
                'status': 'duplicate',
                'prior_status': 'applied',
                'commit_seq': '5',
                'canonical_video_id': _a,
              },
            ],
            'high_water_mark': '7',
          };
        }
        expect(body, {'cursor': null});
        return _pull([_upsert('5', _video(_a, 'From the writer'))], 'p5');
      },
    );
    await restored.sync();
    expect(restored.pending, isEmpty);
    expect(restored.rejected, isEmpty);
    expect(restored.metadata, {'fingerprint': 'local-only'});
    expect(restored.records[_a]!['title'], 'From the writer');
    expect(disk!['cursor'], 'p5');
  });

  test(
    'a wrong receipt invalidates the whole batch; rejected ops remain',
    () async {
      var badReceipt = true;
      final engine = SyncEngine(
        save: (_) async {},
        call: (route, body) async {
          if (route.endsWith('pull')) return _pull([], 'empty');
          return {
            'receipts': [
              {
                'op_id': 'one',
                'status': 'conflict',
                'code': 'favorite_conflict',
              },
              {
                'op_id': badReceipt ? 'foreign' : 'two',
                'status': 'duplicate',
                'prior_status': 'rejected',
                'code': 'invalid_payload',
              },
            ],
            'high_water_mark': '7',
          };
        },
      );
      await engine.enqueueAll([
        _operation('one'),
        _operation('two', video: _b),
      ]);
      await expectLater(engine.sync(), throwsFormatException);
      expect(engine.pending.length, 2);
      expect(engine.rejected, isEmpty);
      badReceipt = false;
      await engine.sync();
      expect(engine.pending, isEmpty);
      expect(engine.rejected.keys, unorderedEquals(['one', 'two']));
      expect(
        engine.rejected['two']?['operation'],
        _operation('two', video: _b),
      );
      await expectLater(engine.enqueue(_operation('two')), throwsStateError);
    },
  );

  test('pull applies same sequence across page boundaries and commits cursor atomically', () async {
    var fail = false;
    final engine = SyncEngine(
      save: (next) async {
        if (fail && next['cursor'] == 'second') throw StateError('disk full');
      },
      call: (route, body) async => switch (body['cursor']) {
        null => _pull(
          [_upsert('6', _video(_a, 'A', 'g0'))],
          'first',
          more: true,
        ),
        'first' => _pull([
          {
            'kind': 'favorite.tombstone',
            'commit_seq': '6',
            'video_id': _a,
            'generation': 'g0',
          },
          _upsert('7', _video(_b, 'B')),
        ], 'second'),
        _ => throw StateError('Unexpected cursor'),
      },
    );
    fail = true;
    await expectLater(engine.sync(), throwsStateError);
    expect(engine.state['cursor'], 'first');
    expect(engine.records[_a]!['favorite_generation'], 'g0');
    expect(engine.records.containsKey(_b), isFalse);
    fail = false;
    await engine.sync();
    expect(engine.state['cursor'], 'second');
    expect(engine.records[_a]!.containsKey('favorite_generation'), isFalse);
    expect(engine.favoriteTombstones, {_a: 'g0'});
    expect(engine.records[_b]!['title'], 'B');
  });

  test(
    'compacted history uses one pinned snapshot and does not spin',
    () async {
      var firstPage = 0;
      var pulls = 0;
      var fail = true;
      final engine = SyncEngine(
        save: (_) async {},
        errorCode: (error) =>
            error is ArgumentError ? error.message as String : null,
        call: (route, body) async {
          if (route.endsWith('pull')) {
            pulls++;
            expect(body['cursor'], isNull);
            throw ArgumentError('cursor_reset_required');
          }
          if (body['cursor'] == null) {
            firstPage++;
            return _snapshot('7', [_video(_a, 'A')], cursor: 's1');
          }
          expect(body['cursor'], 's1');
          return _snapshot(fail ? '8' : '7', [_video(_b, 'B')]);
        },
      );
      await expectLater(engine.sync(), throwsFormatException);
      expect(engine.records, isEmpty);
      fail = false;
      await engine.sync();
      expect(engine.records.keys, unorderedEquals([_a, _b]));
      await engine.sync();
      expect(pulls, 3);
      expect(firstPage, 3);
    },
  );

  test(
    'after snapshot, replay skips history below the pinned checkpoint',
    () async {
      var initial = true;
      final engine = SyncEngine(
        save: (_) async {},
        call: (route, body) async {
          if (route.endsWith('snapshot')) {
            return _snapshot('5', [_video(_a, 'Pinned')]);
          }
          if (initial) {
            initial = false;
            throw const SyncRemoteException('cursor_reset_required');
          }
          return _pull([
            _upsert('3', _video(_a, 'Obsolete')),
            _upsert('5', _video(_a, 'Also obsolete')),
            _upsert('7', _video(_b, 'New')),
          ], 'after');
        },
      );
      await engine.sync();
      await engine.sync();
      expect(engine.records[_a]!['title'], 'Pinned');
      expect(engine.records[_b]!['title'], 'New');
      expect(engine.state['cursor'], 'after');
    },
  );

  test(
    'older retry tombstones cannot replace the most recent removal',
    () async {
      var round = 0;
      WireObject tombstone(String seq, String generation) => {
        'kind': 'favorite.tombstone',
        'commit_seq': seq,
        'video_id': _a,
        'generation': generation,
      };
      final engine = SyncEngine(
        save: (_) async {},
        call: (route, body) async {
          if (route.endsWith('snapshot')) {
            return _snapshot('8', [_video(_a, 'Retained')]);
          }
          if (round++ > 0) {
            throw const SyncRemoteException('cursor_reset_required');
          }
          return _pull([
            _upsert('1', _video(_a, 'A', 'g0')),
            tombstone('2', 'g0'),
            _upsert('2', _video(_a, 'A')),
            _upsert('3', _video(_a, 'A', 'g1')),
            tombstone('4', 'g1'),
            _upsert('4', _video(_a, 'A')),
            tombstone('5', 'g0'),
            _upsert('5', _video(_a, 'A')),
          ], 'p5');
        },
      );
      await engine.sync();
      expect(engine.favoriteTombstones, {_a: 'g1'});
      expect(engine.records[_a]!['favorite_generation'], isNull);
      await engine.sync();
      expect(engine.favoriteTombstones, {_a: 'g1'});
      expect(engine.records[_a]!['title'], 'Retained');
    },
  );
  test('local media URLs and thumbnail paths cannot be queued', () async {
    final engine = SyncEngine(
      save: (_) async => fail('Invalid draft must not be persisted'),
      call: (route, body) async => fail('Invalid draft must not be sent'),
    );
    final invalid = _operation('bad')
      ..['kind'] = 'video.upsert'
      ..['payload'] = {'title': 'Private', 'page_url': 'file:///C:/private'};
    await expectLater(engine.enqueue(invalid), throwsFormatException);
    invalid['payload'] = {'title': 'Private', 'thumbnail': 'private.png'};
    await expectLater(engine.enqueue(invalid), throwsFormatException);
    expect(engine.pending, isEmpty);
  });
}
