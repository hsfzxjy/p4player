import 'dart:convert';

import 'connection_wire.dart';

WireObject requireConnectionObject(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException('Expected an object.');
  }
  return Map<String, Object?>.from(value);
}

String requireConnectionString(Object? value) {
  if (value is! String || value.isEmpty) {
    throw const FormatException('Expected a nonempty string.');
  }
  return value;
}

List<WireObject> requireConnectionObjects(Object? value) {
  if (value is! List) throw const FormatException('Expected a list.');
  return value.map(requireConnectionObject).toList();
}

class ConnectionProfile {
  const ConnectionProfile({
    required this.origin,
    required this.deviceId,
    required this.deviceSeed,
    required this.charter,
    required this.delegations,
    required this.federation,
    this.ownerSeed,
    this.genesisSeed,
    this.paused = false,
    this.history = const [],
    this.previousScopes = const [],
  });
  final Uri origin;
  final String deviceId, deviceSeed;
  final String? ownerSeed, genesisSeed;
  final WireObject charter, federation;
  final List<WireObject> delegations;
  final bool paused;
  final List<WireObject> history;
  final List<String> previousScopes;

  WireObject get manifest => requireConnectionObject(federation['manifest']);
  String get tenant => requireConnectionString(charter['tenant_id']);
  String get library => requireConnectionString(charter['library_id']);
  String get cacheScope => '$tenant/$library/$deviceId';

  ConnectionProfile update({
    WireObject? federation,
    bool? paused,
    List<WireObject>? history,
  }) => ConnectionProfile(
    origin: origin,
    deviceId: deviceId,
    deviceSeed: deviceSeed,
    charter: charter,
    delegations: delegations,
    federation: federation ?? this.federation,
    ownerSeed: ownerSeed,
    genesisSeed: genesisSeed,
    paused: paused ?? this.paused,
    history: history ?? this.history,
    previousScopes: previousScopes,
  );

  WireObject toJson() => {
    'version': 1,
    'origin': origin.toString(),
    'device_id': deviceId,
    'device_seed': deviceSeed,
    'charter': charter,
    'owner_delegations': delegations,
    'federation': federation,
    if (ownerSeed != null) 'owner_seed': ownerSeed,
    if (genesisSeed != null) 'genesis_seed': genesisSeed,
    'paused': paused,
    'history': history,
    'previous_scopes': previousScopes,
  };

  static ConnectionProfile fromJson(WireObject json) {
    if (json['version'] != 1) {
      throw const FormatException('Unknown connection version.');
    }
    return ConnectionProfile(
      origin: Uri.parse(requireConnectionString(json['origin'])),
      deviceId: requireConnectionString(json['device_id']),
      deviceSeed: requireConnectionString(json['device_seed']),
      charter: requireConnectionObject(json['charter']),
      delegations: requireConnectionObjects(json['owner_delegations']),
      federation: requireConnectionObject(json['federation']),
      ownerSeed: json['owner_seed'] as String?,
      genesisSeed: json['genesis_seed'] as String?,
      paused: json['paused'] == true,
      history: requireConnectionObjects(json['history'] ?? []),
      previousScopes: (json['previous_scopes'] as List? ?? const [])
          .map(requireConnectionString)
          .toList(),
    );
  }
}

class DevicePairingCode {
  const DevicePairingCode(
    this.origin,
    this.invitation,
    this.charter,
    this.delegations,
    this.federation, [
    this.history = const [],
  ]);
  final Uri origin;
  final String invitation;
  final WireObject charter, federation;
  final List<WireObject> delegations, history;

  static DevicePairingCode parse(String text) {
    if (text.length > 128 * 1024) {
      throw const FormatException('Pairing code too large.');
    }
    final json = requireConnectionObject(jsonDecode(text));
    if (json['version'] != 1) {
      throw const FormatException('Unknown pairing code version.');
    }
    return DevicePairingCode(
      Uri.parse(requireConnectionString(json['origin'])),
      requireConnectionString(json['invitation']),
      requireConnectionObject(json['charter']),
      requireConnectionObjects(json['owner_delegations']),
      requireConnectionObject(json['federation']),
      requireConnectionObjects(json['federation_history'] ?? []),
    );
  }

  String encode() => jsonEncode({
    'version': 1,
    'origin': origin.toString(),
    'invitation': invitation,
    'charter': charter,
    'owner_delegations': delegations,
    'federation': federation,
    if (history.isNotEmpty) 'federation_history': history,
  });
}
