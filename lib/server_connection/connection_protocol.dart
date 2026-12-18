import 'dart:convert';
import 'dart:math';

import 'connection_successor.dart';
import 'connection_transport.dart';
import 'connection_trust.dart';
import 'connection_wire.dart';

export 'connection_transport.dart';
export 'connection_trust.dart' show ConnectionTrust, NodePin;
export 'connection_wire.dart' show WireObject;

class ConnectionCredential {
  const ConnectionCredential(this.accessToken, this.expiresAt);
  final String accessToken;
  final DateTime expiresAt;
}

class ConnectionEnrollment extends ConnectionCredential {
  const ConnectionEnrollment({
    required String accessToken,
    required DateTime expiresAt,
    required this.federation,
    required this.charter,
    required this.ownerDelegations,
    required this.pin,
  }) : super(accessToken, expiresAt);

  final WireObject federation;
  final WireObject charter;
  final List<WireObject> ownerDelegations;
  final NodePin pin;
}

class ConnectionReplicaGrant {
  const ConnectionReplicaGrant({
    required this.token,
    required this.expiresAt,
    required this.readerNodeIds,
    required this.minimumCheckpoint,
    required this.collectionId,
  });

  final String token;
  final DateTime expiresAt;
  final List<String> readerNodeIds;
  final WireObject minimumCheckpoint;
  final String? collectionId;

  bool acceptsCoverage(Object? value) {
    try {
      final coverage = objectOf(value);
      if (coverage['kind'] != 'replica') return false;
      final reported = objectOf(coverage['checkpoint']);
      final actual = counterOf(reported['commit_seq']);
      final minimum = counterOf(minimumCheckpoint['commit_seq']);
      return validDigest(reported['digest']) &&
          (actual > minimum ||
              actual == minimum &&
                  reported['digest'] == minimumCheckpoint['digest']);
    } on FormatException {
      return false;
    }
  }
}

typedef ClaimCheckpoint = Future<void> Function(WireObject claim);

class ConnectionProtocol {
  ConnectionProtocol({
    ConnectionTransport? transport,
    DateTime Function()? clock,
  }) : _transport = transport ?? HttpsConnectionTransport(),
       _clock = clock ?? DateTime.now;

  final ConnectionTransport _transport;
  final DateTime Function() _clock;
  static const _version = <String, Object?>{'major': 1, 'minor': 0};

  static String newSecret() => _random(32);
  static String newId() => newUuid();
  static String newUuid() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return [
      hex.substring(0, 8),
      hex.substring(8, 12),
      hex.substring(12, 16),
      hex.substring(16, 20),
      hex.substring(20, 32),
    ].join('-');
  }

  static String _random(int length) {
    final rng = Random.secure();
    return encode64(List.generate(length, (_) => rng.nextInt(256)));
  }

  static Future<String> tenantIdFromSeed(String seed) async =>
      ConnectionTrust.tenantId(await ConnectionTrust.publicKey(seed));

  static Uri writerOrigin(WireObject federation) {
    final manifest = objectOf(federation['manifest']);
    final writer = stringOf(manifest['writer_node_id']);
    for (final record in arrayOf(manifest['members'])) {
      final member = objectOf(record);
      if (member['node_id'] == writer) {
        return connectionOrigin(Uri.parse(stringOf(member['url'])));
      }
    }
    wireFailure('Missing writer endpoint');
  }

  static const _boot = {
    '/v1/enrollment/challenge',
    '/v1/enrollment/claim',
    '/v1/federation/discover',
  };
  static const _established = {
    '/v1/devices/challenge',
    '/v1/devices/token',
    '/v1/devices/pairing-invite',
    '/v1/devices/revoke',
    '/v1/capabilities',
    '/v1/search',
    '/v1/videos/get',
    '/v1/sync/push',
    '/v1/sync/pull',
    '/v1/sync/snapshot',
    '/v1/federation/jobs/start',
    '/v1/federation/jobs/status',
    '/v1/federation/jobs/control',
  };

  /// Established calls use a locally accepted federation, never an unverified
  /// advertisement from an error response. Credential scope is still checked
  /// server-side for each operation.
  Future<WireObject> request(
    Uri origin,
    String path,
    WireObject body, {
    WireObject? federation,
    String? bearer,
  }) async {
    final base = connectionOrigin(origin);
    if (federation == null) {
      if (!_boot.contains(path) || bearer != null) {
        throw const ConnectionProtocolException('route_requires_federation');
      }
      return _transport.post(base, path, body);
    }
    if (bearer?.startsWith('p4s1.') == true && path != '/v1/search') {
      throw const ConnectionProtocolException('invalid_credential_scope');
    }
    if (!_established.contains(path)) {
      throw const ConnectionProtocolException('invalid_api_route');
    }
    final members = await ConnectionTrust.members(
      objectOf(federation['manifest']),
    );
    if (!members.values.any((pin) => pin.origin == base)) {
      throw const ConnectionProtocolException('unpinned_server');
    }
    return _transport.post(base, path, {
      'request_id': newId(),
      'protocol': _version,
      'federation': federation,
      'body': body,
    }, bearer: bearer);
  }

  Future<WireObject> search(
    Uri origin,
    WireObject federation,
    String bearer,
    String query, {
    String? cursor,
    int? limit,
    String? collectionId,
  }) {
    if (query.runes.isEmpty || query.runes.length > 256) {
      wireFailure('Invalid search query length');
    }
    if (limit != null && (limit < 1 || limit > 100)) {
      wireFailure('Invalid search limit');
    }
    return request(
      origin,
      '/v1/search',
      {
        'query': query,
        'cursor': ?cursor,
        'limit': ?limit,
        'collection_id': ?collectionId,
      },
      federation: federation,
      bearer: bearer,
    );
  }

  Future<WireObject> getVideos(
    Uri origin,
    WireObject federation,
    String bearer,
    List<String> ids,
  ) {
    if (ids.isEmpty || ids.length > 100) {
      wireFailure('Invalid hydration request size');
    }
    return request(
      origin,
      '/v1/videos/get',
      {'video_ids': ids},
      federation: federation,
      bearer: bearer,
    );
  }

  Future<WireObject> push(
    Uri origin,
    WireObject federation,
    String bearer,
    List<WireObject> operations,
  ) {
    if (operations.isEmpty || operations.length > 100) {
      wireFailure('Invalid push batch size');
    }
    return request(
      origin,
      '/v1/sync/push',
      {'operations': operations},
      federation: federation,
      bearer: bearer,
    );
  }

  Future<WireObject> pull(
    Uri origin,
    WireObject federation,
    String bearer, {
    String? cursor,
    int? limit,
    int? targetBytes,
    String? collectionId,
  }) => _page(
    origin,
    federation,
    bearer,
    '/v1/sync/pull',
    cursor,
    limit,
    targetBytes,
    collectionId,
  );

  Future<WireObject> snapshot(
    Uri origin,
    WireObject federation,
    String bearer, {
    String? cursor,
    int? limit,
    int? targetBytes,
    String? collectionId,
  }) => _page(
    origin,
    federation,
    bearer,
    '/v1/sync/snapshot',
    cursor,
    limit,
    targetBytes,
    collectionId,
  );

  Future<WireObject> _page(
    Uri origin,
    WireObject federation,
    String bearer,
    String path,
    String? cursor,
    int? limit,
    int? targetBytes,
    String? collectionId,
  ) {
    if (limit != null && (limit < 1 || limit > 200) ||
        targetBytes != null && (targetBytes < 1 || targetBytes > 524288)) {
      wireFailure('Invalid synchronization page bounds');
    }
    return request(
      origin,
      path,
      {
        'cursor': ?cursor,
        'limit': ?limit,
        'target_bytes': ?targetBytes,
        'collection_id': ?collectionId,
      },
      federation: federation,
      bearer: bearer,
    );
  }

  Future<ConnectionEnrollment> bootstrapNew({
    required Uri origin,
    required String invitation,
    required String libraryId,
    required String claimId,
    required String genesisSeed,
    required String ownerSeed,
    required String deviceSeed,
    required String deviceId,
    NodePin? pin,
    WireObject? savedClaim,
    ClaimCheckpoint? beforeClaim,
  }) async {
    final base = connectionOrigin(origin);
    final genesisPublic = await ConnectionTrust.publicKey(genesisSeed);
    final tenant = await ConnectionTrust.tenantId(genesisPublic);
    final scope = ConnectionTrust.scope(tenant, libraryId);
    final challenge = await _loadChallenge(
      base,
      invitation,
      tenant,
      libraryId,
      claimId,
      'new_tenant',
      savedClaim: savedClaim,
    );
    final observed = await _challengePin(challenge, base);
    if (pin != null && !observed.sameIdentity(pin)) {
      throw const ConnectionProtocolException('node_pin_mismatch');
    }
    final charter = <String, Object?>{
      'tenant_id': tenant,
      'library_id': libraryId,
      'genesis_key': genesisPublic,
      'registrar': observed.toWire(),
    };
    charter['signature'] = await ConnectionTrust.sign(
      'charter',
      genesisSeed,
      scope,
      {'role': 'genesis'},
      charter,
    );
    final charterDigest = await ConnectionTrust.digest('charter-id', charter);
    final delegation = <String, Object?>{
      'charter_digest': charterDigest,
      'key_version': '1',
      'key': await ConnectionTrust.publicKey(ownerSeed),
    };
    delegation['signature'] = await ConnectionTrust.sign(
      'owner-delegation',
      genesisSeed,
      scope,
      {'role': 'genesis'},
      delegation,
    );
    final chain = [delegation];
    final manifest = <String, Object?>{
      'protocol': _version,
      'tenant_id': tenant,
      'library_id': libraryId,
      'epoch': '1',
      'previous': null,
      'writer_node_id': observed.nodeId,
      'members': [observed.toWire()],
    };
    final md = await ConnectionTrust.digest('manifest', manifest);
    final signer = {'role': 'owner', 'key_version': '1'};
    final ownerSignature = {
      'key_version': '1',
      'signature': await ConnectionTrust.sign(
        'owner-manifest',
        ownerSeed,
        ConnectionTrust.scope(tenant, libraryId, manifestId: md),
        signer,
        manifest,
      ),
    };
    final claim = <String, Object?>{
      'challenge': challenge,
      'tenant_id': tenant,
      'library_id': libraryId,
      'charter': charter,
      'charter_digest': charterDigest,
      'owner_key_version': '1',
      'owner_delegations': chain,
      'device_id': deviceId,
      'device_key': await ConnectionTrust.publicKey(deviceSeed),
      'genesis_manifest': {
        'manifest': manifest,
        'owner_signature': ownerSignature,
      },
    };
    final ownerProof = await ConnectionTrust.sign(
      'enrollment-owner',
      ownerSeed,
      scope,
      signer,
      claim,
    );
    final deviceProof = await _deviceProof(deviceSeed, deviceId, scope, claim);
    claim['owner_proof'] = ownerProof;
    claim['device_proof'] = deviceProof;
    final result = await _claim(base, claimId, claim, savedClaim, beforeClaim);
    final federation = objectOf(result['federation']);
    if (canonicalJson(federation['manifest']) != canonicalJson(manifest)) {
      wireFailure('Server returned a different genesis manifest');
    }
    await ConnectionTrust.verifyGenesis(
      federation,
      charter,
      chain,
      registrarPin: observed,
    );
    final credential = await _finishDevice(
      base,
      result,
      deviceId,
      deviceSeed,
      federation,
    );
    return ConnectionEnrollment(
      accessToken: credential.accessToken,
      expiresAt: credential.expiresAt,
      federation: federation,
      charter: charter,
      ownerDelegations: chain,
      pin: observed,
    );
  }

  Future<ConnectionEnrollment> pairDevice({
    required Uri origin,
    required String invitation,
    required String claimId,
    required String deviceSeed,
    required String deviceId,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
    required WireObject federation,
    List<WireObject> federationHistory = const [],
    WireObject? savedClaim,
    ClaimCheckpoint? beforeClaim,
  }) async {
    await _verifyBundle(
      federation,
      charter,
      ownerDelegations,
      federationHistory,
    );
    final base = connectionOrigin(origin);
    if (base != writerOrigin(federation)) {
      throw const ConnectionProtocolException('unpinned_server');
    }
    final manifest = objectOf(federation['manifest']);
    final scope = ConnectionTrust.scope(
      stringOf(manifest['tenant_id']),
      stringOf(manifest['library_id']),
    );
    final tenant = stringOf(scope['tenant_id']);
    final library = stringOf(scope['library_id']);
    final (key, version, charterDigest) = await ConnectionTrust.ownership(
      charter,
      ownerDelegations,
    );
    // Ownership is verified from the public chain; device pairing never needs
    // the genesis seed or the owner seed.
    if (key.isEmpty) wireFailure('Invalid owner chain');
    final members = await ConnectionTrust.members(manifest);
    final pin = members[stringOf(manifest['writer_node_id'])]!;
    final challenge = await _loadChallenge(
      base,
      invitation,
      tenant,
      library,
      claimId,
      'pair_device',
      savedClaim: savedClaim,
    );
    if (!(await _challengePin(challenge, base)).sameIdentity(pin)) {
      throw const ConnectionProtocolException('node_pin_mismatch');
    }
    final claim = <String, Object?>{
      'challenge': challenge,
      'tenant_id': tenant,
      'library_id': library,
      'charter': charter,
      'charter_digest': charterDigest,
      'owner_key_version': version,
      'owner_delegations': ownerDelegations,
      'device_id': deviceId,
      'device_key': await ConnectionTrust.publicKey(deviceSeed),
    };
    claim['device_proof'] = await _deviceProof(
      deviceSeed,
      deviceId,
      scope,
      claim,
    );
    final result = await _claim(base, claimId, claim, savedClaim, beforeClaim);
    if (canonicalJson(result['federation']) != canonicalJson(federation)) {
      throw const ConnectionProtocolException('federation_changed');
    }
    final credential = await _finishDevice(
      base,
      result,
      deviceId,
      deviceSeed,
      federation,
    );
    return ConnectionEnrollment(
      accessToken: credential.accessToken,
      expiresAt: credential.expiresAt,
      federation: federation,
      charter: charter,
      ownerDelegations: ownerDelegations,
      pin: pin,
    );
  }

  Future<void> verifyTrustedFederation({
    required WireObject federation,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
    List<WireObject> federationHistory = const [],
  }) => _verifyBundle(federation, charter, ownerDelegations, federationHistory);

  static Future<void> _verifyBundle(
    WireObject federation,
    WireObject charter,
    List<WireObject> chain,
    List<WireObject> history,
  ) async {
    if (history.isEmpty) {
      await ConnectionTrust.verifyGenesis(federation, charter, chain);
      return;
    }
    if (history.length > 64) wireFailure('Federation history is too long');
    var old = history.first;
    await ConnectionTrust.verifyGenesis(old, charter, chain);
    for (final successor in [...history.skip(1), federation]) {
      await verifyFederationSuccessor(old, successor, charter, chain);
      old = successor;
    }
  }

  Future<WireObject> _loadChallenge(
    Uri origin,
    String invitation,
    String tenant,
    String library,
    String claimId,
    String purpose, {
    WireObject? savedClaim,
  }) async {
    identifierOf(library);
    identifierOf(claimId);
    final challenge = savedClaim == null
        ? await request(origin, '/v1/enrollment/challenge', {
            'claim_id': claimId,
            'purpose': purpose,
            'invitation': invitation,
            'tenant_id': tenant,
            'library_id': library,
          })
        : objectOf(savedClaim['challenge']);
    checkFields(challenge, {
      'claim_id',
      'challenge_id',
      'invitation_id',
      'purpose',
      'destination_node_id',
      'destination_node_key',
      'destination_origin',
      'nonce',
      'expires_at',
      'tenant_id',
      'library_id',
    });
    if (challenge['claim_id'] != claimId ||
        challenge['purpose'] != purpose ||
        challenge['tenant_id'] != tenant ||
        challenge['library_id'] != library) {
      wireFailure('Enrollment challenge belongs to a different claim');
    }
    for (final name in ['challenge_id', 'invitation_id']) {
      identifierOf(challenge[name]);
    }
    decode64(challenge['nonce'], 32);
    if (savedClaim == null) {
      _requireFresh(challenge['expires_at'], const Duration(minutes: 2));
    }
    return challenge;
  }

  static Future<NodePin> _challengePin(WireObject challenge, Uri origin) async {
    final pin = await NodePin.fromWire({
      'node_id': challenge['destination_node_id'],
      'key': challenge['destination_node_key'],
      'url': challenge['destination_origin'],
    });
    if (pin.origin != origin) {
      throw const ConnectionProtocolException('node_pin_mismatch');
    }
    return pin;
  }

  static Future<String> _deviceProof(
    String seed,
    String id,
    WireObject scope,
    WireObject value,
  ) {
    identifierOf(id);
    return ConnectionTrust.sign('enrollment-device', seed, scope, {
      'role': 'device',
      'device_id': id,
    }, value);
  }

  Future<WireObject> _claim(
    Uri base,
    String claimId,
    WireObject claim,
    WireObject? savedClaim,
    ClaimCheckpoint? beforeClaim,
  ) async {
    if (savedClaim != null) {
      if (canonicalJson(savedClaim) != canonicalJson(claim)) {
        wireFailure('Saved claim does not match the local keys');
      }
    } else if (beforeClaim != null) {
      await beforeClaim(decodeWireObject(canonicalJson(claim)));
    }
    final result = await request(base, '/v1/enrollment/claim', claim);
    if (result['status'] != 'active' || result['claim_id'] != claimId) {
      wireFailure('Enrollment did not activate the expected claim');
    }
    return result;
  }

  Future<ConnectionCredential> _finishDevice(
    Uri origin,
    WireObject result,
    String deviceId,
    String deviceSeed,
    WireObject federation,
  ) async {
    final device = result['device'];
    if (device == null) {
      return renew(
        origin: origin,
        federation: federation,
        deviceId: deviceId,
        deviceSeed: deviceSeed,
      );
    }
    return _validateCredential(objectOf(device), deviceId, federation);
  }

  Future<ConnectionCredential> renew({
    required Uri origin,
    required WireObject federation,
    required String deviceId,
    required String deviceSeed,
  }) async {
    final base = connectionOrigin(origin);
    if (base != writerOrigin(federation)) {
      throw const ConnectionProtocolException('unpinned_writer');
    }
    identifierOf(deviceId);
    final manifest = objectOf(federation['manifest']);
    final md = await ConnectionTrust.digest('manifest', manifest);
    final scope = ConnectionTrust.scope(
      stringOf(manifest['tenant_id']),
      stringOf(manifest['library_id']),
      manifestId: md,
    );
    final c = await request(base, '/v1/devices/challenge', {
      'device_id': deviceId,
    }, federation: federation);
    checkFields(c, {
      'challenge_id',
      'device_id',
      'nonce',
      'tenant_id',
      'library_id',
      'manifest_id',
      'writer_node_id',
      'writer_origin',
      'expires_at',
    });
    if (c['device_id'] != deviceId ||
        c['tenant_id'] != scope['tenant_id'] ||
        c['library_id'] != scope['library_id'] ||
        c['manifest_id'] != md ||
        c['writer_node_id'] != manifest['writer_node_id'] ||
        connectionOrigin(Uri.parse(stringOf(c['writer_origin']))) != base) {
      wireFailure('Renewal challenge does not belong to the pinned writer');
    }
    identifierOf(c['challenge_id']);
    decode64(c['nonce'], 32);
    _requireFresh(c['expires_at'], const Duration(minutes: 2));
    final proof = await ConnectionTrust.sign(
      'device-token',
      deviceSeed,
      scope,
      {'role': 'device', 'device_id': deviceId},
      c,
    );
    final result = await request(base, '/v1/devices/token', {
      'challenge': c,
      'device_proof': proof,
    }, federation: federation);
    return _validateCredential(result, deviceId, federation);
  }

  Future<ConnectionCredential> _validateCredential(
    WireObject response,
    String deviceId,
    WireObject federation,
  ) async {
    checkFields(response, {'device_id', 'access_token', 'expires_at'});
    final token = stringOf(response['access_token']);
    final p = token.split('.');
    if (token.length > 8192 ||
        p.length != 3 ||
        p.first != 'p4a1' ||
        response['device_id'] != deviceId) {
      wireFailure('Invalid device credential');
    }
    final raw = base64Url.decode(base64Url.normalize(p[1]));
    if (encode64(raw) != p[1]) wireFailure('Noncanonical device credential');
    final json = utf8.decode(raw);
    final claims = decodeWireObject(json);
    if (canonicalJson(claims) != json) {
      wireFailure('Noncanonical credential claims');
    }
    checkFields(claims, {
      'tenant_id',
      'library_id',
      'manifest_id',
      'issuer_node_id',
      'device_id',
      'issued_at',
      'expires_at',
      'scopes',
    });
    final manifest = objectOf(federation['manifest']);
    final md = await ConnectionTrust.digest('manifest', manifest);
    final members = await ConnectionTrust.members(manifest);
    final writer = members[stringOf(manifest['writer_node_id'])]!;
    if (claims['tenant_id'] != manifest['tenant_id'] ||
        claims['library_id'] != manifest['library_id'] ||
        claims['manifest_id'] != md ||
        claims['device_id'] != deviceId ||
        claims['issuer_node_id'] != writer.nodeId ||
        claims['expires_at'] != response['expires_at']) {
      wireFailure(
        'Device credential is for a different federation or installation',
      );
    }
    final scopes = arrayOf(claims['scopes']);
    if (scopes.isEmpty ||
        scopes.any((scope) => scope is! String || scope.isEmpty)) {
      wireFailure('Invalid device credential scopes');
    }
    final issued = _time(claims['issued_at']);
    final expires = _requireFresh(
      response['expires_at'],
      const Duration(minutes: 15),
    );
    if (issued.isAfter(_clock().toUtc().add(const Duration(seconds: 5))) ||
        !expires.isAfter(issued) ||
        expires.difference(issued) > const Duration(minutes: 15)) {
      wireFailure('Invalid credential lifetime');
    }
    await ConnectionTrust.verify(
      'device-access',
      writer.publicKey,
      p[2],
      ConnectionTrust.scope(
        stringOf(manifest['tenant_id']),
        stringOf(manifest['library_id']),
        manifestId: md,
      ),
      {'role': 'node', 'node_id': writer.nodeId},
      claims,
    );
    return ConnectionCredential(token, expires);
  }

  static DateTime _time(Object? value) {
    final text = stringOf(value);
    if (!RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')
        .hasMatch(text)) {
      wireFailure('Noncanonical timestamp');
    }
    final result = DateTime.parse(text);
    if (_timeString(result) != text) wireFailure('Invalid timestamp');
    return result;
  }

  static String _timeString(DateTime time) =>
      '${time.toUtc().toIso8601String().split('.').first}Z';

  DateTime _requireFresh(Object? value, Duration lifetime) {
    final expires = _time(value);
    final now = _clock().toUtc();
    if (!expires.isAfter(now) ||
        expires.isAfter(now.add(lifetime + const Duration(seconds: 5)))) {
      wireFailure('Server proof is not fresh');
    }
    return expires;
  }

  Future<String> createPairingInvite({
    required Uri origin,
    required WireObject federation,
    required String ownerSeed,
    required String keyVersion,
    String? existingDeviceId,
  }) async {
    final base = connectionOrigin(origin);
    if (base != writerOrigin(federation)) {
      throw const ConnectionProtocolException('unpinned_writer');
    }
    final manifest = objectOf(federation['manifest']);
    final md = await ConnectionTrust.digest('manifest', manifest);
    if (counterOf(keyVersion) < BigInt.one) {
      wireFailure('Invalid owner version');
    }
    final scope = ConnectionTrust.scope(
      stringOf(manifest['tenant_id']),
      stringOf(manifest['library_id']),
      manifestId: md,
    );
    final secret = newSecret();
    final value = <String, Object?>{
      'command_id': newId(),
      'invitation_id': newId(),
      'invitation_secret_digest': await ConnectionTrust.rawDigest(
        decode64(secret, 32),
      ),
      'expires_at': _timeString(_clock().add(const Duration(minutes: 14))),
      'existing_device_id': ?existingDeviceId,
    };
    final sig = await ConnectionTrust.sign(
      'device-pairing-invite',
      ownerSeed,
      scope,
      {'role': 'owner', 'key_version': keyVersion},
      value,
    );
    final response = await request(base, '/v1/devices/pairing-invite', {
      ...value,
      'owner_signature': {'key_version': keyVersion, 'signature': sig},
    }, federation: federation);
    if (response['command_id'] != value['command_id'] ||
        response['invitation_id'] != value['invitation_id'] ||
        response['expires_at'] != value['expires_at']) {
      wireFailure('Mismatched pairing invitation receipt');
    }
    return secret;
  }

  Future<ConnectionReplicaGrant> verifyReplicaSearchGrant({
    required WireObject federation,
    required String deviceId,
    required WireObject grant,
  }) async {
    try {
      checkFields(grant, {'token', 'expires_at'});
      final token = stringOf(grant['token']);
      final parts = token.split('.');
      if (token.length > 8192 || parts.length != 3 || parts.first != 'p4s1') {
        wireFailure('Unexpected replica search token');
      }
      final raw = base64Url.decode(base64Url.normalize(parts[1]));
      if (encode64(raw) != parts[1]) {
        wireFailure('Noncanonical replica search token');
      }
      final text = utf8.decode(raw);
      final claims = decodeWireObject(text);
      if (canonicalJson(claims) != text) {
        wireFailure('Noncanonical replica search claims');
      }
      checkFields(claims, {
        'tenant_id',
        'library_id',
        'manifest_id',
        'issuer_node_id',
        'device_id',
        'issued_at',
        'expires_at',
        'scopes',
        'reader_node_ids',
        'min_checkpoint',
        'collection_id',
      });
      final manifest = objectOf(federation['manifest']);
      final md = await ConnectionTrust.digest('manifest', manifest);
      final members = await ConnectionTrust.members(manifest);
      final writer = members[stringOf(manifest['writer_node_id'])]!;
      if (claims['tenant_id'] != manifest['tenant_id'] ||
          claims['library_id'] != manifest['library_id'] ||
          claims['manifest_id'] != md ||
          claims['device_id'] != deviceId ||
          claims['issuer_node_id'] != writer.nodeId ||
          claims['expires_at'] != grant['expires_at']) {
        wireFailure('Replica grant is not for this federation or device');
      }
      final scopes = arrayOf(claims['scopes']);
      if (scopes.length != 1 || scopes.single != 'search') {
        wireFailure('Invalid replica search grant scope');
      }
      final readers = arrayOf(claims['reader_node_ids']).map(stringOf).toList();
      if (readers.isEmpty || readers.length > 4) {
        wireFailure('Empty or oversized replica audience');
      }
      var previous = '';
      for (final reader in readers) {
        if (!members.containsKey(reader) ||
            reader == writer.nodeId ||
            reader.compareTo(previous) <= 0) {
          wireFailure('Unknown or duplicate replica audience');
        }
        previous = reader;
      }
      final cp = objectOf(claims['min_checkpoint']);
      checkFields(cp, {'commit_seq', 'digest'});
      counterOf(cp['commit_seq']);
      if (!validDigest(cp['digest'])) {
        wireFailure('Replica grant has an invalid checkpoint');
      }
      final collection = claims['collection_id'];
      if (collection != null) identifierOf(collection);
      final issued = _time(claims['issued_at']);
      final expires = _requireFresh(
        grant['expires_at'],
        const Duration(minutes: 15),
      );
      if (issued.isAfter(_clock().toUtc().add(const Duration(seconds: 5))) ||
          !expires.isAfter(issued) ||
          expires.difference(issued) > const Duration(minutes: 15)) {
        wireFailure('Invalid replica grant lifetime');
      }
      await ConnectionTrust.verify(
        'replica-search',
        writer.publicKey,
        parts[2],
        ConnectionTrust.scope(
          stringOf(manifest['tenant_id']),
          stringOf(manifest['library_id']),
          manifestId: md,
        ),
        {'role': 'node', 'node_id': writer.nodeId},
        claims,
      );
      return ConnectionReplicaGrant(
        token: token,
        expiresAt: expires,
        readerNodeIds: List.unmodifiable(readers),
        minimumCheckpoint: Map.unmodifiable(cp),
        collectionId: collection as String?,
      );
    } on FormatException {
      throw const ConnectionProtocolException('invalid_replica_search_grant');
    } on ArgumentError {
      throw const ConnectionProtocolException('invalid_replica_search_grant');
    }
  }

  Future<WireObject> discover({
    required Uri origin,
    required WireObject federation,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
  }) async {
    final base = connectionOrigin(origin);
    final manifest = objectOf(federation['manifest']);
    final md = await ConnectionTrust.verifyOwnerManifest(
      federation,
      charter,
      ownerDelegations,
    );
    final members = await ConnectionTrust.members(manifest);
    final locator = manifest['discovery_url'];
    if (!members.values.any((pin) => pin.origin == base) &&
        (locator == null ||
            connectionOrigin(Uri.parse(stringOf(locator))) != base)) {
      throw const ConnectionProtocolException('unpinned_server');
    }
    final answer = await request(base, '/v1/federation/discover', {
      'tenant_id': manifest['tenant_id'],
      'library_id': manifest['library_id'],
      'known_manifest_id': md,
    });
    final successor = objectOf(answer['federation']);
    if (canonicalJson(federation) != canonicalJson(successor)) {
      await verifyFederationSuccessor(
        federation,
        successor,
        charter,
        ownerDelegations,
      );
    }
    return successor;
  }
}
