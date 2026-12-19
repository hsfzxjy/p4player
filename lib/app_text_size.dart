import 'package:flutter/widgets.dart';

import 'app_typography.dart';

class AppTextSize extends StatelessWidget {
  const AppTextSize({super.key, required this.child, this.compact = true});

  final Widget child;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (AppType.windows) return child;
    final media = MediaQuery.of(context);
    final current = media.textScaler;
    final system = current is _CompactTextScaler ? current.system : current;
    return MediaQuery(
      data: media.copyWith(
        textScaler: compact ? _CompactTextScaler(system) : system,
      ),
      child: child,
    );
  }
}

class _CompactTextScaler extends TextScaler {
  const _CompactTextScaler(this.system);

  static const factor = 0.92;
  final TextScaler system;

  // Apply app density before accessibility scaling, including nonlinear scales.
  @override
  double scale(double fontSize) => system.scale(fontSize * factor);

  @override
  double get textScaleFactor => scale(14) / 14;

  @override
  bool operator ==(Object other) =>
      other is _CompactTextScaler && other.system == system;

  @override
  int get hashCode => system.hashCode;
}
