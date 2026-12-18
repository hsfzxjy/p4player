import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';

import 'video_card_grid.dart';
import 'video_details.dart';
import 'web_video_resolver.dart';

class WebVideoPicker extends StatelessWidget {
  const WebVideoPicker({
    super.key,
    required this.videos,
    this.details = const [],
  });

  final List<WebVideo> videos;
  final List<VideoDetails> details;

  @override
  Widget build(BuildContext context) {
    final entries = <VideoRecord, WebVideo>{
      for (final (index, video) in videos.indexed)
        VideoRecord(
          video.uri.toString(),
          '${index + 1}. ${index < details.length ? details[index].title ?? video.label : video.label}',
          page: video.page,
          details: index < details.length
              ? details[index]
              : const VideoDetails(),
        ): video,
    };
    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 600),
      title: Text('Videos found (${videos.length})'),
      content: SizedBox(
        width: 540,
        height: math.min(380, MediaQuery.sizeOf(context).height * .55),
        child: VideoCardGrid(
          items: entries.keys.toList(growable: false),
          onOpen: (record) => Navigator.of(context).pop(entries[record]),
        ),
      ),
      actions: [
        Button(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
