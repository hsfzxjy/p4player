import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'browser_history.dart';
import 'player_chrome.dart';
import 'video_details.dart';
import 'video_cover.dart';

class FavoriteTile extends StatefulWidget {
  const FavoriteTile({
    super.key,
    required this.video,
    required this.onOpen,
    this.onDetails,
    this.onMove,
    this.isPrivate = false,
    this.onOpenSource,
    this.onRemove,
    required this.compact,
  });

  final VideoRecord video;
  final bool compact;
  final VoidCallback onOpen;
  final VoidCallback? onDetails, onMove;
  final bool isPrivate;
  final VoidCallback? onOpenSource, onRemove;

  static double titleSize(bool compact) => compact ? 14 : 17;
  static double sourceSize(bool compact) => compact ? 12 : 14;

  @override
  State<FavoriteTile> createState() => _FavoriteTileState();
}

class _FavoriteTileState extends State<FavoriteTile> {
  final _actions = FlyoutController();

  @override
  void dispose() {
    _actions.dispose();
    super.dispose();
  }

  Future<void> _showActions() async {
    if (_actions.isOpen) return;
    final selected = await _actions.showFlyout<VoidCallback>(
      placementMode: FlyoutPlacementMode.bottomRight,
      builder: (context) {
        MenuFlyoutItem item(IconData icon, String label, VoidCallback action) =>
            MenuFlyoutItem(
              leading: Icon(icon),
              text: Text(label),
              closeAfterClick: false,
              onPressed: () => Navigator.pop(context, action),
            );
        return MenuFlyout(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: AppPalette.of(context).separator),
          ),
          items: [
            if (widget.onDetails case final details?)
              item(
                system.FluentIcons.info_20_regular,
                'Video details',
                details,
              ),
            if (widget.onMove case final move?)
              item(
                system.FluentIcons.folder_20_regular,
                widget.isPrivate
                    ? 'Move to Favorites'
                    : 'Move to Private favorites',
                move,
              ),
            if (widget.onOpenSource case final open?)
              item(system.FluentIcons.open_20_regular, 'Open source', open),
            if (widget.onRemove case final remove?)
              item(
                system.FluentIcons.delete_20_regular,
                'Remove from favorites',
                remove,
              ),
          ],
        );
      },
    );
    if (mounted) selected?.call();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final video = widget.video;
    final compact = widget.compact;
    final sourceUri = Uri.tryParse(video.source);
    final domain = video.page?.host ?? browserAddress(video.source)?.host;
    final source = switch (sourceUri?.scheme) {
      'file' => 'Local file',
      'p4p' => domain ?? 'Server library',
      _ => domain ?? 'Video',
    };
    return Stack(
      children: [
        Positioned.fill(
          child: Semantics(
            button: true,
            child: HoverButton(
              onPressed: widget.onOpen,
              cursor: SystemMouseCursors.click,
              builder: (context, states) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: ColoredBox(
                        color: palette.chrome,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            VideoThumbnail(video: video),
                            if (video.details.duration case final duration?)
                              Positioned(
                                bottom: 6,
                                right: 6,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: const Color(0xd9192432),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      clockText(duration),
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Colors.white,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(top: 8, end: 36),
                    child: Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        height: 1.22,
                        fontSize: FavoriteTile.titleSize(compact),
                        fontWeight: FontWeight.w600,
                        color: states.isHovered ? palette.accent : null,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 36),
                    child: Text(
                      source,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        height: 1.2,
                        fontSize: FavoriteTile.sourceSize(compact),
                        color: palette.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: LayoutBuilder(
            builder: (_, size) => Stack(
              children: [
                PositionedDirectional(
                  top: size.maxWidth * 9 / 16 + 1,
                  end: 0,
                  child: FlyoutTarget(
                    controller: _actions,
                    child: AppTooltip(
                      message: 'Video actions',
                      child: IconButton(
                        onPressed: _showActions,
                        icon: const SizedBox(
                          width: 22,
                          height: 22,
                          child: Icon(
                            system.FluentIcons.more_horizontal_20_regular,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
