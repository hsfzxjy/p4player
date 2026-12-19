import 'package:fluent_ui/fluent_ui.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart' as system;
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/favorite_playback_button.dart';
import 'package:p4player/player_chrome.dart';

void main() {
  testWidgets(
    'ordinary and private stars act separately and show their state',
    (tester) async {
      var toggles = 0;
      var privateSaves = 0;
      Future<void> render({bool saved = false, bool privateSaved = false}) =>
          tester.pumpWidget(
            FluentApp(
              home: Center(
                child: FavoritePlaybackButton(
                  favorite: saved,
                  privateFavorite: privateSaved,
                  onToggle: () => toggles++,
                  onSavePrivate: () => privateSaves++,
                ),
              ),
            ),
          );

      final ordinary = find.byWidgetPredicate(
        (w) => w is AppTooltip && w.message == 'Save to ordinary favorites',
      );
      final private = find.byWidgetPredicate(
        (w) => w is AppTooltip && w.message == 'Save to private favorites',
      );
      final highlighted = find.byIcon(
        system.FluentIcons.star_checkmark_20_regular,
      );
      await render();
      expect(
        find.byIcon(system.FluentIcons.lock_closed_12_filled),
        findsOneWidget,
      );
      expect(highlighted, findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(ordinary));
      await mouse.down(tester.getCenter(ordinary));
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect((toggles, privateSaves), (1, 0));

      await tester.tap(private);
      await tester.pumpAndSettle();
      expect((toggles, privateSaves), (1, 1));
      await render(privateSaved: true);
      expect(highlighted, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is AppTooltip && w.message == 'Saved to private favorites',
        ),
        findsOneWidget,
      );
      await render(saved: true);
      expect(highlighted, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is AppTooltip && w.message == 'Remove ordinary favorite',
        ),
        findsOneWidget,
      );
    },
  );
}
