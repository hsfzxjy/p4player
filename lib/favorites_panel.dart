import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;

import 'app_theme.dart';
import 'app_typography.dart';
import 'browser_history.dart';
import 'favorite_details_dialog.dart';
import 'favorite_management_list.dart';
import 'favorite_tile.dart';
import 'favorites_toolbar.dart';
import 'private_favorite_route.dart';
import 'server_connection/favorite_search.dart';
import 'server_connection/favorite_server_search.dart';
import 'server_connection/favorite_sync.dart';
import 'server_connection/server_connection.dart';
import 'server_connection/sync_records.dart';
import 'video_details.dart';

class FavoritesPanel extends StatefulWidget {
  const FavoritesPanel({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onRemove,
    this.server,
    this.onOpenRemote,
    this.onOpenWebPage,
    this.isPrivate = false,
    this.onPrivacy,
    this.onMove,
    this.onMoveBatch,
    this.onRemoveBatch,
    this.privateAccess,
  });

  final List<VideoRecord> items;
  final ValueChanged<VideoRecord> onOpen;
  final ValueChanged<String> onRemove;
  final ServerConnection? server;
  final ValueChanged<RemoteFavorite>? onOpenRemote;
  final ValueChanged<Uri>? onOpenWebPage;
  final bool isPrivate;
  final VoidCallback? onPrivacy;
  final ValueChanged<VideoRecord>? onMove;
  final Future<bool> Function(List<VideoRecord>)? onMoveBatch;
  final Future<bool> Function(List<String>)? onRemoveBatch;
  final ValueNotifier<bool>? privateAccess;

  @override
  State<FavoritesPanel> createState() => _FavoritesPanelState();
}

class _FavoritesPanelState extends State<FavoritesPanel> {
  static const _pageSize = 6;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  late final _remote = FavoriteServerSearch(() {
    if (mounted) setState(() {});
  });
  int _page = 0;
  bool _byTitle = false;
  bool _listView = false;
  bool _batchRunning = false;
  final _selected = <String>{};
  String? _batchProblem;

  bool get _connected =>
      widget.server?.connected == true && widget.onOpenRemote != null;

  @override
  void didUpdateWidget(covariant FavoritesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPrivate != widget.isPrivate ||
        !identical(oldWidget.server, widget.server)) {
      _selected.clear();
      _batchProblem = null;
    }
    final saved = widget.items.map((video) => video.source).toSet();
    _selected.retainAll(saved);
    if (!_connected || !identical(oldWidget.server, widget.server)) {
      _remote.clear();
    }
  }

  @override
  void dispose() {
    _remote.clear();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _showDetails(VideoRecord card, {RemoteFavorite? result}) async {
    final server = widget.server;
    final id = serverVideoId(card.source);
    final selected = await showDialog<Uri>(
      context: context,
      builder: (_) => PrivateFavoriteRoute(
        access: widget.privateAccess,
        child: FavoriteDetailsDialog(
          video: card,
          remote: result,
          allowWebNavigation: widget.onOpenWebPage != null,
          loadRemote: result == null && server != null && id != null
              ? () => server.details(id, private: widget.isPrivate)
              : null,
        ),
      ),
    );
    if (mounted && selected != null && widget.privateAccess?.value != false) {
      widget.onOpenWebPage?.call(selected);
    }
  }

  void _searchServer({bool more = false}) {
    if (!more) {
      _selected.clear();
      _batchProblem = null;
      _page = 0;
      _top();
      FocusScope.of(context).unfocus();
    }
    _remote.search(
      widget.server!,
      _query.text,
      more: more,
      private: widget.isPrivate,
    );
  }

  Future<void> _applyBatch(
    List<VideoRecord> selected, {
    required bool move,
  }) async {
    if (_batchRunning || selected.isEmpty) return;
    if (!move || widget.isPrivate) {
      final count = selected.length;
      final videos = count == 1 ? '1 video' : '$count videos';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => PrivateFavoriteRoute(
          access: widget.privateAccess,
          child: ContentDialog(
            title: Text(move ? 'Move to Favorites?' : 'Remove favorites?'),
            content: Text(
              move
                  ? '$videos will become visible in ordinary Favorites.'
                  : 'Remove $videos from favorites? The video files will not be deleted.',
            ),
            actions: [
              Button(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(move ? 'Move' : 'Remove'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true) return;
    }
    if (!mounted ||
        widget.privateAccess?.value == false ||
        _batchRunning ||
        widget.server?.busy == true) {
      return;
    }
    final targets = selected.map((video) => video.source).toSet();
    final live = widget.items
        .where((video) => targets.contains(video.source))
        .toList();
    if (live.isEmpty) return;
    setState(() {
      _batchRunning = true;
      _batchProblem = null;
    });
    try {
      final ok = move
          ? await widget.onMoveBatch!(live)
          : await widget.onRemoveBatch!(
              live.map((video) => video.source).toList(),
            );
      if (!mounted) return;
      setState(() {
        if (ok) {
          _selected.removeAll(targets);
          _remote.clear();
        } else {
          _batchProblem =
              widget.server?.message ?? 'Could not update favorites.';
        }
      });
    } finally {
      if (mounted) setState(() => _batchRunning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final server = widget.server;
    final serverResults = _connected && _remote.didSearch;
    final savedSources = {for (final video in widget.items) video.source};
    final remotes = <String, RemoteFavorite>{};
    List<VideoRecord> items;
    String? problem;
    if (serverResults) {
      final local = _remote.localHits
          .where((video) => savedSources.contains(video.source))
          .toList();
      final cachedIds = {
        for (final video in local) ?server!.serverIdForCard(video),
      };
      final hits = _remote.hits.where(
        (hit) => server!.canShowFavorite(hit, private: widget.isPrivate),
      );
      remotes.addEntries(hits.map((hit) => MapEntry(hit.videoId, hit)));
      items = [
        ...local,
        for (final hit in hits)
          if (!cachedIds.contains(hit.videoId))
            serverCard(
              hit.videoId,
              hit.title,
              details: hit.details,
              page: hit.sourcePage,
            ),
      ];
      problem = _remote.problem;
    } else {
      try {
        items = matchingFavorites(widget.items.reversed, _query.text);
      } on FormatException catch (error) {
        items = [];
        problem = error.message.toString();
      }
    }
    if (_byTitle) {
      items.sort((a, b) {
        final order = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        return order == 0 ? a.source.compareTo(b.source) : order;
      });
    }
    final editable = [
      for (final video in items)
        if (savedSources.contains(video.source)) video,
    ];
    final selected = editable
        .where((video) => _selected.contains(video.source))
        .toList();
    final editing = !_batchRunning && server?.busy != true;
    final size = _listView ? 24 : _pageSize;
    final pages = math.max(1, (items.length + size - 1) ~/ size);
    final page = math.min(_page, pages - 1);
    // Keep the cursor on the last surviving page if removal emptied a page.
    _page = page;
    final visible = items.skip(page * size).take(size).toList();

    return ColoredBox(
      color: palette.background,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final textScaler = MediaQuery.textScalerOf(context);
            final bodySize = AppType.body.fontSize ?? 14;
            final compact =
                constraints.maxWidth < 750 ||
                textScaler.scale(bodySize) > bodySize * 1.2;
            final width = math.min(constraints.maxWidth, 1190.0);
            final gutter = compact ? 16.0 : 34.0;
            final gap = compact ? 12.0 : 20.0;
            final columns = width - 2 * gutter < 235 ? 1 : (compact ? 2 : 3);
            final coverWidth =
                (width - 2 * gutter - (columns - 1) * gap) / columns;
            final titleLine = AppType.lineExtent(
              textScaler,
              AppType.favoriteTitle(compact),
            );
            final sourceLine = AppType.lineExtent(
              textScaler,
              AppType.favoriteSource(compact),
            );
            final tileHeight =
                coverWidth * 9 / 16 + 16 + 2 * titleLine + sourceLine;
            final insets = EdgeInsets.symmetric(horizontal: gutter);
            return Center(
              child: SizedBox(
                width: width,
                child: CustomScrollView(
                  controller: _scroll,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        gutter,
                        compact ? 16 : 22,
                        gutter,
                        18,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: FavoritesToolbar(
                          count: serverResults
                              ? items.length
                              : widget.items.length,
                          compact: compact,
                          listView: _listView,
                          onToggleView: () {
                            setState(() {
                              _listView = !_listView;
                              _page = 0;
                              _selected.clear();
                              _batchProblem = null;
                            });
                            _top();
                          },
                          isPrivate: widget.isPrivate,
                          onPrivacy: widget.onPrivacy,
                          controller: _query,
                          byTitle: _byTitle,
                          connected: _connected,
                          serverResults: serverResults,
                          onSearchServer:
                              _connected &&
                                  !_remote.running &&
                                  _query.text.trim().isNotEmpty
                              ? _searchServer
                              : null,
                          onBack: serverResults
                              ? () => setState(() {
                                  _page = 0;
                                  _remote.clear();
                                  _query.clear();
                                  _selected.clear();
                                  _batchProblem = null;
                                  _top();
                                })
                              : null,
                          onChanged: (_) => setState(() {
                            _page = 0;
                            _selected.clear();
                            _batchProblem = null;
                            _remote.clear();
                          }),
                          onSort: (value) => setState(() {
                            _byTitle = value;
                            _page = 0;
                            _top();
                          }),
                        ),
                      ),
                    ),
                    if (serverResults && _remote.running)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 12),
                        sliver: const SliverToBoxAdapter(child: ProgressBar()),
                      ),
                    if (problem != null || serverResults && _remote.replica)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 12),
                        sliver: SliverToBoxAdapter(
                          child: Text(
                            problem ?? 'Read-only replica results. Recent changes may be missing.',
                            style: TextStyle(
                              color: problem == null
                                  ? palette.muted
                                  : palette.error,
                            ),
                          ),
                        ),
                      ),
                    if (_listView)
                      SliverPadding(
                        padding: insets,
                        sliver: PinnedHeaderSliver(
                          child: FavoriteSelectionBar(
                            selected: selected.length,
                            available: editable.length,
                            isPrivate: widget.isPrivate,
                            onSelectAll:
                                !editing || selected.length == editable.length
                                ? null
                                : () => setState(
                                    () => _selected.addAll(
                                      editable.map((video) => video.source),
                                    ),
                                  ),
                            onClear: !editing || selected.isEmpty
                                ? null
                                : () => setState(_selected.clear),
                            onMove:
                                !editing ||
                                    selected.isEmpty ||
                                    widget.onMoveBatch == null
                                ? null
                                : () => _applyBatch(selected, move: true),
                            onRemove:
                                !editing ||
                                    selected.isEmpty ||
                                    widget.onRemoveBatch == null
                                ? null
                                : () => _applyBatch(selected, move: false),
                          ),
                        ),
                      ),
                    if (_listView && _batchProblem != null)
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 6),
                        sliver: SliverToBoxAdapter(
                          child: Text(
                            _batchProblem!,
                            style: TextStyle(color: palette.error),
                          ),
                        ),
                      ),
                    if (visible.isEmpty && problem == null && !_remote.running)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: insets,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  widget.items.isEmpty &&
                                          _query.text.trim().isEmpty
                                      ? system.FluentIcons.star_24_regular
                                      : system.FluentIcons.search_24_regular,
                                  size: 32,
                                  color: palette.muted,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  _query.text.trim().isEmpty
                                      ? 'No favorites yet'
                                      : 'No matching videos',
                                  style: AppType.emptyTitle,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _query.text.trim().isEmpty
                                      ? widget.isPrivate
                                            ? 'Move videos here from Favorites.'
                                            : 'Star a video to add it to your library.'
                                      : 'Try a different title or context.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: palette.muted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    else if (visible.isNotEmpty) ...[
                      SliverPadding(
                        padding: insets,
                        sliver: _listView
                            ? SliverList.builder(
                                itemCount: visible.length,
                                itemBuilder: (_, index) {
                                  final video = visible[index];
                                  final result =
                                      remotes[serverVideoId(video.source)];
                                  return FavoriteManagementRow(
                                    key: ValueKey(video.source),
                                    video: video,
                                    selected: _selected.contains(video.source),
                                    onSelect:
                                        editing &&
                                            savedSources.contains(video.source)
                                        ? (value) => setState(() {
                                            if (value == true) {
                                              _selected.add(video.source);
                                            } else {
                                              _selected.remove(video.source);
                                            }
                                          })
                                        : null,
                                    onPlay: result == null
                                        ? () => widget.onOpen(video)
                                        : () => widget.onOpenRemote!(result),
                                    onDetails: () =>
                                        _showDetails(video, result: result),
                                  );
                                },
                              )
                            : SliverGrid.builder(
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: columns,
                                      crossAxisSpacing: gap,
                                      mainAxisSpacing: compact ? 10 : 16,
                                      mainAxisExtent: tileHeight,
                                    ),
                                itemCount: visible.length,
                                itemBuilder: (_, index) {
                                  final video = visible[index];
                                  final result =
                                      remotes[serverVideoId(video.source)];
                                  final webPage = browserAddress(
                                    video.page?.toString() ?? '',
                                  );
                                  final openWebPage = widget.onOpenWebPage;
                                  return FavoriteTile(
                                    key: ValueKey(video.source),
                                    video: video,
                                    compact: compact,
                                    onOpen: result == null
                                        ? () => widget.onOpen(video)
                                        : () => widget.onOpenRemote!(result),
                                    isPrivate: widget.isPrivate,
                                    onDetails: () =>
                                        _showDetails(video, result: result),
                                    onMove:
                                        widget.onMove == null ||
                                            server?.busy == true ||
                                            !savedSources.contains(video.source)
                                        ? null
                                        : () {
                                            setState(_remote.clear);
                                            widget.onMove!(video);
                                          },
                                    onOpenSource:
                                        webPage == null || openWebPage == null
                                        ? null
                                        : () => openWebPage(webPage),
                                    onRemove:
                                        server?.busy == true ||
                                            !savedSources.contains(video.source)
                                        ? null
                                        : () => widget.onRemove(video.source),
                                  );
                                },
                              ),
                      ),
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 14),
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                if (pages > 1)
                                  _PageSelector(
                                    page: page,
                                    total: pages,
                                    onSelect: (index) {
                                      setState(() => _page = index);
                                      _top();
                                    },
                                  ),
                                if (serverResults && _remote.cursor != null)
                                  Button(
                                    onPressed: _remote.running
                                        ? null
                                        : () => _searchServer(more: true),
                                    child: const Text(
                                      'Load more server results',
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PageSelector extends StatelessWidget {
  const _PageSelector({
    required this.page,
    required this.total,
    required this.onSelect,
  });
  final int page, total;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final first = math.max(0, math.min(page - 1, total - 3));
    final palette = AppPalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: page == 0 ? null : () => onSelect(page - 1),
          icon: const Icon(
            system.FluentIcons.chevron_left_20_regular,
            semanticLabel: 'Previous page',
          ),
        ),
        for (var n = first; n < math.min(first + 3, total); n++)
          Semantics(
            selected: n == page,
            label: 'Page ${n + 1} of $total',
            child: n == page
                ? FilledButton(
                    onPressed: () => onSelect(n),
                    style: ButtonStyle(
                      backgroundColor: WidgetStatePropertyAll(
                        palette.addressFocused,
                      ),
                      foregroundColor: WidgetStatePropertyAll(palette.accent),
                    ),
                    child: Text('${n + 1}'),
                  )
                : HyperlinkButton(
                    onPressed: () => onSelect(n),
                    child: Text('${n + 1}'),
                  ),
          ),
        IconButton(
          onPressed: page == total - 1 ? null : () => onSelect(page + 1),
          icon: const Icon(
            system.FluentIcons.chevron_right_20_regular,
            semanticLabel: 'Next page',
          ),
        ),
      ],
    );
  }
}
