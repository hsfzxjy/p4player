import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/controls.dart';
import 'package:p4player/main.dart';
import 'package:p4player/playback_bar.dart';
import 'package:p4player/playback_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> waitFor(
  WidgetTester tester,
  bool Function() check,
  String reason,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 40));
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  fail('Timed out: $reason');
}

const fixture = String.fromEnvironment('P4PLAYER_TAP_FIXTURE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android video controls and double taps work in both motion modes',
    skip: !Platform.isAndroid || fixture.isEmpty,
    (tester) async {
      MediaKit.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        P4PlayerApp(
          settings: settings,
          initialAddress: Uri.file(fixture).toString(),
        ),
      );
      final view = find.byType(PlaybackView);
      await waitFor(
        tester,
        () =>
            view.evaluate().isNotEmpty &&
            tester.widget<PlaybackView>(view).player.state.duration.inSeconds >=
                30,
        'the native player loads the local video',
      );
      final player = tester.widget<PlaybackView>(view).player;
      await player.pause();
      await player.seek(const Duration(seconds: 15));
      await waitFor(
        tester,
        () => (player.state.position.inMilliseconds - 15000).abs() < 300,
        'initial seek',
      );

      final bar = find.byType(PlaybackBar);
      final barOpacity = find.byWidgetPredicate(
        (widget) => widget is AnimatedOpacity && widget.child is PlaybackBar,
      );
      double opacity() => tester.widget<AnimatedOpacity>(barOpacity).opacity;

      Future<void> waitForTap() async {
        await tester.pump(const Duration(milliseconds: 350));
        await Future<void>.delayed(const Duration(milliseconds: 350));
        await tester.pump();
      }

      Future<void> tapSurface(Offset position) async {
        await tester.tapAt(position);
        await waitForTap();
      }

      Future<void> checkHiddenBarTaps() async {
        final playerBounds = tester.getRect(view);
        final picture = Offset(
          playerBounds.center.dx,
          (playerBounds.top + tester.getTopLeft(bar).dy) / 2,
        );
        final hiddenButton =
            tester.getRect(bar).bottomLeft + const Offset(24, -23);
        // Keep the bar's normal controls usable without forwarding the tap
        // to the video. Then pause again and isolate the reveal gesture.
        await tester.tapAt(hiddenButton);
        await waitFor(
          tester,
          () => player.state.playing,
          'visible play button',
        );
        expect(opacity(), 1);
        await player.pause();
        await waitForTap();

        for (final (label, position) in [
          ('bottom', hiddenButton),
          ('top', playerBounds.topLeft + const Offset(14, 14)),
          ('middle', picture),
        ]) {
          await tapSurface(picture);
          expect(opacity(), 0, reason: 'single tap hides the visible bar');
          await tapSurface(position);
          expect(opacity(), 1, reason: 'tap near the $label reveals the bar');
          expect(player.state.playing, isFalse);
        }
      }

      Future<void> doubleTap(double fraction) async {
        final rect = tester.getRect(view);
        final position = Offset(
          rect.left + rect.width * fraction,
          rect.top + rect.height * .45,
        );
        await tester.tapAt(position);
        await tester.pump(const Duration(milliseconds: 65));
        await Future<void>.delayed(const Duration(milliseconds: 65));
        await tester.tapAt(position);
        await tester.pump();
      }

      await checkHiddenBarTaps();
      await doubleTap(.17);
      await waitFor(
        tester,
        () => (player.state.position.inMilliseconds - 10000).abs() < 400,
        'left seeks backward 5 seconds',
      );
      await doubleTap(.83);
      await waitFor(
        tester,
        () => (player.state.position.inMilliseconds - 15000).abs() < 400,
        'right seeks forward 5 seconds',
      );
      await doubleTap(.5);
      await waitFor(
        tester,
        () => player.state.playing,
        'center resumes playback',
      );
      await tester.pump(const Duration(milliseconds: 360));
      await Future<void>.delayed(const Duration(milliseconds: 360));
      await doubleTap(.5);
      await waitFor(
        tester,
        () => !player.state.playing,
        'center pauses playback',
      );

      settings.setAnimations(false);
      settings.controls.touchDoubleTapActions
        ..[TapZone.center] = DoubleTapAction.none
        ..[TapZone.left] = DoubleTapAction.playPause
        ..[TapZone.right] = DoubleTapAction.backward;
      settings.saveControls();
      await tester.pump();
      await checkHiddenBarTaps();
      await doubleTap(.5);
      await tester.pump(const Duration(milliseconds: 400));
      expect(player.state.playing, isFalse);
      final before = player.state.position;
      await doubleTap(.83);
      await waitFor(
        tester,
        () =>
            (before.inMilliseconds -
                    player.state.position.inMilliseconds -
                    5000)
                .abs() <
            400,
        'reassigned right seeks backward with animations disabled',
      );
      await doubleTap(.17);
      await waitFor(
        tester,
        () => player.state.playing,
        'reassigned left resumes with animations disabled',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
    },
  );
}
