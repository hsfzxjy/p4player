import 'dart:async';

import 'package:media_kit_video/media_kit_video.dart';

/// Metadata is not enough: keep the website active until the fresh, muted
/// replacement has produced a frame in its own decoder and renderer.
Future<bool> waitForBrowserVideo(
  VideoController video,
  Completer<bool> failure,
) => Future.any([
  video.waitUntilFirstFrameRendered.then((_) => true),
  failure.future,
]).timeout(const Duration(seconds: 15), onTimeout: () => false);
