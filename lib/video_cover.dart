import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'video_details.dart';

class VideoThumbnail extends StatelessWidget {
  const VideoThumbnail({super.key, required this.video});
  final VideoRecord video;

  @override
  Widget build(BuildContext context) {
    final placeholder = Center(
      child: Icon(
        system.FluentIcons.video_clip_20_regular,
        color: AppPalette.of(context).muted,
        size: 30,
      ),
    );
    if (video.thumbnailFile case final path?) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        width: double.infinity,
        cacheWidth: 480,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    if (video.details.thumbnail case final uri?) {
      return Image.network(
        uri.toString(),
        fit: BoxFit.cover,
        width: double.infinity,
        cacheWidth: 480,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    return placeholder;
  }
}
