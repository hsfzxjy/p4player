import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'connection_wire.dart';

/// A standard PNG with one private ancillary chunk before IEND. The image
/// pixels are decorative; only the recovery bundle and its header are trusted.
abstract final class RecoveryCardCodec {
  static const maxImageBytes = 16 * 1024 * 1024;
  static const _maxBundleBytes = 256 * 1024;
  static const _maxPasswordBytes = 1024;

  static const _version = 1;
  static const _saltBytes = 16;
  static const _nonceBytes = 12;
  static const _tagBytes = 16;
  static const _headerBytes = 1 + _saltBytes + _nonceBytes;
  static const _maxPayloadBytes = _headerBytes + _maxBundleBytes + _tagBytes;
  static const _signature = [137, 80, 78, 71, 13, 10, 26, 10];
  static const _chunk = 0x70724344; // prCD: ancillary, private, unsafe to copy.
  static const _ihdr = 0x49484452;
  static const _plte = 0x504c5445;
  static const _idat = 0x49444154;
  static const _iend = 0x49454e44;
  static const _domain = 'P4Player recovery card prCD\u0000';
  static final _crcTable = Uint32List.fromList(
    List.generate(256, (index) {
      var value = index;
      for (var bit = 0; bit < 8; bit++) {
        value = (value >>> 1) ^ (value.isOdd ? 0xedb88320 : 0);
      }
      return value;
    }),
  );

  static Future<Uint8List> seal(
    Uint8List png,
    WireObject bundle,
    String password,
  ) async {
    _checkImageSize(png);
    _checkPassword(password);
    // Encode in this isolate so the worker only captures bytes and strings,
    // not caller-supplied objects or an exception that could contain secrets.
    final Uint8List plain;
    try {
      plain = utf8.encode(canonicalJson(bundle));
    } on FormatException {
      throw const FormatException('Invalid recovery bundle.');
    }
    try {
      if (plain.length > _maxBundleBytes) {
        throw const FormatException('Recovery bundle is too large.');
      }
      return await _sealInWorker(png, plain, password);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  static Future<WireObject> open(Uint8List png, String password) async {
    _checkImageSize(png);
    _checkPassword(password);
    return Isolate.run(() => _open(png, password));
  }

  static Future<Uint8List> _sealInWorker(
    Uint8List png,
    Uint8List plain,
    String password,
  ) => Isolate.run(() => _seal(png, plain, password));

  static void _checkImageSize(Uint8List png) {
    if (png.length > maxImageBytes) {
      throw const FormatException('Recovery card image is too large.');
    }
  }

  static void _checkPassword(String password) {
    if (password.isEmpty || password.length > _maxPasswordBytes) {
      throw const FormatException('Invalid recovery card passphrase length.');
    }
    final encoded = utf8.encode(password);
    final tooLong = encoded.length > _maxPasswordBytes;
    encoded.fillRange(0, encoded.length, 0);
    if (tooLong) {
      throw const FormatException('Invalid recovery card passphrase length.');
    }
  }

  static Future<SecretKey> _key(String password, List<int> salt) async {
    final bytes = utf8.encode(password);
    final passphrase = SecretKeyData(bytes, overwriteWhenDestroyed: true);
    try {
      // Card version 1 fixes both the algorithm and cost. An untrusted image
      // cannot request a more expensive derivation.
      return await Argon2id(
        parallelism: 1,
        memory: 19 * 1024,
        iterations: 2,
        hashLength: 32,
      ).deriveKey(secretKey: passphrase, nonce: salt);
    } finally {
      passphrase.destroy();
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static List<int> _aad(List<int> header) => [
    ...utf8.encode(_domain),
    ...header,
  ];

  static Future<Uint8List> _seal(
    Uint8List png,
    Uint8List plain,
    String password,
  ) async {
    try {
      final parsed = _scan(png);
      if (parsed.payload != null) {
        throw const FormatException('Image already contains a recovery card.');
      }
      final length = _headerBytes + plain.length + _tagBytes;
      if (png.length + 12 + length > maxImageBytes) {
        throw const FormatException('Recovery card image is too large.');
      }
      final random = Random.secure();
      final header = Uint8List(_headerBytes)..[0] = _version;
      for (var index = 1; index < header.length; index++) {
        header[index] = random.nextInt(256);
      }
      final salt = Uint8List.sublistView(header, 1, 1 + _saltBytes);
      final nonce = Uint8List.sublistView(header, 1 + _saltBytes);
      final key = await _key(password, salt);
      final SecretBox box;
      try {
        box = await AesGcm.with256bits().encrypt(
          plain,
          secretKey: key,
          nonce: nonce,
          aad: _aad(header),
        );
      } finally {
        key.destroy();
      }

      final output = Uint8List(png.length + 12 + length);
      final offset = parsed.endOffset;
      final dataStart = offset + 8;
      final tagStart = dataStart + _headerBytes + plain.length;
      final crcOffset = dataStart + length;
      final data = ByteData.sublistView(output);
      output.setRange(0, offset, png);
      data.setUint32(offset, length);
      data.setUint32(offset + 4, _chunk);
      output.setRange(dataStart, dataStart + _headerBytes, header);
      output.setRange(dataStart + _headerBytes, tagStart, box.cipherText);
      output.setRange(tagStart, crcOffset, box.mac.bytes);
      data.setUint32(crcOffset, _crc(output, offset + 4, crcOffset));
      output.setRange(crcOffset + 4, output.length, png, offset);
      return output;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  static Future<WireObject> _open(Uint8List png, String password) async {
    final payload = _scan(png).payload;
    if (payload == null) {
      throw const FormatException('This PNG has no recovery card.');
    }
    if (payload[0] != _version) {
      throw const FormatException('Unsupported recovery card version.');
    }
    final header = Uint8List.sublistView(payload, 0, _headerBytes);
    final salt = Uint8List.sublistView(header, 1, 1 + _saltBytes);
    final nonce = Uint8List.sublistView(header, 1 + _saltBytes);
    final tagStart = payload.length - _tagBytes;
    final box = SecretBox(
      Uint8List.sublistView(payload, _headerBytes, tagStart),
      nonce: nonce,
      mac: Mac(Uint8List.sublistView(payload, tagStart)),
    );
    final key = await _key(password, salt);
    final List<int> plain;
    try {
      plain = await AesGcm.with256bits().decrypt(
        box,
        secretKey: key,
        aad: _aad(header),
      );
    } on SecretBoxAuthenticationError {
      throw const FormatException(
        'Incorrect passphrase or damaged recovery card.',
      );
    } finally {
      key.destroy();
    }
    try {
      final json = utf8.decode(plain);
      final bundle = decodeWireObject(json);
      if (canonicalJson(bundle) != json) {
        throw const FormatException('Noncanonical recovery bundle.');
      }
      return bundle;
    } on FormatException {
      throw const FormatException('Invalid recovery bundle.');
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  static ({int endOffset, Uint8List? payload}) _scan(Uint8List png) {
    const invalid = FormatException('Invalid or damaged PNG recovery card.');
    if (png.length < _signature.length) throw invalid;
    for (var index = 0; index < _signature.length; index++) {
      if (png[index] != _signature[index]) throw invalid;
    }
    final data = ByteData.sublistView(png);
    Uint8List? payload;
    var sawImageData = false, endedImageData = false, sawPalette = false;
    var imageDataSize = 0;
    var offset = _signature.length;

    while (png.length - offset >= 12) {
      final length = data.getUint32(offset);
      if (length > png.length - offset - 12) throw invalid;
      final type = data.getUint32(offset + 4);
      final start = offset + 8;
      final crcOffset = start + length;
      for (var index = offset + 4; index < start; index++) {
        final letter = png[index];
        final uppercase = letter >= 65 && letter <= 90;
        final lowercase = letter >= 97 && letter <= 122;
        if (!uppercase && !lowercase || index == offset + 6 && !uppercase) {
          throw invalid;
        }
      }
      if (_crc(png, offset + 4, crcOffset) != data.getUint32(crcOffset)) {
        throw invalid;
      }
      if ((offset == _signature.length) != (type == _ihdr)) throw invalid;
      if (type != _idat && sawImageData) endedImageData = true;
      switch (type) {
        case _ihdr:
          if (length != 13 ||
              data.getUint32(start) == 0 ||
              data.getUint32(start + 4) == 0 ||
              data.getUint32(start) > 0x7fffffff ||
              data.getUint32(start + 4) > 0x7fffffff) {
            throw invalid;
          }
        case _plte:
          if (sawPalette ||
              sawImageData ||
              length == 0 ||
              length > 768 ||
              length % 3 != 0) {
            throw invalid;
          }
          sawPalette = true;
        case _idat:
          if (endedImageData) throw invalid;
          sawImageData = true;
          imageDataSize += length;
        case _chunk:
          if (!sawImageData ||
              payload != null ||
              length < _headerBytes + _tagBytes + 2 ||
              length > _maxPayloadBytes) {
            throw invalid;
          }
          payload = Uint8List.sublistView(png, start, crcOffset);
        case _iend:
          if (length != 0 ||
              imageDataSize == 0 ||
              crcOffset + 4 != png.length) {
            throw invalid;
          }
          return (endOffset: offset, payload: payload);
        default:
          if ((png[offset + 4] & 0x20) == 0) throw invalid;
      }
      offset = crcOffset + 4;
    }
    throw invalid;
  }

  static int _crc(Uint8List bytes, int start, int end) {
    var crc = 0xffffffff;
    for (var index = start; index < end; index++) {
      crc = _crcTable[(crc ^ bytes[index]) & 0xff] ^ (crc >>> 8);
    }
    return crc ^ 0xffffffff;
  }
}
