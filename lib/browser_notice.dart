import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'app_typography.dart';

class BrowserNotice extends StatelessWidget {
  const BrowserNotice({
    super.key,
    required this.message,
    this.isError = false,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final foreground = isError
        ? palette.error
        : FluentTheme.of(context).typography.body?.color;
    return Align(
      alignment: Alignment.topLeft,
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                key: const ValueKey('browser-notice-background'),
                decoration: BoxDecoration(
                  color: palette.surface.withValues(alpha: 0.88),
                  borderRadius: const BorderRadius.all(Radius.circular(4)),
                ),
              ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        message,
                        style: AppType.caption.copyWith(color: foreground),
                      ),
                    ),
                  ),
                ),
              ),
              if (onAction != null)
                SizedBox(
                  width: 28,
                  height: 28,
                  child: IconButton(
                    key: ValueKey(
                      isError
                          ? 'dismiss-browser-notice'
                          : 'cancel-browser-opening',
                    ),
                    style: const ButtonStyle(
                      padding: WidgetStatePropertyAll(EdgeInsets.zero),
                    ),
                    icon: Icon(
                      system.FluentIcons.dismiss_16_regular,
                      size: 14,
                      color: foreground,
                      semanticLabel: actionLabel,
                    ),
                    onPressed: onAction,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
