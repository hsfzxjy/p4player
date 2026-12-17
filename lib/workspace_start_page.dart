import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart' as m;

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
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            m.Icons.play_circle_outline,
            color: AppPalette.of(context).accent,
            size: 52,
          ),
          const SizedBox(height: 10),
          const Text(
            'p4player',
            style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            'Open a video or browse to a page.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppPalette.of(context).muted),
          ),
          const SizedBox(height: 22),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton(
                onPressed: onOpenFile,
                child: const Text('Open file'),
              ),
              Button(
                onPressed: onEnterAddress,
                child: const Text('Enter address'),
              ),
              Button(onPressed: onFavorites, child: const Text('Favorites')),
              Button(onPressed: onSettings, child: const Text('Settings')),
            ],
          ),
        ],
      ),
    ),
  );
}
