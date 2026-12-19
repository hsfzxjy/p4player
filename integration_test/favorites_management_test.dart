import 'dart:convert';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/main.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Real app: switch favorites view and remove multiple entries', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'favorites': [
        for (final title in ['First demo', 'Second demo'])
          jsonEncode({
            'source': 'https://example.test/$title.mp4',
            'title': title,
          }),
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings(prefs);
    await tester.pumpWidget(
      P4PlayerApp(
        settings: settings,
        initialAddress: favoritesAddress.toString(),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('Compact list view'));
    await tap(find.byTooltip('Select all matching favorites'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(find.byTooltip('Remove selected favorites'));
    await tap(find.widgetWithText(FilledButton, 'Remove'));
    expect(find.text('No favorites yet'), findsOneWidget);
    expect(prefs.getStringList('favorites'), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    settings.dispose();
  });
}
