import 'dart:convert';
import 'dart:io';

import 'connection_profile.dart';
import 'connection_transport.dart';

/// Invitation transport only; the existing enrollment verifies the signed data.
abstract final class PairingQr {
  static const _prefix = 'P4P-PAIR-1:';
  static const _maxQrLength = 1800;
  static const _maxCodeBytes = 128 * 1024;

  static String? encode(String code) {
    final bytes = utf8.encode(code);
    if (bytes.length > _maxCodeBytes) return null;
    final payload = '$_prefix${base64Url.encode(zlib.encode(bytes))}';
    return payload.length <= _maxQrLength ? payload : null;
  }

  static String decode(String payload) {
    if (payload.length > _maxQrLength || !payload.startsWith(_prefix)) {
      throw const FormatException('Not a P4Player pairing QR code.');
    }
    final encoded = payload.substring(_prefix.length);
    final bytes = base64Url.decode(encoded);
    final sink = _BoundedBytes(_maxCodeBytes);
    ZLibDecoder().startChunkedConversion(sink)
      ..add(bytes)
      ..close();
    final text = utf8.decode(sink.bytes);
    try {
      connectionOrigin(DevicePairingCode.parse(text).origin);
    } on ConnectionProtocolException {
      throw const FormatException('Expected an HTTPS server address.');
    }
    return text;
  }
}

class _BoundedBytes implements Sink<List<int>> {
  _BoundedBytes(this.limit);

  final int limit;
  final bytes = <int>[];

  @override
  void add(List<int> data) {
    if (bytes.length + data.length > limit) {
      throw const FormatException('Pairing code too large.');
    }
    bytes.addAll(data);
  }

  @override
  void close() {}
}
