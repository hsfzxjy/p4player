import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'player_chrome.dart';

class FavoritePlaybackButton extends StatefulWidget {
  const FavoritePlaybackButton({
    super.key,
    required this.favorite,
    required this.onToggle,
    this.onSavePrivate,
  });

  final bool favorite;
  final VoidCallback onToggle;
  final VoidCallback? onSavePrivate;

  @override
  State<FavoritePlaybackButton> createState() => _FavoritePlaybackButtonState();
}

class _FavoritePlaybackButtonState extends State<FavoritePlaybackButton> {
  final _menu = FlyoutController();

  @override
  void dispose() {
    _menu.dispose();
    super.dispose();
  }

  Future<void> _showMenu() async {
    if (_menu.isOpen || widget.onSavePrivate == null) return;
    final selected = await _menu.showFlyout<bool>(
      placementMode: FlyoutPlacementMode.topRight,
      builder: (context) => MenuFlyout(
        items: [
          MenuFlyoutItem(
            leading: const Icon(system.FluentIcons.folder_20_regular),
            text: const Text('Save to Private favorites'),
            closeAfterClick: false,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (mounted && selected == true) widget.onSavePrivate?.call();
  }

  @override
  Widget build(BuildContext context) => FlyoutTarget(
    controller: _menu,
    child: GestureDetector(
      onLongPress: widget.onSavePrivate == null ? null : _showMenu,
      onSecondaryTapUp: widget.onSavePrivate == null
          ? null
          : (_) => _showMenu(),
      child: actionIcon(
        widget.favorite
            ? system.FluentIcons.star_checkmark_20_regular
            : system.FluentIcons.star_20_regular,
        'Toggle favorite',
        widget.onToggle,
      ),
    ),
  );
}
