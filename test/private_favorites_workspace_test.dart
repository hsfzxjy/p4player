import 'dart:async';
import 'dart:convert';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/private_favorite_auth.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:p4player/workspace_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'private tabs and navigation never appear in the session snapshot',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final session = WorkspaceSession(prefs);
      final registry = PageRegistry(
        [],
        PageDefinition(
          matches: (_) => true,
          title: (uri) => uri.host,
          build: (_, _) => const SizedBox.shrink(),
        ),
      );
      final nav = session.restore(registry);
      nav.newTab(Uri.parse('https://ordinary.example'));
      nav.newPrivateTab(Uri.parse('https://private.example'));
      nav.open(Uri.parse('https://secret.example'));
      nav.replaceCurrent(
        nav.active.page,
        Uri.parse('https://replacement.example'),
      );
      await session.flush();
      final stored = prefs.getString(WorkspaceSession.storageKey)!;
      expect(stored, contains('ordinary.example'));
      expect(stored, isNot(contains('private.example')));
      expect(stored, isNot(contains('secret.example')));
      expect(stored, isNot(contains('replacement.example')));
      nav.closePrivateTabs();
      expect(nav.tabs, hasLength(2));
      expect(nav.active.page.address.host, 'ordinary.example');
      nav.dispose();
    },
  );

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      'private favorites require verification and lock manually ($platform)',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        SharedPreferences.setMockInitialValues({
          'favorites': [
            jsonEncode({
              'source': 'https://example.test/regular.mp4',
              'title': 'Ordinary fixture',
            }),
            jsonEncode({
              'source': 'https://example.test/hidden.mp4',
              'title': 'Sensitive fixture',
              'isPrivate': true,
            }),
          ],
        });
        final preferences = await SharedPreferences.getInstance();
        Completer<PrivateFavoriteVerification>? verification;
        await tester.pumpWidget(
          FluentApp(
            theme: AppPalette.day.theme,
            home: PageWorkspace(
              settings: AppSettings(preferences),
              initialAddress: favoritesAddress.toString(),
              authenticatePrivate: () =>
                  verification?.future ??
                  Future.value(PrivateFavoriteVerification.unavailable),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Ordinary fixture'), findsOneWidget);
        expect(find.text('Sensitive fixture'), findsNothing);
        final unlock = find.widgetWithText(Button, 'Private favorites');
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsNothing);
        expect(
          find.textContaining(
            platform == TargetPlatform.windows
                ? 'Sign-in options'
                : 'screen lock',
          ),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(Button, 'OK'));
        await tester.pumpAndSettle();

        verification = Completer<PrivateFavoriteVerification>();
        await tester.tap(unlock);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        verification.complete(PrivateFavoriteVerification.verified);
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsOneWidget);
        expect(find.text('Ordinary fixture'), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsOneWidget);
        await tester.tap(find.widgetWithText(Button, 'Lock'));
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsNothing);
        expect(find.text('Ordinary fixture'), findsOneWidget);
        verification = Completer<PrivateFavoriteVerification>();
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsNothing);
        verification.complete(PrivateFavoriteVerification.incomplete);
        await tester.pumpAndSettle();
        expect(find.text('Sensitive fixture'), findsNothing);
        expect(
          preferences.getString(WorkspaceSession.storageKey),
          isNot(contains('private-favorites')),
        );
      },
    );
  }
}
