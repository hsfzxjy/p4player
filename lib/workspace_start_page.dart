import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';

class WorkspaceStartPage extends StatelessWidget {
  const WorkspaceStartPage({
    super.key,
    required this.onOpenFile,
    required this.onEnterAddress,
    required this.onFavorites,
    required this.onSettings,
  });

  final VoidCallback onOpenFile, onEnterAddress, onFavorites, onSettings;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const margin = 16.0;
      const gap = 12.0;
      final side = ((constraints.maxWidth - margin * 2 - gap) / 2).clamp(
        0.0,
        128.0,
      );
      final accent = AppPalette.of(context).accent;

      Widget tile(String label, IconData icon, VoidCallback action) =>
          SizedBox.square(
            dimension: side,
            child: Button(
              onPressed: action,
              style: const ButtonStyle(
                padding: WidgetStatePropertyAll(EdgeInsets.all(8)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 28, color: accent),
                  const SizedBox(height: 8),
                  Flexible(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          );

      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(margin),
          child: SizedBox(
            width: side * 2 + gap,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    tile(
                      'Open file',
                      system.FluentIcons.folder_open_28_regular,
                      onOpenFile,
                    ),
                    const SizedBox(width: gap),
                    tile(
                      'Enter address',
                      system.FluentIcons.globe_28_regular,
                      onEnterAddress,
                    ),
                  ],
                ),
                const SizedBox(height: gap),
                Row(
                  children: [
                    tile(
                      'Favorites',
                      system.FluentIcons.star_28_regular,
                      onFavorites,
                    ),
                    const SizedBox(width: gap),
                    tile(
                      'Settings',
                      system.FluentIcons.settings_28_regular,
                      onSettings,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
