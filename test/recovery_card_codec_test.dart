import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/recovery_card_codec.dart';

final _plainPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ'
  '/pLvAAAAAElFTkSuQmCC',
);
const _bundle = {
  'tenantId': 'fictional-test-tenant',
  'signingKey': 'fictional-private-signing-key',
  'servers': [
    {'origin': 'https://example.invalid', 'label': 'Primary'},
  ],
};
const _password = 'sample password 三 张 !';
const _chunkOffset = 57; // Offset of IEND in the original one-pixel PNG.

void main() {
  test('round trips a bundle without altering the decorative PNG', () async {
    final card = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
    expect(
      ascii.decode(card.sublist(_chunkOffset + 4, _chunkOffset + 8)),
      'prCD',
    );
    final length = ByteData.sublistView(card).getUint32(_chunkOffset);
    expect(card.sublist(0, _chunkOffset), _plainPng.sublist(0, _chunkOffset));
    expect(
      card.sublist(_chunkOffset + length + 12),
      _plainPng.sublist(_chunkOffset),
    );
    expect(latin1.decode(card), isNot(contains(_bundle['signingKey'])));
    final opened = await RecoveryCardCodec.open(card, _password);
    expect(opened, _bundle);
    expect(opened.keys, ['servers', 'signingKey', 'tenantId']);
  });

  test('repeated exports are randomized and passphrases are exact', () async {
    final first = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
    final second = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
    expect(first, isNot(equals(second)));
    await expectLater(
      RecoveryCardCodec.open(first, '$_password '),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Incorrect passphrase or damaged recovery card.',
        ),
      ),
    );
  });

  test('rejects tampering even if the outer PNG CRC is repaired', () async {
    final card = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
    final length = ByteData.sublistView(card).getUint32(_chunkOffset);
    final offset = _chunkOffset + 8 + length;
    card[offset - 1] ^= 1;
    ByteData.sublistView(card)
        .setUint32(offset, _crc(card, _chunkOffset + 4, offset));
    await expectLater(
      RecoveryCardCodec.open(card, _password),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Incorrect passphrase or damaged recovery card.',
        ),
      ),
    );
  });

  test(
    'rejects missing or duplicate chunks, corrupt CRCs and bad framing',
    () async {
      await expectLater(
        RecoveryCardCodec.open(_plainPng, _password),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'This PNG has no recovery card.',
          ),
        ),
      );
      final card = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
      final end = card.length - 12;
      final duplicate = Uint8List.fromList([
        ...card.sublist(0, end),
        ...card.sublist(_chunkOffset, end),
        ...card.sublist(end),
      ]);
      final badCrc = Uint8List.fromList(card)..[end - 1] ^= 1;
      final badLength = Uint8List.fromList(card);
      ByteData.sublistView(badLength).setUint32(_chunkOffset, 0x7fffffff);

      for (final image in [
        duplicate,
        badCrc,
        badLength,
        Uint8List.sublistView(card, 0, card.length - 1),
        Uint8List.fromList([...card, 0]),
      ]) {
        await expectLater(
          RecoveryCardCodec.open(image, _password),
          throwsFormatException,
        );
      }
      await expectLater(
        RecoveryCardCodec.seal(card, _bundle, _password),
        throwsFormatException,
      );
    },
  );

  test('rejects unsupported version and out-of-budget inputs', () async {
    final card = await RecoveryCardCodec.seal(_plainPng, _bundle, _password);
    final length = ByteData.sublistView(card).getUint32(_chunkOffset);
    final offset = _chunkOffset + 8 + length;
    card[_chunkOffset + 8] = 2;
    ByteData.sublistView(card)
        .setUint32(offset, _crc(card, _chunkOffset + 4, offset));
    await expectLater(
      RecoveryCardCodec.open(card, _password),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          'Unsupported recovery card version.',
        ),
      ),
    );
    await expectLater(RecoveryCardCodec.open(card, ''), throwsFormatException);
    await expectLater(
      RecoveryCardCodec.seal(_plainPng, _bundle, '字' * 342),
      throwsFormatException,
    );
    await expectLater(
      RecoveryCardCodec.open(
        Uint8List(RecoveryCardCodec.maxImageBytes + 1),
        _password,
      ),
      throwsFormatException,
    );
    await expectLater(
      RecoveryCardCodec.seal(_plainPng, {
        'oversized': 'a' * (256 * 1024),
      }, _password),
      throwsFormatException,
    );
  });
}

int _crc(Uint8List bytes, int start, int end) {
  var crc = 0xffffffff;
  for (var index = start; index < end; index++) {
    crc ^= bytes[index];
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >>> 1) ^ (crc.isOdd ? 0xedb88320 : 0);
    }
  }
  return crc ^ 0xffffffff;
}
