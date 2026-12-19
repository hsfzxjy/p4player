import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'app_typography.dart';

class AppTooltip extends StatelessWidget {
  const AppTooltip({super.key, required this.message, required this.child});

  final String message;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!MediaQuery.disableAnimationsOf(context)) {
      return Tooltip(message: message, child: child);
    }
    return RawTooltip(
      semanticsTooltip: message,
      animationStyle: AnimationStyle.noAnimation,
      tooltipBuilder: (_, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: AppPalette.of(context).surface,
          border: Border.all(color: AppPalette.of(context).separator),
          borderRadius: BorderRadius.circular(0),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Text(message),
        ),
      ),
      child: child,
    );
  }
}

Widget actionIcon(IconData icon, String label, VoidCallback onPressed) =>
    AppTooltip(
      message: label,
      child: IconButton(onPressed: onPressed, icon: Icon(icon, size: 20)),
    );

class FullscreenPlaybackBar extends StatelessWidget {
  const FullscreenPlaybackBar({
    super.key,
    required this.title,
    required this.onBack,
  });

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xe6000000), Color(0x00000000)],
      ),
    ),
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Row(
          children: [
            AppTooltip(
              message: 'Exit fullscreen',
              child: SizedBox.square(
                dimension: 48,
                child: IconButton(
                  onPressed: onBack,
                  icon: const Icon(system.FluentIcons.arrow_left_24_regular),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: AppType.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

String clockText(Duration value) {
  final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
  final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
  return value.inHours > 0
      ? '${value.inHours}:$minutes:$seconds'
      : '$minutes:$seconds';
}
