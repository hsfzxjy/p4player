import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'windows_profile_protection.dart';

abstract interface class ConnectionStorage {
  Future<String?> readProfile();
  Future<void> writeProfile(String value);
  Future<void> clearProfile();
  Future<String?> readCache(String scope);
  Future<void> writeCache(String scope, String value);
}

/// The profile is encrypted by the OS before any bytes are written to disk.
/// Cache files contain metadata and queued operations, never bearer or key material.
class LocalConnectionStorage implements ConnectionStorage {
  const LocalConnectionStorage();

  static const _android = MethodChannel(
    'io.github.hsfzxjy.p4player/server-credentials',
  );
  static const maxProfileBytes = 1 << 20;

  static Future<Uint8List> _transform(String action, Uint8List input) async {
    if (input.isEmpty || input.length > maxProfileBytes + 4096) {
      throw const FormatException('Invalid secure profile size.');
    }
    if (Platform.isWindows) {
      return action == 'protect'
          ? protectWindowsProfile(input)
          : unprotectWindowsProfile(input);
    }
    if (Platform.isAndroid) {
      final result = await _android.invokeMethod<Uint8List>(action, input);
      if (result != null && result.isNotEmpty) return result;
    }
    throw StateError('Secure profile storage is unavailable.');
  }

  @override
  Future<String?> readProfile() async {
    final file = await _path('profile-v1.protected');
    if (!await file.exists()) return null;
    if (await file.length() > maxProfileBytes + 4096) {
      throw const FormatException('Invalid secure profile size.');
    }
    final plaintext = await _transform('unprotect', await file.readAsBytes());
    return decodeProfileBuffer(plaintext);
  }

  @visibleForTesting
  static String decodeProfileBuffer(Uint8List plaintext) {
    try {
      return utf8.decode(plaintext);
    } finally {
      try {
        plaintext.fillRange(0, plaintext.length, 0);
      } on UnsupportedError {
        // Flutter delivers platform replies as immutable views. The native
        // source buffer is wiped after the reply is encoded.
      }
    }
  }

  @override
  Future<void> writeProfile(String value) async {
    final bytes = Uint8List.fromList(utf8.encode(value));
    try {
      if (bytes.length > maxProfileBytes) {
        throw const FormatException('Invalid secure profile size.');
      }
      final ciphertext = await _transform('protect', bytes);
      await _atomicWrite(await _path('profile-v1.protected'), ciphertext);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  @override
  Future<void> clearProfile() async {
    final file = await _path('profile-v1.protected');
    if (await file.exists()) await file.delete();
  }

  Future<File> _path(String base) async {
    final support = await getApplicationSupportDirectory();
    final directory = await Directory(
      '${support.path}${Platform.pathSeparator}server-cache',
    ).create(recursive: true);
    return File('${directory.path}${Platform.pathSeparator}$base');
  }

  Future<File> _cache(String scope) =>
      _path('${sha256.convert(utf8.encode(scope))}.json');

  @override
  Future<String?> readCache(String scope) async {
    final file = await _cache(scope);
    return await file.exists() ? file.readAsString() : null;
  }

  @override
  Future<void> writeCache(String scope, String value) async {
    await _atomicWrite(await _cache(scope), utf8.encode(value));
  }

  Future<void> _atomicWrite(File file, List<int> bytes) async {
    final temporary = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.${Random.secure().nextInt(1 << 30)}.tmp',
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}

class MemoryConnectionStorage implements ConnectionStorage {
  String? _profile;
  final _caches = <String, String>{};
  @override
  Future<String?> readProfile() async => _profile;
  @override
  Future<void> writeProfile(String value) async => _profile = value;
  @override
  Future<void> clearProfile() async => _profile = null;
  @override
  Future<String?> readCache(String scope) async => _caches[scope];
  @override
  Future<void> writeCache(String scope, String value) async =>
      _caches[scope] = value;
}
