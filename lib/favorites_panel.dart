import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';
import 'video_card_grid.dart';
import 'video_details.dart';
import 'server_connection/server_connection.dart';
import 'server_connection/favorite_search.dart';
import 'server_connection/server_search_panel.dart';
import 'server_connection/sync_records.dart';

class FavoritesPanel extends StatefulWidget {
  const FavoritesPanel({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onRemove,
    this.server,
    this.onOpenRemote,
  });

  final List<VideoRecord> items;
  final ValueChanged<VideoRecord> onOpen;
  final ValueChanged<String> onRemove;
  final ServerConnection? server;
  final ValueChanged<RemoteFavorite>? onOpenRemote;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    List<VideoRecord> list;
    String? invalidQuery;
    try {
      list = matchingFavorites(widget.items.reversed, query);
    } on FormatException catch (error) {
      list = [];
      invalidQuery = error.message.toString();
    }
    final local = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextBox(
              placeholder: 'Search titles and context',
              onChanged: (value) => setState(() => query = value),
            ),
          ),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
            child: Text(
              invalidQuery ??
                  (widget.items.isEmpty
                      ? 'Star a video to keep it here.'
                      : 'No matching videos.'),
              style: TextStyle(color: AppPalette.of(context).muted),
            ),
          )
        else
          Expanded(
            child: VideoCardGrid(
              key: ValueKey(query),
              items: list,
              onOpen: widget.onOpen,
              onRemove: widget.server?.busy == true
                  ? null
                  : (video) => widget.onRemove(video.source),
            ),
          ),
      ],
    );
    return ColoredBox(
      color: AppPalette.of(context).surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 12, 12),
            child: Text(
              'Favorites',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child:
                widget.server?.connected == true && widget.onOpenRemote != null
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: ServerSearchPanel(
                      connection: widget.server!,
                      onOpen: widget.onOpenRemote!,
                      onOpenLocal: widget.onOpen,
                      localContent: local,
                    ),
                  )
                : local,
          ),
        ],
      ),
    );
  }
}
