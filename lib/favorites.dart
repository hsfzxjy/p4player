import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'browser_history.dart';
import 'video_details.dart';

class FavoriteStore extends ChangeNotifier {
  FavoriteStore(this._preferences) {
    for (final raw in _preferences.getStringList('favorites') ?? <String>[]) {
      try {
        final value = jsonDecode(raw);
        if (value is List &&
            value.length >= 2 &&
            value[0] is String &&
            value[1] is String) {
          final source = value[0] as String;
          _items[source] = VideoRecord(
            source,
            value[1] as String,
            page: value.length > 2 && value[2] is String
                ? browserAddress(value[2] as String)
                : null,
          );
        } else if (value is Map &&
            value['source'] is String &&
            value['title'] is String) {
          final source = value['source'] as String;
          _items[source] = VideoRecord(
            source,
            value['title'] as String,
            page: value['page'] is String
                ? browserAddress(value['page'] as String)
                : null,
            details: VideoDetails.decode(value['details']),
            mediaVerified: value['mediaVerified'] == true,
            isPrivate: value['isPrivate'] == true,
            thumbnailFile: value['thumbnailFile'] is String
                ? value['thumbnailFile'] as String
                : null,
          );
        }
      } on FormatException {
        continue;
      }
    }
  }

  final SharedPreferences _preferences;
  final Map<String, VideoRecord> _items = {};
  List<VideoRecord> get items =>
      _items.values.where((v) => !v.isPrivate).toList(growable: false);
  List<VideoRecord> get privateItems =>
      _items.values.where((v) => v.isPrivate).toList(growable: false);
  List<VideoRecord> get allItems => _items.values.toList(growable: false);
  bool contains(String? source) => _items[source]?.isPrivate == false;
  bool isPrivateFavorite(String source) => _items[source]?.isPrivate == true;

  void setPrivate(String source, bool isPrivate) =>
      setPrivateAll([source], isPrivate);

  void setPrivateAll(Iterable<String> sources, bool isPrivate) {
    var changed = false;
    for (final source in sources) {
      final current = _items[source];
      if (current == null || current.isPrivate == isPrivate) continue;
      _items[source] = current.withPrivacy(isPrivate);
      changed = true;
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  void add(VideoRecord video) {
    _items[video.source] = _items[video.source]?.isPrivate == true
        ? video.withPrivacy(true)
        : video;
    _save();
    notifyListeners();
  }

  void completeThumbnail(VideoRecord video, String file) {
    if (!identical(_items[video.source], video)) {
      unawaited(_deleteThumbnail(file));
      return;
    }
    add(
      VideoRecord(
        video.source,
        video.title,
        page: video.page,
        details: video.details,
        mediaVerified: video.mediaVerified,
        isPrivate: video.isPrivate,
        thumbnailFile: file,
      ),
    );
  }

  void remove(String source) => removeAll([source]);

  void removeAll(Iterable<String> sources) {
    var changed = false;
    for (final source in sources) {
      final removed = _items.remove(source);
      if (removed == null) continue;
      changed = true;
      final path = removed.thumbnailFile;
      if (path != null) unawaited(_deleteThumbnail(path));
    }
    if (!changed) return;
    _save();
    notifyListeners();
  }

  Future<void> _deleteThumbnail(String path) async {
    try {
      final support = await getApplicationSupportDirectory();
      final thumbnail = File(path).absolute;
      final folder = Directory(
        '${support.path}${Platform.pathSeparator}video-thumbnails',
      );
      if (thumbnail.parent.path == folder.path &&
          RegExp(r'^p4p-[0-9]+-[0-9]+\.png$')
              .hasMatch(thumbnail.uri.pathSegments.last)) {
        await thumbnail.delete();
      }
    } catch (_) {
      // Removing an entry should not depend on its thumbnail file.
    }
  }

  Future<String?> saveThumbnail(Uint8List png) async {
    try {
      final support = await getApplicationSupportDirectory();
      final folder = await Directory(
        '${support.path}${Platform.pathSeparator}video-thumbnails',
      ).create(recursive: true);
      final file = File(
        '${folder.path}${Platform.pathSeparator}p4p-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}.png',
      );
      await file.writeAsBytes(png);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  void _save() {
    unawaited(
      _preferences.setStringList('favorites', [
        for (final item in _items.values)
          jsonEncode({
            'source': item.source,
            'title': item.title,
            'page': item.page?.toString(),
            'details': item.details.encode(),
            if (item.mediaVerified) 'mediaVerified': true,
            if (item.isPrivate) 'isPrivate': true,
            'thumbnailFile': item.thumbnailFile,
          }),
      ]),
    );
  }
}
