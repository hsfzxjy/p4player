import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/services.dart';

import 'address_history_match.dart';
import 'browser_history.dart';
import 'player_chrome.dart';
import 'workspace_address_suggestions.dart';
import 'app_theme.dart';
import 'workspace_tab_chrome.dart';

class WorkspaceAddressBar extends StatefulWidget {
  const WorkspaceAddressBar({
    super.key,
    required this.address,
    required this.title,
    required this.owner,
    required this.focus,
    required this.history,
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
    this.syncButton,
  });

  final Uri address;
  final String title;
  final Object owner;
  final FocusNode focus;
  final BrowserHistory history;
  final bool mobile;
  final bool Function(String) onSubmit;
  final VoidCallback onOpenFile, onHome, onSettings, onFavorites, onHistory;
  final VoidCallback? onBack, onForward, onRefresh, onPlayHere;
  final int? videoCount;
  final Widget? syncButton;

  @override
  State<WorkspaceAddressBar> createState() => _WorkspaceAddressBarState();
}

class _WorkspaceAddressBarState extends State<WorkspaceAddressBar> {
  late final input = TextEditingController(text: widget.address.toString());
  final mobileMenu = FlyoutController();
  final suggestionsOverlay = OverlayPortalController();
  List<AddressSuggestion> suggestions = const [];
  int selected = -1;
  bool invalid = false;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    if (!widget.focus.hasFocus) {
      input.text = widget.address.toString();
      final hadSuggestions = suggestions.isNotEmpty;
      _clearSuggestions();
      if (widget.mobile || invalid || hadSuggestions) {
        setState(() => invalid = false);
      }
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
      _clearSuggestions();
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

  void _clearSuggestions() {
    if (suggestionsOverlay.isShowing) suggestionsOverlay.hide();
    suggestions = const [];
    selected = -1;
  }

  void _edited(String text) {
    if (!widget.focus.hasFocus) return;
    final matches = matchAddressHistory(widget.history, text);
    if (matches.isEmpty && suggestionsOverlay.isShowing) {
      suggestionsOverlay.hide();
    } else if (matches.isNotEmpty && !suggestionsOverlay.isShowing) {
      suggestionsOverlay.show();
    }
    if (matches.isEmpty && suggestions.isEmpty && !invalid) return;
    setState(() {
      suggestions = matches;
      selected = -1;
      invalid = false;
    });
  }

  KeyEventResult _suggestionKey(FocusNode _, KeyEvent event) {
    if (suggestions.isEmpty || !widget.focus.hasFocus || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final composing = input.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        setState(() => selected = (selected + 1) % suggestions.length);
      case LogicalKeyboardKey.arrowUp:
        setState(
          () =>
              selected = selected <= 0 ? suggestions.length - 1 : selected - 1,
        );
      case LogicalKeyboardKey.escape:
        setState(_clearSuggestions);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (selected < 0) return KeyEventResult.ignored;
        if (event is KeyDownEvent) _submitEditing(input.text);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _submitEditing(String value) =>
      submit(selected < 0 ? value : suggestions[selected].address.toString());

  Widget _withSuggestions(Widget child) =>
      OverlayPortal.overlayChildLayoutBuilder(
        controller: suggestionsOverlay,
        overlayChildBuilder: (context, layout) {
          if (suggestions.isEmpty || !widget.focus.hasFocus) {
            return const SizedBox.shrink();
          }
          final anchor = MatrixUtils.transformRect(
            layout.childPaintTransform,
            Offset.zero & layout.childSize,
          );
          final top = anchor.bottom + (widget.mobile ? separatorHeight : 0);
          final width = layout.overlaySize.width;
          final maxHeight =
              layout.overlaySize.height -
              top -
              MediaQuery.viewInsetsOf(context).bottom;
          if (maxHeight <= 0) return const SizedBox.shrink();
          return Stack(
            children: [
              Positioned(
                top: top,
                left: widget.mobile ? 0 : anchor.left,
                right: widget.mobile ? 0 : width - anchor.right,
                child: TextFieldTapRegion(
                  child: WorkspaceAddressSuggestions(
                    suggestions: suggestions,
                    selected: selected,
                    mobile: widget.mobile,
                    maxHeight: maxHeight,
                    contentPadding: EdgeInsets.only(
                      left: widget.mobile ? anchor.left + 12 : 10,
                      right: widget.mobile ? width - anchor.right + 12 : 10,
                    ),
                    onSelect: (candidate) =>
                        submit(candidate.address.toString()),
                  ),
                ),
              ),
            ],
          );
        },
        child: child,
      );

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
    const addressRadius = BorderRadius.all(Radius.circular(0));
    final items = [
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
    final editor = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _suggestionKey,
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
                decoration: WidgetStateProperty.resolveWith(
                  (states) => BoxDecoration(
                    color: states.isFocused
                        ? palette.addressFocused
                        : palette.addressIdle,
                    borderRadius: addressRadius,
                    border: const Border(),
                  ),
                ),
                // Fluent's TextBox merges these with its default strokes.
                foregroundDecoration: const WidgetStatePropertyAll(
                  BoxDecoration(border: Border()),
                ),
                padding: widget.mobile
                    ? kTextBoxPadding
                    : const EdgeInsetsDirectional.fromSTEB(5, 3, 5, 3),
                focusNode: widget.focus,
                placeholder: 'Enter an address or file path',
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.go,
                onChanged: _edited,
                onTapOutside: (_) => widget.focus.unfocus(),
                onEditingComplete: () {},
                onSubmitted: _submitEditing,
                suffix: widget.mobile
                    ? null
                    : IconButton(
                        icon: const Icon(
                          system.FluentIcons.arrow_right_20_regular,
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
                    EdgeInsetsDirectional.fromSTEB(10, 5, 40, 6),
                  ),
                  backgroundColor: WidgetStatePropertyAll(palette.addressIdle),
                  shape: const WidgetStatePropertyAll(
                    RoundedRectangleBorder(borderRadius: addressRadius),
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
          if (showTitle)
            PositionedDirectional(
              end: 2,
              top: 0,
              bottom: 0,
              child: Center(
                child: workspaceIcon(
                  system.FluentIcons.arrow_clockwise_20_regular,
                  'Refresh',
                  widget.onRefresh,
                  key: const ValueKey('mobile-address-refresh'),
                  size: 18,
                  style: compactChromeIconStyle,
                ),
              ),
            ),
        ],
      ),
    );
    final addressRow = Padding(
      key: const ValueKey('workspace-address-row'),
      padding: widget.mobile
          ? const EdgeInsets.fromLTRB(8, 5, 8, 5)
          : const EdgeInsets.symmetric(horizontal: 0, vertical: 4),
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
                system.FluentIcons.arrow_left_20_regular,
                'Back',
                widget.onBack,
                key: const ValueKey('workspace-back'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                system.FluentIcons.arrow_right_20_regular,
                'Forward',
                widget.onForward,
                key: const ValueKey('workspace-forward'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                system.FluentIcons.arrow_clockwise_20_regular,
                'Refresh',
                widget.onRefresh,
                key: const ValueKey('workspace-refresh'),
                style: compactChromeIconStyle,
              ),
              workspaceIcon(
                system.FluentIcons.home_20_regular,
                'Home',
                widget.onHome,
                style: compactChromeIconStyle,
              ),
              const SizedBox(width: 6),
            ],
            Expanded(child: widget.mobile ? editor : _withSuggestions(editor)),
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
                            child: Icon(
                              system.FluentIcons.video_clip_20_regular,
                              size: 19,
                            ),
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
            ?widget.syncButton,
            const SizedBox(width: 4),
            if (widget.mobile)
              workspaceIcon(
                system.FluentIcons.more_horizontal_20_regular,
                'Page actions',
                () => _showMobileMenu(items),
                style: compactChromeIconStyle,
              )
            else
              DropDownButton(
                buttonBuilder: (_, open) => workspaceIcon(
                  system.FluentIcons.more_horizontal_20_regular,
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
            FlyoutTarget(
              controller: mobileMenu,
              child: _withSuggestions(addressRow),
            )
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
            action(system.FluentIcons.arrow_left_20_regular, 'Back', onBack),
            action(
              system.FluentIcons.arrow_right_20_regular,
              'Forward',
              onForward,
            ),
            action(
              system.FluentIcons.tab_desktop_20_regular,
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
            action(
              system.FluentIcons.settings_20_regular,
              'Settings',
              onSettings,
            ),
            action(system.FluentIcons.home_20_regular, 'Home', onHome),
          ],
        ),
      ),
    );
  }
}
