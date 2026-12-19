import 'connection_profile.dart';
import 'connection_protocol.dart';
import 'connection_wire.dart';

/// The authenticated plaintext inside a recovery card. Never log this object.
final class RecoveryCard {
  RecoveryCard._(
    this.ownerSeed,
    this.ownerKeyVersion,
    this.charter,
    this.delegations,
    this.federation,
    this.history,
  );

  final String ownerSeed, ownerKeyVersion;
  final WireObject charter, federation;
  final List<WireObject> delegations, history;

  Uri get origin => ConnectionProtocol.writerOrigin(federation);
  String get tenantId => stringOf(charter['tenant_id']);

  static Future<RecoveryCard> fromProfile(
    ConnectionProfile profile,
    ConnectionProtocol protocol,
  ) async {
    final seed = profile.ownerSeed;
    if (seed == null) throw StateError('The library owner is required.');
    final (_, version, _) = await ConnectionTrust.ownership(
      profile.charter,
      profile.delegations,
    );
    final card = RecoveryCard._(
      seed,
      version,
      profile.charter,
      profile.delegations,
      profile.federation,
      profile.history,
    );
    await card.verify(protocol);
    return card;
  }

  static Future<RecoveryCard> decode(
    WireObject value,
    ConnectionProtocol protocol,
  ) async {
    checkFields(value, {
      'version',
      'owner_seed',
      'owner_key_version',
      'charter',
      'owner_delegations',
      'federation',
      'federation_history',
    });
    if (value['version'] != 1) wireFailure('Unsupported recovery bundle.');
    final card = RecoveryCard._(
      stringOf(value['owner_seed']),
      stringOf(value['owner_key_version']),
      objectOf(value['charter']),
      requireConnectionObjects(value['owner_delegations']),
      objectOf(value['federation']),
      requireConnectionObjects(value['federation_history']),
    );
    await card.verify(protocol);
    return card;
  }

  WireObject encode() => {
    'version': 1,
    'owner_seed': ownerSeed,
    'owner_key_version': ownerKeyVersion,
    'charter': charter,
    'owner_delegations': delegations,
    'federation': federation,
    'federation_history': history,
  };

  Future<void> verify(ConnectionProtocol protocol) async {
    await protocol.verifyTrustedFederation(
      federation: federation,
      charter: charter,
      ownerDelegations: delegations,
      federationHistory: history,
    );
    final (active, version, _) = await ConnectionTrust.ownership(
      charter,
      delegations,
    );
    if (ownerKeyVersion != version ||
        await ConnectionTrust.publicKey(ownerSeed) != active) {
      wireFailure('The recovery key does not match the authorized owner.');
    }
  }

  Future<RecoveryCard> discover(ConnectionProtocol protocol) async {
    final manifest = objectOf(federation['manifest']);
    final locators = {
      origin,
      for (final m in requireConnectionObjects(manifest['members']))
        connectionOrigin(Uri.parse(stringOf(m['url']))),
      if (manifest['discovery_url'] case final String address)
        connectionOrigin(Uri.parse(address)),
    };
    Object? lastFailure;
    for (final locator in locators) {
      try {
        final next = await protocol.discover(
          origin: locator,
          federation: federation,
          charter: charter,
          ownerDelegations: delegations,
        );
        if (canonicalJson(next) == canonicalJson(federation)) return this;
        final updated = RecoveryCard._(
          ownerSeed,
          ownerKeyVersion,
          charter,
          delegations,
          next,
          [...history, federation],
        );
        await updated.verify(protocol);
        return updated;
      } on FormatException catch (error) {
        lastFailure = error;
      } on ConnectionProtocolException catch (error) {
        lastFailure = error;
      }
    }
    if (lastFailure case final ConnectionProtocolException error
        when const {
          'server_unreachable',
          'request_timed_out',
          'tls_validation_failed',
        }.contains(error.code)) {
      throw error;
    }
    throw const ConnectionProtocolException('recovery_topology_unavailable');
  }
}
