import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' as m;
import 'package:p4player/buffered_slider_track.dart';
import 'package:p4player/controls.dart';
import 'package:p4player/playback_bar.dart';
import 'package:p4player/playback_cache.dart';
import 'package:p4player/player_chrome.dart';

Finder control(String label) =>
    find.byWidgetPredicate((w) => w is AppTooltip && w.message == label);

void main() {
  testWidgets(
    'windowed playback keeps a usable seek track in the control row',
    (tester) async {
      final previews = <Duration>[];
      final seeks = <Duration>[];
      final actions = <PlayerAction>[];
      const buffered = [
        BufferedRange(Duration(seconds: 15), Duration(seconds: 35)),
      ];

      Future<void> render(
        double width, {
        bool full = false,
        double scale = 1,
      }) => tester.pumpWidget(
        FluentApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Center(
              child: SizedBox(
                width: width,
                child: PlaybackBar(
                  width: width,
                  title: 'Video',
                  position: const Duration(seconds: 15),
                  duration: const Duration(minutes: 2),
                  canSeek: true,
                  buffered: buffered,
                  playing: true,
                  rate: 1,
                  volume: 100,
                  favorite: false,
                  full: full,
                  onAction: actions.add,
                  onRate: (_) {},
                  onFavorite: () {},
                  onSavePrivate: () {},
                  onPreview: previews.add,
                  onSeek: seeks.add,
                ),
              ),
            ),
          ),
        ),
      );

      final seek = find.byType(m.Slider);
      final play = control('Play / pause');
      final fullscreen = control('Fullscreen');
      for (final (width, scale) in [
        (180.0, 1.0),
        (220.0, 1.0),
        (260.0, 1.0),
        (320.0, 2.0),
        (390.0, 1.0),
        (550.0, 2.0),
        (740.0, 1.0),
      ]) {
        await render(width, scale: scale);
        expect(
          tester.takeException(),
          isNull,
          reason: 'width=$width scale=$scale',
        );
        final seekBounds = tester.getRect(seek);
        expect(seekBounds.width, greaterThan(60));
        expect(
          seekBounds.left,
          greaterThanOrEqualTo(tester.getRect(play).right),
        );
        expect(
          seekBounds.right,
          lessThanOrEqualTo(tester.getRect(fullscreen).left),
        );
        expect(seekBounds.center.dy, closeTo(tester.getCenter(play).dy, 0.1));
      }

      final track =
          tester
                  .widget<m.SliderTheme>(
                    find
                        .ancestor(
                          of: seek,
                          matching: find.byType(m.SliderTheme),
                        )
                        .first,
                  )
                  .data
                  .trackShape
              as BufferedSliderTrack;
      expect(track.ranges, buffered);

      await render(72);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(seek).width, greaterThan(0));
      expect(
        tester.getCenter(seek).dy,
        closeTo(tester.getCenter(play).dy, 0.1),
      );

      await render(390);
      expect(find.text('00:15 / 02:00'), findsOneWidget);
      final bounds = tester.getRect(seek);
      final drag = await tester.startGesture(
        Offset(bounds.left + bounds.width * 0.25, bounds.center.dy),
      );
      await drag.moveTo(Offset(bounds.right - 20, bounds.center.dy));
      await drag.up();
      await tester.pump();
      expect(previews, isNotEmpty);
      expect(seeks.single, greaterThan(const Duration(seconds: 60)));
      await tester.tap(fullscreen);
      await tester.pumpAndSettle();
      expect(actions.single, PlayerAction.fullscreen);

      await render(740, full: true);
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(seek).bottom,
        lessThanOrEqualTo(tester.getRect(play).top),
      );
      expect(tester.getSize(seek).width, greaterThan(690));
    },
  );
}
