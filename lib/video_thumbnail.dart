import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:media_kit/media_kit.dart';

Future<Uint8List?> captureVideoThumbnail(Player player, {Uri? poster}) async {
  try {
    final bytes = await player.screenshot().timeout(
      const Duration(milliseconds: 900),
    );
    if (bytes != null && bytes.isNotEmpty) {
      final thumbnail = await _resizeThumbnail(bytes);
      if (thumbnail != null) return thumbnail;
    }
  } catch (_) {
    // Some Android video surfaces do not support native screenshots.
  }
  if (poster == null) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  try {
    return await _posterBytes(
      client,
      poster,
    ).timeout(const Duration(seconds: 3));
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<Uint8List?> _posterBytes(HttpClient client, Uri poster) async {
  final request = await client.getUrl(poster);
  request.followRedirects = false;
  final response = await request.close();
  const maxBytes = 2 * 1024 * 1024;
  if (response.statusCode != HttpStatus.ok ||
      response.contentLength > maxBytes ||
      response.headers.contentType?.primaryType != 'image') {
    return null;
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (bytes.length + chunk.length > maxBytes) return null;
    bytes.add(chunk);
  }
  return _resizeThumbnail(bytes.takeBytes());
}

Future<Uint8List?> _resizeThumbnail(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final longer = descriptor.width > descriptor.height
          ? descriptor.width
          : descriptor.height;
      final scale = longer > 384 ? 384 / longer : 1.0;
      final codec = await descriptor.instantiateCodec(
        targetWidth: (descriptor.width * scale).round().clamp(1, 384),
        targetHeight: (descriptor.height * scale).round().clamp(1, 384),
      );
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          return (await image.toByteData(format: ui.ImageByteFormat.png))
              ?.buffer
              .asUint8List();
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
