import 'dart:convert';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/server_connection/connection_profile.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/server_connection/server_connection.dart';
import 'package:p4player/server_connection/tenant_identicon.dart';
import 'package:p4player/settings_page.dart';
import 'package:p4player/video_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LocalProfileProtocol extends ConnectionProtocol {
  @override
  Future<void> verifyTrustedFederation({
    required WireObject federation,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
    List<WireObject> federationHistory = const [],
  }) async {}
}

void main() {
  test('the identicon algorithm has fixed color and shape vectors', () {
    const a = 'p4t1_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
    const b = 'p4t1_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBA';
    expect(TenantIdenticon(a).pattern, (
      cells: 0x7e30,
      ink: const Color(0xff926618),
    ));
    expect(TenantIdenticon(b).pattern, (
      cells: 0xd36,
      ink: const Color(0xff6a547a),
    ));
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('settings show and copy the saved tenant ID on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = platform == TargetPlatform.android
          ? const Size(320, 680)
          : const Size(960, 720);
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const tenant = 'p4t1_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
      final origin = Uri.https('fixture.example.test');
      final profile = ConnectionProfile(
        origin: origin,
        deviceId: 'fixture-device',
        deviceSeed: 'fixture-only',
        ownerSeed: 'fixture-owner',
        charter: {'tenant_id': tenant, 'library_id': 'fixture-library'},
        delegations: const [],
        federation: {
          'manifest': {
            'writer_node_id': 'fixture-writer',
            'members': [
              {'node_id': 'fixture-writer', 'url': origin.toString()},
            ],
          },
        },
      );
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final settings = AppSettings(preferences);
      final favorites = FavoriteStore(preferences);
      favorites.add(VideoRecord('file:///ordinary.mp4', 'Local favorite'));
      favorites.add(
        VideoRecord('file:///private.mp4', 'Private favorite', isPrivate: true),
      );
      final storage = MemoryConnectionStorage();
      await storage.writeCache(profile.cacheScope, '{}');
      await storage.writeProfile(jsonEncode(profile.toJson()));
      final server = ServerConnection(
        favorites,
        storage: storage,
        protocol: _LocalProfileProtocol(),
      );
      await server.ready;

      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        FluentApp(
          home: SettingsPage(settings: settings, connection: server),
        ),
      );
      expect(find.text('Tenant ID'), findsOneWidget);
      expect(find.text(tenant), findsOneWidget);
      expect(
        tester.widget<TenantIdenticon>(find.byType(TenantIdenticon)).pattern,
        (cells: 0x7e30, ink: const Color(0xff926618)),
      );
      await tester.tap(find.text('Copy ID'));
      await tester.pump();
      expect(clipboard, tenant);

      await tester.tap(find.text('Pause'));
      await tester.pumpAndSettle();
      expect(find.text('Server connection paused'), findsOneWidget);
      expect(find.byType(TenantIdenticon), findsOneWidget);
      expect(find.text(tenant), findsOneWidget);

      final export = find.byKey(const ValueKey('server-export-recovery-card'));
      expect(export, findsOneWidget);
      await tester.ensureVisible(export);
      await tester.tap(export);
      await tester.pumpAndSettle();
      expect(find.byType(ContentDialog), findsOneWidget);
      expect(find.byKey(const ValueKey('recovery-password')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      final remove = find.byKey(const ValueKey('server-remove'));
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Remove server?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await storage.readProfile(), isNotNull);
      expect(server.hasProfile, isTrue);

      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('server-confirm-remove')));
      await tester.pumpAndSettle();
      expect(server.hasProfile, isFalse);
      expect(await storage.readProfile(), isNull);
      expect(await storage.readCache(profile.cacheScope), '{}');
      expect(server.items.single.title, 'Local favorite');
      expect(server.privateItems.single.title, 'Private favorite');
      expect(find.text('Create library'), findsOneWidget);
      expect(find.byType(TenantIdenticon), findsNothing);

      final fresh = ServerConnection(favorites, storage: storage);
      await fresh.ready;
      expect(fresh.hasProfile, isFalse);
      await tester.pumpWidget(
        FluentApp(
          home: SettingsPage(settings: settings, connection: fresh),
        ),
      );
      final restore = find.byKey(const ValueKey('server-import-recovery-card'));
      expect(restore, findsOneWidget);
      expect(export, findsNothing);
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(find.text('Choose PNG'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      fresh.dispose();
      server.dispose();
      favorites.dispose();
      settings.dispose();
    });
  }
}
