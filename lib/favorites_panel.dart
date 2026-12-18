import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';
import 'video_card_grid.dart';
import 'video_details.dart';

class FavoritesPanel extends StatefulWidget {
  const FavoritesPanel({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onRemove,
  });

  final List<VideoRecord> items;
  final ValueChanged<VideoRecord> onOpen;
  final ValueChanged<String> onRemove;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final terms = query
        .toLowerCase()
        .trim()
        .split(RegExp(r'\s+'))
        .where((x) => x.isNotEmpty)
        .toList();
    final list = widget.items.reversed
        .where((video) => video.matches(terms))
        .toList(growable: false);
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
                widget.items.isEmpty
                    ? 'Star a video to keep it here.'
                    : 'No matching videos.',
                style: TextStyle(color: AppPalette.of(context).muted),
              ),
            )
          else
            Expanded(
              child: VideoCardGrid(
                key: ValueKey(query),
                items: list,
                onOpen: widget.onOpen,
                onRemove: (video) => widget.onRemove(video.source),
              ),
            ),
        ],
      ),
    );
  }
}
