import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart' show TextInputAction;
import 'package:material_ui/material_ui.dart' as m;

import 'player_chrome.dart';
import 'app_theme.dart';
import 'workspace_tab_chrome.dart';

class WorkspaceAddressBar extends StatefulWidget {
  const WorkspaceAddressBar({
    super.key,
    required this.address,
    required this.title,
    required this.owner,
    required this.focus,
    required this.onSubmit,
    required this.mobile,
    required this.onOpenFile,
    required this.onHome,
    required this.onSettings,
    required this.onFavorites,
    required this.onHistory,
    this.onBack,
    this.onForward,
    this.onRefresh,
    this.onPlayHere,
    this.videoCount,
  });

  final Uri address;
  final String title;
  final Object owner;
  final FocusNode focus;
  final bool mobile;
  final bool Function(String) onSubmit;
  final VoidCallback onOpenFile, onHome, onSettings, onFavorites, onHistory;
  final VoidCallback? onBack, onForward, onRefresh, onPlayHere;
  final int? videoCount;

  @override
  State<WorkspaceAddressBar> createState() => _WorkspaceAddressBarState();
}

class _WorkspaceAddressBarState extends State<WorkspaceAddressBar> {
  late final input = TextEditingController(text: widget.address.toString());
  final mobileMenu = FlyoutController();
  bool invalid = false;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (!widget.focus.hasFocus) {
      input.text = widget.address.toString();
      if (widget.mobile || invalid) setState(() => invalid = false);
      return;
    }
    if (widget.mobile) setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.focus.hasFocus) return;
      input.selection = TextSelection(
        baseOffset: 0,
        extentOffset: input.text.length,
      );
    });
  }

  @override
  void didUpdateWidget(covariant WorkspaceAddressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus) {
      oldWidget.focus.removeListener(_focusChanged);
      widget.focus.addListener(_focusChanged);
    }
    if (widget.owner != oldWidget.owner ||
        (!widget.focus.hasFocus && widget.address != oldWidget.address)) {
      input.text = widget.address.toString();
      invalid = false;
    }
  }

  @override
  void dispose() {
    widget.focus.removeListener(_focusChanged);
    mobileMenu.dispose();
    input.dispose();
    super.dispose();
  }

  void submit(String value) {
    if (widget.onSubmit(value)) {
      widget.focus.unfocus();
    } else {
      setState(() => invalid = true);
    }
  }

  static const separatorHeight = 1.0;

  void _showMobileMenu(List<MenuFlyoutItem> items) {
    if (mobileMenu.isOpen) return;
    final navigator = Navigator.of(context);
    final viewport = navigator.context.findRenderObject()! as RenderBox;
    final row = mobileMenu.attachState.context.findRenderObject()! as RenderBox;
    final padding = MediaQuery.paddingOf(navigator.context);

    // Fluent positions the flyout inside its own SafeArea. Convert the row
    // edge from navigator coordinates to that inset coordinate space.
    final rowEnd = row.localToGlobal(
      Offset(row.size.width, row.size.height + separatorHeight),
      ancestor: viewport,
    );
    mobileMenu.showFlyout<void>(
      placementMode: FlyoutPlacementMode.bottomRight,
      position: rowEnd - Offset(padding.left, padding.top),
      builder: (_) => MenuFlyout(items: items),
    );
  }

  @override
  Widget build(BuildContext context) {
    final videoCount = widget.videoCount;
    final palette = AppPalette.of(context);
    final resources = FluentTheme.of(context).resources;
    final items = [
      if (widget.mobile && videoCount != null)
        MenuFlyoutItem(
          text: const Text('Refresh'),
          onPressed: widget.onRefresh,
        ),
      MenuFlyoutItem(
        text: const Text('Open file'),
        onPressed: widget.onOpenFile,
      ),
      MenuFlyoutItem(
        text: const Text('Favorites'),
        onPressed: widget.onFavorites,
      ),
      MenuFlyoutItem(
        text: const Text('Browser history'),
        onPressed: widget.onHistory,
      ),
      if (!widget.mobile)
        MenuFlyoutItem(
          text: const Text('Settings'),
          onPressed: widget.onSettings,
        ),
    ];
    final showTitle = widget.mobile && !widget.focus.hasFocus;
    final addressRow = Padding(
      key: const ValueKey('workspace-address-row'),
      padding: widget.mobile
          ? const EdgeInsets.fromLTRB(8, 5, 8, 5)
          : const EdgeInsets.symmetric(horizontal: 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: widget.mobile
              ? 0
              : compactDesktopChromeHeight(context) - separatorHeight,
        ),
        child: Row(
          children: [
            if (!widget.mobile) ...[
              workspaceIcon(
                m.Icons.arrow_back,
                'Back',
                widget.onBack,
                key: const ValueKey('workspace-back'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                m.Icons.arrow_forward,
                'Forward',
                widget.onForward,
                key: const ValueKey('workspace-forward'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                m.Icons.refresh,
                'Refresh',
                widget.onRefresh,
                key: const ValueKey('workspace-refresh'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                m.Icons.home_outlined,
                'Home',
                widget.onHome,
                style: compactChromeIconStyle,
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  IgnorePointer(
                    ignoring: showTitle,
                    child: Opacity(
                      opacity: showTitle ? 0 : 1,
                      child: TextBox(
                        key: const ValueKey('workspace-address'),
                        controller: input,
                        padding: widget.mobile
                            ? kTextBoxPadding
                            : const EdgeInsetsDirectional.fromSTEB(9, 3, 5, 3),
                        focusNode: widget.focus,
                        placeholder: 'Enter an address or file path',
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.go,
                        onChanged: (_) {
                          if (invalid) setState(() => invalid = false);
                        },
                        onTapOutside: widget.mobile
                            ? (_) => widget.focus.unfocus()
                            : null,
                        onEditingComplete: () {},
                        onSubmitted: submit,
                        suffix: widget.mobile
                            ? null
                            : IconButton(
                                icon: const Icon(
                                  m.Icons.arrow_forward,
                                  size: 16,
                                  semanticLabel: 'Go to address',
                                ),
                                onPressed: () => submit(input.text),
                                style: compactChromeIconStyle,
                              ),
                      ),
                    ),
                  ),
                  if (showTitle)
                    Positioned.fill(
                      child: IconButton(
                        key: const ValueKey('workspace-address-title'),
                        style: ButtonStyle(
                          padding: const WidgetStatePropertyAll(
                            kTextBoxPadding,
                          ),
                          backgroundColor: WidgetStateProperty.resolveWith(
                            (states) =>
                                states.contains(WidgetState.hovered) ||
                                    states.contains(WidgetState.pressed)
                                ? resources.controlFillColorSecondary
                                : resources.controlFillColorDisabled,
                          ),
                          shape: WidgetStatePropertyAll(
                            RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(4),
                              side: BorderSide(
                                color: resources.controlStrokeColorDefault,
                              ),
                            ),
                          ),
                        ),
                        onPressed: widget.focus.requestFocus,
                        icon: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            widget.title,
                            style: TextStyle(color: palette.muted),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (videoCount != null) ...[
              const SizedBox(width: 4),
              AppTooltip(
                message: 'Play here ($videoCount)',
                child: IconButton(
                  style: compactChromeIconStyle,
                  onPressed: widget.onPlayHere,
                  icon: Semantics(
                    label: 'Play here ($videoCount)',
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        const SizedBox(
                          width: 24,
                          height: 20,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Icon(m.Icons.ondemand_video, size: 19),
                          ),
                        ),
                        PositionedDirectional(
                          top: -3,
                          end: -3,
                          child: ExcludeSemantics(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: videoCount == 0
                                    ? palette.muted
                                    : palette.accent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                child: Text(
                                  videoCount > 99 ? '99+' : '$videoCount',
                                  style: TextStyle(
                                    color: palette.surface,
                                    fontSize: 9,
                                    height: 1.2,
                                    fontWeight: FontWeight.w600,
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
            ],
            const SizedBox(width: 4),
            if (widget.mobile)
              workspaceIcon(
                m.Icons.more_horiz,
                'Page actions',
                () => _showMobileMenu(items),
                style: compactChromeIconStyle,
              )
            else
              DropDownButton(
                buttonBuilder: (_, open) => workspaceIcon(
                  m.Icons.more_horiz,
                  'Page actions',
                  open,
                  style: compactChromeIconStyle,
                ),
                items: items,
              ),
          ],
        ),
      ),
    );
    return ColoredBox(
      color: widget.mobile ? palette.chrome : palette.desktopToolbar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.mobile)
            FlyoutTarget(controller: mobileMenu, child: addressRow)
          else
            addressRow,
          if (invalid)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 5),
              child: Text(
                'Enter a valid address or file path.',
                style: TextStyle(color: AppPalette.of(context).error),
              ),
            ),
          SizedBox(
            height: separatorHeight,
            child: ColoredBox(color: AppPalette.of(context).separator),
          ),
        ],
      ),
    );
  }
}

class MobileWorkspaceBar extends StatelessWidget {
  const MobileWorkspaceBar({
    super.key,
    required this.onBack,
    required this.onForward,
    required this.onTabs,
    required this.onSettings,
    required this.onHome,
    required this.count,
    required this.showingTabs,
  });

  static const height = 54.0;
  final VoidCallback? onBack, onForward;
  final VoidCallback onTabs, onSettings, onHome;
  final int count;
  final bool showingTabs;

  @override
  Widget build(BuildContext context) {
    Widget action(
      IconData icon,
      String label,
      VoidCallback? callback, {
      bool selected = false,
      Widget? visual,
    }) => Expanded(
      child: Semantics(
        selected: selected,
        child: AppTooltip(
          message: label,
          child: IconButton(
            key: ValueKey('mobile-$label'),
            icon: SizedBox(
              height: height - 8,
              child: Center(
                child: visual ?? Icon(icon, size: 22, semanticLabel: label),
              ),
            ),
            onPressed: callback,
          ),
        ),
      ),
    );
    return ColoredBox(
      color: AppPalette.of(context).chrome,
      child: SizedBox(
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            action(m.Icons.arrow_back, 'Back', onBack),
            action(m.Icons.arrow_forward, 'Forward', onForward),
            action(
              m.Icons.tab,
              'Tabs',
              onTabs,
              selected: showingTabs,
              visual: Container(
                width: 25,
                height: 25,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: showingTabs
                        ? AppPalette.of(context).accent
                        : AppPalette.of(context).muted,
                  ),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  count > 99 ? '99+' : '$count',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ),
            action(m.Icons.settings_outlined, 'Settings', onSettings),
            action(m.Icons.home_outlined, 'Home', onHome),
          ],
        ),
      ),
    );
  }
}
