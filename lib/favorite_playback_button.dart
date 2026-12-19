import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'player_chrome.dart';

class FavoritePlaybackButton extends StatelessWidget {
  const FavoritePlaybackButton({
    super.key,
    required this.favorite,
    required this.privateFavorite,
    required this.onToggle,
    this.onSavePrivate,
  });

  final bool favorite, privateFavorite;
  final VoidCallback onToggle;
  final VoidCallback? onSavePrivate;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      actionIcon(
        favorite
            ? system.FluentIcons.star_checkmark_20_regular
            : system.FluentIcons.star_20_regular,
        favorite ? 'Remove ordinary favorite' : 'Save to ordinary favorites',
        onToggle,
      ),
      AppTooltip(
        message: privateFavorite
            ? 'Saved to private favorites'
            : 'Save to private favorites',
        child: IconButton(
          onPressed: onSavePrivate,
          icon: SizedBox(
            width: 20,
            height: 20,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  privateFavorite
                      ? system.FluentIcons.star_checkmark_20_regular
                      : system.FluentIcons.star_20_regular,
                  size: 18,
                ),
                Positioned(
                  bottom: -1,
                  right: -2,
                  child: Icon(
                    system.FluentIcons.lock_closed_12_filled,
                    size: 10,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}
