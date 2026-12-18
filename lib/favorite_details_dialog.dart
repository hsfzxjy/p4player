import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'browser_history.dart';
import 'player_chrome.dart';
import 'server_connection/favorite_sync.dart';
import 'server_connection/sync_records.dart';
import 'video_details.dart';

class FavoriteDetailsDialog extends StatefulWidget {
  const FavoriteDetailsDialog({
    super.key,
    required this.video,
    required this.allowWebNavigation,
    this.remote,
    this.loadRemote,
  });

  final VideoRecord video;
  final bool allowWebNavigation;
  final RemoteFavorite? remote;
  final Future<RemoteFavorite?> Function()? loadRemote;

  @override
  State<FavoriteDetailsDialog> createState() => _FavoriteDetailsDialogState();
}

class _FavoriteDetailsDialogState extends State<FavoriteDetailsDialog> {
  late final Future<RemoteFavorite?>? _remote = widget.loadRemote?.call();

  @override
  Widget build(BuildContext context) => ContentDialog(
    constraints: const BoxConstraints(maxWidth: 500, maxHeight: 600),
    title: const Text('Video details'),
    content: SizedBox(
      width: double.infinity,
      child: SingleChildScrollView(
        primary: false,
        child: FutureBuilder<RemoteFavorite?>(
          future: _remote,
          initialData: widget.remote,
          builder: (context, snapshot) => _buildFields(context, snapshot),
        ),
      ),
    ),
    actions: [
      Button(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );

  Widget _buildFields(
    BuildContext context,
    AsyncSnapshot<RemoteFavorite?> snapshot,
  ) {
    final remote = snapshot.data;
    final video = widget.video;
    final details = remote?.details ?? video.details;
    final links = <Uri, String>{};
    void addLink(Uri? uri, String label) {
      final address = uri == null ? null : browserAddress(uri.toString());
      if (address != null) links.putIfAbsent(address, () => label);
    }

    addLink(remote?.page ?? video.page, 'Source page');
    if (remote != null) {
      for (final source in remote.playbackSources) {
        addLink(source.uri, source.isPage ? 'Playback page' : 'Video URL');
      }
    } else {
      addLink(browserAddress(video.source), 'Video URL');
    }

    final width = details.width;
    final height = details.height;
    final duration = details.duration;
    final location = Uri.tryParse(video.source);
    final muted = AppPalette.of(context).muted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          remote?.title ?? video.title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        if (width != null && height != null || duration != null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 16,
            runSpacing: 6,
            children: [
              if (width != null && height != null)
                Text('Resolution: $width×$height'),
              if (duration != null) Text('Duration: ${clockText(duration)}'),
            ],
          ),
        ],
        for (final entry in links.entries) ...[
          const SizedBox(height: 14),
          Text(entry.value, style: TextStyle(color: muted)),
          if (widget.allowWebNavigation)
            HyperlinkButton(
              onPressed: () => Navigator.pop(context, entry.key),
              style: const ButtonStyle(
                padding: WidgetStatePropertyAll(
                  EdgeInsets.symmetric(vertical: 6),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.key.toString(),
                      style: const TextStyle(
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(system.FluentIcons.open_16_regular, size: 16),
                ],
              ),
            )
          else
            SelectableText(entry.key.toString()),
        ],
        if (location?.scheme == 'file') ...[
          const SizedBox(height: 14),
          Text('Local file', style: TextStyle(color: muted)),
          SelectableText(video.source),
        ] else if (links.isEmpty && serverVideoId(video.source) != null) ...[
          const SizedBox(height: 14),
          Text(
            snapshot.connectionState == ConnectionState.waiting
                ? 'Loading video links…'
                : 'No web links are available.',
            style: TextStyle(color: muted),
          ),
        ],
        if (details.context.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Divider(size: 1),
          const SizedBox(height: 12),
          const Text('Context', style: TextStyle(fontWeight: FontWeight.w600)),
          for (final paragraph in details.context)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SelectableText(paragraph),
            ),
        ],
      ],
    );
  }
}
