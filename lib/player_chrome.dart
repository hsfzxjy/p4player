import 'package:fluent_ui/fluent_ui.dart';

import 'app_theme.dart';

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

String clockText(Duration value) {
  final seconds = (value.inSeconds % 60).toString().padLeft(2, '0');
  final minutes = (value.inMinutes % 60).toString().padLeft(2, '0');
  return value.inHours > 0
      ? '${value.inHours}:$minutes:$seconds'
      : '$minutes:$seconds';
}
