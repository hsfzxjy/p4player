import 'package:fluent_ui/fluent_ui.dart';

class AppMotion extends StatelessWidget {
  const AppMotion({super.key, required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final disabled = !enabled || media.disableAnimations;
    final theme = FluentTheme.of(context);
    return FluentTheme(
      data: disabled
          ? theme.copyWith(
              fasterAnimationDuration: Duration.zero,
              fastAnimationDuration: Duration.zero,
              mediumAnimationDuration: Duration.zero,
              slowAnimationDuration: Duration.zero,
            )
          : theme,
      child: MediaQuery(
        data: media.copyWith(disableAnimations: disabled),
        child: child,
      ),
    );
  }
}
