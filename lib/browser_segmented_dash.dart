import 'dart:convert';
import 'dart:io';

class BrowserSegmentedDash {
  const BrowserSegmentedDash._(this.duration, this._video, this._audio);

  final String duration;
  final _DashProjectionTrack _video;
  final _DashProjectionTrack? _audio;

  static BrowserSegmentedDash? decode(Object? value, Uri original) {
    if (value is! Map || original.scheme != 'https') return null;
    final duration = value['duration'];
    if (duration is! String ||
        duration.length > 32 ||
        !RegExp(r'^PT(?=\d)(?:\d+H)?(?:\d+M)?(?:\d+(?:\.\d+)?S)?$')
            .hasMatch(duration)) {
      return null;
    }
    final video = _DashProjectionTrack.decode(
      value['video'],
      original,
      video: true,
    );
    final rawAudio = value['audio'];
    final audio = rawAudio == null
        ? null
        : _DashProjectionTrack.decode(rawAudio, original, video: false);
    if (video == null || (rawAudio != null && audio == null)) return null;
    return BrowserSegmentedDash._(duration, video, audio);
  }

  String get manifest =>
      '''
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" profiles="urn:mpeg:dash:profile:isoff-live:2011" mediaPresentationDuration="$duration" minBufferTime="PT2S">
  <Period>
    ${_video.adaptation('video')}
    ${_audio?.adaptation('audio') ?? ''}
  </Period>
</MPD>
''';

  Future<File> write() async {
    final directory = await Directory.systemTemp.createTemp('p4player-dash-');
    final file = File.fromUri(directory.uri.resolve('source.mpd'));
    try {
      return await file.writeAsString(manifest);
    } catch (_) {
      await remove(file);
      rethrow;
    }
  }

  static Future<void> remove(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // It may not have been created, or may still be closing in the decoder.
    }
    try {
      await file.parent.delete();
    } on FileSystemException {
      // Never remove anything other than our own now-empty temporary directory.
    }
  }
}

class _DashProjectionTrack {
  const _DashProjectionTrack({
    required this.mime,
    required this.codec,
    required this.media,
    required this.init,
    required this.bandwidth,
    required this.width,
    required this.height,
    required this.timescale,
    required this.duration,
    required this.first,
  });

  final String mime, codec, media, init;
  final int bandwidth, width, height, timescale, duration, first;

  static _DashProjectionTrack? decode(
    Object? raw,
    Uri original, {
    required bool video,
  }) {
    if (raw is! Map) return null;
    final mime = raw['mime'];
    if (video ? mime != 'video/mp4' : mime != 'audio/mp4') {
      return null;
    }
    final codec = raw['codec'];
    if (codec is! String ||
        !RegExp(r'^[a-z0-9][a-z0-9.-]{0,80}$').hasMatch(codec)) {
      return null;
    }

    final number = RegExp(r'\$Number(?:%0[1-9]d)?\$');
    String? url(Object? raw, {required bool numbered}) {
      if (raw is! String ||
          raw.length > 2048 ||
          !raw.startsWith('${original.origin}/') ||
          raw.codeUnits.any((code) => code < 33 || code > 126)) {
        return null;
      }
      final matches = number.allMatches(raw);
      if (matches.length != (numbered ? 1 : 0)) return null;
      final resolved = raw.replaceAll(number, '1');
      final uri = Uri.tryParse(resolved);
      if (resolved.contains(r'$') ||
          uri == null ||
          uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.origin != original.origin ||
          uri.hasQuery ||
          uri.hasFragment ||
          !uri.hasAbsolutePath) {
        return null;
      }
      return const HtmlEscape(HtmlEscapeMode.attribute).convert(raw);
    }

    int? bounded(String key, {int min = 1, int max = 2147483647}) {
      final value = raw[key];
      return value is int && value >= min && value <= max ? value : null;
    }

    final media = url(raw['media'], numbered: true);
    final init = url(raw['init'], numbered: false);
    final bandwidth = bounded('bandwidth');
    final timescale = bounded('timescale');
    final duration = bounded('duration');
    final first = bounded('first', min: 0);
    final width = bounded('width', min: video ? 1 : 0, max: 16384);
    final height = bounded('height', min: video ? 1 : 0, max: 16384);
    if (media == null ||
        init == null ||
        bandwidth == null ||
        timescale == null ||
        duration == null ||
        first == null ||
        height == null ||
        width == null) {
      return null;
    }
    return _DashProjectionTrack(
      mime: mime as String,
      codec: codec,
      media: media,
      init: init,
      bandwidth: bandwidth,
      width: width,
      height: height,
      timescale: timescale,
      duration: duration,
      first: first,
    );
  }

  String adaptation(String kind) {
    final dimensions = kind == 'video'
        ? ' width="$width" height="$height"'
        : '';
    return '''
<AdaptationSet contentType="$kind" mimeType="$mime">
  <SegmentTemplate timescale="$timescale" duration="$duration" startNumber="$first" initialization="$init" media="$media"/>
  <Representation id="$kind" bandwidth="$bandwidth" codecs="$codec"$dimensions/>
</AdaptationSet>''';
  }
}
