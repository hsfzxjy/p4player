import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_session.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/recovery_card_image.dart';
import 'package:p4player/server_connection/server_connection.dart';
import 'package:p4player/video_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

const endpoint = String.fromEnvironment('P4PLAYER_VPS_ORIGIN');
const ca = String.fromEnvironment('P4PLAYER_VPS_CA_B64');
const invite = String.fromEnvironment('P4PLAYER_VPS_OPERATOR_INVITE');

class CountingTransport implements ConnectionTransport {
  CountingTransport(this.inner);
  final ConnectionTransport inner;
  int calls = 0;

  @override
  Future<Map<String, Object?>> post(
    Uri origin,
    String path,
    Map<String, Object?> body, {
    String? bearer,
  }) {
    calls++;
    return inner.post(origin, path, body, bearer: bearer);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'a PNG restores an owner on a second real HTTPS device',
    (tester) async {
      await tester.runAsync(() async {
        final tls = SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificatesBytes(base64Decode(ca));
        final client = HttpClient(context: tls)..findProxy = (_) => 'DIRECT';
        addTearDown(() => client.close(force: true));
        final transport = CountingTransport(
          HttpsConnectionTransport(client: client),
        );
        final protocol = ConnectionProtocol(transport: transport);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final favorites = FavoriteStore(prefs);
        final oldStorage = MemoryConnectionStorage();
        final owner = ServerConnection(
          favorites,
          protocol: protocol,
          storage: oldStorage,
        );
        addTearDown(owner.dispose);
        expect(
          await owner.create(endpoint, invite),
          isTrue,
          reason: owner.message,
        );
        favorites.add(
          VideoRecord(
            'https://cdn.example.invalid/recovery.mp4',
            'Recovery acceptance fixture',
            page: Uri.parse('https://watch.example.invalid/recovery'),
          ),
        );
        expect(await owner.sync(), isTrue, reason: owner.message);
        final old = owner.session.profile!;
        const password = 'Synthetic card password 123';
        final png = (await owner.exportRecoveryCard(
          await renderRecoveryCardImage(),
          password,
        ))!;
        final fresh = MemoryConnectionStorage();
        final device = ServerConnection(
          FavoriteStore(prefs),
          protocol: protocol,
          storage: fresh,
        );
        addTearDown(device.dispose);
        await device.ready;
        final before = transport.calls;
        expect(
          await device.readRecoveryCard(png, 'Wrong synthetic password'),
          isNull,
        );
        expect(await fresh.readProfile(), isNull);
        expect(transport.calls, before);
        final card = (await device.readRecoveryCard(png, password))!;
        expect(card.tenantId, old.tenant);
        expect(card.origin.toString(), endpoint);
        expect(await fresh.readProfile(), isNull);
        expect(transport.calls, before);
        expect(
          await device.restoreRecoveryCard(card),
          isTrue,
          reason: device.message,
        );
        expect(device.isOwner, isTrue);
        final restored = device.session.profile!;
        expect(restored.tenant, old.tenant);
        expect(restored.library, old.library);
        expect(restored.deviceId, isNot(old.deviceId));
        expect(
          (await device.search('Recovery acceptance fixture'))
              .hits
              .single
              .title,
          'Recovery acceptance fixture',
        );
        final original = ConnectionSession(protocol, oldStorage);
        await original.restore();
        expect(
          (await original.request('/v1/search', {
            'query': 'Recovery acceptance fixture',
          }))['hits'],
          hasLength(1),
        );
        expect(await device.pairingCode(), isNotEmpty, reason: device.message);
      });
    },
    skip: endpoint.isEmpty,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
