import 'dart:convert';

typedef WireObject = Map<String, Object?>;

Never wireFailure(String reason) => throw FormatException(reason);

WireObject objectOf(Object? value) {
  if (value is! Map<String, Object?>) {
    wireFailure('Expected a protocol object');
  }
  return value;
}

List<Object?> arrayOf(Object? value) {
  if (value is! List<Object?>) wireFailure('Expected a protocol array');
  return value;
}

String stringOf(Object? value) {
  if (value is! String || value.isEmpty) wireFailure('Expected protocol text');
  return value;
}

void checkFields(
  WireObject value,
  Set<String> required, [
  Set<String> optional = const {},
]) {
  if (!required.every(value.containsKey) ||
      value.keys.any(
        (key) => !required.contains(key) && !optional.contains(key),
      )) {
    wireFailure('Unrecognized or missing signed protocol fields');
  }
}

WireObject without(WireObject value, Iterable<String> columns) =>
    Map.of(value)..removeWhere((key, _) => columns.contains(key));

final _idPattern = RegExp(r'^[A-Za-z0-9_-]+$');
final _digestPattern = RegExp(r'^sha256:[a-f0-9]{64}$');
final _counterPattern = RegExp(r'^(0|[1-9][0-9]{0,19})$');
bool validDigest(Object? value) =>
    value is String && _digestPattern.hasMatch(value);

BigInt counterOf(Object? value) {
  final raw = stringOf(value);
  if (!_counterPattern.hasMatch(raw)) {
    wireFailure('Noncanonical protocol counter');
  }
  final parsed = BigInt.parse(raw);
  if (parsed.toString() != raw) wireFailure('Noncanonical protocol counter');
  if (parsed >= (BigInt.one << 64)) {
    wireFailure('Protocol counter out of range');
  }
  return parsed;
}

void identifierOf(Object? value) {
  final text = stringOf(value);
  if (utf8.encode(text).length > 128 ||
      text.trim() != text ||
      text.contains('\x00')) {
    wireFailure('Invalid protocol identifier');
  }
}

String encode64(List<int> data) => base64UrlEncode(data).replaceAll('=', '');

List<int> decode64(Object? value, int expectedLength) {
  final text = stringOf(value);
  if (!_idPattern.hasMatch(text)) wireFailure('Invalid protocol base64url');
  final bytes = base64Url.decode(base64Url.normalize(text));
  if (bytes.length != expectedLength || encode64(bytes) != text) {
    wireFailure('Noncanonical protocol base64url');
  }
  return bytes;
}

void checkUnicode(String value) {
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final a = units[i];
    if (a >= 0xdc00 && a <= 0xdfff) wireFailure('Unpaired UTF-16 surrogate');
    if (a >= 0xd800 && a <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        wireFailure('Unpaired UTF-16 surrogate');
      }
    }
  }
}

/// JCS for the v1 signed schema's JSON subset. Its numeric values are safe
/// integers; counters with a larger range are canonical decimal strings.
String canonicalJson(Object? value) {
  if (value == null || value is bool) return jsonEncode(value);
  if (value is int && value.abs() <= 9007199254740991) {
    return value.toString();
  }
  if (value is String) {
    checkUnicode(value);
    return jsonEncode(value);
  }
  if (value is List<Object?>) {
    return '[${value.map(canonicalJson).join(',')}]';
  }
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return '{${keys.map((key) => '${canonicalJson(key)}:${canonicalJson(value[key])}').join(',')}}';
  }
  wireFailure('Unsupported signed JSON type');
}

/// Reject duplicate decoded names and invalid Unicode instead of allowing
/// Dart JSON decoding to overwrite earlier values.
WireObject decodeWireObject(String source) =>
    objectOf(_WireReader(source).read());

class _WireReader {
  _WireReader(this.source);

  final String source;
  int position = 0;

  Object? read() {
    final value = _value(0);
    _space();
    if (position != source.length) wireFailure('Unexpected trailing JSON');
    return value;
  }

  int get _next => position < source.length ? source.codeUnitAt(position) : -1;

  void _space() {
    while (_next == 32 || _next == 9 || _next == 10 || _next == 13) {
      position++;
    }
  }

  bool _eat(int unit) {
    _space();
    if (_next != unit) return false;
    position++;
    return true;
  }

  String _string() {
    _space();
    if (_next != 34) wireFailure('Missing JSON string');
    final start = position++;
    while (position < source.length) {
      final ch = source.codeUnitAt(position++);
      if (ch == 92) {
        if (position >= source.length) wireFailure('Incomplete JSON escape');
        position++;
      } else if (ch == 34) {
        final value = jsonDecode(source.substring(start, position)) as String;
        checkUnicode(value);
        return value;
      }
    }
    wireFailure('Unterminated JSON string');
  }

  Object? _value(int depth) {
    if (depth > 64) wireFailure('JSON nesting limit');
    _space();
    if (_eat(123)) {
      final result = <String, Object?>{};
      if (_eat(125)) return result;
      do {
        final key = _string();
        if (result.containsKey(key)) wireFailure('Duplicate JSON name');
        if (!_eat(58)) wireFailure('Missing JSON separator');
        result[key] = _value(depth + 1);
      } while (_eat(44));
      if (!_eat(125)) wireFailure('Unterminated JSON object');
      return result;
    }
    if (_eat(91)) {
      final result = <Object?>[];
      if (_eat(93)) return result;
      do {
        result.add(_value(depth + 1));
      } while (_eat(44));
      if (!_eat(93)) wireFailure('Unterminated JSON array');
      return result;
    }
    if (_next == 34) return _string();
    final start = position;
    while (_next >= 0 && !{32, 9, 10, 13, 44, 93, 125}.contains(_next)) {
      position++;
    }
    if (position == start) wireFailure('Missing JSON value');
    final value = jsonDecode(source.substring(start, position)) as Object?;
    if (value is double && !value.isFinite) {
      wireFailure('Nonfinite JSON number');
    }
    return value;
  }
}
