import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/main.dart';
import 'package:p4player/server_connection/connection_session.dart';
import 'package:p4player/server_connection/connection_profile.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/pairing_qr.dart';
import 'package:p4player/server_connection/pairing_qr_image.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

const origin = String.fromEnvironment('P4PLAYER_VPS_ORIGIN');
const caB64 = String.fromEnvironment('P4PLAYER_VPS_CA_B64');
const pairingB64 = String.fromEnvironment('P4PLAYER_VPS_PAIRING_B64');
const operatorInvite = String.fromEnvironment('P4PLAYER_VPS_OPERATOR_INVITE');
const fixturePlatform = String.fromEnvironment('P4PLAYER_VPS_PLATFORM');
const scanStillImage = bool.fromEnvironment('P4PLAYER_VPS_SCAN_STILL_IMAGE');
const scanPairingQr = bool.fromEnvironment('P4PLAYER_VPS_SCAN_PAIRING_QR');
const expectPeerUpload = bool.fromEnvironment(
  'P4PLAYER_VPS_EXPECT_PEER_UPLOAD',
);
const remoteTitle = 'P4Player fixture 海燈';

Finder serverKey(String name) => find.byKey(ValueKey(name));

Future<void> waitForServer(
  WidgetTester tester,
  bool Function() done,
  String description,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 18));
  do {
    await Future<void>.delayed(const Duration(milliseconds: 75));
    await tester.pump();
    if (done()) return;
  } while (DateTime.now().isBefore(deadline));
  final message = serverKey('server-message').evaluate().firstOrNull?.widget;
  final text = message is Text ? message.data : null;
  fail(
    text == null
        ? 'Timed out waiting for $description'
        : 'Timed out waiting for $description ($text)',
  );
}

Future<void> fill(WidgetTester tester, String key, String value) async {
  final field = serverKey(key);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pump();
}

Future<void> press(WidgetTester tester, String key) async {
  final button = serverKey(key);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pump();
}

Future<void> verifyAndroidCredentialProtection() async {
  const channel = MethodChannel(
    'io.github.hsfzxjy.p4player/server-credentials',
  );
  final clear = Uint8List.fromList(utf8.encode('synthetic fixture credential'));
  final first = (await channel.invokeMethod<Uint8List>('protect', clear))!;
  final second = (await channel.invokeMethod<Uint8List>('protect', clear))!;
  expect(first.length, greaterThan(clear.length));
  expect(first, isNot(orderedEquals(second)));
  expect(
    await channel.invokeMethod<Uint8List>('unprotect', first),
    orderedEquals(clear),
  );
  final tampered = Uint8List.fromList(first);
  tampered[tampered.length - 1] ^= 1;
  await expectLater(
    channel.invokeMethod<Uint8List>('unprotect', tampered),
    throwsA(
      isA<PlatformException>().having(
        (error) => error.code,
        'problem code',
        'invalid_ciphertext',
      ),
    ),
  );
}

Future<Uint8List> renderPairingImage(WidgetTester tester) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox.square(
          dimension: 250,
          child: RepaintBoundary(
            key: key,
            child: PairingQrImage(
              payload: PairingQr.encode(utf8.decode(base64Decode(pairingB64)))!,
            ),
          ),
        ),
      ),
    ),
  );
  return (await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 4);
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
          .asUint8List();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native app enrolls, pairs, searches and syncs a real TLS VPS', (
    tester,
  ) async {
    expect(
      [
        origin,
        pairingB64,
        operatorInvite,
        fixturePlatform,
      ].every((value) => value.isNotEmpty),
      isTrue,
      reason: 'Start the synthetic native fixture and pass its Dart defines.',
    );
    expect(
      (Platform.isWindows && fixturePlatform == 'windows') ||
          (Platform.isAndroid && fixturePlatform == 'android'),
      isTrue,
      reason: 'Choose the one-use fixture file for this platform.',
    );
    await tester.runAsync(() async {
      final untrusted = HttpClient(
        context: SecurityContext(withTrustedRoots: false),
      )..findProxy = (_) => 'DIRECT';
      try {
        await expectLater(
          HttpsConnectionTransport(client: untrusted)
              .post(Uri.parse(origin), '/v1/federation/discover', {}),
          throwsA(
            isA<ConnectionProtocolException>().having(
              (exception) => exception.code,
              'problem code',
              'tls_validation_failed',
            ),
          ),
        );
      } finally {
        untrusted.close(force: true);
      }
    });
    if (Platform.isAndroid) {
      await tester.runAsync(verifyAndroidCredentialProtection);
    }
    MediaKit.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings(await SharedPreferences.getInstance());
    final tls = SecurityContext(withTrustedRoots: caB64.isEmpty);
    if (caB64.isNotEmpty) tls.setTrustedCertificatesBytes(base64Decode(caB64));
    final http = HttpClient(context: tls)..findProxy = (_) => 'DIRECT';
    final protocol = ConnectionProtocol(
      transport: HttpsConnectionTransport(client: http),
    );
    addTearDown(() => http.close(force: true));

    Future<void> open(String page, ConnectionStorage storage) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        P4PlayerApp(
          settings: settings,
          initialAddress: page,
          serverStorage: storage,
          serverProtocol: protocol,
        ),
      );
      await tester.pump();
    }

    final stillImage = scanStillImage ? await renderPairingImage(tester) : null;
    final newLibrary = MemoryConnectionStorage();
    await open('p4p://settings', newLibrary);
    await waitForServer(
      tester,
      () => serverKey('server-origin').evaluate().isNotEmpty,
      'server setup form',
    );
    await fill(tester, 'server-origin', origin);
    await fill(tester, 'server-invitation', operatorInvite);
    await press(tester, 'server-create');
    await waitForServer(
      tester,
      () => serverKey('server-sync').evaluate().isNotEmpty,
      'new library enrollment',
    );

    await press(tester, 'server-copy-pairing');
    await waitForServer(
      tester,
      () => serverKey('server-pairing-qr').evaluate().isNotEmpty,
      'owner pairing QR code',
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    final pairedLibrary = MemoryConnectionStorage();
    await open('p4p://settings', pairedLibrary);
    await waitForServer(
      tester,
      () => serverKey('server-pairing-code').evaluate().isNotEmpty,
      'pairing form',
    );
    if (scanPairingQr) {
      expect(Platform.isAndroid, isTrue);
      await press(tester, 'server-scan-pairing');
      if (stillImage != null) {
        final scanner = tester.widget<MobileScanner>(
          find.byType(MobileScanner),
        );
        final capture = await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('p4p-qr-');
          try {
            final file = await File('${dir.path}/code.png')
                .writeAsBytes(stillImage);
            return await scanner.controller!.analyzeImage(
              file.path,
              formats: const [BarcodeFormat.qrCode],
            );
          } finally {
            await dir.delete(recursive: true);
          }
        });
        expect(capture?.barcodes ?? [], isNotEmpty);
        scanner.onDetect!(capture!);
        await tester.pump();
      }
      await waitForServer(
        tester,
        () => serverKey('server-confirm-scanned-pairing').evaluate().isNotEmpty,
        'camera scan and server confirmation',
      );
      expect(find.textContaining(origin), findsOneWidget);
      expect(serverKey('server-sync'), findsNothing);
      await press(tester, 'server-confirm-scanned-pairing');
    } else {
      await fill(
        tester,
        'server-pairing-code',
        utf8.decode(base64Decode(pairingB64)),
      );
      await press(tester, 'server-pair');
    }
    await waitForServer(
      tester,
      () => serverKey('server-sync').evaluate().isNotEmpty,
      'existing library pairing',
    );

    if (scanPairingQr) {
      final expected = DevicePairingCode.parse(
        utf8.decode(base64Decode(pairingB64)),
      );
      await tester.runAsync(() async {
        final verifier = ConnectionSession(protocol, pairedLibrary);
        await verifier.restore();
        expect(verifier.profile?.library, expected.charter['library_id']);
        expect(verifier.profile?.tenant, expected.charter['tenant_id']);
        final result = await verifier.request('/v1/search', {
          'query': 'fixture',
        });
        final hits = (result['hits']! as List).cast<Map>();
        expect(hits.map((hit) => hit['title']), contains(remoteTitle));
      });
      return;
    }

    // The fixture video must come from the server, not a local catalog seeded
    // by the test. Only the trust anchor and pairing invitation are supplied.
    await open('p4p://favorites', pairedLibrary);
    await waitForServer(
      tester,
      () => serverKey('server-search').evaluate().isNotEmpty,
      'server search field after reopening the app',
    );
    expect(find.text(remoteTitle), findsNothing);
    await fill(tester, 'server-search', '湖 AND 燈');
    await press(tester, 'server-search-submit');
    await waitForServer(
      tester,
      () => find.text(remoteTitle).evaluate().isNotEmpty,
      'single-Han server search result before full sync',
    );

    if (expectPeerUpload) {
      final peerPlatform = Platform.isAndroid ? 'windows' : 'android';
      final peerTitle = 'Native upload $peerPlatform';
      await tester.runAsync(() async {
        final verifier = ConnectionSession(protocol, pairedLibrary);
        await verifier.restore();
        final result = await verifier.request('/v1/search', {
          'query': peerTitle,
        });
        final hits = (result['hits']! as List).cast<Map>();
        expect(
          hits.any((hit) => hit['title'] == peerTitle),
          isTrue,
          reason: 'The second native client must read the first client’s VPS upload.',
        );
      });
      await open('p4p://favorites', pairedLibrary);
      await waitForServer(
        tester,
        () => serverKey('server-search').evaluate().isNotEmpty,
        'fresh server-search view for the cross-platform check',
      );
      await fill(tester, 'server-search', peerTitle);
      await press(tester, 'server-search-submit');
      await waitForServer(
        tester,
        () => find.text(peerTitle).evaluate().isNotEmpty,
        'favorite uploaded by the $peerPlatform client on this VPS',
      );
    }
    final localTitle = 'Native upload $fixturePlatform';
    final uploadUrl = 'https://cdn.example.invalid/$fixturePlatform.mp4';
    await settings.preferences.setStringList('favorites', [
      jsonEncode({
        'source': uploadUrl,
        'page': 'https://watch.example.invalid/upload/$fixturePlatform',
        'title': localTitle,
        'details': {
          'context': ['Fresh native upload'],
        },
      }),
    ]);
    await open('p4p://settings', pairedLibrary);
    await waitForServer(
      tester,
      () => serverKey('server-sync').evaluate().isNotEmpty,
      'connection restored from device credentials',
    );
    await press(tester, 'server-sync');
    await waitForServer(
      tester,
      () => find.textContaining('Last synced').evaluate().isNotEmpty,
      'successful manual sync',
    );
    expect(find.text('Favorites synced.'), findsOneWidget);

    // A new authenticated session queries the VPS directly, bypassing both
    // the local Favorites preferences and the sync cache.
    await tester.runAsync(() async {
      final verifier = ConnectionSession(protocol, pairedLibrary);
      await verifier.restore();
      final result = await verifier.request('/v1/search', {
        'query': localTitle,
        'limit': 10,
      });
      final hits = (result['hits']! as List).cast<Map>();
      expect(hits.any((hit) => hit['title'] == localTitle), isTrue);
    });

    await open('p4p://favorites', pairedLibrary);
    await waitForServer(
      tester,
      () => find.text(remoteTitle).evaluate().isNotEmpty,
      'cached remote favorite in a fresh Favorites view',
    );
  }, skip: origin.isEmpty);
}
