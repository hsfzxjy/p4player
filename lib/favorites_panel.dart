import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart' as m;

import 'player_chrome.dart';
import 'app_theme.dart';

class FavoritesPanel extends StatelessWidget {
  const FavoritesPanel({
    super.key,
    required this.items,
    required this.opening,
    required this.onOpen,
    required this.onRemove,
  });
  final Map<String, String> items;
  final bool opening;
  final void Function(String, String) onOpen;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AppPalette.of(context).surface,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 14, 12, 12),
          child: Text(
            'Favorites',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              'Star a video to keep it here.',
              style: TextStyle(color: AppPalette.of(context).muted),
            ),
          ),
        Expanded(
          child: ListView(
            children: [
              for (final item in items.entries)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Button(
                          onPressed: opening
                              ? null
                              : () => onOpen(item.key, item.value),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              item.value,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                      actionIcon(
                        m.Icons.close,
                        'Remove favorite',
                        () => onRemove(item.key),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
