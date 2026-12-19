import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_session.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/connection_successor.dart';
import 'package:p4player/server_connection/connection_wire.dart';
import 'package:p4player/server_connection/recovery_card.dart';

const _date = '2030-01-01T00:00:00Z';
final _origin = Uri.parse('https://example.test');
String _seed(int value) => encode64(List.filled(32, value));

class _TestPeer implements ConnectionTransport {
  _TestPeer(this.pin);
  final NodePin pin;
  static final seed = _seed(8);
  late WireObject charter;
  late WireObject federation;
  late List<WireObject> chain;
  late String keyVersion;
  final Set<String> enrolled = {};
  final Map<String, String> deviceKeys = {};
  final List<String> paths = [];
  int claims = 0;
  bool failClaimAfterCommit = false;
  bool advertiseForeignBootstrapOrigin = false;

  static Future<_TestPeer> create() async {
    final pub = await ConnectionTrust.publicKey(seed);
    return _TestPeer(NodePin(_origin, await ConnectionTrust.nodeId(pub), pub));
  }

  @override
  Future<WireObject> post(
    Uri origin,
    String path,
    WireObject body, {
    String? bearer,
  }) async {
    expect(origin, _origin);
    paths.add(path);
    switch (path) {
      case '/v1/enrollment/challenge':
        return {
          'claim_id': body['claim_id'],
          'purpose': body['purpose'],
          'tenant_id': body['tenant_id'],
          'library_id': body['library_id'],
          'challenge_id': 'challenge-1',
          'invitation_id': 'invite-1',
          'destination_node_id': pin.nodeId,
          'destination_node_key': pin.publicKey,
          'destination_origin': advertiseForeignBootstrapOrigin
              ? 'https://other.test'
              : pin.origin.toString(),
          'nonce': _seed(9),
          'expires_at': '2030-01-01T00:02:00Z',
        };
      case '/v1/enrollment/claim':
        claims++;
        final id = stringOf(
          body['claim_id'] ?? objectOf(body['challenge'])['claim_id'],
        );
        final claimChallenge = objectOf(body['challenge']);
        final tenant = stringOf(body['tenant_id']);
        final library = stringOf(body['library_id']);
        final sc = ConnectionTrust.scope(tenant, library);
        final purpose = claimChallenge['purpose'];
        final char = objectOf(body['charter']);
        final ownership = arrayOf(body['owner_delegations'])
            .map(objectOf)
            .toList();
        final (owner, version, charterDigest) = await ConnectionTrust.ownership(
          char,
          ownership,
        );
        final deviceId = stringOf(body['device_id']);
        final deviceKey = stringOf(body['device_key']);
        final unsigned = without(body, ['owner_proof', 'device_proof']);
        await ConnectionTrust.verify(
          'enrollment-device',
          deviceKey,
          body['device_proof'],
          sc,
          {'role': 'device', 'device_id': deviceId},
          unsigned,
        );
        final replay = !enrolled.add(id);
        if (!replay && purpose == 'new_tenant') {
          await ConnectionTrust.verify(
            'enrollment-owner',
            owner,
            body['owner_proof'],
            sc,
            {'role': 'owner', 'key_version': version},
            unsigned,
          );
          final offered = objectOf(body['genesis_manifest']);
          final manifest = objectOf(offered['manifest']);
          final md = await ConnectionTrust.verifyOwnerManifest(
            offered,
            char,
            ownership,
          );
          final scope = ConnectionTrust.scope(tenant, library, manifestId: md);
          final checkpoint = {
            'commit_seq': '0',
            'digest': await ConnectionTrust.digest('genesis-checkpoint', {
              'scope': scope,
              'charter_digest': charterDigest,
              'commit_seq': '0',
            }),
          };
          final value = {
            'charter_digest': charterDigest,
            'checkpoint': checkpoint,
          };
          final vote = {
            'node_id': pin.nodeId,
            'signature': await ConnectionTrust.sign(
              'genesis-vote',
              seed,
              scope,
              {'role': 'node', 'node_id': pin.nodeId},
              value,
            ),
          };
          final receipt = {
            'node_id': pin.nodeId,
            'signature': await ConnectionTrust.sign(
              'genesis-enrollment',
              seed,
              scope,
              {'role': 'node', 'node_id': pin.nodeId},
              value,
            ),
          };
          federation = {
            'manifest': manifest,
            'owner_signature': offered['owner_signature'],
            'activation_proof': {
              'kind': 'genesis',
              ...value,
              'votes': [vote],
              'enrollment_receipts': [receipt],
            },
          };
          charter = char;
          chain = ownership;
          keyVersion = version;
        }
        deviceKeys[deviceId] = deviceKey;
        if (failClaimAfterCommit) {
          failClaimAfterCommit = false;
          throw const ConnectionProtocolException('server_unreachable');
        }
        return {
          'claim_id': id,
          'status': 'active',
          'federation': federation,
          if (!replay) 'device': await _device(deviceId),
        };
      case '/v1/devices/challenge':
        final req = objectOf(body['body']);
        final manifest = objectOf(federation['manifest']);
        return {
          'challenge_id': 'renew-1',
          'device_id': req['device_id'],
          'nonce': _seed(10),
          'tenant_id': manifest['tenant_id'],
          'library_id': manifest['library_id'],
          'manifest_id': await ConnectionTrust.digest('manifest', manifest),
          'writer_node_id': pin.nodeId,
          'writer_origin': pin.origin.toString(),
          'expires_at': '2030-01-01T00:02:00Z',
        };
      case '/v1/devices/token':
        final req = objectOf(body['body']);
        final challenge = objectOf(req['challenge']);
        final device = stringOf(challenge['device_id']);
        final scope = ConnectionTrust.scope(
          stringOf(challenge['tenant_id']),
          stringOf(challenge['library_id']),
          manifestId: stringOf(challenge['manifest_id']),
        );
        await ConnectionTrust.verify(
          'device-token',
          deviceKeys[device]!,
          req['device_proof'],
          scope,
          {'role': 'device', 'device_id': device},
          challenge,
        );
        return _device(device);
      case '/v1/federation/discover':
        expect(body['tenant_id'], charter['tenant_id']);
        expect(body['library_id'], charter['library_id']);
        return {'federation': federation};
      case '/v1/devices/pairing-invite':
        final value = objectOf(body['body']);
        final m = objectOf(federation['manifest']);
        final scope = ConnectionTrust.scope(
          stringOf(m['tenant_id']),
          stringOf(m['library_id']),
          manifestId: await ConnectionTrust.digest('manifest', m),
        );
        final (owner, version, _) = await ConnectionTrust.ownership(
          charter,
          chain,
        );
        expect(
          value['invitation_secret_digest'],
          matches(r'^sha256:[a-f0-9]{64}$'),
        );
        await ConnectionTrust.ownerSignature(
          'device-pairing-invite',
          objectOf(value['owner_signature']),
          owner,
          version,
          scope,
          without(value, ['owner_signature']),
        );
        return {
          'command_id': value['command_id'],
          'invitation_id': value['invitation_id'],
          'expires_at': value['expires_at'],
        };
      case '/v1/search':
        expect(bearer, isNotNull);
        expect(objectOf(body['body'])['query'], '猫 AND 纪录片');
        return {'hits': [], 'next_cursor': null};
      default:
        throw StateError('Unexpected API path');
    }
  }

  Future<WireObject> _device(String id) async {
    final m = objectOf(federation['manifest']);
    final md = await ConnectionTrust.digest('manifest', m);
    final scope = ConnectionTrust.scope(
      stringOf(m['tenant_id']),
      stringOf(m['library_id']),
      manifestId: md,
    );
    final claims = <String, Object?>{
      ...scope,
      'issuer_node_id': pin.nodeId,
      'device_id': id,
      'issued_at': _date,
      'expires_at': '2030-01-01T00:15:00Z',
      'scopes': ['search', 'sync_pull'],
    };
    final sig = await ConnectionTrust.sign('device-access', seed, scope, {
      'role': 'node',
      'node_id': pin.nodeId,
    }, claims);
    return {
      'device_id': id,
      'expires_at': claims['expires_at'],
      'access_token':
          'p4a1.${encode64(utf8.encode(canonicalJson(claims)))}.$sig',
    };
  }
}

Future<ConnectionEnrollment> _bootstrap(
  ConnectionProtocol protocol, {
  ClaimCheckpoint? beforeClaim,
  WireObject? savedClaim,
}) => protocol.bootstrapNew(
  origin: _origin,
  invitation: _seed(3),
  libraryId: 'library-1',
  claimId: 'claim-1',
  genesisSeed: _seed(1),
  ownerSeed: _seed(2),
  deviceSeed: _seed(4),
  deviceId: 'device-1',
  beforeClaim: beforeClaim,
  savedClaim: savedClaim,
);

void main() {
  test(
    'recovery replays a lost claim without replacing the old device',
    () async {
      final peer = await _TestPeer.create();
      final api = ConnectionProtocol(
        transport: peer,
        clock: () => DateTime.parse(_date),
      );
      final owner = ConnectionSession(api, MemoryConnectionStorage());
      await owner.create(_origin, _seed(3));
      final previous = owner.profile!;
      final card = await RecoveryCard.fromProfile(previous, api);
      expect(
        card.encode().keys,
        isNot(contains(anyOf('genesis_seed', 'device_seed', 'device_id'))),
      );

      final clean = MemoryConnectionStorage();
      final receiving = ConnectionSession(api, clean);
      final requests = peer.paths.length;
      await expectLater(
        RecoveryCard.decode({...card.encode(), 'owner_seed': _seed(6)}, api),
        throwsFormatException,
      );
      expect(peer.paths.length, requests);
      peer.failClaimAfterCommit = true;
      await expectLater(
        receiving.recover(card),
        throwsA(isA<ConnectionProtocolException>()),
      );
      expect(receiving.profile, isNull);
      final newId = peer.deviceKeys.keys.singleWhere(
        (id) => id != previous.deviceId,
      );
      final restarted = ConnectionSession(api, clean);
      await restarted.restore();
      await restarted.recover(card);
      expect(restarted.profile!.deviceId, newId);
      expect(restarted.profile!.tenant, previous.tenant);
      expect(restarted.profile!.library, previous.library);
      expect(restarted.profile!.ownerSeed, previous.ownerSeed);
      expect(restarted.profile!.genesisSeed, isNull);
      expect(
        peer.paths.where((path) => path == '/v1/devices/pairing-invite'),
        hasLength(1),
      );
      expect(peer.deviceKeys.keys, unorderedEquals([previous.deviceId, newId]));
      expect(peer.paths.where((path) => path.contains('revoke')), isEmpty);
    },
  );

  test(
    'published signatures validate from Dart without normalizing the payload',
    () async {
      final signed = decodeWireObject(
        File('docs/api/signing-vectors-v1.json').readAsStringSync(),
      );
      final pub = stringOf(signed['public_key']);
      expect(await ConnectionTrust.tenantId(pub), signed['tenant_id']);
      for (final fixture in arrayOf(signed['vectors'])) {
        final f = objectOf(fixture);
        final label = stringOf(f['label']);
        final object = objectOf(f['object']);
        expect(await ConnectionTrust.digest(label, object), f['sha256']);
        await ConnectionTrust.verify(
          label,
          pub,
          f['signature'],
          objectOf(object['scope']),
          objectOf(object['signer']),
          objectOf(object['value']),
        );
      }
      expect(
        () => decodeWireObject(r'{"x":1,"\u0078":2}'),
        throwsFormatException,
      );
      expect(() => decodeWireObject(r'{"x":"\ud800"}'), throwsFormatException);
    },
  );

  test('lost enrollment response replays exact claim and renews without a cached token', () async {
    final server = await _TestPeer.create();
    final api = ConnectionProtocol(
      transport: server,
      clock: () => DateTime.parse(_date),
    );
    WireObject? saved;
    server.failClaimAfterCommit = true;
    await expectLater(
      _bootstrap(
        api,
        beforeClaim: (claim) async {
          saved = claim;
        },
      ),
      throwsA(isA<ConnectionProtocolException>()),
    );
    expect(saved, isNotNull);
    final enrolled = await _bootstrap(api, savedClaim: saved);
    expect(enrolled.pin.publicKey, server.pin.publicKey);
    expect(server.paths, [
      '/v1/enrollment/challenge',
      '/v1/enrollment/claim',
      '/v1/enrollment/claim',
      '/v1/devices/challenge',
      '/v1/devices/token',
    ]);
    expect(enrolled.accessToken, startsWith('p4a1.'));
    final grant = await api.createPairingInvite(
      origin: _origin,
      federation: enrolled.federation,
      ownerSeed: _seed(2),
      keyVersion: '1',
    );
    final second = await api.pairDevice(
      origin: _origin,
      invitation: grant,
      claimId: 'claim-2',
      deviceSeed: _seed(5),
      deviceId: 'device-2',
      charter: enrolled.charter,
      ownerDelegations: enrolled.ownerDelegations,
      federation: enrolled.federation,
    );
    expect(second.accessToken, isNot(enrolled.accessToken));
    await api.request(
      _origin,
      '/v1/search',
      {'query': '猫 AND 纪录片'},
      federation: second.federation,
      bearer: second.accessToken,
    );
    await expectLater(
      api.request(
        Uri.parse('https://untrusted.test'),
        '/v1/search',
        {'query': '猫'},
        federation: second.federation,
        bearer: second.accessToken,
      ),
      throwsA(
        isA<ConnectionProtocolException>().having(
          (e) => e.code,
          'code',
          'unpinned_server',
        ),
      ),
    );
  });

  test(
    'bootstrap never submits proof to an origin supplied by the server',
    () async {
      final server = await _TestPeer.create();
      server.advertiseForeignBootstrapOrigin = true;
      final api = ConnectionProtocol(
        transport: server,
        clock: () => DateTime.parse(_date),
      );
      await expectLater(
        _bootstrap(api),
        throwsA(isA<ConnectionProtocolException>()),
      );
      expect(server.claims, 0);
      expect(server.paths, ['/v1/enrollment/challenge']);
    },
  );
  test('membership transition requires all freeze receipts, a matching stage, and the coordinator decision', () async {
    final server = await _TestPeer.create();
    final api = ConnectionProtocol(
      transport: server,
      clock: () => DateTime.parse(_date),
    );
    final joined = await _bootstrap(api);
    final old = joined.federation;
    final parent = objectOf(old['manifest']);
    final parentId = await ConnectionTrust.digest('manifest', parent);
    final tenant = stringOf(parent['tenant_id']),
        library = stringOf(parent['library_id']);
    final newPub = await ConnectionTrust.publicKey(_seed(33));
    final newNode = NodePin(
      Uri.parse('https://b.example.test'),
      await ConnectionTrust.nodeId(newPub),
      newPub,
    );
    final ids = [server.pin.nodeId, newNode.nodeId]..sort();
    final keyMap = {
      server.pin.nodeId: _TestPeer.seed,
      newNode.nodeId: _seed(33),
    };
    final roster = [
      server.pin.toWire(),
      newNode.toWire(),
    ]..sort((a, b) => stringOf(a['node_id']).compareTo(stringOf(b['node_id'])));
    final next = <String, Object?>{
      ...parent,
      'epoch': '2',
      'previous': parentId,
      'writer_node_id': newNode.nodeId,
      'members': roster,
    };
    final nextId = await ConnectionTrust.digest('manifest', next);
    final owner = {'role': 'owner', 'key_version': '1'};
    final ownerSignature = <String, Object?>{
      'key_version': '1',
      'signature': await ConnectionTrust.sign(
        'owner-manifest',
        _seed(2),
        ConnectionTrust.scope(tenant, library, manifestId: nextId),
        owner,
        next,
      ),
    };
    final plan = <String, Object?>{
      'job_id': 'job-1',
      'kind': 'membership',
      'parent_manifest_id': parentId,
      'successor': {'manifest': next, 'owner_signature': ownerSignature},
      'coordinator_node_id': server.pin.nodeId,
      'destination_node_id': newNode.nodeId,
      'participant_ids': ids,
      'source_ids': <String>[],
    };
    plan['owner_signature'] = {
      'key_version': '1',
      'signature': await ConnectionTrust.sign(
        'transition-plan',
        _seed(2),
        ConnectionTrust.scope(tenant, library, manifestId: parentId),
        owner,
        plan,
      ),
    };
    final planId = await ConnectionTrust.digest('plan-id', plan);
    final planScope = {
      'tenant_id': tenant,
      'library_id': library,
      'plan_digest': planId,
    };
    Future<WireObject> signedNode(
      String label,
      String node,
      WireObject value,
    ) async => {
      ...value,
      'proof': {
        'node_id': node,
        'signature': await ConnectionTrust.sign(
          label,
          keyMap[node]!,
          planScope,
          {'role': 'node', 'node_id': node},
          value,
        ),
      },
    };
    final cuts = <WireObject>[];
    for (final node in ids) {
      cuts.add(
        await signedNode('freeze', node, {
          'plan_digest': planId,
          'scope': 'library',
          'checkpoint': objectOf(old['activation_proof'])['checkpoint'],
        }),
      );
    }
    final stage = await signedNode('stage', newNode.nodeId, {
      'plan_digest': planId,
      'staged_digest': await ConnectionTrust.rawDigest([2]),
      'covered_cuts': cuts,
    });
    final decision = await signedNode('decision', server.pin.nodeId, {
      'plan_digest': planId,
      'decision': 'commit',
      'freeze_receipts': cuts,
      'staging_receipt': stage,
    });
    final candidate = {
      'manifest': next,
      'owner_signature': ownerSignature,
      'activation_proof': {
        'kind': 'successor',
        'plan': plan,
        'decision': decision,
      },
    };
    await verifyFederationSuccessor(
      old,
      candidate,
      joined.charter,
      joined.ownerDelegations,
    );
    // A coordinator signature does not make incomplete participant evidence valid.
    final shortened = cuts.take(1).toList();
    final incompleteStage = await signedNode('stage', newNode.nodeId, {
      'plan_digest': planId,
      'staged_digest': await ConnectionTrust.rawDigest([2]),
      'covered_cuts': shortened,
    });
    final incompleteDecision = await signedNode('decision', server.pin.nodeId, {
      'plan_digest': planId,
      'decision': 'commit',
      'freeze_receipts': shortened,
      'staging_receipt': incompleteStage,
    });
    final changed = {
      ...candidate,
      'activation_proof': {
        'kind': 'successor',
        'plan': plan,
        'decision': incompleteDecision,
      },
    };
    await expectLater(
      verifyFederationSuccessor(
        old,
        changed,
        joined.charter,
        joined.ownerDelegations,
      ),
      throwsFormatException,
    );
  });
  test('replica search grant binds scope and certified checkpoint', () async {
    final server = await _TestPeer.create();
    final api = ConnectionProtocol(
      transport: server,
      clock: () => DateTime.parse(_date),
    );
    final enrollment = await _bootstrap(api);
    final parent = objectOf(enrollment.federation['manifest']);
    final pub = await ConnectionTrust.publicKey(_seed(42));
    final id = await ConnectionTrust.nodeId(pub);
    final members = [
      server.pin.toWire(),
      NodePin(Uri.parse('https://reader.example.test'), id, pub).toWire(),
    ]..sort((a, b) => stringOf(a['node_id']).compareTo(stringOf(b['node_id'])));
    final m = <String, Object?>{...parent, 'members': members};
    final federation = {'manifest': m};
    final md = await ConnectionTrust.digest('manifest', m);
    final scope = ConnectionTrust.scope(
      stringOf(m['tenant_id']),
      stringOf(m['library_id']),
      manifestId: md,
    );
    final cp = {
      'commit_seq': '42',
      'digest': await ConnectionTrust.rawDigest([42]),
    };
    const expires = '2030-01-01T00:15:00Z';
    final claims = <String, Object?>{
      ...scope,
      'issuer_node_id': server.pin.nodeId,
      'device_id': 'device-1',
      'issued_at': _date,
      'expires_at': expires,
      'scopes': ['search'],
      'reader_node_ids': [id],
      'min_checkpoint': cp,
      'collection_id': null,
    };
    final signature = await ConnectionTrust.sign(
      'replica-search',
      _TestPeer.seed,
      scope,
      {'role': 'node', 'node_id': server.pin.nodeId},
      claims,
    );
    final token = [
      'p4s1',
      encode64(utf8.encode(canonicalJson(claims))),
      signature,
    ].join('.');
    final wire = {'token': token, 'expires_at': expires};
    final grant = await api.verifyReplicaSearchGrant(
      federation: federation,
      deviceId: 'device-1',
      grant: wire,
    );
    expect(grant.token, token);
    expect(grant.readerNodeIds, [id]);
    expect(
      grant.acceptsCoverage({'kind': 'replica', 'checkpoint': cp}),
      isTrue,
    );
    expect(
      grant.acceptsCoverage({'kind': 'complete', 'checkpoint': cp}),
      isFalse,
    );
    expect(
      grant.acceptsCoverage({
        'kind': 'replica',
        'checkpoint': {...cp, 'commit_seq': '41'},
      }),
      isFalse,
    );
    expect(
      grant.acceptsCoverage({
        'kind': 'replica',
        'checkpoint': {
          ...cp,
          'digest': await ConnectionTrust.rawDigest([43]),
        },
      }),
      isFalse,
    );
    await expectLater(
      api.verifyReplicaSearchGrant(
        federation: federation,
        deviceId: 'device-2',
        grant: wire,
      ),
      throwsA(
        isA<ConnectionProtocolException>().having(
          (e) => e.code,
          'code',
          'invalid_replica_search_grant',
        ),
      ),
    );
    await expectLater(
      api.request(
        _origin,
        '/v1/sync/pull',
        {},
        federation: federation,
        bearer: token,
      ),
      throwsA(
        isA<ConnectionProtocolException>().having(
          (e) => e.code,
          'code',
          'invalid_credential_scope',
        ),
      ),
    );
  });
}
