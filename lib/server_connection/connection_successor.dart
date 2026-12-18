import 'connection_trust.dart';
import 'connection_wire.dart';

/// Verify exactly one transition from a locally accepted federation. A remote
/// response cannot supply its own trust anchor or skip intervening epochs.
Future<void> verifyFederationSuccessor(
  WireObject previous,
  WireObject next,
  WireObject charter,
  List<WireObject> ownerDelegations,
) async {
  checkFields(
    next,
    {'manifest', 'owner_signature', 'activation_proof'},
    {'release_certificate'},
  );
  final parent = objectOf(previous['manifest']);
  final candidate = objectOf(next['manifest']);
  final old = await ConnectionTrust.members(parent);
  final members = await ConnectionTrust.members(candidate);
  final oldId = await ConnectionTrust.verifyOwnerManifest(
    previous,
    charter,
    ownerDelegations,
  );
  final nextId = await ConnectionTrust.verifyOwnerManifest(
    next,
    charter,
    ownerDelegations,
  );
  if (canonicalJson(previous) == canonicalJson(next)) return;
  if (candidate['previous'] != oldId ||
      counterOf(candidate['epoch']) !=
          counterOf(parent['epoch']) + BigInt.one ||
      nextId == oldId) {
    wireFailure('Missing a trusted consecutive federation transition');
  }
  final proof = objectOf(next['activation_proof']);
  checkFields(proof, {'kind', 'plan', 'decision'});
  if (proof['kind'] != 'successor') {
    wireFailure('Unexpected activation proof');
  }
  final plan = objectOf(proof['plan']);
  checkFields(plan, {
    'job_id',
    'kind',
    'parent_manifest_id',
    'successor',
    'coordinator_node_id',
    'destination_node_id',
    'participant_ids',
    'source_ids',
    'owner_signature',
  });
  identifierOf(plan['job_id']);
  final successor = objectOf(plan['successor']);
  checkFields(successor, {'manifest', 'owner_signature'});
  if (plan['parent_manifest_id'] != oldId ||
      canonicalJson(successor['manifest']) != canonicalJson(candidate) ||
      canonicalJson(successor['owner_signature']) !=
          canonicalJson(next['owner_signature'])) {
    wireFailure('Transition plan does not authorize this successor');
  }
  final kind = stringOf(plan['kind']);
  final coordinator = stringOf(plan['coordinator_node_id']);
  final destination = stringOf(plan['destination_node_id']);
  final union = <String, NodePin>{...old};
  if (!{'handoff', 'membership', 'absorb'}.contains(kind) ||
      !old.containsKey(coordinator) ||
      !members.containsKey(destination)) {
    wireFailure('Invalid transition participants');
  }
  for (final entry in members.entries) {
    final known = union[entry.key];
    if (known != null && !known.sameIdentity(entry.value)) {
      wireFailure('Transition replaces a pinned endpoint or key');
    }
    union[entry.key] = entry.value;
  }
  final removed = old.keys.toSet().difference(members.keys.toSet());
  final added = members.keys.toSet().difference(old.keys.toSet());
  if (kind == 'handoff' && (removed.isNotEmpty || added.isNotEmpty)) {
    wireFailure('Handoff cannot alter membership');
  }
  ConnectionTrust.requireIDs(
    _unique(plan['participant_ids']),
    union.keys.toSet(),
  );
  final sources = _unique(plan['source_ids']);
  if (sources.length > 5 ||
      sources.contains(destination) ||
      !union.keys.toSet().containsAll(sources)) {
    wireFailure('Invalid transition sources');
  }
  if (kind == 'absorb') {
    if (removed.isEmpty) wireFailure('Absorption has no source to retire');
    ConnectionTrust.requireIDs(sources, removed);
  }
  final tenant = stringOf(candidate['tenant_id']);
  final library = stringOf(candidate['library_id']);
  final (owner, version, _) = await ConnectionTrust.ownership(
    charter,
    ownerDelegations,
  );
  await ConnectionTrust.ownerSignature(
    'transition-plan',
    objectOf(plan['owner_signature']),
    owner,
    version,
    ConnectionTrust.scope(tenant, library, manifestId: oldId),
    without(plan, ['owner_signature']),
  );
  final planDigest = await ConnectionTrust.digest('plan-id', plan);
  final scope = {
    'tenant_id': tenant,
    'library_id': library,
    'plan_digest': planDigest,
  };
  final decision = objectOf(proof['decision']);
  checkFields(decision, {
    'plan_digest',
    'decision',
    'freeze_receipts',
    'staging_receipt',
    'proof',
  });
  if (decision['plan_digest'] != planDigest ||
      decision['decision'] != 'commit') {
    wireFailure('Transition does not contain a commit decision');
  }
  await ConnectionTrust.nodeSignature(
    'decision',
    objectOf(decision['proof']),
    union,
    scope,
    without(decision, ['proof']),
    expected: coordinator,
  );
  final stage = objectOf(decision['staging_receipt']);
  checkFields(stage, {'plan_digest', 'staged_digest', 'covered_cuts', 'proof'});
  if (stage['plan_digest'] != planDigest ||
      !validDigest(stage['staged_digest']) ||
      canonicalJson(stage['covered_cuts']) !=
          canonicalJson(decision['freeze_receipts'])) {
    wireFailure('Staging certificate does not cover the committed freeze cuts');
  }
  await ConnectionTrust.nodeSignature(
    'stage',
    objectOf(stage['proof']),
    union,
    scope,
    without(stage, ['proof']),
    expected: destination,
  );
  final frozen = <String>{};
  for (final entry in arrayOf(decision['freeze_receipts'])) {
    final cut = objectOf(entry);
    checkFields(cut, {'plan_digest', 'checkpoint', 'scope', 'proof'});
    if (cut['plan_digest'] != planDigest || cut['scope'] != 'library') {
      wireFailure('Invalid freeze scope');
    }
    final cp = objectOf(cut['checkpoint']);
    checkFields(cp, {'commit_seq', 'digest'});
    counterOf(cp['commit_seq']);
    if (!validDigest(cp['digest'])) wireFailure('Invalid freeze checkpoint');
    final who = await ConnectionTrust.nodeSignature(
      'freeze',
      objectOf(cut['proof']),
      union,
      scope,
      without(cut, ['proof']),
    );
    if (!frozen.add(who)) wireFailure('Duplicate freeze receipt');
  }
  ConnectionTrust.requireIDs(frozen, union.keys.toSet());
  final release = next['release_certificate'];
  if (kind == 'absorb' && release == null) {
    wireFailure('Absorption has not been released');
  }
  if (release != null) {
    final body = objectOf(release);
    checkFields(body, {'plan_digest', 'decision_acks', 'proof'});
    if (body['plan_digest'] != planDigest) {
      wireFailure('Release references a different plan');
    }
    await ConnectionTrust.nodeSignature(
      'release',
      objectOf(body['proof']),
      union,
      scope,
      without(body, ['proof']),
      expected: coordinator,
    );
    final seen = <String>{};
    for (final x in arrayOf(body['decision_acks'])) {
      final ack = objectOf(x);
      checkFields(ack, {'plan_digest', 'decision', 'proof'});
      if (ack['plan_digest'] != planDigest || ack['decision'] != 'commit') {
        wireFailure('Invalid transition acknowledgment');
      }
      final who = await ConnectionTrust.nodeSignature(
        'decision-ack',
        objectOf(ack['proof']),
        union,
        scope,
        without(ack, ['proof']),
      );
      if (!seen.add(who)) wireFailure('Duplicate release acknowledgment');
    }
    ConnectionTrust.requireIDs(seen, union.keys.toSet());
  }
}

Set<String> _unique(Object? value) {
  final found = <String>{};
  for (final id in arrayOf(value)) {
    if (!found.add(stringOf(id))) wireFailure('Duplicate transition member');
  }
  return found;
}
