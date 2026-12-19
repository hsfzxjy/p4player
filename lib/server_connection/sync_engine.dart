import 'dart:async';
import 'dart:convert';

import 'connection_wire.dart';

typedef SyncCall = Future<WireObject> Function(String route, WireObject body);
typedef SyncSave = Future<void> Function(WireObject state);

/// Use an [errorCode] adapter on SyncEngine if the transport has its own error.
class SyncRemoteException implements Exception {
  const SyncRemoteException(this.code);
  final String code;

  @override
  String toString() => 'Sync remote error: $code';
}

/// Serialized mutation queue over a cache and durable outbox for one connection.
/// The transport owns authentication and the wire envelope.
class SyncEngine {
  SyncEngine({
    required SyncCall call,
    required SyncSave save,
    WireObject? initialState,
    String? Function(Object)? errorCode,
  }) : this._(call, save, initialState, errorCode);

  SyncEngine._(
    this._call,
    this._save,
    WireObject? initialState,
    String? Function(Object)? errorCode,
  ) : _errorCode = errorCode ?? _defaultErrorCode,
      _state = initialState == null ? _initial() : _restore(initialState);

  final SyncCall _call;
  final SyncSave _save;
  final String? Function(Object) _errorCode;
  WireObject _state;
  Future<void> _tail = Future<void>.value();
  Future<void>? _syncing;

  WireObject get state => _copy(_state);
  WireObject get metadata => _copy(_object(_state['metadata']));
  Map<String, String> get favoriteTombstones =>
      _object(_state['favorite_tombstones'])
          .map((id, generation) => MapEntry(id, _id(generation)));
  Map<String, WireObject> get records =>
      _object(_state['records'])
          .map((id, v) => MapEntry(id, _copy(_object(v))));
  List<WireObject> get pending =>
      _list(_state['pending']).map((v) => _copy(_object(v))).toList();
  Map<String, WireObject> get rejected =>
      _object(_state['rejected'])
          .map((id, v) => MapEntry(id, _copy(_object(v))));

  Future<void> enqueue(WireObject operation) => enqueueAll([operation]);

  Future<void> enqueueAll(List<WireObject> operations, {WireObject? metadata}) {
    final copies = operations.map(_copy).toList();
    final extra = metadata == null ? null : _copy(metadata);
    return _serialize(() async {
      final next = state;
      final queue = _list(next['pending']);
      final existing = {
        for (final op in queue) _operationId(_object(op)): op,
        for (final value in _object(next['rejected']).values)
          _operationId(_object(_object(value)['operation'])): _object(
            value,
          )['operation'],
      };
      for (final op in copies) {
        final id = _operationId(op);
        _checkOperation(op);
        if (existing.containsKey(id)) {
          if (_canonical(existing[id]) != _canonical(op)) {
            throw StateError('An operation ID cannot be reused with new data.');
          }
          continue;
        }
        existing[id] = op;
        queue.add(op);
      }
      if (extra != null) next['metadata'] = extra;
      await _persist(next);
    });
  }

  Future<void> sync() {
    final running = _syncing;
    if (running != null) return running;
    return _syncing = _serialize(() async {
      try {
        await _push();
        await _pull();
      } finally {
        _syncing = null;
      }
    });
  }

  Future<void> _serialize(Future<void> Function() work) {
    final result = _tail.then((_) => work());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _persist(WireObject next) async {
    await _save(_copy(next));
    _state = next;
  }

  Future<void> _push() async {
    while (_list(_state['pending']).isNotEmpty) {
      final batch = <WireObject>[];
      var budget = 0;
      for (final item in _list(_state['pending']).take(100)) {
        final operation = _object(item);
        final cost = utf8.encode(jsonEncode(operation)).length + 1;
        // Leave space under the wire's 512 KiB limit for the signed envelope.
        if (batch.isNotEmpty && budget + cost > (256 << 10)) break;
        batch.add(_copy(operation));
        budget += cost;
      }
      final response = await _call('/v1/sync/push', {'operations': batch});
      final watermark = _counter(response['high_water_mark']);
      final receipts = _list(response['receipts']);
      _require(receipts.length == batch.length, 'Receipt count differs');
      final next = state;
      final failures = _object(next['rejected']);
      BigInt? lastApplied;
      for (var i = 0; i < batch.length; i++) {
        final op = batch[i];
        final id = _operationId(op);
        final receipt = _object(receipts[i]);
        _require(receipt['op_id'] == id, 'Receipt does not match operation');
        final status = receipt['status'];
        final prior = receipt['prior_status'];
        final effective = status == 'duplicate' ? prior : status;
        _require(
          const {'applied', 'rejected', 'conflict'}.contains(effective) &&
              (status == 'duplicate' || !receipt.containsKey('prior_status')),
          'Invalid receipt status',
        );
        if (effective == 'applied') {
          final seq = _counter(receipt['commit_seq']);
          _require(
            seq > BigInt.zero && seq <= watermark,
            'Invalid receipt sequence',
          );
          _id(receipt['canonical_video_id'], uuid: true);
          _require(
            !receipt.containsKey('code'),
            'Applied receipt has a failure code',
          );
          if (status == 'applied') {
            _require(
              lastApplied == null || seq > lastApplied,
              'Unordered applied receipts',
            );
            lastApplied = seq;
          }
        } else {
          final code = receipt['code'];
          _require(
            code is String &&
                code.isNotEmpty &&
                code.length <= 80 &&
                !receipt.containsKey('commit_seq') &&
                !receipt.containsKey('canonical_video_id'),
            'Invalid unsuccessful receipt',
          );
          failures[id] = {'operation': op, 'receipt': _copy(receipt)};
        }
      }
      _list(next['pending']).removeRange(0, batch.length);
      await _persist(next);
    }
  }

  Future<void> _pull() async {
    final seen = <String>{};
    for (var page = 0; page < _maxPages; page++) {
      final cursor = _cursor(_state);
      final WireObject response;
      try {
        response = await _call('/v1/sync/pull', {'cursor': cursor});
      } catch (error) {
        if (_errorCode(error) != 'cursor_reset_required') rethrow;
        await _snapshot();
        return;
      }
      final changes = _list(response['changes']);
      final watermark = _counter(response['high_water_mark']);
      final more = _more(response);
      final nextCursor = _cursor(response, 'next_cursor');
      _require(
        nextCursor != null || (!more && changes.isEmpty && cursor == null),
        'Pull did not return its continuation',
      );
      _require(
        !more ||
            (changes.isNotEmpty &&
                nextCursor != cursor &&
                seen.add(nextCursor!)),
        'Pull did not advance',
      );
      _require(changes.length <= 200, 'Pull page exceeds limit');
      final next = state;
      final floor = _counter(next['snapshot_seq']);
      var last = _counter(next['last_change']);
      _require(
        watermark >= last && watermark >= floor,
        'Pull watermark went backwards',
      );
      for (final item in changes) {
        final change = _object(item);
        final seq = _counter(change['commit_seq']);
        _require(
          seq > BigInt.zero && seq >= last && seq <= watermark,
          'Unordered pull changes',
        );
        last = seq;
        if (seq > floor) {
          _applyChange(
            _object(next['records']),
            _object(next['favorite_tombstones']),
            change,
          );
        }
      }
      if (cursor != null && cursor == nextCursor && changes.isNotEmpty) {
        throw const FormatException('Pull repeated a page without advancing.');
      }
      next['last_change'] = last.toString();
      next['cursor'] = nextCursor;
      await _persist(next);
      if (!more) return;
    }
    throw const FormatException('Pull page limit exceeded.');
  }

  Future<void> _snapshot() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _readSnapshot();
        return;
      } catch (error) {
        if (attempt == 1 || _errorCode(error) != 'cursor_reset_required') {
          rethrow;
        }
      }
    }
  }

  Future<void> _readSnapshot() async {
    final videos = <String, Object?>{};
    final seen = <String>{};
    String? cursor;
    String? digest;
    BigInt? base;
    for (var page = 0; page < _maxPages; page++) {
      final response = await _call('/v1/sync/snapshot', {'cursor': cursor});
      final checkpoint = _object(response['base_checkpoint']);
      final seq = _counter(checkpoint['commit_seq']);
      _require(
        seq >= _counter(_state['snapshot_seq']) &&
            seq >= _counter(_state['last_change']),
        'Snapshot checkpoint went backwards',
      );
      final hash = checkpoint['digest'];
      _require(
        hash is String && _digest.hasMatch(hash),
        'Invalid snapshot digest',
      );
      _require(
        base == null || (base == seq && digest == hash),
        'Snapshot checkpoint changed between pages',
      );
      base = seq;
      digest = hash as String;
      final pageVideos = _list(response['videos']);
      _require(pageVideos.length <= 200, 'Snapshot page exceeds limit');
      for (final video in pageVideos) {
        final record = _video(video);
        final id = record['video_id']! as String;
        _require(!videos.containsKey(id), 'Snapshot repeats a canonical video');
        videos[id] = record;
      }
      final more = _more(response);
      cursor = _cursor(response, 'next_cursor');
      if (!more) {
        _require(cursor == null, 'Unexpected terminal snapshot cursor');
        final next = state;
        _object(next['favorite_tombstones'])
            .removeWhere((id, _) => !videos.containsKey(id));
        next
          ..['records'] = videos
          ..['snapshot_seq'] = base.toString()
          ..['last_change'] = '0'
          ..['cursor'] = null;
        // v1 has no snapshot-to-pull cursor. A later sync either replays
        // available changes above this floor or takes a fresh snapshot once.
        await _persist(next);
        return;
      }
      _require(
        cursor != null && pageVideos.isNotEmpty && seen.add(cursor),
        'Snapshot did not advance',
      );
    }
    throw const FormatException('Snapshot page limit exceeded.');
  }
}

const _maxPages = 10000;
final _uint = RegExp(r'^(0|[1-9][0-9]{0,19})$');
final _uuid = RegExp(
  r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
  caseSensitive: false,
);
final _digest = RegExp(r'^sha256:[a-f0-9]{64}$');
final _maxCounter = BigInt.parse('18446744073709551615');

String? _defaultErrorCode(Object error) =>
    error is SyncRemoteException ? error.code : null;

WireObject _initial() => {
  'version': 1,
  'cursor': null,
  'snapshot_seq': '0',
  'last_change': '0',
  'pending': <Object?>[],
  'rejected': <String, Object?>{},
  'records': <String, Object?>{},
  'favorite_tombstones': <String, Object?>{},
  'metadata': <String, Object?>{},
};

WireObject _restore(WireObject stored) {
  final copy = _copy(stored);
  _require(copy['version'] == 1, 'Unsupported sync state');
  _cursor(copy);
  _counter(copy['snapshot_seq']);
  _counter(copy['last_change']);
  _object(copy['metadata']);
  for (final entry in _object(copy['favorite_tombstones']).entries) {
    _id(entry.key, uuid: true);
    _id(entry.value);
  }
  for (final op in _list(copy['pending'])) {
    _checkOperation(_object(op));
  }
  for (final entry in _object(copy['rejected']).entries) {
    final failure = _object(entry.value);
    _require(
      _operationId(_object(failure['operation'])) == entry.key,
      'Invalid rejected operation key',
    );
    _require(
      _object(failure['receipt'])['op_id'] == entry.key,
      'Invalid rejected receipt key',
    );
  }
  for (final entry in _object(copy['records']).entries) {
    _require(
      _video(entry.value)['video_id'] == entry.key,
      'Invalid cached video key',
    );
  }
  return copy;
}

void _require(bool ok, String message) {
  if (!ok) throw FormatException(message);
}

WireObject _object(Object? value) {
  if (value is WireObject) return value;
  throw const FormatException('Expected an object.');
}

List<Object?> _list(Object? value) {
  if (value is List<Object?>) return value;
  throw const FormatException('Expected a list.');
}

WireObject _copy(WireObject object) => _object(jsonDecode(jsonEncode(object)));

String _canonical(Object? value) {
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return '{${keys.map((key) => '${jsonEncode(key)}:${_canonical(value[key])}').join(',')}}';
  }
  if (value is List<Object?>) {
    return '[${value.map(_canonical).join(',')}]';
  }
  return jsonEncode(value);
}

BigInt _counter(Object? value) {
  if (value is String && _uint.hasMatch(value)) {
    final result = BigInt.parse(value);
    if (result <= _maxCounter) return result;
  }
  throw const FormatException('Invalid sync counter.');
}

String _id(Object? value, {bool uuid = false}) {
  if (value is String &&
      value.isNotEmpty &&
      value.length <= 128 &&
      (!uuid || _uuid.hasMatch(value))) {
    return value;
  }
  throw const FormatException('Invalid sync identifier.');
}

String? _cursor(WireObject object, [String key = 'cursor']) {
  final value = object[key];
  _require(object.containsKey(key), 'Missing cursor');
  if (value == null) return null;
  if (value is String && value.isNotEmpty && value.length <= 4096) return value;
  throw const FormatException('Invalid sync cursor.');
}

bool _more(WireObject object) {
  final more = object['has_more'];
  if (more is bool) return more;
  throw const FormatException('Missing page continuation flag.');
}

const _payloadKeys = {
  'video.upsert': {
    'title',
    'page_url',
    'duration_ms',
    'resolution',
    'visibility',
  },
  'video.visibility.set': {'visibility'},
  'video.merge': {'target_id'},
  'title.set': {'revision'},
  'context.add': {'passage_id', 'text', 'origin'},
  'context.revise': {'revision'},
  'context.remove': {'passage_id', 'observed_heads'},
  'playback_source.set': {'source'},
  'playback_source.remove': {'source_id', 'observed_heads'},
  'favorite.add': {'generation', 'observed_tombstone'},
  'favorite.remove': {'generation'},
};

String _operationId(WireObject op) => _id(op['op_id']);

void _checkOperation(WireObject op) {
  _operationId(op);
  _id(op['video_id'], uuid: true);
  _require(
    op.length == 4 && op.containsKey('kind'),
    'Invalid operation envelope',
  );
  final keys = _payloadKeys[op['kind']];
  final payload = _object(op['payload']);
  _require(
    keys != null && payload.keys.every(keys.contains),
    'Unsupported operation payload',
  );
  _checkMetadata(payload);
}

void _checkMetadata(Object? value) {
  if (value is WireObject) {
    for (final entry in value.entries) {
      final key = entry.key.toLowerCase();
      _require(
        !const {
          'thumbnail',
          'thumbnail_url',
          'thumbnail_path',
          'file_path',
          'local_path',
        }.contains(key),
        'Local file and thumbnail data cannot be synchronized',
      );
      if (key == 'url' || key.endsWith('_url')) {
        final raw = entry.value;
        final uri = raw is String ? Uri.tryParse(raw) : null;
        _require(
          uri != null &&
              (uri.scheme == 'http' || uri.scheme == 'https') &&
              uri.host.isNotEmpty &&
              uri.userInfo.isEmpty,
          'Only HTTP(S) metadata URLs can be synchronized',
        );
      }
      _checkMetadata(entry.value);
    }
  } else if (value is List<Object?>) {
    for (final item in value) {
      _checkMetadata(item);
    }
  }
}

WireObject _video(Object? value) {
  final video = _copy(_object(value));
  _id(video['video_id'], uuid: true);
  final title = video['title'];
  _require(title is String && title.isNotEmpty, 'Invalid video title');
  _list(video['title_revisions']);
  _list(video['contexts']);
  if (video.containsKey('favorite_generation')) {
    _id(video['favorite_generation']);
  }
  if (video.containsKey('visibility')) {
    _require(
      const {'ordinary', 'private'}.contains(video['visibility']),
      'Invalid video visibility',
    );
  }
  _checkMetadata(video);
  return video;
}

void _applyChange(
  WireObject records,
  WireObject tombstones,
  WireObject change,
) {
  switch (change['kind']) {
    case 'video.upsert':
      final video = _video(change['video']);
      records[video['video_id']! as String] = video;
    case 'video.remove':
      final id = _id(change['video_id'], uuid: true);
      records.remove(id);
      tombstones.remove(id);
    case 'alias.set':
      final alias = _id(change['alias'], uuid: true);
      final target = _id(change['target'], uuid: true);
      _require(alias != target, 'Invalid self-alias');
      records.remove(alias);
      tombstones.remove(alias);
    // Upsert is authoritative: its aliases already contain the full set.
    case 'favorite.tombstone':
      final id = _id(change['video_id'], uuid: true);
      final generation = _id(change['generation']);
      final value = records[id];
      if (value != null &&
          _object(value)['favorite_generation'] == generation) {
        _object(value).remove('favorite_generation');
        // The server also emits a tombstone for idempotent removal of older
        // generations. Only a transition from this generation changes latest.
        tombstones[id] = generation;
      }
    default:
      throw const FormatException('Unsupported sync change.');
  }
}
