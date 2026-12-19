import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/gestures.dart';

import 'player_chrome.dart';
import 'app_theme.dart';
import 'app_typography.dart';
import 'workspace_navigation.dart';

class DesktopTabStrip extends StatefulWidget {
  const DesktopTabStrip({
    super.key,
    required this.navigation,
    required this.onNew,
    required this.onSelect,
    required this.onClose,
    required this.onList,
    this.dragArea,
  });

  final WorkspaceNavigation navigation;
  final VoidCallback onNew, onList;
  final Widget? dragArea;
  final ValueChanged<WorkspaceTab> onSelect, onClose;

  @override
  State<DesktopTabStrip> createState() => _DesktopTabStripState();
}

class _DesktopTabStripState extends State<DesktopTabStrip> {
  static const tabWidth = 164.0;
  final scroll = ScrollController();
  WorkspaceTab? lastActive;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nav = widget.navigation;
    final tabs = nav.tabs;
    if (lastActive != nav.active) {
      lastActive = nav.active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !scroll.hasClients) return;
        final position = scroll.position;
        final left = nav.tabs.indexOf(nav.active) * tabWidth;
        final right = left + tabWidth;
        final desired = left < position.pixels
            ? left
            : right > position.pixels + position.viewportDimension
            ? math.min(left, right - position.viewportDimension)
            : position.pixels;
        scroll.jumpTo(desired.clamp(0.0, position.maxScrollExtent));
      });
    }
    final palette = AppPalette.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final actionWidth = math.min(32.0, constraints.maxWidth / 2);
        final minDragWidth = widget.dragArea == null ? 0.0 : 44.0;
        final tabBudget = math.max(
          0.0,
          constraints.maxWidth - 2 * actionWidth - minDragWidth,
        );
        final stripWidth = math.min(tabs.length * tabWidth, tabBudget);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: stripWidth,
              child: Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent &&
                      event.scrollDelta.dx == 0 &&
                      scroll.hasClients) {
                    GestureBinding.instance.pointerSignalResolver.register(
                      event,
                      (_) {
                        if (!scroll.hasClients) return;
                        final position = scroll.position;
                        scroll.jumpTo(
                          (position.pixels + event.scrollDelta.dy).clamp(
                            0.0,
                            position.maxScrollExtent,
                          ),
                        );
                      },
                    );
                  }
                },
                child: ListView.builder(
                  key: const ValueKey('desktop-tab-viewport'),
                  controller: scroll,
                  scrollDirection: Axis.horizontal,
                  itemExtent: tabWidth,
                  itemCount: tabs.length,
                  itemBuilder: (context, index) {
                    final tab = tabs[index];
                    final active = tab == nav.active;
                    return ColoredBox(
                      color: active ? palette.desktopToolbar : palette.chrome,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Semantics(
                              selected: active,
                              child: AppTooltip(
                                message:
                                    '${tab.page.title}\n${tab.page.address}',
                                child: IconButton(
                                  style: const ButtonStyle(
                                    padding: WidgetStatePropertyAll(
                                      EdgeInsets.symmetric(horizontal: 9),
                                    ),
                                    shape: WidgetStatePropertyAll(
                                      RoundedRectangleBorder(),
                                    ),
                                  ),
                                  onPressed: () => widget.onSelect(tab),
                                  icon: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      tab.page.title,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppType.tabTitle(active).copyWith(
                                        color: AppType.windows && !active
                                            ? palette.muted
                                            : null,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          workspaceIcon(
                            system.FluentIcons.dismiss_16_regular,
                            'Close tab',
                            () => widget.onClose(tab),
                            size: 15,
                            style: compactChromeIconStyle,
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            SizedBox(
              width: actionWidth,
              child: workspaceIcon(
                system.FluentIcons.add_20_regular,
                'New tab',
                widget.onNew,
                style: compactChromeIconStyle,
              ),
            ),
            SizedBox(
              width: actionWidth,
              child: workspaceIcon(
                system.FluentIcons.chevron_down_20_regular,
                'Show all tabs',
                widget.onList,
                style: compactChromeIconStyle,
              ),
            ),
            Expanded(child: widget.dragArea ?? const SizedBox.expand()),
          ],
        );
      },
    );
  }
}

class TabListPanel extends StatelessWidget {
  const TabListPanel({
    super.key,
    required this.navigation,
    required this.mobile,
    required this.onNew,
    required this.onSelect,
    required this.onClose,
  });

  final WorkspaceNavigation navigation;
  final bool mobile;
  final VoidCallback onNew;
  final ValueChanged<WorkspaceTab> onSelect, onClose;

  @override
  Widget build(BuildContext context) {
    final tabs = navigation.tabs;
    final palette = AppPalette.of(context);
    final numberWidth = 16.0 + tabs.length.toString().length * 9;
    return DecoratedBox(
      key: const ValueKey('workspace-tab-list'),
      decoration: BoxDecoration(
        color: palette.surface,
        border: mobile
            ? Border(top: BorderSide(color: palette.separator))
            : Border.all(color: palette.separator),
        borderRadius: mobile ? BorderRadius.zero : BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 14,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: ListView.builder(
        key: const ValueKey('workspace-tab-list-scroll'),
        primary: false,
        shrinkWrap: true,
        padding: const EdgeInsets.all(8),
        itemCount: tabs.length + 1,
        itemBuilder: (context, index) {
          if (index == tabs.length) {
            return Padding(
              padding: const EdgeInsets.only(top: 4),
              child: CustomPaint(
                foregroundPainter: _DashedTabBorder(palette.muted),
                child: workspaceIcon(
                  system.FluentIcons.add_20_regular,
                  'New tab',
                  onNew,
                  key: const ValueKey('tab-list-new'),
                  style: const ButtonStyle(
                    padding: WidgetStatePropertyAll(EdgeInsets.all(10)),
                    shape: WidgetStatePropertyAll(RoundedRectangleBorder()),
                  ),
                ),
              ),
            );
          }
          final tab = tabs[index];
          final active = tab == navigation.active;
          return Padding(
            key: ObjectKey(tab),
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppType.windows
                    ? (active ? palette.addressFocused : Colors.transparent)
                    : (active ? palette.surface : palette.chrome),
                borderRadius: BorderRadius.circular(6),
                border: AppType.windows
                    ? null
                    : Border.all(
                        color: active ? palette.accent : palette.separator,
                      ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      selected: active,
                      child: IconButton(
                        onPressed: () => onSelect(tab),
                        style: const ButtonStyle(
                          padding: WidgetStatePropertyAll(
                            EdgeInsets.fromLTRB(6, 7, 6, 7),
                          ),
                          shape: WidgetStatePropertyAll(
                            RoundedRectangleBorder(),
                          ),
                        ),
                        icon: Row(
                          children: [
                            SizedBox(
                              width: numberWidth,
                              child: Text(
                                '${index + 1}',
                                key: const ValueKey('tab-list-number'),
                                textAlign: TextAlign.center,
                                style: AppType.caption.copyWith(
                                  color: palette.muted,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    tab.page.title,
                                    key: const ValueKey('tab-list-title'),
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppType.tabListTitle,
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    tab.page.address.toString(),
                                    key: const ValueKey('tab-list-link'),
                                    maxLines: 1,
                                    softWrap: false,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppType.tabListAddress.copyWith(
                                      color: palette.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  workspaceIcon(
                    system.FluentIcons.dismiss_16_regular,
                    'Close tab',
                    () => onClose(tab),
                    style: compactChromeIconStyle,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DashedTabBorder extends CustomPainter {
  const _DashedTabBorder(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final outline = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(0.5),
          const Radius.circular(6),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final edge in outline.computeMetrics()) {
      for (var offset = 0.0; offset < edge.length; offset += 8) {
        canvas.drawPath(
          edge.extractPath(offset, math.min(offset + 5, edge.length)),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_DashedTabBorder oldDelegate) =>
      oldDelegate.color != color;
}

double compactDesktopChromeHeight(BuildContext context) => math.max(
  34,
  AppType.lineExtent(MediaQuery.textScalerOf(context), AppType.desktopAddress) +
      16,
);

const compactChromeIconStyle = ButtonStyle(
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: 6, vertical: 4),
  ),
);

Widget workspaceIcon(
  IconData icon,
  String label,
  VoidCallback? action, {
  double size = 20,
  Key? key,
  ButtonStyle? style,
}) => AppTooltip(
  key: key,
  message: label,
  child: IconButton(
    icon: Icon(icon, size: size, semanticLabel: label),
    onPressed: action,
    style: style,
  ),
);
