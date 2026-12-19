import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/server_connection.dart';
import 'package:p4player/video_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _origin = String.fromEnvironment('P4PLAYER_VPS_ORIGIN');
const _ca = String.fromEnvironment('P4PLAYER_VPS_CA_B64');
const _invite = String.fromEnvironment('P4PLAYER_VPS_OPERATOR_INVITE');
const _title = 'Private acceptance watercolor';
const _source = 'https://cdn.example.invalid/private-test.mp4';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'two paired devices sync private favorites without exposing them normally',
    (tester) async {
      await tester.runAsync(() async {
        final tls = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(base64Decode(_ca));
        final http = HttpClient(context: tls)..findProxy = (_) => 'DIRECT';
        addTearDown(() => http.close(force: true));
        final protocol = ConnectionProtocol(
          transport: HttpsConnectionTransport(client: http),
        );

        Future<ServerConnection> newDevice() async {
          SharedPreferences.setMockInitialValues({});
          final favorites = FavoriteStore(
            await SharedPreferences.getInstance(),
          );
          addTearDown(favorites.dispose);
          final connection = ServerConnection(
            favorites,
            protocol: protocol,
            storage: MemoryConnectionStorage(),
          );
          addTearDown(connection.dispose);
          await connection.ready;
          return connection;
        }

        final owner = await newDevice();
        final peer = await newDevice();
        expect(
          await owner.create(_origin, _invite),
          isTrue,
          reason: owner.message,
        );
        final pairing = await owner.pairingCode();
        expect(pairing, isNotNull, reason: owner.message);
        expect(await peer.pair(pairing!), isTrue, reason: peer.message);
        expect(peer.tenantId, owner.tenantId);
        expect(
          peer.session.profile!.deviceId,
          isNot(owner.session.profile!.deviceId),
        );

        owner.favorites.add(
          VideoRecord(
            _source,
            _title,
            page: Uri.parse('https://watch.example.invalid/private-test'),
          ),
        );
        Future<void> sync(ServerConnection connection) async {
          expect(await connection.sync(), isTrue, reason: connection.message);
          expect(connection.rejected, 0, reason: connection.message);
        }

        await sync(owner);
        final id = (await peer.search(_title)).hits.single.videoId;
        await sync(peer);
        expect(peer.items.where((item) => item.title == _title), hasLength(1));

        await owner.setPrivate(
          owner.items.singleWhere((item) => item.title == _title),
          true,
        );
        await sync(owner);
        await sync(peer);
        expect((await peer.search(_title)).hits, isEmpty);
        expect(await peer.details(id), isNull);
        expect(await peer.details(id, private: true), isNotNull);
        final defaultLookup = await peer.session.request('/v1/videos/get', {
          'video_ids': [id],
        });
        expect(
          (defaultLookup['results'] as List).single,
          isNot(contains('video')),
        );
        final privateSearch = await peer.session.request('/v1/search', {
          'query': _title,
          'visibility': 'private',
        });
        expect(privateSearch['hits'], hasLength(1));
        expect(
          (privateSearch['hits'] as List).single,
          containsPair('visibility', 'private'),
        );
        expect(peer.items.where((item) => item.title == _title), isEmpty);
        expect(
          peer.privateItems
              .singleWhere((item) => item.title == _title)
              .isPrivate,
          isTrue,
        );

        final stale = await owner.session.request('/v1/sync/push', {
          'operations': [
            {
              'op_id': 'f8a77a4b-fd71-466b-8c82-a3bb3cbedea7',
              'kind': 'video.upsert',
              'video_id': id,
              'payload': {'title': _title, 'visibility': 'ordinary'},
            },
          ],
        });
        expect(
          (stale['receipts'] as List).single,
          containsPair('status', 'applied'),
        );
        expect((await peer.search(_title)).hits, isEmpty);
        await sync(peer);

        await peer.setPrivate(
          peer.privateItems.singleWhere((item) => item.title == _title),
          false,
        );
        await sync(peer);
        await sync(owner);
        expect((await owner.search(_title)).hits.single.videoId, id);
        expect((await owner.details(id))?.title, _title);
        expect(await owner.details(id, private: true), isNull);
        expect(
          owner.privateItems.where((item) => item.title == _title),
          isEmpty,
        );
        expect(
          owner.items.singleWhere((item) => item.title == _title).isPrivate,
          isFalse,
        );
      });
    },
    skip: _origin.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
