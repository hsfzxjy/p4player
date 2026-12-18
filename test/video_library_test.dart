import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/favorites_panel.dart';
import 'package:p4player/video_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('preserves legacy favorites and indexes saved video context', () async {
    SharedPreferences.setMockInitialValues({
      'favorites': [
        '["https://example.test/one","Legacy","https://example.test/article"]',
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    final favorites = FavoriteStore(prefs);
    expect(favorites.items.single.page?.path, '/article');
    const details = VideoDetails(
      width: 1920,
      height: 1080,
      duration: Duration(seconds: 40),
      context: ['A mountain hiking route', '沿途可看到古桥'],
    );
    favorites.add(
      VideoRecord(
        'https://example.test/two',
        'Mountain trail',
        details: details,
      ),
    );
    final video = FavoriteStore(prefs).items.last;
    expect(video.matches(['trail', 'hiking', '古桥']), isTrue);
    expect(video.matches(['trail', 'vacation']), isFalse);
    expect(video.details.width, 1920);
    expect(video.details.duration, const Duration(seconds: 40));
  });

  testWidgets('favorites paginate and filter titles and context together', (
    tester,
  ) async {
    final videos = List.generate(
      15,
      (i) => VideoRecord(
        'https://example.test/$i',
        'Clip $i',
        details: VideoDetails(
          context: [i == 14 ? 'Mountain summit' : 'Town park'],
        ),
      ),
    );
    final opened = <String>[];
    await tester.pumpWidget(
      FluentApp(
        home: FavoritesPanel(
          items: videos,
          onOpen: (video) => opened.add(video.title),
          onRemove: (_) {},
        ),
      ),
    );
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('Clip 0'), findsOneWidget);
    final field = find.byType(TextBox);
    await tester.enterText(field, 'clip mountain');
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsNothing);
    expect(find.text('Clip 14'), findsOneWidget);
    expect(find.text('Clip 0'), findsNothing);
    await tester.tap(find.text('Clip 14'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(opened, ['Clip 14']);
  });
}
