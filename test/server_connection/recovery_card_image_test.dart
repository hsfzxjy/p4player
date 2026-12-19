import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/recovery_card_codec.dart';
import 'package:p4player/server_connection/recovery_card_image.dart';

void main() {
  test('the original recovery artwork is compact PNG and can carry a sealed payload', () async {
    final artwork = await renderRecoveryCardImage();
    expect(artwork.length, lessThan(128 * 1024));
    final header = ByteData.sublistView(artwork);
    expect(header.getUint32(16), recoveryCardImageWidth);
    expect(header.getUint32(20), recoveryCardImageHeight);

    const passphrase = 'a sufficiently long fixture passphrase';
    const fixture = {'version': 1, 'fixture': 'synthetic data'};
    final sealed = await RecoveryCardCodec.seal(artwork, fixture, passphrase);
    final codec = await ui.instantiateImageCodec(sealed);
    try {
      final frame = await codec.getNextFrame();
      try {
        expect(frame.image.width, recoveryCardImageWidth);
        expect(frame.image.height, recoveryCardImageHeight);
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
    expect(await RecoveryCardCodec.open(sealed, passphrase), fixture);
  });
}
