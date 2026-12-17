import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;

import 'browser_segmented_dash.dart';

const _mediaExtensions = {
  'm3u8',
  'mpd',
  'mp4',
  'm4v',
  'mov',
  'webm',
  'mkv',
  'avi',
  'ts',
  'ogv',
};

String? _mediaFormat(Uri uri) {
  final name = uri.pathSegments.lastOrNull ?? '';
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final extension = name.substring(dot + 1).toLowerCase();
  return _mediaExtensions.contains(extension) ? extension : null;
}

bool hasVideoFileExtension(Uri uri) => _mediaFormat(uri) != null;

class BrowserDashTracks {
  const BrowserDashTracks(this.video, this.audio);

  final Uri video, audio;

  static BrowserDashTracks? decode(Object? value, Uri manifest) {
    if (value is! Map || manifest.scheme != 'https') return null;
    Uri? track(Object? raw) {
      if (raw is! String || raw.length > 8192) return null;
      final uri = Uri.tryParse(raw);
      return uri != null &&
              uri.scheme == 'https' &&
              uri.hasAuthority &&
              uri.userInfo.isEmpty &&
              uri.origin == manifest.origin &&
              !uri.hasFragment
          ? uri
          : null;
    }

    final video = track(value['video']);
    final audio = track(value['audio']);
    if (video == null ||
        audio == null ||
        video == audio ||
        video == manifest ||
        audio == manifest) {
      return null;
    }
    return BrowserDashTracks(video, audio);
  }

  String get mpvSource {
    String item(Uri uri) {
      final url = uri.toString();
      return '%${utf8.encode(url).length}%$url';
    }

    return 'edl://${item(video)};!new_stream;${item(audio)}';
  }
}

class WebVideo {
  const WebVideo(
    this.uri, {
    this.page,
    this.title,
    this.format,
    this.anchor,
    this.document,
    this.renditionGroup,
    this.userAgent,
    this.dashTracks,
    this.hlsVariant,
    this.projectedDash,
  });

  final Uri uri;
  final Uri? page, document, hlsVariant;
  final String? title, userAgent;
  final BrowserDashTracks? dashTracks;
  final BrowserSegmentedDash? projectedDash;
  final String? format, anchor, renditionGroup;

  String get label {
    final filename = uri.pathSegments.lastOrNull ?? '';
    return title ?? (filename.isEmpty ? uri.host : filename);
  }
}

class WebVideoException implements Exception {
  const WebVideoException(this.message);
  final String message;
}

class WebVideoResolver {
  static const _maxPageBytes = 2 * 1024 * 1024;
  static const _maxPages = 6;

  Future<List<WebVideo>> resolve(Uri url) async {
    if (!_isWebUri(url)) {
      throw const WebVideoException('Enter a valid HTTP(S) URL.');
    }
    final known = _mediaFormat(url);
    if (known != null) return [WebVideo(url, format: known)];

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 7)
      ..userAgent = 'p4player/1.0';
    try {
      return await _resolve(client, url).timeout(const Duration(seconds: 20));
    } finally {
      client.close(force: true);
    }
  }

  Future<List<WebVideo>> _resolve(HttpClient client, Uri url) async {
    final pending = <(Uri, Uri?)>[(url, null)];
    final visited = <Uri>{};
    final videos = <Uri, WebVideo>{};

    for (var i = 0; i < pending.length && i < _maxPages; i++) {
      final (address, parent) = pending[i];
      if (!visited.add(address)) continue;
      try {
        final request = await client.getUrl(address);
        request.maxRedirects = 5;
        // Embedded pages cannot redirect discovery to another origin.
        request.followRedirects = parent == null;
        if (parent != null) {
          request.headers.set(HttpHeaders.refererHeader, parent.toString());
        }
        final response = await request.close();
        var effective = address;
        for (final redirect in response.redirects) {
          effective = effective.resolveUri(redirect.location);
        }
        if (response.statusCode != HttpStatus.ok) {
          await response.listen((_) {}).cancel();
          if (parent != null) continue;
          throw WebVideoException(
            'The site returned HTTP ${response.statusCode}.',
          );
        }

        final mime = response.headers.contentType?.mimeType;
        final format = _mediaFormat(effective) ?? _contentFormat(mime);
        if (format != null) {
          await response.listen((_) {}).cancel();
          videos.putIfAbsent(
            effective,
            () => WebVideo(effective, page: parent, format: format),
          );
          continue;
        }

        final body = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (body.length + chunk.length > _maxPageBytes) {
            throw const WebVideoException(
              'The webpage exceeds the import size limit.',
            );
          }
          body.add(chunk);
        }
        final text = utf8.decode(body.takeBytes(), allowMalformed: true);
        if (text.trimLeft().startsWith('#EXTM3U')) {
          videos.putIfAbsent(
            effective,
            () => WebVideo(effective, page: parent, format: 'm3u8'),
          );
          continue;
        }
        final result = _extract(text, effective);
        for (final video in result.videos) {
          videos.putIfAbsent(video.uri, () => video);
        }
        for (final frame in result.frames) {
          if (pending.length >= _maxPages) break;
          if (!visited.contains(frame) &&
              !pending.any((item) => item.$1 == frame)) {
            pending.add((frame, effective));
          }
        }
      } on WebVideoException {
        if (i == 0) rethrow;
      } on IOException {
        if (i == 0) rethrow;
      }
    }
    return videos.values.toList(growable: false);
  }
}

bool _isWebUri(Uri uri) =>
    (uri.scheme == 'http' || uri.scheme == 'https') &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty;

String? _contentFormat(String? mime) {
  if (mime == null) return null;
  return switch (mime) {
    'application/vnd.apple.mpegurl' || 'application/x-mpegurl' => 'm3u8',
    'application/dash+xml' => 'mpd',
    'application/octet-stream' => 'media',
    _ when mime.startsWith('video/') => mime.substring(6),
    _ => null,
  };
}

final _scriptStrings = RegExp(r'''(["'`])([^"'`<>\r\n]*)\1''');
final _escapedUnicode = RegExp(r'\\u([0-9a-fA-F]{4})');
final _encodedPunctuation = RegExp(
  r'%(?:2f|3a|3f|26|3d|2e)',
  caseSensitive: false,
);

String _decodeScriptString(String value) {
  var decoded = value
      .replaceAll(r'\/', '/')
      .replaceAllMapped(
        _escapedUnicode,
        (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)),
      );
  if (!decoded.contains('://') && _encodedPunctuation.hasMatch(decoded)) {
    try {
      decoded = Uri.decodeComponent(decoded);
    } on FormatException {
      // A literal URL containing a percent sign may still be usable.
    }
  }
  return decoded;
}

({List<WebVideo> videos, List<Uri> frames}) _extract(String source, Uri page) {
  final document = html.parse(source);
  Uri? resolve(String? raw, Uri base) {
    final value = raw?.trim();
    if (value == null || value.isEmpty || value.contains(RegExp(r'\s'))) {
      return null;
    }
    final reference = Uri.tryParse(value);
    if (reference == null) return null;
    final uri = base.resolveUri(reference);
    return _isWebUri(uri) ? uri.removeFragment() : null;
  }

  final base =
      resolve(document.querySelector('base[href]')?.attributes['href'], page) ??
      page;
  final entries = <Uri, WebVideo>{};

  void add(String? raw, {String? title, String? mime, bool declared = false}) {
    final uri = resolve(raw, base);
    if (uri == null) return;
    final format = _mediaFormat(uri) ?? _contentFormat(mime);
    if (format == null && !declared) return;
    final label = title?.trim();
    entries.putIfAbsent(
      uri,
      () => WebVideo(
        uri,
        page: page,
        title: label == '' ? null : label,
        format: format,
      ),
    );
  }

  for (final video in document.querySelectorAll('video')) {
    final title = video.attributes['title'] ?? video.attributes['aria-label'];
    add(video.attributes['src'], title: title, declared: true);
    for (final item in video.querySelectorAll('source[src]')) {
      add(
        item.attributes['src'],
        title: title,
        mime: item.attributes['type'],
        declared: true,
      );
    }
  }

  for (final meta in document.querySelectorAll('meta[content]')) {
    final kind = (meta.attributes['property'] ?? meta.attributes['name'])
        ?.toLowerCase();
    if (kind == 'og:video' ||
        kind == 'og:video:url' ||
        kind == 'og:video:secure_url' ||
        kind == 'twitter:player:stream') {
      // Social metadata sometimes points to another HTML player, not a stream.
      add(meta.attributes['content']);
    }
  }

  for (final script in document.querySelectorAll('script:not([src])')) {
    for (final match in _scriptStrings.allMatches(script.text)) {
      add(_decodeScriptString(match[2]!));
    }
  }

  final frames = <Uri>[];
  for (final frame in document.querySelectorAll('iframe[src]')) {
    final uri = resolve(frame.attributes['src'], base);
    if (uri == null) continue;
    if (_mediaFormat(uri) != null) {
      add(frame.attributes['src']);
    } else if (uri.origin == page.origin &&
        frames.length < WebVideoResolver._maxPages) {
      frames.add(uri);
    }
  }

  return (videos: entries.values.toList(growable: false), frames: frames);
}
