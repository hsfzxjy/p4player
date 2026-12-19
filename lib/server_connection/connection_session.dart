import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'connection_profile.dart';
import 'connection_protocol.dart';
import 'connection_storage.dart';
import 'recovery_card.dart';
import 'connection_wire.dart' show canonicalJson;

enum ConnectionRestoreStage { profileRead, profileDecode, federation, cache }

class ConnectionRestoreFailure implements Exception {
  const ConnectionRestoreFailure(this.stage, this.cause);

  final ConnectionRestoreStage stage;
  final Object cause;
}

/// Owns the persisted trust anchor; no access token is written to disk.
class ConnectionSession {
  ConnectionSession(this.protocol, this.storage);
  final ConnectionProtocol protocol;
  final ConnectionStorage storage;

  ConnectionProfile? profile;
  WireObject? _attempt;
  String? _bearer;
  DateTime? _expiresAt;
  Future<String>? _renewing;
  Future<bool>? _discovering;

  Future<void> _profileWrites = Future.value();
  bool _removing = false;
  int _epoch = 0;

  bool get available => !_removing && profile != null && !profile!.paused;

  Future<void> _persist(Future<void> Function() operation) {
    final next = _profileWrites.then((_) => operation());
    _profileWrites = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return next;
  }

  Uri get origin => ConnectionProtocol.writerOrigin(profile!.federation);

  Future<void> restore() async {
    var stage = ConnectionRestoreStage.profileRead;
    try {
      final raw = await storage.readProfile();
      if (raw == null) return;
      stage = ConnectionRestoreStage.profileDecode;
      final value = requireConnectionObject(jsonDecode(raw));
      ConnectionProfile? restored;
      if (value['attempt'] != null) {
        _attempt = requireConnectionObject(value['attempt']);
        if (value['active'] != null) {
          restored = ConnectionProfile.fromJson(
            requireConnectionObject(value['active']),
          );
        }
      } else {
        restored = ConnectionProfile.fromJson(value);
      }
      if (restored != null) {
        stage = ConnectionRestoreStage.federation;
        await protocol.verifyTrustedFederation(
          federation: restored.federation,
          charter: restored.charter,
          ownerDelegations: restored.delegations,
          federationHistory: restored.history,
        );
      }
      profile = restored;
    } catch (error) {
      throw ConnectionRestoreFailure(stage, error);
    }
  }

  Future<void> _saveAttempt(WireObject value) async {
    await storage.writeProfile(
      jsonEncode({
        'attempt': value,
        if (profile != null) 'active': profile!.toJson(),
      }),
    );
    _attempt = value;
  }

  Future<WireObject> _prepare(
    Uri origin,
    String invite, {
    required bool create,
    WireObject extra = const {},
  }) async {
    if (create && profile != null) {
      throw StateError('A server profile is already saved.');
    }
    final trimmed = invite.trim();
    if (trimmed.isEmpty || trimmed.length > 2048) {
      throw const FormatException('Invalid invitation.');
    }
    final key = sha256
        .convert(utf8.encode('${origin.toString()}\n$trimmed'))
        .toString();
    if (_attempt case final old?
        when old['key'] == key && old['create'] == create) {
      return old;
    }
    final value = <String, Object?>{
      ...extra,
      'key': key,
      'create': create,
      'claim_id': ConnectionProtocol.newId(),
      'device_id': ConnectionProtocol.newId(),
      'device_seed': ConnectionProtocol.newSecret(),
      if (create) ...{
        'library_id': ConnectionProtocol.newId(),
        'genesis_seed': ConnectionProtocol.newSecret(),
        'owner_seed': ConnectionProtocol.newSecret(),
      },
    };
    await _saveAttempt(value);
    return value;
  }

  Future<void> create(Uri origin, String invitation) async {
    final draft = await _prepare(origin, invitation, create: true);
    final genesisSeed = draft['genesis_seed']! as String;
    final ownerSeed = draft['owner_seed']! as String;
    final deviceId = draft['device_id']! as String;
    final deviceSeed = draft['device_seed']! as String;
    final enrollment = await protocol.bootstrapNew(
      origin: origin,
      invitation: invitation.trim(),
      libraryId: draft['library_id']! as String,
      claimId: draft['claim_id']! as String,
      genesisSeed: genesisSeed,
      ownerSeed: ownerSeed,
      deviceSeed: deviceSeed,
      deviceId: deviceId,
      savedClaim: draft['claim'] as WireObject?,
      beforeClaim: (claim) => _saveAttempt({...draft, 'claim': claim}),
    );
    await _activate(
      ConnectionProfile(
        origin: origin,
        deviceId: deviceId,
        deviceSeed: deviceSeed,
        charter: enrollment.charter,
        delegations: enrollment.ownerDelegations,
        federation: enrollment.federation,
        ownerSeed: ownerSeed,
        genesisSeed: genesisSeed,
      ),
      enrollment.accessToken,
      enrollment.expiresAt,
    );
  }

  Future<void> pair(DevicePairingCode code) => _pair(code);

  Future<void> recover(RecoveryCard card) async {
    if (profile != null) {
      throw StateError(
        'Recovery requires a device without a saved connection.',
      );
    }
    await card.verify(protocol);
    final current = await card.discover(protocol);
    final manifestId = await ConnectionTrust.digest(
      'manifest',
      requireConnectionObject(current.federation['manifest']),
    );
    final pending = _attempt;
    final deadline = DateTime.tryParse(
      pending?['recovery_expires_at'] as String? ?? '',
    );
    final reusing =
        pending?['recovery_manifest'] == manifestId &&
        pending?['recovery_owner_version'] == current.ownerKeyVersion &&
        pending?['recovery_invitation'] is String &&
        (pending?['claim'] != null ||
            (deadline?.isAfter(DateTime.now().toUtc()) ?? false));
    final invitation = reusing
        ? pending!['recovery_invitation']! as String
        : await protocol.createPairingInvite(
            origin: current.origin,
            federation: current.federation,
            ownerSeed: current.ownerSeed,
            keyVersion: current.ownerKeyVersion,
          );
    await _pair(
      DevicePairingCode(
        current.origin,
        invitation,
        current.charter,
        current.delegations,
        current.federation,
        current.history,
      ),
      recovery: current,
      extra: {
        'recovery_manifest': manifestId,
        'recovery_owner_version': current.ownerKeyVersion,
        'recovery_invitation': invitation,
        'recovery_expires_at': reusing
            ? pending!['recovery_expires_at']
            : DateTime.now()
                  .toUtc()
                  .add(const Duration(minutes: 13))
                  .toIso8601String(),
      },
    );
  }

  Future<void> _pair(
    DevicePairingCode code, {
    RecoveryCard? recovery,
    WireObject extra = const {},
  }) async {
    final prior = profile;
    if (prior != null) {
      final current = canonicalJson(prior.manifest);
      final offered = [...code.history, code.federation];
      if (!prior.paused ||
          canonicalJson(code.charter) != canonicalJson(prior.charter) ||
          !offered.any(
            (federation) => canonicalJson(federation['manifest']) == current,
          )) {
        throw const ConnectionProtocolException('unpinned_server');
      }
    }
    final draft = await _prepare(
      code.origin,
      code.invitation,
      create: false,
      extra: extra,
    );
    final deviceId = draft['device_id']! as String;
    final deviceSeed = draft['device_seed']! as String;
    final enrollment = await protocol.pairDevice(
      origin: code.origin,
      invitation: code.invitation,
      claimId: draft['claim_id']! as String,
      deviceSeed: deviceSeed,
      deviceId: deviceId,
      charter: code.charter,
      ownerDelegations: code.delegations,
      federation: code.federation,
      federationHistory: code.history,
      savedClaim: draft['claim'] as WireObject?,
      beforeClaim: (claim) => _saveAttempt({...draft, 'claim': claim}),
    );
    await _activate(
      ConnectionProfile(
        origin: code.origin,
        deviceId: deviceId,
        deviceSeed: deviceSeed,
        charter: enrollment.charter,
        delegations: enrollment.ownerDelegations,
        federation: enrollment.federation,
        history: code.history,
        ownerSeed: recovery?.ownerSeed ?? prior?.ownerSeed,
        genesisSeed: prior?.genesisSeed,
        previousScopes: prior == null
            ? const []
            : [...prior.previousScopes, prior.cacheScope],
      ),
      enrollment.accessToken,
      enrollment.expiresAt,
    );
  }

  Future<void> _activate(
    ConnectionProfile next,
    String token,
    DateTime expiry,
  ) async {
    await storage.writeProfile(jsonEncode(next.toJson()));
    profile = next;
    _attempt = null;
    _bearer = token;
    _expiresAt = expiry;
  }

  Future<void> _save(ConnectionProfile value) => _persist(() async {
    if (_removing) throw StateError('Server connection changed.');
    final attempt = _attempt;
    await storage.writeProfile(
      jsonEncode(
        attempt == null
            ? value.toJson()
            : {'active': value.toJson(), 'attempt': attempt},
      ),
    );
    profile = value;
  });

  Future<void> remove() async {
    _removing = true;
    try {
      await _persist(storage.clearProfile);
      _epoch++;
      profile = null;
      _attempt = null;
      _bearer = null;
      _expiresAt = null;
      _renewing = null;
      _discovering = null;
    } finally {
      _removing = false;
    }
  }

  Future<void> pause(bool value) async {
    if (profile case final current?) await _save(current.update(paused: value));
    if (value) {
      _bearer = null;
      _expiresAt = null;
    }
  }

  Future<String> createDeviceCode() async {
    final current = profile;
    if (!available || current?.ownerSeed == null) {
      throw StateError('The library owner is required.');
    }
    final (_, version, _) = await ConnectionTrust.ownership(
      current!.charter,
      current.delegations,
    );
    final invitation = await protocol.createPairingInvite(
      origin: origin,
      federation: current.federation,
      ownerSeed: current.ownerSeed!,
      keyVersion: version,
    );
    return DevicePairingCode(
      origin,
      invitation,
      current.charter,
      current.delegations,
      current.federation,
      current.history,
    ).encode();
  }

  Future<String> _token() {
    final current = profile;
    if (!available || current == null) {
      return Future.error(StateError('Server connection is paused.'));
    }
    final expiry = _expiresAt;
    if (_bearer case final token?
        when expiry != null &&
            expiry.isAfter(
              DateTime.now().toUtc().add(const Duration(seconds: 20)),
            )) {
      return Future.value(token);
    }
    final epoch = _epoch;
    return _renewing ??= _renew(current).whenComplete(() {
      if (_epoch == epoch) _renewing = null;
    });
  }

  Future<String> _renew(ConnectionProfile current) async {
    final credential = await protocol.renew(
      origin: ConnectionProtocol.writerOrigin(current.federation),
      federation: current.federation,
      deviceId: current.deviceId,
      deviceSeed: current.deviceSeed,
    );
    if (!available || !identical(current, profile)) {
      throw StateError('Server connection changed.');
    }
    _bearer = credential.accessToken;
    _expiresAt = credential.expiresAt;
    return credential.accessToken;
  }

  Future<bool> _discover() {
    final epoch = _epoch;
    return _discovering ??= _findSuccessor().whenComplete(() {
      if (_epoch == epoch) _discovering = null;
    });
  }

  Future<bool> _findSuccessor() async {
    final current = profile!;
    final oldEpoch = current.manifest['epoch'];
    final locators = {
      current.origin,
      for (final m in requireConnectionObjects(current.manifest['members']))
        Uri.parse(requireConnectionString(m['url'])),
    };
    for (final locator in locators) {
      try {
        final next = await protocol.discover(
          origin: locator,
          federation: current.federation,
          charter: current.charter,
          ownerDelegations: current.delegations,
        );
        if (requireConnectionObject(next['manifest'])['epoch'] == oldEpoch) {
          continue;
        }
        if (!available || !identical(current, profile)) return false;
        await _save(
          current.update(
            federation: next,
            history: [...current.history, current.federation],
          ),
        );
        _bearer = null;
        _expiresAt = null;
        return true;
      } on ConnectionProtocolException {
        // Only previously trusted origins are tried. A failed discovery never
        // changes the write authority or the persisted trust anchor.
      }
    }
    return false;
  }

  Future<WireObject> request(String path, WireObject body) async {
    final epoch = _epoch;
    void checkConnection() {
      if (!available || epoch != _epoch) {
        throw StateError('Server connection changed.');
      }
    }

    for (var attempt = 0; ; attempt++) {
      try {
        checkConnection();
        final token = await _token();
        checkConnection();
        final result = await protocol.request(
          origin,
          path,
          body,
          federation: profile!.federation,
          bearer: token,
        );
        checkConnection();
        return result;
      } on ConnectionProtocolException catch (error) {
        if (attempt != 0 || !available || epoch != _epoch) rethrow;
        if (error.code == 'manifest_stale' || error.code == 'not_a_member') {
          if (!await _discover()) rethrow;
        } else if (error.status == 401) {
          _bearer = null;
          _expiresAt = null;
        } else {
          rethrow;
        }
      }
    }
  }
}
