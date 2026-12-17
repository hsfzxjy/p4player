import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/media_url_dialog.dart';
import 'package:p4player/web_video_resolver.dart';

void main() {
  testWidgets(
    'multi-video dialog lists all results and returns the clicked entry',
    (tester) async {
      final first = WebVideo(
        Uri.parse('https://example.com/top.m3u8'),
        title: 'First clip',
      );
      final second = WebVideo(
        Uri.parse('https://example.com/next.mp4'),
        title: 'Second clip',
      );
      WebVideo? chosen;

      await tester.pumpWidget(
        FluentApp(
          home: Builder(
            builder: (context) => Center(
              child: Button(
                child: const Text('Discover'),
                onPressed: () async {
                  chosen = await showDialog<WebVideo>(
                    context: context,
                    builder: (_) => WebVideoPicker(videos: [first, second]),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Discover'));
      await tester.pumpAndSettle();
      expect(find.text('Videos found (2)'), findsOneWidget);
      expect(find.text('1. First clip'), findsOneWidget);
      expect(find.text('2. Second clip'), findsOneWidget);
      await tester.tap(find.text('2. Second clip'));
      await tester.pumpAndSettle();
      expect(chosen, same(second));
    },
  );
}
