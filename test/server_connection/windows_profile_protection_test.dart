import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/windows_profile_protection.dart';

void main() {
  test('Windows DPAPI round-trips and authenticates profile data', () {
    final plaintext = Uint8List.fromList([0, 37, 128, 255, 65, 0, 10, 90]);
    final ciphertext = protectWindowsProfile(plaintext);
    expect(ciphertext, isNot(orderedEquals(plaintext)));
    expect(unprotectWindowsProfile(ciphertext), orderedEquals(plaintext));

    final tampered = Uint8List.fromList(ciphertext);
    tampered[tampered.length - 1] ^= 0x01;
    expect(() => unprotectWindowsProfile(tampered), throwsStateError);
    expect(() => unprotectWindowsProfile(Uint8List(0)), throwsFormatException);
  }, skip: !Platform.isWindows);
}
