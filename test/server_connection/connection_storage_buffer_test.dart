import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_storage.dart';

void main() {
  test(
    'an immutable Android method-channel reply still restores the profile',
    () {
      const codec = StandardMethodCodec();
      const profile = '{"device_id":"synthetic"}';
      final encoded = codec.encodeSuccessEnvelope(
        Uint8List.fromList(utf8.encode(profile)),
      );
      final reply =
          codec.decodeEnvelope(encoded.asUnmodifiableView()) as Uint8List;
      expect(() => reply.fillRange(0, reply.length, 0), throwsUnsupportedError);
      expect(LocalConnectionStorage.decodeProfileBuffer(reply), profile);
    },
  );

  test('an owned buffer is wiped after successful or failed decoding', () {
    final valid = Uint8List.fromList(utf8.encode('{}'));
    expect(LocalConnectionStorage.decodeProfileBuffer(valid), '{}');
    expect(valid, everyElement(0));
    final invalid = Uint8List.fromList([0xff]);
    expect(
      () => LocalConnectionStorage.decodeProfileBuffer(invalid),
      throwsFormatException,
    );
    expect(invalid, everyElement(0));
  });
}
