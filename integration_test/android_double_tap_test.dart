import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/controls.dart';
import 'package:p4player/main.dart';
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
    'Android video double taps honor all three zones and motion modes',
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
