import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'connection_wire.dart';

class ConnectionProtocolException implements Exception {
  const ConnectionProtocolException(this.code, {this.status});

  final String code;
  final int? status;

  @override
  String toString() => 'P4Player connection: $code';
}

abstract interface class ConnectionTransport {
  Future<WireObject> post(
    Uri origin,
    String path,
    WireObject body, {
    String? bearer,
  });
}

/// Only a bare HTTPS origin is valid. Normalize a user-entered trailing slash.
Uri connectionOrigin(Uri uri) {
  if (uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      !{'', '/'}.contains(uri.path) ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const ConnectionProtocolException('invalid_https_origin');
  }
  return Uri(
    scheme: 'https',
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  );
}

final _route = RegExp(r'^/v1/[a-z][a-z0-9-]*(/[a-z][a-z0-9-]*)*$');
final _problemCode = RegExp(r'^[a-z][a-z0-9_]{0,127}$');

class HttpsConnectionTransport implements ConnectionTransport {
  HttpsConnectionTransport({HttpClient? client}) : _injectedClient = client;

  final HttpClient? _injectedClient;

  @override
  Future<WireObject> post(
    Uri origin,
    String path,
    WireObject body, {
    String? bearer,
  }) async {
    final base = connectionOrigin(origin);
    if (!_route.hasMatch(path)) {
      throw const ConnectionProtocolException('invalid_api_route');
    }
    if (bearer != null &&
        (bearer.isEmpty ||
            bearer.length > 8192 ||
            !RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(bearer))) {
      throw const ConnectionProtocolException('invalid_credential');
    }
    final target = base.replace(path: path);
    final bytes = utf8.encode(jsonEncode(body));
    final requestLimit = path == '/v1/sync/push' ? 512 << 10 : 2 << 20;
    if (bytes.length > requestLimit) {
      throw const ConnectionProtocolException('request_too_large');
    }
    final client =
        _injectedClient ??
        (HttpClient()
          ..connectionTimeout = const Duration(seconds: 8)
          ..autoUncompress = false
          ..findProxy = ((_) => 'DIRECT'));
    HttpClientRequest? active;
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 16));
      Duration remaining() {
        final delay = deadline.difference(DateTime.now());
        if (delay <= Duration.zero) throw TimeoutException('Connection');
        return delay;
      }

      final request = active = await client
          .postUrl(target)
          .timeout(remaining());
      request.followRedirects = false;
      request.maxRedirects = 0;
      request.persistentConnection = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/json, application/problem+json',
      );
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (bearer != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(remaining());
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw ConnectionProtocolException(
          'redirect_refused',
          status: response.statusCode,
        );
      }
      final type = response.headers.contentType;
      final expected = response.statusCode < 400
          ? 'application/json'
          : 'application/problem+json';
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (type?.mimeType != expected ||
          (type?.charset != null && type!.charset!.toLowerCase() != 'utf-8') ||
          (encoding != null && encoding != 'identity')) {
        throw ConnectionProtocolException(
          'invalid_response',
          status: response.statusCode,
        );
      }
      const maxBody = 8 << 20;
      if (response.contentLength > maxBody) {
        throw const ConnectionProtocolException('response_too_large');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(remaining())) {
        if (buffer.length + chunk.length > maxBody) {
          throw const ConnectionProtocolException('response_too_large');
        }
        remaining();
        buffer.add(chunk);
      }
      final reply = decodeWireObject(utf8.decode(buffer.takeBytes()));
      if (response.statusCode != HttpStatus.ok) {
        final code = reply['code'];
        throw ConnectionProtocolException(
          code is String && _problemCode.hasMatch(code) ? code : 'http_error',
          status: response.statusCode,
        );
      }
      return reply;
    } on HandshakeException {
      throw const ConnectionProtocolException('tls_validation_failed');
    } on TlsException {
      throw const ConnectionProtocolException('tls_validation_failed');
    } on TimeoutException {
      throw const ConnectionProtocolException('request_timed_out');
    } on SocketException {
      throw const ConnectionProtocolException('server_unreachable');
    } on HttpException {
      throw const ConnectionProtocolException('invalid_response');
    } on FormatException {
      throw const ConnectionProtocolException('invalid_response');
    } finally {
      active?.abort();
      if (_injectedClient == null) client.close(force: true);
    }
  }
}
