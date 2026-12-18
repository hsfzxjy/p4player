import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';
import 'favorite_details_dialog.dart';
import 'server_connection/favorite_sync.dart';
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
    this.onOpenWebPage,
  });

  final List<VideoRecord> items;
  final ValueChanged<VideoRecord> onOpen;
  final ValueChanged<String> onRemove;
  final ServerConnection? server;
  final ValueChanged<RemoteFavorite>? onOpenRemote;
  final ValueChanged<Uri>? onOpenWebPage;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  String query = '';

  Future<void> _showDetails(VideoRecord card, {RemoteFavorite? result}) async {
    final server = widget.server;
    final id = serverVideoId(card.source);
    final selected = await showDialog<Uri>(
      context: context,
      builder: (_) => FavoriteDetailsDialog(
        video: card,
        remote: result,
        allowWebNavigation: widget.onOpenWebPage != null,
        loadRemote: result == null && server != null && id != null
            ? () => server.details(id)
            : null,
      ),
    );
    if (mounted && selected != null) widget.onOpenWebPage?.call(selected);
  }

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
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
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
              onDetails: _showDetails,
              onRemove: widget.server?.busy == true
                  ? null
                  : (video) => widget.onRemove(video.source),
            ),
          ),
      ],
    );
    final palette = AppPalette.of(context);
    final connected =
        widget.server?.connected == true && widget.onOpenRemote != null;
    return ColoredBox(
      color: palette.background,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 8, 14, 8),
              child: Text(
                'Favorites',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w600),
              ),
            ),
            const Divider(size: 1),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 920),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(bottom: 8),
                          child: Text(
                            'Saved videos',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Expanded(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: palette.surface,
                              border: Border.all(color: palette.separator),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: connected
                                ? ServerSearchPanel(
                                    connection: widget.server!,
                                    onOpen: widget.onOpenRemote!,
                                    onOpenLocal: widget.onOpen,
                                    onDetails: (card, result) =>
                                        _showDetails(card, result: result),
                                    localContent: local,
                                  )
                                : local,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
