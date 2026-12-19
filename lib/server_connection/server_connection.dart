import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../favorites.dart';
import '../video_details.dart';
import 'connection_profile.dart';
import 'connection_protocol.dart';
import 'connection_session.dart';
import 'connection_storage.dart';
import 'connection_wire.dart' show canonicalJson;
import 'favorite_playback_identity.dart';
import 'favorite_sync.dart';
import 'recovery_card.dart';
import 'recovery_card_codec.dart';
import 'sync_engine.dart';
import 'sync_records.dart';

enum ServerSyncStatus { unbound, pending, syncing, synced, error }

class ServerSearchPage {
  const ServerSearchPage(this.hits, this.cursor, this.replica);
  final List<RemoteFavorite> hits;
  final String? cursor;
  final bool replica;
}

class ServerConnection extends ChangeNotifier {
  ServerConnection(
    this.favorites, {
    ConnectionProtocol? protocol,
    ConnectionStorage? storage,
  }) : session = ConnectionSession(
         protocol ?? ConnectionProtocol(),
         storage ?? const LocalConnectionStorage(),
       ) {
    favorites.addListener(_changed);
    ready = _restore();
  }

  final FavoriteStore favorites;
  final ConnectionSession session;
  late final Future<void> ready;
  FavoriteSync? _favorites;
  FavoritePlaybackIndex? _playbackFavorites, _privatePlaybackFavorites;
  bool loading = true, busy = false, _disposed = false;
  String? message;
  bool hasError = false;
  bool _syncing = false, _lastSyncFailed = false;
  bool? _localChanges;
  DateTime? lastSynced;
  WireObject? _replicaGrant;

  bool get connected => session.available;
  bool get hasProfile => session.profile != null;
  String? get tenantId => session.profile?.tenant;
  bool get isOwner => session.profile?.ownerSeed != null;
  Uri? get origin => hasProfile ? session.origin : null;
  int get pending => _favorites?.engine.pending.length ?? 0;
  int get rejected => _favorites?.engine.rejected.length ?? 0;
  ServerSyncStatus get syncStatus {
    if (loading || _syncing) return ServerSyncStatus.syncing;
    if (!hasProfile) return ServerSyncStatus.unbound;
    final sync = _favorites;
    if (sync == null || !connected || _lastSyncFailed || rejected > 0) {
      return ServerSyncStatus.error;
    }
    final hasChanges =
        pending > 0 ||
        (_localChanges ??= sync.hasLocalChanges(favorites.allItems));
    return hasChanges ? ServerSyncStatus.pending : ServerSyncStatus.synced;
  }

  List<VideoRecord> get items =>
      _favorites?.visible(favorites.allItems) ??
      (loading || hasProfile ? const [] : favorites.items);
  List<VideoRecord> get privateItems =>
      _favorites?.visible(favorites.allItems, private: true) ??
      (loading || hasProfile ? const [] : favorites.privateItems);

  Future<bool> setPrivate(VideoRecord video, bool isPrivate) =>
      setFavoritesPrivate([video], isPrivate);

  Future<bool> setFavoritesPrivate(
    Iterable<VideoRecord> videos,
    bool isPrivate,
  ) => _run(() async {
    final sync = _favorites;
    if (sync != null) {
      await sync.stageVisibilityAll(sync.serverIdsForCards(videos), isPrivate);
    }
    favorites.setPrivateAll(videos.map((video) => video.source), isPrivate);
    message = 'Visibility updated. Sync favorites to send it.';
  });

  String? serverIdForCard(VideoRecord video) =>
      _favorites?.serverIdForCard(video) ?? serverVideoId(video.source);

  bool _conceals(String id) {
    final sync = _favorites;
    if (sync == null) return false;
    if (sync.isPrivateForId(id)) return true;
    final canonical = sync.cached(id)?.videoId ?? id;
    return favorites.privateItems.any(
      (video) => sync.serverIdForCard(video) == canonical,
    );
  }

  bool canShowFavorite(RemoteFavorite hit, {bool private = false}) {
    if (hit.isPrivate != private) return false;
    if (!private) return !_conceals(hit.videoId) && !hit.aliases.any(_conceals);
    final cached = _favorites?.cached(hit.videoId);
    return cached == null || _conceals(hit.videoId);
  }

  void _changed() {
    _localChanges = null;
    _playbackFavorites = null;
    _privatePlaybackFavorites = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    favorites.removeListener(_changed);
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      await session.restore();
      await _openCache();
    } catch (error) {
      final failure = error is ConnectionRestoreFailure
          ? error
          : ConnectionRestoreFailure(ConnectionRestoreStage.cache, error);
      final issue = _restoreIssueCode(failure.cause);
      // Log only a fixed stage and error category, never saved data, paths, or
      // raw exception text. The release app needs this for cold-start reports.
      debugPrint('P4Player connection restore: ${failure.stage.name}/$issue');
      hasError = true;
      message = _restoreMessage(failure.stage, issue);
    } finally {
      loading = false;
      _changed();
    }
  }

  Future<void> _openCache() async {
    final current = session.profile;
    if (current == null) return;
    final scope = current.cacheScope;
    _lastSyncFailed = false;
    _favorites = null;
    _replicaGrant = null;
    lastSynced = null;
    final raw = await session.storage.readCache(scope);
    _favorites = FavoriteSync(
      SyncEngine(
        call: (path, body) {
          if (session.profile?.cacheScope != scope) {
            throw StateError('Sync cache belongs to another device.');
          }
          return session.request(path, body);
        },
        initialState: raw == null
            ? null
            : requireConnectionObject(jsonDecode(raw)),
        save: (state) => session.storage.writeCache(scope, jsonEncode(state)),
        errorCode: (error) =>
            error is ConnectionProtocolException ? error.code : null,
      ),
    );
    _refreshLocalVisibility();
  }

  void _refreshLocalVisibility() {
    final sync = _favorites;
    if (sync == null) return;
    for (final video in favorites.allItems) {
      favorites.setPrivate(video.source, sync.currentVisibility(video));
    }
  }

  Future<bool> _run(Future<void> Function() task, {bool isSync = false}) async {
    await ready;
    if (busy || _disposed) return false;
    busy = true;
    _syncing = isSync;
    hasError = false;
    message = null;
    _changed();
    try {
      await task();
      return true;
    } catch (error) {
      hasError = true;
      message = describeServerError(error);
      return false;
    } finally {
      if (isSync) _lastSyncFailed = hasError;
      _syncing = false;
      busy = false;
      _changed();
    }
  }

  Future<bool> create(String url, String invite) => _run(() async {
    await session.create(connectionOrigin(Uri.parse(url.trim())), invite);
    await _openCache();
    message = 'Server connected.';
  });

  Future<bool> pair(String code) => _run(() async {
    final previous = session.profile;
    final retained = pending + rejected;
    await session.pair(DevicePairingCode.parse(code.trim()));
    await _openCache();
    message = previous != null && retained > 0
        ? 'Device paired again. $retained previous changes were retained locally and were not replayed.'
        : 'Server connected.';
  });

  Future<void> setPaused(bool value) => _run(() async {
    await session.pause(value);
    _replicaGrant = null;
  });

  Future<bool> removeServer() => _run(() async {
    if (!hasProfile) return;
    await session.remove();
    _favorites = null;
    _replicaGrant = null;
    lastSynced = null;
    message = 'Server removed from this device.';
  });

  Future<String?> pairingCode() async {
    String? code;
    await _run(() async {
      code = await session.createDeviceCode();
    });
    return code;
  }

  Future<Uint8List?> exportRecoveryCard(Uint8List png, String password) async {
    Uint8List? bytes;
    await _run(() async {
      final profile = session.profile;
      if (profile == null) throw StateError('No saved library.');
      if (password.runes.length < 12 || password.trim().isEmpty) {
        throw const ConnectionProtocolException('recovery_password_too_short');
      }
      final card = await RecoveryCard.fromProfile(profile, session.protocol);
      final sealed = await RecoveryCardCodec.seal(png, card.encode(), password);
      final opened = await RecoveryCardCodec.open(sealed, password);
      if (canonicalJson(opened) != canonicalJson(card.encode())) {
        throw const ConnectionProtocolException('recovery_card_invalid');
      }
      bytes = sealed;
    });
    return bytes;
  }

  Future<RecoveryCard?> readRecoveryCard(Uint8List png, String password) async {
    RecoveryCard? card;
    await _run(() async {
      try {
        card = await RecoveryCard.decode(
          await RecoveryCardCodec.open(png, password),
          session.protocol,
        );
      } on FormatException {
        throw const ConnectionProtocolException('recovery_card_invalid');
      }
    });
    return card;
  }

  Future<bool> restoreRecoveryCard(RecoveryCard card) => _run(() async {
    if (session.profile != null) {
      throw const ConnectionProtocolException('recovery_profile_exists');
    }
    await session.recover(card);
    await _openCache();
    message = 'Library recovered. Existing devices were not removed.';
  });

  Future<bool> sync() => _run(() async {
    final sync = _favorites;
    if (!connected || sync == null) {
      throw StateError('Server cache is unavailable.');
    }
    final skipped = await sync.stageLocal(favorites.allItems);
    await sync.engine.sync();
    await sync.reconcile();
    _refreshLocalVisibility();
    lastSynced = DateTime.now();
    message = sync.engine.rejected.isNotEmpty
        ? 'Synced with ${sync.engine.rejected.length} rejected changes. Local copies are kept.'
        : skipped > 0
        ? 'Synced. $skipped favorites have no shareable playback link and stayed on this device.'
        : 'Favorites synced.';
    hasError = sync.engine.rejected.isNotEmpty;
  }, isSync: true);

  String? favoriteIdForPlayback({
    required String source,
    required Uri? page,
    required String title,
    required Duration? duration,
    String? openedFavoriteId,
    bool isOnlyWebVideo = false,
  }) {
    final sync = _favorites;
    if (sync == null) return null;
    final index = _playbackFavorites ??= _buildPlaybackIndex(sync);
    return index.match(
      source: source,
      page: page,
      title: title,
      duration: duration,
      openedFavoriteId: openedFavoriteId,
      isOnlyWebVideo: isOnlyWebVideo,
    );
  }

  bool isPrivateFavoriteForPlayback({
    required String source,
    Uri? page,
    required String title,
    Duration? duration,
    String? openedFavoriteId,
    bool isOnlyWebVideo = false,
  }) {
    if (favorites.isPrivateFavorite(source)) return true;
    final sync = _favorites;
    if (sync == null) return false;
    final index = _privatePlaybackFavorites ??= _buildPlaybackIndex(
      sync,
      private: true,
    );
    return index.match(
          source: source,
          page: page,
          title: title,
          duration: duration,
          openedFavoriteId: openedFavoriteId,
          isOnlyWebVideo: isOnlyWebVideo,
        ) !=
        null;
  }

  FavoritePlaybackIndex _buildPlaybackIndex(
    FavoriteSync sync, {
    bool private = false,
  }) {
    final localPrivateIds = favorites.privateItems
        .map(sync.serverIdForCard)
        .whereType<String>()
        .toSet();
    return FavoritePlaybackIndex(
      sync
          .activePlaybackRecords(includePrivate: private)
          .where(
            (record) =>
                (sync.isPrivateForId(record.videoId) ||
                    localPrivateIds.contains(record.videoId) ||
                    record.aliases.any(localPrivateIds.contains)) ==
                private,
          ),
    );
  }

  Future<bool> removePlaybackFavorite(String id, String localSource) =>
      _run(() async {
        final sync = _favorites;
        if (sync == null) return;
        await sync.stageRemoteRemoval(id);
        if (favorites.contains(localSource)) favorites.remove(localSource);
        message = 'Removal queued. Sync favorites to send it.';
      });

  void removeFavorite(String source) {
    unawaited(removeFavorites([source]));
  }

  Future<bool> removeFavorites(Iterable<String> sources) => _run(() async {
    final targets = sources.toSet();
    final sync = _favorites;
    if (sync != null) {
      await sync.stageRemoteRemovals([
        ...targets.map(serverVideoId).whereType<String>(),
        ...sync.serverIdsForCards(
          favorites.allItems.where((video) => targets.contains(video.source)),
        ),
      ]);
    }
    favorites.removeAll(targets);
    message = 'Removal queued. Sync favorites to send it.';
  });

  Future<ServerSearchPage> search(
    String query, {
    String? cursor,
    bool replica = false,
    bool private = false,
  }) async {
    await ready;
    final normalized = query.trim();
    if (!connected || normalized.isEmpty || normalized.runes.length > 256) {
      throw const FormatException(
        'Search must be 1–256 characters with a server connected.',
      );
    }
    final body = <String, Object?>{
      'query': normalized,
      'limit': 24,
      'cursor': ?cursor,
      if (private) 'visibility': 'private',
    };
    WireObject result;
    if (replica) {
      if (private) {
        throw const ConnectionProtocolException('authority_unavailable');
      }
      result = await _replicaSearch(body);
    } else {
      try {
        result = await session.request('/v1/search', body);
      } on ConnectionProtocolException catch (error) {
        if (private ||
            cursor != null ||
            !const {
                  'server_unreachable',
                  'request_timed_out',
                  'authority_unavailable',
                }.contains(error.code) &&
                error.status != 503) {
          rethrow;
        }
        result = await _replicaSearch(body);
      }
    }
    final coverage = requireConnectionObject(result['coverage'])['kind'];
    if (coverage != 'complete' && coverage != 'replica') {
      throw const FormatException('Unknown coverage.');
    }
    if (coverage == 'complete') {
      _replicaGrant = result['replica_search_grant'] is Map
          ? requireConnectionObject(result['replica_search_grant'])
          : null;
    }
    return ServerSearchPage(
      requireConnectionObjects(result['hits'])
          .map(
            (hit) =>
                RemoteFavorite.tryParse({...hit, 'contexts': hit['matches']}),
          )
          .whereType<RemoteFavorite>()
          .where((hit) => canShowFavorite(hit, private: private))
          .toList(),
      result['next_cursor'] as String?,
      coverage == 'replica',
    );
  }

  Future<WireObject> _replicaSearch(WireObject body) async {
    final current = session.profile;
    final grant = _replicaGrant;
    if (!connected || current == null || grant == null) {
      throw const ConnectionProtocolException('authority_unavailable');
    }
    final verified = await session.protocol.verifyReplicaSearchGrant(
      federation: current.federation,
      deviceId: current.deviceId,
      grant: grant,
    );
    if (verified.collectionId != null) {
      throw const ConnectionProtocolException('authority_unavailable');
    }
    for (final member in requireConnectionObjects(
      current.manifest['members'],
    )) {
      if (!verified.readerNodeIds.contains(member['node_id']) ||
          member['node_id'] == current.manifest['writer_node_id']) {
        continue;
      }
      try {
        final response = await session.protocol.request(
          Uri.parse(requireConnectionString(member['url'])),
          '/v1/search',
          body,
          federation: current.federation,
          bearer: verified.token,
        );
        if (verified.acceptsCoverage(response['coverage'])) {
          return response;
        }
      } on ConnectionProtocolException {
        // This node cannot serve the pinned grant. Never try a normal write.
      }
    }
    throw const ConnectionProtocolException('authority_unavailable');
  }

  Future<RemoteFavorite?> details(String id, {bool private = false}) async {
    final sync = _favorites;
    final cached = sync?.cached(id);
    final concealed = _conceals(id);
    if (concealed && !private) return null;
    if (cached != null) {
      if (private != concealed) return null;
      return cached.withPrivacy(private);
    }
    final result = await session.request('/v1/videos/get', {
      'video_ids': [id],
      if (private) 'visibility': 'private',
    });
    final matches = requireConnectionObjects(result['results']);
    if (matches.length != 1 || matches.single['requested_id'] != id) {
      throw const FormatException('Unexpected lookup response.');
    }
    final record = RemoteFavorite.tryParse(matches.single['video']);
    if (record?.isPrivate != private || (!private && _conceals(id))) {
      return null;
    }
    return record;
  }
}

String _restoreIssueCode(Object error) => switch (error) {
  PlatformException(:final code)
      when const {
        'credentials_key_missing',
        'invalid_ciphertext',
        'invalid_input',
        'credential_protection_unavailable',
      }.contains(code) =>
    code,
  PlatformException() => 'platform_error',
  MissingPluginException() => 'channel_unavailable',
  FileSystemException() => 'storage_error',
  FormatException() => 'invalid_data',
  ConnectionProtocolException() => 'trust_error',
  StateError() => 'state_error',
  UnsupportedError() => 'unsupported_operation',
  _ => 'unexpected_error',
};

String _restoreMessage(ConnectionRestoreStage stage, String issue) {
  final reason = switch ((stage, issue)) {
    (_, 'credentials_key_missing') =>
      'The device key for the saved connection is missing.',
    (_, 'invalid_ciphertext') => 'The saved connection could not be decrypted.',
    (ConnectionRestoreStage.profileRead, _) =>
      'Could not read the saved server connection.',
    (ConnectionRestoreStage.profileDecode, _) =>
      'Could not read the saved connection format.',
    (ConnectionRestoreStage.federation, _) =>
      'Could not verify the saved server identity.',
    (ConnectionRestoreStage.cache, _) =>
      'Could not load the saved favorites cache.',
  };
  return '$reason (${stage.name}/$issue)';
}

String describeServerError(Object error) {
  if (error is ConnectionProtocolException) {
    return switch (error.code) {
      'recovery_password_too_short' =>
        'Use a recovery password with at least 12 characters.',
      'recovery_card_invalid' => 'Could not open this recovery card. Check the password and use the original PNG file.',
      'recovery_profile_exists' =>
        'Restore on an installation without a saved server connection.',
      'recovery_topology_unavailable' => 'Could not verify the current library from this card. Try a newer recovery card.',
      'invalid_https_origin' =>
        'Enter the server’s HTTPS origin without a path.',
      'tls_validation_failed' =>
        'The server’s HTTPS certificate could not be verified.',
      'node_pin_mismatch' || 'unpinned_server' || 'manifest_untrusted' =>
        'The server identity did not match the paired library.',
      'manifest_stale' || 'federation_changed' || 'not_a_member' => 'The server’s membership changed. If no trusted member is reachable, pair again.',
      'authority_unavailable' || 'server_unreachable' || 'request_timed_out' => 'The server is unavailable. Local favorites and queued changes are kept.',
      'federation_locked' =>
        'The server is temporarily read-only during maintenance.',
      'cursor_stale' => 'The server results changed. Run the search again.',
      'invalid_credential' || 'invalid_token' || 'device_revoked' =>
        'The invitation or device authorization is invalid or expired.',
      _ => 'Server request failed (${error.code}).',
    };
  }
  if (error is FormatException) {
    return 'Invalid pairing code, address, or server response.';
  }
  return 'Could not load or save the server connection.';
}
