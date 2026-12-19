import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../video_details.dart';
import 'connection_profile.dart';
import 'connection_protocol.dart';
import 'sync_engine.dart';
import 'sync_records.dart';

const serverVideoScheme = 'p4p';
const serverVideoHost = 'server-video';

VideoRecord serverCard(
  String id,
  String title, {
  VideoDetails? details,
  Uri? page,
  bool isPrivate = false,
}) => VideoRecord(
  'p4p://server-video/$id',
  title,
  page: page,
  isPrivate: isPrivate,
  details: details ?? const VideoDetails(),
);

String? serverVideoId(String source) {
  final uri = Uri.tryParse(source);
  if (uri == null ||
      uri.scheme != serverVideoScheme ||
      uri.host != serverVideoHost ||
      uri.pathSegments.length != 1) {
    return null;
  }
  final id = uri.pathSegments.single;
  return RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$').hasMatch(id)
      ? id
      : null;
}

class FavoriteSync {
  FavoriteSync(this.engine);
  final SyncEngine engine;

  static String localKey(String source) =>
      sha256.convert(utf8.encode(source)).toString();

  Map<String, WireObject> get _ledger => _maps(engine.metadata['favorites']);
  Map<String, WireObject> get _moves =>
      _maps(engine.metadata['visibility_moves']);
  Map<String, WireObject> get _removals => _maps(engine.metadata['removals']);

  Map<String, WireObject> _maps(Object? raw) => raw is! Map
      ? {}
      : requireConnectionObject(raw)
            .map((key, value) => MapEntry(key, requireConnectionObject(value)));

  bool isPrivateForId(String id) {
    final raw = _get(engine.records, id);
    final canonical = raw?['video_id'] as String? ?? id;
    final moves = _moves;
    return raw?['visibility'] == 'private' ||
        moves.containsKey(id) ||
        moves.containsKey(canonical) ||
        ((raw?['aliases'] as List? ?? const []).any(moves.containsKey));
  }

  List<VideoRecord> visible(List<VideoRecord> local, {bool private = false}) {
    final records = engine.records;
    final ledger = _ledger;
    final removed = _removals;
    final rejected = engine.rejected;
    final moves = _moves;
    bool hidden(WireObject value) =>
        value['visibility'] == 'private' ||
        moves.containsKey(value['video_id']) ||
        (value['aliases'] as List? ?? const []).any(moves.containsKey);
    final aliases = <String, WireObject>{};
    final media = <String, String>{};
    for (final record in records.values) {
      final id = record['video_id']! as String;
      for (final alias
          in (record['aliases'] as List? ?? const []).whereType<String>()) {
        aliases[alias] = record;
      }
      for (final src
          in (record['playback_sources'] as List? ?? const [])
              .whereType<Map>()) {
        if (src['kind'] == 'direct_media' && src['url'] is String) {
          media[src['url'] as String] = id;
        }
      }
    }
    final matched = <String>{};
    final display = <VideoRecord>[];
    for (final video in local) {
      final entry = ledger[localKey(video.source)];
      final initial = entry?['video_id'];
      final directId = media[favoriteSyncDirectIdentity(video)];
      final remote =
          (initial is String ? records[initial] ?? aliases[initial] : null) ??
          records[directId];
      if (remote != null) {
        matched.add(remote['video_id']! as String);
        if (entry?['synced'] == true &&
            remote['favorite_generation'] == null &&
            entry?['fingerprint'] == favoriteSyncFingerprint(video)) {
          continue;
        }
      }
      final concealed =
          (remote != null && hidden(remote)) ||
          moves.containsKey(initial) ||
          video.isPrivate;
      if (concealed == private) display.add(video.withPrivacy(concealed));
    }
    for (final video in records.values) {
      final record = RemoteFavorite.tryParse(video);
      if (record == null ||
          hidden(video) != private ||
          record.favoriteGeneration == null ||
          matched.contains(record.videoId) ||
          (removed[record.videoId]?['generation'] ==
                  record.favoriteGeneration &&
              !rejected.containsKey(removed[record.videoId]?['op_id']))) {
        continue;
      }
      display.add(
        serverCard(
          record.videoId,
          record.title,
          details: record.details,
          page: record.sourcePage,
          isPrivate: private,
        ),
      );
    }
    return display;
  }

  bool _directMatch(WireObject video, String locator) {
    final raw = video['playback_sources'];
    if (raw is! List) return false;
    return requireConnectionObjects(raw)
        .any((x) => x['kind'] == 'direct_media' && x['url'] == locator);
  }

  WireObject? _get(Map<String, WireObject> values, String id) {
    if (values[id] case final record?) return record;
    for (final value in values.values) {
      final aliases = value['aliases'];
      if (aliases is List && aliases.contains(id)) return value;
    }
    return null;
  }

  String? serverIdForCard(VideoRecord video) {
    final remoteId = serverVideoId(video.source);
    if (remoteId != null) return remoteId;
    final id = _ledger[localKey(video.source)]?['video_id'];
    if (id is String) return cached(id)?.videoId ?? id;
    final locator = favoriteSyncDirectIdentity(video);
    return locator == null
        ? null
        : engine.records.values
                  .where((v) => _directMatch(v, locator))
                  .firstOrNull?['video_id']
              as String?;
  }

  Iterable<String> serverIdsForCards(Iterable<VideoRecord> videos) sync* {
    final records = engine.records;
    final ledger = _ledger;
    final directIds = <String, String>{};
    final canonicalIds = <String, String>{};
    for (final record in records.values) {
      final id = record['video_id']! as String;
      canonicalIds[id] = id;
      for (final alias
          in (record['aliases'] as List? ?? const []).whereType<String>()) {
        canonicalIds.putIfAbsent(alias, () => id);
      }
      for (final entry
          in (record['playback_sources'] as List? ?? const [])
              .whereType<Map>()) {
        if (entry['kind'] != 'direct_media') continue;
        if (entry['url'] case final String url) {
          directIds.putIfAbsent(url, () => id);
        }
      }
    }
    for (final video in videos) {
      if (serverVideoId(video.source) case final id?) {
        yield id;
      } else if (ledger[localKey(video.source)]?['video_id']
          case final String id) {
        yield canonicalIds[id] ?? id;
      } else if (directIds[favoriteSyncDirectIdentity(video)] case final id?) {
        yield id;
      }
    }
  }

  RemoteFavorite? cached(String id) =>
      RemoteFavorite.tryParse(_get(engine.records, id));

  Iterable<RemoteFavorite> activePlaybackRecords({
    bool includePrivate = false,
  }) sync* {
    final removed = _removals;
    final rejected = engine.rejected;
    final moves = _moves;
    for (final value in engine.records.values) {
      final record = RemoteFavorite.tryParse(value);
      final generation = record?.favoriteGeneration;
      if (record == null ||
          generation == null ||
          (!includePrivate &&
              (record.isPrivate ||
                  moves.containsKey(record.videoId) ||
                  record.aliases.any(moves.containsKey)))) {
        continue;
      }
      final removal = removed[record.videoId];
      if (removal?['generation'] == generation &&
          !rejected.containsKey(removal?['op_id'])) {
        continue;
      }
      yield record;
    }
  }

  bool hasLocalChanges(List<VideoRecord> local) {
    final ledger = _ledger;
    final keys = <String>{};
    for (final video in local) {
      final key = localKey(video.source);
      keys.add(key);
      final fingerprint = favoriteSyncFingerprint(video);
      if (fingerprint != null && _needsUpsert(ledger[key], fingerprint)) {
        return true;
      }
    }
    final records = engine.records;
    final removed = _removals;
    return ledger.entries.any(
      (entry) =>
          !keys.contains(entry.key) &&
          entry.value['present'] == true &&
          _pendingRemoval(entry.value, records, removed) != null,
    );
  }

  bool _needsUpsert(WireObject? previous, String fingerprint) =>
      previous?['fingerprint'] != fingerprint || previous?['present'] != true;

  ({String id, String generation})? _pendingRemoval(
    WireObject previous,
    Map<String, WireObject> records,
    Map<String, WireObject> removed,
  ) {
    final generation = previous['generation'] as String?;
    if (generation == null) return null;
    final id = previous['video_id']! as String;
    final record = _get(records, id);
    final canonical = record?['video_id'] as String? ?? id;
    final removal = removed[canonical];
    if ((record != null && record['favorite_generation'] != generation) ||
        (removal?['generation'] == generation &&
            !engine.rejected.containsKey(removal?['op_id']))) {
      return null;
    }
    return (id: canonical, generation: generation);
  }

  Future<int> stageLocal(List<VideoRecord> local) async {
    final records = engine.records;
    final ledger = _ledger;
    final tombstones = engine.favoriteTombstones;
    final removed = _removals;
    final moves = _moves;
    final sourceKeys = {for (final item in local) localKey(item.source)};
    final operations = <WireObject>[];
    var skipped = 0;
    for (final video in local) {
      final fingerprint = favoriteSyncFingerprint(video);
      if (fingerprint == null) {
        skipped++;
        continue;
      }
      final key = localKey(video.source);
      final previous = ledger[key];
      if (!_needsUpsert(previous, fingerprint)) continue;
      final direct = favoriteSyncDirectIdentity(video);
      final initialId = previous?['video_id'] as String?;
      final existing = initialId != null
          ? _get(records, initialId)
          : direct == null
          ? null
          : records.values.where((v) => _directMatch(v, direct)).firstOrNull;
      final id =
          existing?['video_id'] as String? ??
          initialId ??
          ConnectionProtocol.newUuid();
      final oldGeneration = existing?['favorite_generation'] as String?;
      final isReadd = previous?['present'] == false;
      final wasKnown = previous?['present'] == true;
      final add = oldGeneration == null && (!wasKnown || isReadd);
      final generation =
          oldGeneration ??
          (add
              ? ConnectionProtocol.newId()
              : previous?['generation'] as String?);
      final observed =
          tombstones[id] ??
          (isReadd ? (previous?['generation'] as String?) : null);
      final next = buildFavoriteOperations(
        video,
        videoId: id,
        newId: ConnectionProtocol.newId,
        generation: generation,
        observedTombstone: observed,
        includeFavorite: add,
      );
      if (next.isEmpty) continue;
      operations.addAll(next);
      if (previous == null &&
          video.isPrivate &&
          existing?['visibility'] != 'private' &&
          existing != null) {
        final move = buildFavoriteVisibility(
          videoId: id,
          isPrivate: true,
          newId: ConnectionProtocol.newId,
        );
        operations.add(move);
        moves[id] = {'op_id': move['op_id']};
      }
      final addOp = next
          .where((op) => op['kind'] == 'favorite.add')
          .firstOrNull;
      removed.remove(id);
      ledger[key] = {
        'video_id': id,
        'generation': generation,
        'fingerprint': fingerprint,
        'present': true,
        'synced': oldGeneration != null || previous?['synced'] == true && !add,
        if (addOp != null) 'add_op': addOp['op_id'],
      };
    }
    for (final entry in ledger.entries) {
      final previous = entry.value;
      if (sourceKeys.contains(entry.key) || previous['present'] != true) {
        continue;
      }
      if (_pendingRemoval(previous, records, removed) case (
        id: final canonical,
        generation: final generation,
      )) {
        final operation = buildFavoriteRemoval(
          videoId: canonical,
          generation: generation,
          newId: ConnectionProtocol.newId,
        );
        operations.add(operation);
        removed[canonical] = {
          'generation': generation,
          'op_id': operation['op_id'],
        };
      }
      previous['present'] = false;
    }
    final metadata = {
      ...engine.metadata,
      'favorites': ledger,
      'removals': removed,
      'visibility_moves': moves,
    };
    if (operations.isNotEmpty ||
        jsonEncode(metadata) != jsonEncode(engine.metadata)) {
      await engine.enqueueAll(operations, metadata: metadata);
    }
    return skipped;
  }

  Future<void> stageVisibilityAll(Iterable<String> ids, bool isPrivate) async {
    final moves = _moves;
    final operations = <WireObject>[];
    for (final id in ids.toSet()) {
      final operation = buildFavoriteVisibility(
        videoId: id,
        isPrivate: isPrivate,
        newId: ConnectionProtocol.newId,
      );
      operations.add(operation);
      moves[id] = {'op_id': operation['op_id']};
    }
    if (operations.isEmpty) return;
    await engine.enqueueAll(
      operations,
      metadata: {...engine.metadata, 'visibility_moves': moves},
    );
  }

  bool currentVisibility(VideoRecord video) {
    final id = serverIdForCard(video);
    if (id == null) return video.isPrivate;
    if (isPrivateForId(id)) return true;
    final remote = cached(id);
    if (remote == null || _ledger[localKey(video.source)]?['synced'] != true) {
      return video.isPrivate;
    }
    return remote.isPrivate;
  }

  Future<void> stageRemoteRemoval(String id) => stageRemoteRemovals([id]);

  Future<void> stageRemoteRemovals(Iterable<String> ids) async {
    final removed = _removals;
    final rejected = engine.rejected;
    final records = engine.records;
    final aliases = <String, WireObject>{};
    for (final record in records.values) {
      for (final alias
          in (record['aliases'] as List? ?? const []).whereType<String>()) {
        aliases.putIfAbsent(alias, () => record);
      }
    }
    final operations = <WireObject>[];
    for (final id in ids) {
      final record = RemoteFavorite.tryParse(records[id] ?? aliases[id]);
      final generation = record?.favoriteGeneration;
      if (record == null || generation == null) continue;
      final existing = removed[record.videoId];
      if (existing?['generation'] == generation &&
          !rejected.containsKey(existing?['op_id'])) {
        continue;
      }
      final operation = buildFavoriteRemoval(
        videoId: record.videoId,
        generation: generation,
        newId: ConnectionProtocol.newId,
      );
      operations.add(operation);
      removed[record.videoId] = {
        'generation': generation,
        'op_id': operation['op_id'],
      };
    }
    if (operations.isEmpty) return;
    await engine.enqueueAll(
      operations,
      metadata: {...engine.metadata, 'removals': removed},
    );
  }

  Future<void> reconcile() async {
    final records = engine.records;
    final ledger = _ledger;
    final removed = _removals;
    final rejected = engine.rejected;
    var changed = false;
    for (final entry in ledger.values) {
      if (entry['present'] != true) continue;
      final record = _get(records, entry['video_id']! as String);
      if (record == null) continue;
      final canonical = record['video_id']! as String;
      final live = record['favorite_generation'];
      if (live == null) continue;
      final failedAdd = rejected[entry['add_op']]?['receipt'];
      final aliasMerge =
          canonical != entry['video_id'] &&
          failedAdd is Map &&
          failedAdd['code'] == 'favorite_conflict';
      if (live != entry['generation'] && !aliasMerge) continue;
      if (entry['synced'] != true || aliasMerge) {
        entry['synced'] = true;
        entry['video_id'] = canonical;
        entry['generation'] = live;
        changed = true;
      }
    }
    final retired = removed.entries
        .where((entry) {
          final generation = records[entry.key]?['favorite_generation'];
          return rejected.containsKey(entry.value['op_id']) ||
              (records.containsKey(entry.key) &&
                  generation != entry.value['generation']);
        })
        .map((entry) => entry.key)
        .toList();
    for (final id in retired) {
      removed.remove(id);
      changed = true;
    }
    final moves = _moves;
    final inFlight = engine.pending.map((op) => op['op_id']).toSet();
    final count = moves.length;
    moves.removeWhere(
      (_, move) =>
          !inFlight.contains(move['op_id']) &&
          !rejected.containsKey(move['op_id']),
    );
    if (changed || count != moves.length) {
      await engine.enqueueAll(
        [],
        metadata: {
          ...engine.metadata,
          'favorites': ledger,
          'removals': removed,
          'visibility_moves': moves,
        },
      );
    }
  }
}
