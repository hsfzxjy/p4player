import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/favorite_playback_button.dart';

void main() {
  testWidgets('a desktop primary click toggles the ordinary favorite', (
    tester,
  ) async {
    var toggles = 0;
    var privateSaves = 0;
    await tester.pumpWidget(
      FluentApp(
        home: Center(
          child: FavoritePlaybackButton(
            favorite: false,
            onToggle: () => toggles++,
            onSavePrivate: () => privateSaves++,
          ),
        ),
      ),
    );
    final star = find.byType(FavoritePlaybackButton);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(star));
    await mouse.down(tester.getCenter(star));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(toggles, 1);
    expect(privateSaves, 0);
  });
}
