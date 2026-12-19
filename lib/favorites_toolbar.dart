import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'app_typography.dart';
import 'player_chrome.dart';

class FavoritesToolbar extends StatelessWidget {
  const FavoritesToolbar({
    super.key,
    required this.count,
    required this.compact,
    required this.controller,
    required this.onChanged,
    required this.byTitle,
    required this.onSort,
    required this.connected,
    required this.serverResults,
    required this.listView,
    required this.onToggleView,
    this.onSearchServer,
    this.onBack,
    this.isPrivate = false,
    this.onPrivacy,
  });

  final int count;
  final bool compact, byTitle, connected, serverResults, listView;
  final VoidCallback onToggleView;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final ValueChanged<bool> onSort;
  final VoidCallback? onSearchServer, onBack, onPrivacy;
  final bool isPrivate;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final muted = AppType.favoritesCount(compact)
        .copyWith(color: palette.muted);
    final sortDefault = serverResults ? 'Search relevance' : 'Recently saved';
    const alphaSort = 'Title A–Z';
    final sortLabel = byTitle ? alphaSort : sortDefault;
    final sort = DropDownButton(
      title: AppType.windows
          ? AppTooltip(
              message: 'Sort: $sortLabel',
              child: Icon(
                system.FluentIcons.arrow_sort_20_regular,
                size: 16,
                semanticLabel: 'Sort: $sortLabel',
              ),
            )
          : Text(sortLabel),
      items: [
        MenuFlyoutItem(
          text: Text(sortDefault),
          selected: AppType.windows && !byTitle,
          onPressed: () => onSort(false),
        ),
        MenuFlyoutItem(
          text: const Text(alphaSort),
          selected: AppType.windows && byTitle,
          onPressed: () => onSort(true),
        ),
      ],
    );
    final countText = serverResults
        ? '$count ${count == 1 ? 'result' : 'results loaded'}'
        : '$count saved ${count == 1 ? 'video' : 'videos'}';
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isPrivate ? 'Private favorites' : 'Favorites',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppType.favoritesHeading(compact),
        ),
        const SizedBox(height: 6),
        Text(countText, style: muted),
      ],
    );
    final search = TextBox(
      key: ValueKey(connected ? 'server-search' : 'favorites-search'),
      controller: controller,
      placeholder: 'Search titles and context',
      prefix: Padding(
        padding: const EdgeInsetsDirectional.only(start: 10, end: 4),
        child: Icon(
          system.FluentIcons.search_20_regular,
          size: 16,
          color: palette.muted,
        ),
      ),
      decoration: WidgetStateProperty.resolveWith(
        (states) => BoxDecoration(
          color: states.isFocused ? palette.addressFocused : palette.chrome,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: states.isFocused
                ? palette.accent
                : palette.separator.withValues(alpha: 0.45),
          ),
        ),
      ),
      foregroundDecoration: const WidgetStatePropertyAll(
        BoxDecoration(border: Border()),
      ),
      onChanged: onChanged,
      textInputAction: connected
          ? TextInputAction.search
          : TextInputAction.done,
      onSubmitted: (_) => onSearchServer?.call(),
    );
    final serverButton = connected
        ? Button(
            key: const ValueKey('server-search-submit'),
            onPressed: onSearchServer,
            child: const Text('Search server'),
          )
        : null;
    final privacy = onPrivacy == null
        ? null
        : Button(
            onPressed: onPrivacy,
            child: Text(isPrivate ? 'Lock' : 'Private favorites'),
          );
    final view = actionIcon(
      listView
          ? system.FluentIcons.grid_20_regular
          : system.FluentIcons.list_20_regular,
      listView ? 'Card view' : 'Compact list view',
      onToggleView,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact) ...[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: 8,
            runSpacing: 6,
            children: [heading, sort, view, ?privacy],
          ),
          const SizedBox(height: 14),
          search,
          if (serverButton != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: serverButton,
            ),
          ],
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: heading),
              const SizedBox(width: 14),
              Expanded(
                flex: 3,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        SizedBox(width: 242, child: search),
                        ?serverButton,
                        sort,
                        view,
                        ?privacy,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        if (onBack != null) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: HyperlinkButton(
              onPressed: onBack,
              child: const Text('Back to local favorites'),
            ),
          ),
        ],
      ],
    );
  }
}
