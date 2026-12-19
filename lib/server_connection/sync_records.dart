import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../video_details.dart';
import 'connection_wire.dart';

const _maximumContexts = 24;
const _maximumContextBytes = 8192;
const _maximumUrlBytes = 2048;

final _videoIdPattern = RegExp(
  r'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$',
);
final _httpPattern = RegExp(
  r'^(https?)://([^/?#]+)(.*)$',
  caseSensitive: false,
);
final _mediaExtension = RegExp(
  r'\.(?:mp4|m4v|webm|mov|mkv|ogv|avi|mpeg|mpg|m3u8|mpd)$',
  caseSensitive: false,
);
final _urlInsideText = RegExp(
  r'''(?:https?://|blob:|data:|file://)[^\s<>"']+''',
  caseSensitive: false,
);
final _pathInsideText = RegExp(
  r'''(?:\b[A-Z]:[\\/]|(?:^|[\s("'=])\\\\|(?:^|[\s("'=])/(?:[^/\s]+/)+[^/\s]+)''',
  caseSensitive: false,
);
final _secretInsideText = RegExp(
  r'\b(?:access.?token|refresh.?token|api.?key|authorization|cookie|password|signature|session.?id|bearer)\s*(?:=|:)\s*\S',
  caseSensitive: false,
);

bool _secretKey(String key) {
  final raw = key.toLowerCase();
  final flat = raw.replaceAll(RegExp(r'[-_.]'), '');
  return raw.startsWith('x-amz-') ||
      raw.startsWith('x-goog-') ||
      raw.startsWith('x-ms-') ||
      flat.endsWith('signature') ||
      flat.endsWith('token') ||
      flat.endsWith('sessionid') ||
      const {
        'token',
        'accesstoken',
        'refreshtoken',
        'idtoken',
        'authorization',
        'auth',
        'authkey',
        'signature',
        'sig',
        'jwt',
        'expires',
        'expire',
        'keypairid',
        'policy',
        'hdnea',
        'hdnts',
        'credential',
        'cookie',
        'password',
        'apikey',
        'session',
        'sessionid',
        'xtoken',
        'secret',
        'accesskey',
        'accessticket',
        'signed',
        'sign',
        'hmac',
        'mac',
        'bearer',
        'expiry',
        'expiration',
        'exp',
        'setcookie',
        'credentials',
        'ticket',
        'wstime',
        'wssecret',
      }.contains(flat);
}

final _opaqueToken = RegExp(r'^[a-zA-Z0-9_.~+/=-]+$');
final _jwt = RegExp(r'^eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$');
final _wrappedUrl = RegExp(
  r'^(?:https?://|blob:|data:|file:|content:|asset:)',
  caseSensitive: false,
);
final _control = RegExp(r'[\x00-\x1f\x7f]');
final _unresolvedEscape = RegExp(r'%[0-9a-fA-F]{2}');
final _credentialPart = RegExp(r'(?:^|[&?;#\s])([^&?;#=\s]+)=');

bool _unsafeUrlPart(
  String value, {
  bool nestedValue = false,
  bool parameterName = false,
}) {
  // Query/path accessors decode once. Inspect additional escaping without
  // ever rewriting the URL to be synced.
  for (var pass = 0; pass < 3; pass++) {
    if ((parameterName && _secretKey(value)) ||
        _control.hasMatch(value) ||
        _secretInsideText.hasMatch(value) ||
        _jwt.hasMatch(value) ||
        _credentialPart.allMatches(value).any((m) => _secretKey(m.group(1)!)) ||
        (nestedValue &&
            (_pathInsideText.hasMatch(value) || _wrappedUrl.hasMatch(value))) ||
        (value.length > 48 && _opaqueToken.hasMatch(value))) {
      return true;
    }
    if (!_unresolvedEscape.hasMatch(value)) return false;
    value = Uri.decodeComponent(value);
  }
  return true;
}

bool _safeParameters(Map<String, List<String>> values) => !values.entries.any(
  (entry) =>
      _unsafeUrlPart(entry.key, parameterName: true) ||
      entry.value.any((value) => _unsafeUrlPart(value, nestedValue: true)),
);

final _embeddedIPv4 = RegExp(
  r'(?:^|[.-])(?=([0-9]{1,3}(?:[.-][0-9]{1,3}){3})(?:[.-]|$))',
);

bool _embedsPrivateIPv4(String host) {
  // These wildcard DNS domains intentionally encode IPv4 addresses. Do not
  // generalize to arbitrary dotted labels: many are ordinary hostnames.
  for (final suffix in const ['.sslip.io', '.nip.io']) {
    if (!host.endsWith(suffix)) continue;
    final prefix = host.substring(0, host.length - suffix.length);
    for (final match in _embeddedIPv4.allMatches(prefix)) {
      final literal = match.group(1)!.replaceAll('-', '.');
      if (literal.split('.').every((field) => int.parse(field) <= 255) &&
          !_publicHost(literal)) {
        return true;
      }
    }
  }
  return false;
}

bool _publicHost(String host) {
  if (host.isEmpty ||
      host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal') ||
      host.endsWith('.lan') ||
      host.endsWith('.home.arpa')) {
    return false;
  }
  if (host.contains(':')) {
    final ipv6 = Uri.parseIPv6Address(host);
    // Refuse unspecified, loopback, mapped/compatible IPv4, link-local,
    // multicast, unique-local, and zone-scoped authorities.
    return !ipv6.take(12).every((byte) => byte == 0) &&
        !(ipv6.take(10).every((byte) => byte == 0) &&
            ipv6[10] == 255 &&
            ipv6[11] == 255) &&
        (ipv6[0] & 0xfe) != 0xfc &&
        !(ipv6[0] == 0xfe && (ipv6[1] & 0xc0) == 0x80) &&
        !(ipv6[0] == 0xfe && (ipv6[1] & 0xc0) == 0xc0) &&
        ipv6[0] != 0xff;
  }
  if (RegExp(r'^[0-9.]+$').hasMatch(host)) {
    final fields = host.split('.');
    if (fields.length != 4 ||
        fields.any((part) => part.length > 1 && part.startsWith('0'))) {
      return false;
    }
    final parts = fields.map(int.tryParse).toList();
    if (parts.any((part) => part == null || part > 255)) return false;
    final a = parts[0]!;
    final b = parts[1]!;
    return !(a == 0 ||
        a == 10 ||
        a == 127 ||
        a >= 224 ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168));
  }
  return host.contains('.') &&
      !_embedsPrivateIPv4(host) &&
      !RegExp(r'(?:^|\.)0x[a-fA-F0-9]+(?:\.|$)').hasMatch(host);
}

final class _PortableLink {
  const _PortableLink(this.uri, this.value);

  final Uri uri;
  final String value;
}

/// Keep the exact path/query/fragment bytes. Only HTTP scheme/hostname
/// casing and default ports are normalized, matching server identity rules.
_PortableLink? _portableLink(Object? value) {
  if (value is! String ||
      value.isEmpty ||
      utf8.encode(value).length > _maximumUrlBytes ||
      RegExp(r'%(?![a-fA-F0-9]{2})').hasMatch(value) ||
      RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value)) {
    return null;
  }
  final match = _httpPattern.firstMatch(value);
  if (match == null || match.group(2)!.contains('@')) return null;
  try {
    final uri = Uri.parse(value);
    final scheme = uri.scheme.toLowerCase();
    final rawHost = uri.host.toLowerCase();
    final host = rawHost.startsWith('[') && rawHost.endsWith(']')
        ? rawHost.substring(1, rawHost.length - 1)
        : rawHost;
    final checkHost = host.endsWith('.')
        ? host.substring(0, host.length - 1)
        : host;
    if (uri.userInfo.isNotEmpty ||
        !_publicHost(checkHost) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.query.contains(';') ||
        !_safeParameters(uri.queryParametersAll)) {
      return null;
    }
    if (uri.hasFragment) {
      final decoded = Uri.decodeComponent(
        value.substring(value.indexOf('#') + 1),
      );
      if (_unsafeUrlPart(decoded) ||
          (decoded.contains('=') &&
              decoded
                  .split('&')
                  .any(
                    (part) => !_safeParameters(
                      Uri.splitQueryString(part)
                          .map((key, value) => MapEntry(key, [value])),
                    ),
                  ))) {
        return null;
      }
    }
    final segments = uri.pathSegments;
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      final bareName = segment.split(';').first;
      final candidateToken = bareName.replaceFirst(_mediaExtension, '');
      if ((i + 1 < segments.length &&
              _unsafeUrlPart(bareName, parameterName: true)) ||
          _unsafeUrlPart(segment) ||
          _unsafeUrlPart(candidateToken)) {
        return null;
      }
    }
    final hostText = host.contains(':') ? '[$host]' : host;
    final port = uri.port == (scheme == 'https' ? 443 : 80)
        ? ''
        : ':${uri.port}';
    return _PortableLink(uri, '$scheme://$hostText$port${match.group(3)}');
  } on FormatException {
    return null;
  }
}

String? _portableText(Object? value, int maxScalars, int maxBytes) {
  if (value is! String) return null;
  try {
    checkUnicode(value);
  } on FormatException {
    return null;
  }
  final stripped = value
      .replaceAll(_urlInsideText, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (stripped.isEmpty ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(stripped) ||
      _pathInsideText.hasMatch(stripped) ||
      _secretInsideText.hasMatch(stripped) ||
      RegExp(r'\b(?:p4s1|p4a1)\.[a-zA-Z0-9_-]+\.').hasMatch(stripped)) {
    return null;
  }
  final out = StringBuffer();
  var bytes = 0;
  var scalars = 0;
  for (final rune in stripped.runes) {
    bytes += rune <= 0x7f
        ? 1
        : rune <= 0x7ff
        ? 2
        : rune <= 0xffff
        ? 3
        : 4;
    if (++scalars > maxScalars || bytes > maxBytes) break;
    out.writeCharCode(rune);
  }
  final result = out.toString().trim();
  return result.isEmpty ? null : result;
}

_PortableLink? _directLink(
  VideoRecord record, {
  required bool directMediaIsDurable,
}) {
  final link = _portableLink(record.source);
  if (link == null) return null;
  if (directMediaIsDurable ||
      record.mediaVerified ||
      (_mediaExtension.hasMatch(link.uri.path) && link.uri != record.page)) {
    return link;
  }
  return null;
}

/// Returns the exact portable media locator for canonical matching. It is a
/// playback candidate, not a guarantee of longevity. A page URL alone is not
/// an asset identity.
String? favoriteSyncDirectIdentity(
  VideoRecord record, {
  bool directMediaIsDurable = false,
}) => _directLink(record, directMediaIsDurable: directMediaIsDurable)?.value;

String _digest(String label, Object? data) =>
    sha256.convert(utf8.encode('$label\x00${canonicalJson(data)}')).toString();

final class _FavoriteDraft {
  const _FavoriteDraft(this.upsert, this.sources, this.contexts);

  final WireObject upsert;
  final List<WireObject> sources;
  final List<WireObject> contexts;

  String get fingerprint =>
      _digest('p4player.favorite-draft.v1', <String, Object?>{
        'upsert': upsert,
        'sources': sources,
        'contexts': contexts,
      });
}

_FavoriteDraft? _favoriteDraft(
  VideoRecord record, {
  required bool directMediaIsDurable,
}) {
  final localScheme = Uri.tryParse(record.source)?.scheme.toLowerCase();
  if (const {'file', 'content', 'asset'}.contains(localScheme) ||
      RegExp(r'^(?:[a-zA-Z]:[\\/]|[\\/])').hasMatch(record.source)) {
    return null;
  }
  final page = _portableLink(record.page?.toString());
  final direct = _directLink(
    record,
    directMediaIsDurable: directMediaIsDurable,
  );
  if (direct == null && page == null) return null;

  final title =
      _portableText(record.title, 1024, 4096) ??
      _portableText(record.details.title, 1024, 4096) ??
      'Untitled video';
  final duration = record.details.duration?.inMilliseconds;
  final width = record.details.width;
  final height = record.details.height;
  final upsert = <String, Object?>{
    'title': title,
    if (page != null) 'page_url': page.value,
    if (duration != null && duration >= 0) 'duration_ms': duration.toString(),
    if (width != null &&
        height != null &&
        width >= 1 &&
        width <= 65535 &&
        height >= 1 &&
        height <= 65535)
      'resolution': {'width': width, 'height': height},
  };
  final sources = <WireObject>[];
  void addSource(String kind, _PortableLink link) {
    final id =
        'source-${_digest('p4player.playback-source-id.v1', [kind, link.value])}';
    sources.add({
      'source_id': id,
      'revision_id': id,
      'parents': const <String>[],
      'kind': kind,
      'url': link.value,
    });
  }

  if (direct != null) addSource('direct_media', direct);
  if (page != null) addSource('web_page', page);

  final selected = <String>{};
  for (final text in record.details.context) {
    final part = _portableText(
      text,
      _maximumContextBytes,
      _maximumContextBytes,
    );
    if (part != null) selected.add(part);
    if (selected.length == _maximumContexts) break;
  }
  final sorted = selected.toList()..sort();
  final contexts = <WireObject>[
    for (final text in sorted)
      {
        'passage_id':
            'passage-${_digest('p4player.context-passage-id.v1', text)}',
        'text': text,
        'origin': 'extracted',
      },
  ];
  return _FavoriteDraft(upsert, sources, contexts);
}

/// Fingerprints only the portable draft. Local thumbnails and unshareable
/// playback URLs cannot cause new operations when changed.
String? favoriteSyncFingerprint(
  VideoRecord record, {
  bool directMediaIsDurable = false,
}) => _favoriteDraft(
  record,
  directMediaIsDurable: directMediaIsDurable,
)?.fingerprint;

String _checkedVideoId(String value) {
  if (!_videoIdPattern.hasMatch(value)) {
    throw ArgumentError('Video identifier must be a UUID');
  }
  return value.toLowerCase();
}

String _validOperationId(String value) {
  identifierOf(value);
  return value;
}

/// Produces one bounded draft; persist its contents unchanged before a push.
/// Empty output means the favorite has no safe portable locator.
List<WireObject> buildFavoriteOperations(
  VideoRecord record, {
  required String videoId,
  required String Function() newId,
  String? generation,
  String? observedTombstone,
  bool includeFavorite = true,
  bool directMediaIsDurable = false,
}) {
  final draft = _favoriteDraft(
    record,
    directMediaIsDurable: directMediaIsDurable,
  );
  if (draft == null) return const [];
  final id = _checkedVideoId(videoId);
  final usedIds = <String>{};

  WireObject operation(String kind, WireObject payload) {
    final op = _validOperationId(newId());
    if (!usedIds.add(op)) throw ArgumentError('Operation IDs must be unique');
    return {'kind': kind, 'op_id': op, 'video_id': id, 'payload': payload};
  }

  final result = <WireObject>[
    operation('video.upsert', {
      ...draft.upsert,
      if (record.isPrivate) 'visibility': 'private',
    }),
    // Install the direct locator before dependent additions so the writer
    // resolves any alias before putting context on the canonical record.
    for (final source in draft.sources)
      operation('playback_source.set', {'source': source}),
    for (final paragraph in draft.contexts) operation('context.add', paragraph),
  ];
  if (includeFavorite) {
    if (generation != null) _validOperationId(generation);
    if (observedTombstone != null) _validOperationId(observedTombstone);
    final favorite = operation('favorite.add', const {});
    final selected = generation ?? favorite['op_id'];
    if (selected == observedTombstone) {
      throw ArgumentError('A re-add needs a new favorite generation');
    }
    favorite['payload'] = <String, Object?>{
      'generation': selected,
      'observed_tombstone': ?observedTombstone,
    };
    result.add(favorite);
  }
  return result;
}

WireObject buildFavoriteVisibility({
  required String videoId,
  required bool isPrivate,
  required String Function() newId,
}) => {
  'kind': 'video.visibility.set',
  'op_id': _validOperationId(newId()),
  'video_id': _checkedVideoId(videoId),
  'payload': {'visibility': isPrivate ? 'private' : 'ordinary'},
};

WireObject buildFavoriteRemoval({
  required String videoId,
  required String generation,
  required String Function() newId,
}) => {
  'kind': 'favorite.remove',
  'op_id': _validOperationId(newId()),
  'video_id': _checkedVideoId(videoId),
  'payload': <String, Object?>{'generation': _validOperationId(generation)},
};

final class RemotePlaybackSource {
  const RemotePlaybackSource(this.kind, this.uri, this.url);

  final String kind;
  final Uri uri;
  final String url;

  bool get isPage => kind == 'web_page';
}

/// A remote result can be metadata-only. Opening a web_page source is
/// ordinary browser navigation, never direct playback of its URL.
final class RemoteFavorite {
  const RemoteFavorite._({
    required this.videoId,
    required this.title,
    required this.details,
    required this.favoriteGeneration,
    required this.page,
    required this.playbackSources,
    required this.aliases,
    required this.isPrivate,
  });

  final String videoId;
  final String title;
  final VideoDetails details;
  final String? favoriteGeneration;
  final Uri? page;
  final List<RemotePlaybackSource> playbackSources;
  final List<String> aliases;
  final bool isPrivate;

  RemoteFavorite withPrivacy(bool value) => isPrivate == value
      ? this
      : RemoteFavorite._(
          videoId: videoId,
          title: title,
          details: details,
          favoriteGeneration: favoriteGeneration,
          page: page,
          playbackSources: playbackSources,
          aliases: aliases,
          isPrivate: value,
        );

  String? get openKind => playbackSources.firstOrNull?.kind;
  Uri? get openUri => playbackSources.firstOrNull?.uri;
  Uri? get sourcePage =>
      page ?? playbackSources.where((source) => source.isPage).firstOrNull?.uri;

  VideoRecord? toVideoRecord() {
    final source = playbackSources.firstOrNull;
    if (source == null) return null;
    return VideoRecord(
      source.url,
      title,
      page: sourcePage,
      details: details,
      mediaVerified: !source.isPage,
      isPrivate: isPrivate,
    );
  }

  static RemoteFavorite? tryParse(Object? value) {
    if (value is! Map<String, Object?>) return null;
    final rawId = value['video_id'];
    final rawTitle = value['title'];
    if (rawId is! String ||
        !_videoIdPattern.hasMatch(rawId) ||
        rawTitle is! String ||
        rawTitle.trim().isEmpty) {
      return null;
    }
    final title = _portableText(rawTitle, 1024, 4096) ?? 'Untitled video';
    final id = rawId.toLowerCase();
    final gen = value['favorite_generation'];
    if (gen != null) {
      try {
        identifierOf(gen);
      } on FormatException {
        return null;
      }
    }

    final sources = <RemotePlaybackSource>[];
    final known = <String>{};
    final rawSources = value['playback_sources'];
    if (rawSources is List) {
      for (final raw in rawSources.take(8)) {
        if (raw is! Map) continue;
        final kind = raw['kind'];
        if (kind != 'direct_media' && kind != 'web_page') continue;
        final link = _portableLink(raw['url']);
        if (link == null || !known.add('$kind\x00${link.value}')) continue;
        final source = RemotePlaybackSource(
          kind as String,
          link.uri,
          link.value,
        );
        if (source.isPage) {
          sources.add(source);
        } else {
          final firstPage = sources.indexWhere((item) => item.isPage);
          if (firstPage < 0) {
            sources.add(source);
          } else {
            sources.insert(firstPage, source);
          }
        }
      }
    }
    final page = _portableLink(value['page_url'])?.uri;
    final contexts = <String>[];
    final rawContexts = value['contexts'];
    if (rawContexts is List) {
      for (final item in rawContexts.take(256)) {
        if (item is Map) {
          final text = _portableText(
            item['text'],
            _maximumContextBytes,
            _maximumContextBytes,
          );
          if (text != null) contexts.add(text);
        }
      }
    }
    final aliases = <String>{};
    final rawAliases = value['aliases'];
    if (rawAliases is List) {
      for (final alias in rawAliases.take(256)) {
        if (alias is String && _videoIdPattern.hasMatch(alias)) {
          final normalized = alias.toLowerCase();
          if (normalized != id) aliases.add(normalized);
        }
      }
    }
    int? dimension(Object? n) => n is int && n >= 1 && n <= 65535 ? n : null;
    final res = value['resolution'];
    Duration? duration;
    if (value.containsKey('duration_ms')) {
      try {
        final ms = counterOf(value['duration_ms']);
        if (ms <= BigInt.from(9223372036854775)) {
          duration = Duration(milliseconds: ms.toInt());
        }
      } on FormatException {
        // A bad optional field does not turn valid metadata into a file URL.
      }
    }
    return RemoteFavorite._(
      videoId: id,
      title: title,
      details: VideoDetails(
        title: title,
        width: res is Map ? dimension(res['width']) : null,
        height: res is Map ? dimension(res['height']) : null,
        duration: duration,
        context: List<String>.unmodifiable(contexts),
      ),
      favoriteGeneration: gen as String?,
      page: page,
      playbackSources: List<RemotePlaybackSource>.unmodifiable(sources),
      aliases: List<String>.unmodifiable(aliases),
      isPrivate: value['visibility'] == 'private',
    );
  }
}
