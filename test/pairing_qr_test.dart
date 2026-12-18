import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/rendering.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/server_connection/connection_profile.dart';
import 'package:p4player/server_connection/pairing_qr.dart';
import 'package:p4player/server_connection/pairing_qr_image.dart';

String pairingCode(
  String origin, {
  List<Map<String, Object?>> history = const [],
}) => DevicePairingCode(
  Uri.parse(origin),
  'fixture-invitation',
  {'title': '测试'},
  [],
  {'manifest': {}},
  history,
).encode();

void main() {
  const fixture = String.fromEnvironment('P4PLAYER_QR_CAMERA_FIXTURE');
  const cameraImage = String.fromEnvironment('P4PLAYER_QR_CAMERA_IMAGE');
  if (fixture.isNotEmpty && cameraImage.isNotEmpty) {
    testWidgets('render the Android camera fixture with the app QR widget', (
      tester,
    ) async {
      final defines = jsonDecode(File(fixture).readAsStringSync()) as Map;
      final code = utf8.decode(
        base64Decode(defines['P4PLAYER_VPS_PAIRING_B64'] as String),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 960);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: Colors.white,
            child: Center(
              child: SizedBox.square(
                dimension: 800,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: PairingQrImage(payload: PairingQr.encode(code)!),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          File(cameraImage).writeAsBytesSync(data.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
      expect(File(cameraImage).existsSync(), isTrue);
    });
  }

  test('QR round-trips the original enrollment code including custom port', () {
    final code = pairingCode('https://192.0.2.1:10000');
    expect(PairingQr.decode(PairingQr.encode(code)!), code);
  });

  test('scanner rejects unrelated, corrupt, and unsafe payloads', () {
    for (final payload in [
      'https://example.com',
      'P4P-PAIR-1:AA==',
      PairingQr.encode(pairingCode('http://example.com'))!,
      PairingQr.encode(pairingCode('https://user@example.com'))!,
      PairingQr.encode(pairingCode('https://example.com/path'))!,
    ]) {
      expect(() => PairingQr.decode(payload), throwsFormatException);
    }
  });

  test(
    'scanner bounds decompression and large invitations use manual pairing',
    () {
      final compressed = base64Url.encode(zlib.encode(List.filled(150000, 65)));
      expect(
        () => PairingQr.decode('P4P-PAIR-1:$compressed'),
        throwsFormatException,
      );
      final random = Random(409);
      final history = [
        {
          'signature': base64Url.encode(
            List.generate(2500, (_) => random.nextInt(256)),
          ),
        },
      ];
      expect(
        PairingQr.encode(pairingCode('https://example.com', history: history)),
        isNull,
      );
    },
  );
}
