import 'package:fluent_ui/fluent_ui.dart';

/// Hide sensitive route contents immediately on lock, even above the workspace.
class PrivateFavoriteRoute extends StatelessWidget {
  const PrivateFavoriteRoute({
    super.key,
    required this.access,
    required this.child,
  });

  final ValueNotifier<bool>? access;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final guard = access;
    if (guard == null) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: guard,
      builder: (context, visible, _) {
        if (visible) return child;
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route?.isActive == true) route!.navigator?.removeRoute(route);
        });
        return const SizedBox.shrink();
      },
    );
  }
}
