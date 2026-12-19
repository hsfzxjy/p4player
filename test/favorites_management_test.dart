import 'dart:convert';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/favorite_management_list.dart';
import 'package:p4player/page_workspace.dart';
import 'package:p4player/private_favorite_auth.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final (platform, size) in [
    (TargetPlatform.windows, const Size(1024, 720)),
    (TargetPlatform.android, const Size(360, 720)),
  ]) {
    testWidgets('manage matching favorites across pages on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final prefs = await _seed();
      final settings = AppSettings(prefs);
      await tester.pumpWidget(
        FluentApp(
          theme: AppPalette.day.theme,
          home: PageWorkspace(
            settings: settings,
            initialAddress: favoritesAddress.toString(),
            authenticatePrivate: () async =>
                PrivateFavoriteVerification.verified,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FavoriteManagementRow), findsNothing);

      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byTooltip('Compact list view'));
      final rows = find.byType(FavoriteManagementRow);
      expect(rows, findsWidgets);
      await tap(find.text('Match 25'));
      expect(find.text('1 selected'), findsOneWidget);
      await tap(find.byTooltip('Clear selection'));
      expect(find.text('0 selected'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('favorites-search')),
        'Match',
      );
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Select all matching favorites'));
      expect(find.text('25 selected'), findsOneWidget);
      await tap(find.byTooltip('Remove selected favorites'));
      expect(find.text('Remove favorites?'), findsOneWidget);
      await tap(find.widgetWithText(Button, 'Cancel'));
      expect(find.text('25 selected'), findsOneWidget);

      await tap(find.byTooltip('Move selected to Private favorites'));
      expect(find.text('No matching videos'), findsOneWidget);
      expect(
        _records(prefs).where((entry) => entry['isPrivate'] == true),
        hasLength(25),
      );
      await tap(find.widgetWithText(Button, 'Private favorites'));
      await tap(find.byTooltip('Compact list view'));
      await tap(find.byTooltip('Select all matching favorites'));
      await tap(find.byTooltip('Move selected to Favorites'));
      expect(find.text('Move to Favorites?'), findsOneWidget);
      await tap(find.widgetWithText(Button, 'Cancel'));
      await tap(find.byTooltip('Remove selected favorites'));
      await tap(find.widgetWithText(FilledButton, 'Remove'));
      expect(find.text('No favorites yet'), findsOneWidget);
      expect(_records(prefs).map((entry) => entry['title']), ['Keep']);
      await tap(find.widgetWithText(Button, 'Lock'));
      await tap(find.byTooltip('Compact list view'));
      expect(find.byType(FavoriteManagementRow), findsOneWidget);
      await tap(find.byTooltip('Card view'));
      expect(rows, findsNothing);
      expect(find.text('Keep'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
    });
  }
}

Future<SharedPreferences> _seed() {
  SharedPreferences.setMockInitialValues({
    'favorites': [
      jsonEncode({'source': 'https://example.test/keep.mp4', 'title': 'Keep'}),
      for (var index = 1; index <= 25; index++)
        jsonEncode({
          'source': 'https://example.test/$index.mp4',
          'title': 'Match $index',
        }),
    ],
  });
  return SharedPreferences.getInstance();
}

Iterable<Map<String, dynamic>> _records(SharedPreferences prefs) => prefs
    .getStringList('favorites')!
    .map((raw) => jsonDecode(raw) as Map<String, dynamic>);
