import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

const _maxPlaintextBytes = 16 * 1024 * 1024;
const _maxCiphertextBytes = _maxPlaintextBytes + 4096;
const _noUi = 0x1; // CRYPTPROTECT_UI_FORBIDDEN; no machine-wide flag.

/// Encrypts profile data for the current Windows user.
Uint8List protectWindowsProfile(Uint8List plaintext) =>
    _transform(plaintext, encrypt: true);

/// Decrypts profile data for the current Windows user.
Uint8List unprotectWindowsProfile(Uint8List ciphertext) =>
    _transform(ciphertext, encrypt: false);

final class _DataBlob extends Struct {
  @Uint32()
  external int length;

  external Pointer<Uint8> bytes;
}

// CryptProtectData and CryptUnprotectData differ in the type of their optional
// second parameter. We pass null for both.
typedef _CryptNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _CryptDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);

final _kernel = DynamicLibrary.open('kernel32.dll');
final _getSystemDirectory = _kernel
    .lookupFunction<
      Uint32 Function(Pointer<Utf16>, Uint32),
      int Function(Pointer<Utf16>, int)
    >('GetSystemDirectoryW');
final _localFree = _kernel
    .lookupFunction<
      Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)
    >('LocalFree');

DynamicLibrary _openCrypt32() {
  const capacity = 32768;
  final path = calloc<Uint16>(capacity);
  try {
    final length = _getSystemDirectory(path.cast<Utf16>(), capacity);
    if (length == 0 || length >= capacity) {
      throw StateError('Windows profile protection is unavailable.');
    }
    return DynamicLibrary.open(
      '${path.cast<Utf16>().toDartString(length: length)}\\crypt32.dll',
    );
  } finally {
    calloc.free(path);
  }
}

final _crypt32 = _openCrypt32();
final _protect = _crypt32.lookupFunction<_CryptNative, _CryptDart>(
  'CryptProtectData',
);
final _unprotect = _crypt32.lookupFunction<_CryptNative, _CryptDart>(
  'CryptUnprotectData',
);

Uint8List _transform(Uint8List bytes, {required bool encrypt}) {
  if (!Platform.isWindows) {
    throw UnsupportedError('Windows profile protection is unavailable.');
  }
  final maxInput = encrypt ? _maxPlaintextBytes : _maxCiphertextBytes;
  final maxOutput = encrypt ? _maxCiphertextBytes : _maxPlaintextBytes;
  if (bytes.isEmpty || bytes.length > maxInput) {
    throw const FormatException('Invalid Windows profile size.');
  }

  try {
    return using((arena) {
      final input = arena<_DataBlob>();
      final output = arena<_DataBlob>();
      final source = arena<Uint8>(bytes.length);
      final inputView = source.asTypedList(bytes.length);
      try {
        inputView.setAll(0, bytes);
        input.ref
          ..length = bytes.length
          ..bytes = source;
        final transform = encrypt ? _protect : _unprotect;
        final result = transform(
          input,
          nullptr,
          nullptr,
          nullptr,
          nullptr,
          _noUi,
          output,
        );
        final length = output.ref.length;
        if (result == 0 ||
            output.ref.bytes == nullptr ||
            length == 0 ||
            length > maxOutput) {
          throw StateError('Windows profile protection failed.');
        }
        return Uint8List.fromList(output.ref.bytes.asTypedList(length));
      } finally {
        inputView.fillRange(0, inputView.length, 0);
        final destination = output.ref.bytes;
        if (destination != nullptr) {
          try {
            // DPAPI allocates a buffer of exactly the returned native length.
            // Bound the size copied into Dart; still wipe the native allocation.
            final length = output.ref.length;
            if (length > 0) {
              destination.asTypedList(length).fillRange(0, length, 0);
            }
          } finally {
            _localFree(destination.cast());
          }
        }
      }
    });
  } on Object {
    // Do not propagate native errors, paths, or profile content.
    throw StateError('Windows profile protection failed.');
  }
}
