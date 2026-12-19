import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'app_typography.dart';
import 'player_chrome.dart';
import 'video_details.dart';

class FavoriteSelectionBar extends StatelessWidget {
  const FavoriteSelectionBar({
    super.key,
    required this.selected,
    required this.available,
    required this.onSelectAll,
    required this.onClear,
    required this.onRemove,
    required this.onMove,
    required this.isPrivate,
  });

  final int selected, available;
  final VoidCallback? onSelectAll, onClear, onRemove, onMove;
  final bool isPrivate;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: AppPalette.of(context).surface,
      border: Border(
        bottom: BorderSide(color: AppPalette.of(context).separator),
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      child: Wrap(
        spacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _managementIcon(
            icon: system.FluentIcons.checkbox_checked_20_regular,
            description: 'Select all matching favorites',
            onPressed: available == 0 ? null : onSelectAll,
          ),
          Text('$selected selected', style: AppType.label),
          _managementIcon(
            icon: system.FluentIcons.dismiss_20_regular,
            description: 'Clear selection',
            onPressed: onClear,
          ),
          _managementIcon(
            icon: isPrivate
                ? system.FluentIcons.lock_open_20_regular
                : system.FluentIcons.lock_closed_20_regular,
            description: isPrivate
                ? 'Move selected to Favorites'
                : 'Move selected to Private favorites',
            onPressed: onMove,
          ),
          _managementIcon(
            icon: system.FluentIcons.delete_20_regular,
            description: 'Remove selected favorites',
            onPressed: onRemove,
          ),
        ],
      ),
    ),
  );
}

class FavoriteManagementRow extends StatelessWidget {
  const FavoriteManagementRow({
    super.key,
    required this.video,
    required this.selected,
    required this.onSelect,
    required this.onPlay,
    required this.onDetails,
  });

  final VideoRecord video;
  final bool selected;
  final ValueChanged<bool?>? onSelect;
  final VoidCallback onPlay, onDetails;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final source = video.page?.host;
    final duration = video.details.duration;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected ? palette.addressFocused : null,
        border: Border(bottom: BorderSide(color: palette.separator)),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: AppType.windows ? 40 : 48),
        child: Row(
          children: [
            SizedBox(
              width: AppType.windows ? 40 : 48,
              child: Center(
                child: Semantics(
                  label: 'Select ${video.title}',
                  child: Checkbox(checked: selected, onChanged: onSelect),
                ),
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onSelect == null ? null : () => onSelect!(!selected),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        video.title,
                        style: AppType.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (source != null && source.isNotEmpty)
                        Text(
                          source,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.favoriteSource(true)
                              .copyWith(color: palette.muted),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (duration != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 56),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6, end: 4),
                  child: Text(
                    clockText(duration),
                    style: AppType.favoriteSource(true)
                        .copyWith(color: palette.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            _managementIcon(
              icon: system.FluentIcons.play_20_regular,
              description: 'Play video',
              onPressed: onPlay,
            ),
            _managementIcon(
              icon: system.FluentIcons.info_20_regular,
              description: 'Video details',
              onPressed: onDetails,
            ),
          ],
        ),
      ),
    );
  }
}

Widget _managementIcon({
  required IconData icon,
  required String description,
  required VoidCallback? onPressed,
}) => AppTooltip(
  message: description,
  child: SizedBox.square(
    dimension: AppType.windows ? 32 : 44,
    child: IconButton(onPressed: onPressed, icon: Icon(icon, size: 18)),
  ),
);
