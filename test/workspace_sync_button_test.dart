import 'dart:async';
import 'dart:convert';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/player_chrome.dart';
import 'package:p4player/workspace_tab_chrome.dart';
import 'package:p4player/server_connection/connection_profile.dart';
import 'package:p4player/server_connection/connection_protocol.dart';
import 'package:p4player/server_connection/connection_storage.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SyncProtocol extends ConnectionProtocol {
  final pullGate = Completer<WireObject>();
  bool fail = false;
  int pulls = 0;

  @override
  Future<void> verifyTrustedFederation({
    required WireObject federation,
    required WireObject charter,
    required List<WireObject> ownerDelegations,
    List<WireObject> federationHistory = const [],
  }) async {}

  @override
  Future<ConnectionCredential> renew({
    required Uri origin,
    required WireObject federation,
    required String deviceId,
    required String deviceSeed,
  }) async => ConnectionCredential(
    'test-only',
    DateTime.now().add(const Duration(hours: 1)),
  );

  @override
  Future<WireObject> request(
    Uri origin,
    String path,
    WireObject body, {
    WireObject? federation,
    String? bearer,
  }) async {
    if (path == '/v1/sync/push') {
      final operations = (body['operations'] as List).cast<WireObject>();
      return {
        'high_water_mark': operations.length.toString(),
        'receipts': [
          for (final (index, operation) in operations.indexed)
            {
              'op_id': operation['op_id'],
              'status': 'applied',
              'commit_seq': (index + 1).toString(),
              'canonical_video_id': operation['video_id'],
            },
        ],
      };
    }
    expect(path, '/v1/sync/pull');
    pulls++;
    if (fail) throw const ConnectionProtocolException('request_timed_out');
    return pullGate.future;
  }
}

void main() {
  const buttonKey = ValueKey('workspace-sync-status');

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'sync button opens settings in a new tab when unbound on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        SharedPreferences.setMockInitialValues({});
        final preferences = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          FluentApp(home: PageWorkspace(settings: AppSettings(preferences))),
        );
        await tester.pumpAndSettle();
        final button = find.byKey(buttonKey);
        final more = find.descendant(
          of: find.byType(WorkspaceAddressBar),
          matching: find.byIcon(system.FluentIcons.more_horizontal_20_regular),
        );
        expect(
          tester.getCenter(button).dx,
          lessThan(tester.getCenter(more).dx),
        );
        expect(
          tester.widget<AppTooltip>(button).message,
          'No server connected. Open settings',
        );
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<WorkspaceAddressBar>(find.byType(WorkspaceAddressBar))
              .address
              .host,
          'settings',
        );
        expect(find.text('Server connection'), findsOneWidget);
        if (platform == TargetPlatform.windows) {
          expect(
            tester
                .widget<DesktopTabStrip>(find.byType(DesktopTabStrip))
                .navigation
                .tabs,
            hasLength(2),
          );
        } else {
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('mobile-Tabs')),
              matching: find.text('2'),
            ),
            findsOneWidget,
          );
        }
      },
    );
  }

  testWidgets(
    'sync button reports unstaged changes, busy, success and failure',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final origin = Uri.https('fixture.example.test');
      final profile = ConnectionProfile(
        origin: origin,
        deviceId: 'fixture-device',
        deviceSeed: 'fixture-only',
        charter: const {
          'tenant_id': 'fixture-tenant',
          'library_id': 'fixture-library',
        },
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
      final storage = MemoryConnectionStorage();
      await storage.writeProfile(jsonEncode(profile.toJson()));
      SharedPreferences.setMockInitialValues({
        'favorites': [
          jsonEncode({
            'source': 'https://video.example.test/clip.mp4',
            'title': 'Pending favorite',
          }),
          jsonEncode({
            'source': 'file:///local.mp4',
            'title': 'Local-only favorite',
          }),
        ],
      });
      final preferences = await SharedPreferences.getInstance();
      final protocol = _SyncProtocol();
      await tester.pumpWidget(
        FluentApp(
          home: PageWorkspace(
            settings: AppSettings(preferences),
            serverStorage: storage,
            serverProtocol: protocol,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final button = find.byKey(buttonKey);
      final iconButton = find.descendant(
        of: button,
        matching: find.byType(IconButton),
      );
      expect(
        tester.widget<AppTooltip>(button).message,
        'Local changes to sync. Sync now',
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tester.widget<AppTooltip>(button).message, 'Syncing favorites');
      expect(tester.widget<IconButton>(iconButton).onPressed, isNull);
      expect(protocol.pulls, 1);

      protocol.pullGate.complete({
        'high_water_mark': '1',
        'changes': <Object?>[],
        'next_cursor': 'fixture-cursor',
        'has_more': false,
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<AppTooltip>(button).message,
        'Favorites synced. Sync again',
      );
      protocol.fail = true;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(protocol.pulls, 2);
      expect(
        tester.widget<AppTooltip>(button).message,
        'Sync error. Open settings',
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<WorkspaceAddressBar>(find.byType(WorkspaceAddressBar))
            .address
            .host,
        'settings',
      );
      expect(find.text('Server connection'), findsOneWidget);
    },
  );
}
