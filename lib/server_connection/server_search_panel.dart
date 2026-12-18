import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';

import '../video_card_grid.dart';
import '../video_details.dart';
import 'favorite_search.dart';
import 'connection_protocol.dart';
import 'favorite_sync.dart';
import 'server_connection.dart';
import 'sync_records.dart';

/// Server search is explicitly requested; local typing never sends a query.
class ServerSearchPanel extends StatefulWidget {
  const ServerSearchPanel({
    super.key,
    required this.connection,
    required this.onOpen,
    required this.localContent,
    required this.onOpenLocal,
    required this.onDetails,
  });
  final ServerConnection connection;
  final ValueChanged<RemoteFavorite> onOpen;
  final Widget localContent;
  final ValueChanged<VideoRecord> onOpenLocal;
  final void Function(VideoRecord, RemoteFavorite?) onDetails;

  @override
  State<ServerSearchPanel> createState() => _ServerSearchPanelState();
}

class _ServerSearchPanelState extends State<ServerSearchPanel> {
  final query = TextEditingController();
  List<RemoteFavorite> hits = [];
  List<VideoRecord> localHits = [];
  String? cursor, problem;
  bool running = false, didSearch = false, replica = false;
  String activeQuery = '';
  int generation = 0;

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  Future<void> search({bool more = false}) async {
    final value = more ? activeQuery : query.text.trim();
    if (value.isEmpty || !widget.connection.connected) return;
    final run = ++generation;
    List<VideoRecord>? local;
    if (!more) {
      try {
        local = matchingFavorites(widget.connection.items, value);
      } on FormatException catch (error) {
        setState(() {
          problem = error.message.toString();
          didSearch = true;
          hits = [];
          localHits = [];
          cursor = null;
          running = false;
        });
        return;
      }
    }
    setState(() {
      running = true;
      didSearch = true;
      problem = null;
      if (!more) {
        activeQuery = value;
        localHits = local ?? [];
        hits = [];
        cursor = null;
        replica = false;
      }
    });
    try {
      final result = await widget.connection.search(
        value,
        cursor: more ? cursor : null,
        replica: more && replica,
      );
      if (!mounted || run != generation) return;
      setState(() {
        final merged = {
          for (final item in hits) item.videoId: item,
          for (final item in result.hits) item.videoId: item,
        };
        hits = merged.values.toList();
        cursor = result.cursor;
        replica = result.replica;
      });
    } catch (error) {
      if (!mounted || run != generation) return;
      if (more &&
          error is ConnectionProtocolException &&
          error.code == 'cursor_stale') {
        query.text = value;
        await search();
        return;
      }
      setState(() => problem = describeServerError(error));
    } finally {
      if (mounted && run == generation) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final known = {
      for (final v in localHits) ?widget.connection.serverIdForCard(v),
    };
    final merged = [
      ...localHits,
      for (final hit in hits)
        if (!known.contains(hit.videoId))
          serverCard(hit.videoId, hit.title, details: hit.details),
    ];
    final byId = {for (final hit in hits) hit.videoId: hit};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
          child: Row(
            children: [
              Expanded(
                child: TextBox(
                  key: const ValueKey('server-search'),
                  controller: query,
                  placeholder: 'Search server titles and context',
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => search(),
                ),
              ),
              const SizedBox(width: 6),
              Button(
                key: const ValueKey('server-search-submit'),
                onPressed: running ? null : () => search(),
                child: const Text('Search server'),
              ),
            ],
          ),
        ),
        if (!didSearch)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: widget.localContent,
            ),
          ),
        if (didSearch)
          Align(
            alignment: Alignment.centerLeft,
            child: Button(
              onPressed: () => setState(() {
                generation++;
                running = false;
                didSearch = false;
                hits = [];
                localHits = [];
                cursor = null;
                problem = null;
                replica = false;
              }),
              child: const Text('Back to local favorites'),
            ),
          ),
        if (running)
          const Padding(padding: EdgeInsets.only(top: 8), child: ProgressBar()),
        if (problem case final text?)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(text)),
        if (replica)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Read-only replica results. Recent changes may be missing.',
            ),
          ),
        if (merged.isEmpty && didSearch && !running && problem == null)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('No server matches.'),
          ),
        if (merged.isNotEmpty)
          Expanded(
            child: VideoCardGrid(
              key: ValueKey(activeQuery),
              items: merged,
              onDetails: (card) =>
                  widget.onDetails(card, byId[serverVideoId(card.source)]),
              onOpen: (card) {
                final match = byId[serverVideoId(card.source)];
                if (match != null) {
                  widget.onOpen(match);
                } else {
                  widget.onOpenLocal(card);
                }
              },
            ),
          ),
        if (cursor != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Button(
              onPressed: running ? null : () => search(more: true),
              child: const Text('Load more server results'),
            ),
          ),
      ],
    );
  }
}
