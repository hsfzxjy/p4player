import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';
import 'web_video_resolver.dart';

class WebVideoPicker extends StatelessWidget {
  const WebVideoPicker({super.key, required this.videos});

  final List<WebVideo> videos;

  @override
  Widget build(BuildContext context) => ContentDialog(
    constraints: const BoxConstraints(maxWidth: 380),
    style: const ContentDialogThemeData(
      padding: EdgeInsets.fromLTRB(10, 9, 10, 7),
      titlePadding: EdgeInsets.fromLTRB(5, 0, 5, 5),
      titleStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      bodyPadding: EdgeInsets.zero,
      actionsPadding: EdgeInsets.fromLTRB(10, 3, 10, 6),
    ),
    title: Text('Videos found (${videos.length})'),
    content: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: videos.length,
        separatorBuilder: (_, _) => const SizedBox(height: 2),
        itemBuilder: (context, index) {
          final video = videos[index];
          final format = video.format?.toUpperCase() ?? 'VIDEO';
          return IconButton(
            style: const ButtonStyle(
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              ),
              shape: WidgetStatePropertyAll(RoundedRectangleBorder()),
            ),
            onPressed: () => Navigator.of(context).pop(video),
            icon: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${index + 1}. ${video.label}',
                  style: const TextStyle(fontSize: 13),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$format · ${video.uri.host}${video.uri.path}',
                  style: TextStyle(
                    fontSize: 11,
                    color: AppPalette.of(context).muted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          );
        },
      ),
    ),
    actions: [
      Button(
        onPressed: () => Navigator.of(context).pop(),
        style: const ButtonStyle(
          padding: WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          ),
        ),
        child: const Text('Cancel', style: TextStyle(fontSize: 12)),
      ),
    ],
  );
}
