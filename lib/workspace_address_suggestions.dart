import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';

import 'address_history_match.dart';
import 'app_theme.dart';
import 'app_typography.dart';

class WorkspaceAddressSuggestions extends StatelessWidget {
  const WorkspaceAddressSuggestions({
    super.key,
    required this.suggestions,
    required this.selected,
    required this.mobile,
    required this.maxHeight,
    required this.contentPadding,
    required this.onSelect,
  });

  final List<AddressSuggestion> suggestions;
  final int selected;
  final bool mobile;
  final double maxHeight;
  final EdgeInsets contentPadding;
  final ValueChanged<AddressSuggestion> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final rowHeight = mobile
        ? 40.0
        : math.max(
            34.0,
            AppType.lineExtent(
                  MediaQuery.textScalerOf(context),
                  AppType.desktopLabel,
                ) +
                10,
          );
    final radius = BorderRadius.circular(mobile ? 0 : 5);
    return DecoratedBox(
      key: const ValueKey('workspace-address-suggestions'),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: radius,
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 8)],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: SizedBox(
          height: math.min(maxHeight, rowHeight * suggestions.length),
          child: SingleChildScrollView(
            primary: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < suggestions.length; i++)
                  SizedBox(
                    height: rowHeight,
                    child: ExcludeFocus(
                      child: Semantics(
                        selected: selected == i,
                        child: HoverButton(
                          onPressed: () => onSelect(suggestions[i]),
                          cursor: SystemMouseCursors.click,
                          builder: (context, states) => ColoredBox(
                            color:
                                selected == i ||
                                    states.isHovered ||
                                    states.isPressed
                                ? palette.chrome
                                : palette.surface,
                            child: Padding(
                              padding: contentPadding,
                              child: Row(
                                children: [
                                  if (suggestions[i].title
                                      case final title?) ...[
                                    Flexible(
                                      flex: 5,
                                      child: Text(
                                        title,
                                        style: AppType.windows
                                            ? AppType.label
                                            : null,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    flex: 5,
                                    child: Text(
                                      suggestions[i].address.toString(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppType.caption.copyWith(
                                        color: palette.muted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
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
      ),
    );
  }
}
