import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'connection_transport.dart';
import 'connection_wire.dart';

class NodePin {
  const NodePin(this.origin, this.nodeId, this.publicKey);

  final Uri origin;
  final String nodeId;
  final String publicKey;

  WireObject toWire() => {
    'node_id': nodeId,
    'url': origin.toString(),
    'key': publicKey,
  };

  static Future<NodePin> fromWire(WireObject value) async {
    checkFields(value, {'node_id', 'url', 'key'});
    final text = stringOf(value['url']);
    final uri = connectionOrigin(Uri.parse(text));
    final key = stringOf(value['key']);
    final nodeId = stringOf(value['node_id']);
    if (nodeId != await ConnectionTrust.nodeId(key)) {
      wireFailure('Node key fingerprint does not match its ID');
    }
    return NodePin(uri, nodeId, key);
  }

  bool sameIdentity(NodePin other) =>
      origin == other.origin &&
      nodeId == other.nodeId &&
      publicKey == other.publicKey;
}

class ConnectionTrust {
  static const _algorithm = KeyPairType.ed25519;
  static final _ed25519 = Ed25519();

  static Future<String> publicKey(String seed) async {
    final pair = await _ed25519.newKeyPairFromSeed(decode64(seed, 32));
    return encode64((await pair.extractPublicKey()).bytes);
  }

  static Future<List<int>> _sha(List<int> bytes) async =>
      (await Sha256().hash(bytes)).bytes;

  static Future<String> rawDigest(List<int> bytes) async =>
      'sha256:${(await _sha(bytes)).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';

  static Future<String> tenantId(String genesisPublicKey) async =>
      'p4t1_${encode64(await _sha([...ascii.encode('p4player.tenant-id.v1\x00'), ...decode64(genesisPublicKey, 32)]))}';

  static Future<String> nodeId(String publicKey) async =>
      'p4n1_${encode64(await _sha(decode64(publicKey, 32)))}';

  static List<int> preimage(String label, WireObject value) =>
      utf8.encode('p4player.$label.v1\x00${canonicalJson(value)}');

  static Future<String> digest(String label, WireObject value) =>
      rawDigest(preimage(label, value));

  static WireObject scope(
    String tenant,
    String library, {
    String? manifestId,
  }) => {
    'tenant_id': tenant,
    'library_id': library,
    'manifest_id': ?manifestId,
  };

  static Future<String> sign(
    String label,
    String seed,
    WireObject scope,
    WireObject signer,
    WireObject value,
  ) async {
    final pair = await _ed25519.newKeyPairFromSeed(decode64(seed, 32));
    final result = await _ed25519.sign(
      preimage(label, {'scope': scope, 'signer': signer, 'value': value}),
      keyPair: pair,
    );
    return encode64(result.bytes);
  }

  static Future<void> verify(
    String label,
    String publicKey,
    Object? signature,
    WireObject scope,
    WireObject signer,
    WireObject value,
  ) async {
    final key = SimplePublicKey(decode64(publicKey, 32), type: _algorithm);
    final proof = Signature(decode64(signature, 64), publicKey: key);
    if (!await _ed25519.verify(
      preimage(label, {'scope': scope, 'signer': signer, 'value': value}),
      signature: proof,
    )) {
      wireFailure('Invalid signed federation proof');
    }
  }

  static Future<(String key, String version, String charterDigest)> ownership(
    WireObject charter,
    List<WireObject> chain,
  ) async {
    checkFields(charter, {
      'tenant_id',
      'library_id',
      'genesis_key',
      'registrar',
      'signature',
    });
    final tenant = stringOf(charter['tenant_id']);
    final library = stringOf(charter['library_id']);
    identifierOf(library);
    final genesis = stringOf(charter['genesis_key']);
    if (tenant != await tenantId(genesis) ||
        chain.isEmpty ||
        chain.length > 64) {
      wireFailure('Invalid charter identity or owner chain');
    }
    await NodePin.fromWire(objectOf(charter['registrar']));
    final sc = scope(tenant, library);
    await verify('charter', genesis, charter['signature'], sc, {
      'role': 'genesis',
    }, without(charter, ['signature']));
    final charterDigest = await digest('charter-id', charter);
    var activeKey = genesis;
    for (var i = 0; i < chain.length; i++) {
      final entry = chain[i];
      checkFields(entry, {'charter_digest', 'key_version', 'key', 'signature'});
      if (entry['charter_digest'] != charterDigest ||
          entry['key_version'] != (i + 1).toString()) {
        wireFailure('Owner delegation does not follow pinned charter');
      }
      await verify(
        'owner-delegation',
        activeKey,
        entry['signature'],
        sc,
        i == 0
            ? {'role': 'genesis'}
            : {'role': 'owner', 'key_version': i.toString()},
        without(entry, ['signature']),
      );
      activeKey = stringOf(entry['key']);
      decode64(activeKey, 32);
    }
    return (activeKey, chain.length.toString(), charterDigest);
  }

  static Future<Map<String, NodePin>> members(WireObject manifest) async {
    checkFields(
      manifest,
      {
        'protocol',
        'tenant_id',
        'library_id',
        'epoch',
        'previous',
        'writer_node_id',
        'members',
      },
      {'discovery_url'},
    );
    final protocol = objectOf(manifest['protocol']);
    checkFields(protocol, {'major', 'minor'});
    final minor = protocol['minor'];
    if (protocol['major'] is! int ||
        protocol['major'] != 1 ||
        minor is! int ||
        minor < 0 ||
        minor > 65535) {
      wireFailure('Unsupported server protocol');
    }
    final tenant = stringOf(manifest['tenant_id']);
    if (!tenant.startsWith('p4t1_')) wireFailure('Invalid tenant ID');
    decode64(tenant.substring(5), 32);
    identifierOf(manifest['library_id']);
    final epoch = counterOf(manifest['epoch']);
    if (epoch < BigInt.one ||
        (epoch == BigInt.one
            ? manifest['previous'] != null
            : !validDigest(manifest['previous']))) {
      wireFailure('Invalid manifest epoch or digest');
    }
    final locator = manifest['discovery_url'];
    if (locator != null) connectionOrigin(Uri.parse(stringOf(locator)));
    final entries = arrayOf(manifest['members']);
    if (entries.isEmpty || entries.length > 5) {
      wireFailure('Invalid member count');
    }
    final result = <String, NodePin>{};
    var previous = '';
    for (final entry in entries) {
      final pin = await NodePin.fromWire(objectOf(entry));
      if (pin.nodeId.compareTo(previous) <= 0) {
        wireFailure('Unsorted or duplicate member');
      }
      previous = pin.nodeId;
      result[pin.nodeId] = pin;
    }
    if (!result.containsKey(manifest['writer_node_id'])) {
      wireFailure('Writer not enrolled');
    }
    return result;
  }

  static Future<void> ownerSignature(
    String label,
    WireObject signature,
    String publicKey,
    String version,
    WireObject scope,
    WireObject value,
  ) async {
    checkFields(signature, {'key_version', 'signature'});
    if (signature['key_version'] != version) {
      wireFailure('Stale owner signing key');
    }
    await verify(label, publicKey, signature['signature'], scope, {
      'role': 'owner',
      'key_version': version,
    }, value);
  }

  static Future<String> verifyOwnerManifest(
    WireObject signed,
    WireObject charter,
    List<WireObject> chain,
  ) async {
    final manifest = objectOf(signed['manifest']);
    final tenant = stringOf(charter['tenant_id']);
    final library = stringOf(charter['library_id']);
    if (manifest['tenant_id'] != tenant || manifest['library_id'] != library) {
      wireFailure('Federation does not belong to this charter');
    }
    await members(manifest);
    final (key, version, _) = await ownership(charter, chain);
    final digestValue = await digest('manifest', manifest);
    await ownerSignature(
      'owner-manifest',
      objectOf(signed['owner_signature']),
      key,
      version,
      scope(tenant, library, manifestId: digestValue),
      manifest,
    );
    return digestValue;
  }

  static Future<void> verifyGenesis(
    WireObject federation,
    WireObject charter,
    List<WireObject> chain, {
    NodePin? registrarPin,
  }) async {
    checkFields(federation, {
      'manifest',
      'owner_signature',
      'activation_proof',
    });
    final manifest = objectOf(federation['manifest']);
    final table = await members(manifest);
    final md = await verifyOwnerManifest(federation, charter, chain);
    if (manifest['epoch'] != '1') wireFailure('Expected genesis epoch');
    final registrar = await NodePin.fromWire(objectOf(charter['registrar']));
    if (!(table[registrar.nodeId]?.sameIdentity(registrar) ?? false) ||
        (registrarPin != null && !registrar.sameIdentity(registrarPin))) {
      wireFailure(
        'Genesis registrar does not match the independently pinned node',
      );
    }
    final proof = objectOf(federation['activation_proof']);
    checkFields(proof, {
      'kind',
      'charter_digest',
      'checkpoint',
      'votes',
      'enrollment_receipts',
    });
    final charterDigest = await digest('charter-id', charter);
    if (proof['kind'] != 'genesis' ||
        proof['charter_digest'] != charterDigest) {
      wireFailure('Invalid genesis activation');
    }
    final mScope = scope(
      stringOf(manifest['tenant_id']),
      stringOf(manifest['library_id']),
      manifestId: md,
    );
    final checkpoint = objectOf(proof['checkpoint']);
    checkFields(checkpoint, {'commit_seq', 'digest'});
    final expected = await digest('genesis-checkpoint', {
      'scope': mScope,
      'charter_digest': charterDigest,
      'commit_seq': '0',
    });
    if (checkpoint['commit_seq'] != '0' || checkpoint['digest'] != expected) {
      wireFailure('Genesis checkpoint does not match the signed roster');
    }
    final v = {'charter_digest': charterDigest, 'checkpoint': checkpoint};
    for (final (property, label) in [
      ('votes', 'genesis-vote'),
      ('enrollment_receipts', 'genesis-enrollment'),
    ]) {
      final seen = <String>{};
      for (final x in arrayOf(proof[property])) {
        final p = objectOf(x);
        final who = await nodeSignature(label, p, table, mScope, v);
        if (!seen.add(who)) wireFailure('Duplicate genesis proof');
      }
      requireIDs(seen, table.keys.toSet());
    }
  }

  static Future<String> nodeSignature(
    String label,
    WireObject proof,
    Map<String, NodePin> table,
    WireObject scope,
    WireObject value, {
    String? expected,
  }) async {
    checkFields(proof, {'node_id', 'signature'});
    final id = stringOf(proof['node_id']);
    final pin = table[id];
    if (pin == null || expected != null && expected != id) {
      wireFailure('Proof has an unauthorized signer');
    }
    await verify(label, pin.publicKey, proof['signature'], scope, {
      'role': 'node',
      'node_id': id,
    }, value);
    return id;
  }

  static void requireIDs(Set<String> found, Set<String> required) {
    if (found.length != required.length || !found.containsAll(required)) {
      wireFailure('Incomplete or unexpected federation proof coverage');
    }
  }
}
