import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/favorite_details_dialog.dart';
import 'package:p4player/favorites.dart';
import 'package:p4player/server_connection/sync_records.dart';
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

  testWidgets(
    'compact night favorites show metadata without starting playback',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 560);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final source = Uri.parse('https://example.test/source');
      final destination = <Uri>[];
      await tester.pumpWidget(
        FluentApp(
          theme: AppPalette.night.theme,
          home: FavoritesPanel(
            items: [
              VideoRecord(
                'https://example.test/video.mp4',
                'Sample favorite',
                page: source,
                details: const VideoDetails(
                  width: 1920,
                  height: 1080,
                  duration: Duration(minutes: 2, seconds: 15),
                  context: ['A saved caption'],
                ),
              ),
            ],
            onOpen: (_) => fail('Opening details must not start playback'),
            onRemove: (_) =>
                fail('Opening details must not remove the favorite'),
            onOpenWebPage: destination.add,
          ),
        ),
      );
      await tester.tap(find.byTooltip('Video details'));
      await tester.pumpAndSettle();
      expect(find.text('Resolution: 1920×1080'), findsOneWidget);
      expect(find.text('Duration: 02:15'), findsOneWidget);
      expect(find.text('A saved caption'), findsOneWidget);
      expect(find.byType(HyperlinkButton), findsNWidgets(2));
      await tester.tap(find.text(source.toString()));
      await tester.pumpAndSettle();
      expect(destination, [source]);
      expect(find.byType(ContentDialog), findsNothing);
    },
  );

  testWidgets(
    'server metadata lists page and playback links without duplicates',
    (tester) async {
      const pageUrl = 'https://example.test/page';
      const mediaUrl = 'https://example.test/media.mp4';
      final remote = RemoteFavorite.tryParse({
        'video_id': '12345678-1234-4321-8444-123456789abc',
        'title': 'Server title',
        'page_url': pageUrl,
        'playback_sources': [
          {'kind': 'direct_media', 'url': mediaUrl},
          {'kind': 'web_page', 'url': pageUrl},
        ],
      })!;
      await tester.pumpWidget(
        FluentApp(
          home: FavoriteDetailsDialog(
            video: VideoRecord(
              'p4p://server-video/${remote.videoId}',
              remote.title,
            ),
            allowWebNavigation: true,
            loadRemote: () async => remote,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Source page'), findsOneWidget);
      expect(find.text(pageUrl), findsOneWidget);
      expect(find.text(mediaUrl), findsOneWidget);
      expect(find.byType(HyperlinkButton), findsNWidgets(2));
    },
  );
}
