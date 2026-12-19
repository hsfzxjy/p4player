import '../video_details.dart';
import 'connection_protocol.dart';
import 'favorite_search.dart';
import 'server_connection.dart';
import 'sync_records.dart';

class FavoriteServerSearch {
  FavoriteServerSearch(this.onChanged);

  final void Function() onChanged;
  List<RemoteFavorite> hits = [];
  List<VideoRecord> localHits = [];
  String? cursor, problem;
  bool running = false, didSearch = false, replica = false;
  String activeQuery = '';
  int _generation = 0;

  void _update(void Function() update) {
    update();
    onChanged();
  }

  void clear() {
    _generation++;
    running = false;
    didSearch = false;
    hits = [];
    localHits = [];
    cursor = null;
    problem = null;
    replica = false;
    activeQuery = '';
  }

  Future<void> search(
    ServerConnection connection,
    String query, {
    bool more = false,
    bool private = false,
  }) async {
    final value = more ? activeQuery : query.trim();
    if (value.isEmpty || !connection.connected || (more && cursor == null)) {
      return;
    }
    final run = ++_generation;
    List<VideoRecord>? local;
    if (!more) {
      try {
        local = matchingFavorites(
          private ? connection.privateItems : connection.items,
          value,
        );
      } on FormatException catch (error) {
        _update(() {
          problem = error.message.toString();
          didSearch = true;
          hits = [];
          localHits = [];
          cursor = null;
          replica = false;
          running = false;
        });
        return;
      }
    }
    _update(() {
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
      final result = await connection.search(
        value,
        cursor: more ? cursor : null,
        replica: !private && more && replica,
        private: private,
      );
      if (run != _generation) return;
      _update(() {
        final merged = {
          for (final item in hits) item.videoId: item,
          for (final item in result.hits) item.videoId: item,
        };
        hits = merged.values.toList();
        cursor = result.cursor;
        replica = result.replica;
      });
    } catch (error) {
      if (run != _generation) return;
      if (more &&
          error is ConnectionProtocolException &&
          error.code == 'cursor_stale') {
        await search(connection, value, private: private);
        return;
      }
      _update(() => problem = describeServerError(error));
    } finally {
      if (run == _generation) _update(() => running = false);
    }
  }
}
