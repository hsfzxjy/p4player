import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/browser_history.dart';
import 'package:p4player/workspace_address_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'mobile refresh stays inside the idle address without focusing it',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final history = BrowserHistory(await SharedPreferences.getInstance());
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final address = Uri.parse('https://fixture.example.test/page');
      var refreshes = 0;
      void ignore() {}

      await tester.pumpWidget(
        FluentApp(
          home: WorkspaceAddressBar(
            address: address,
            title: 'Fixture page',
            owner: address,
            focus: focus,
            history: history,
            mobile: true,
            onSubmit: (_) => true,
            onRefresh: () => refreshes++,
            onOpenFile: ignore,
            onHome: ignore,
            onSettings: ignore,
            onFavorites: ignore,
            onHistory: ignore,
          ),
        ),
      );
      final refresh = find.byKey(const ValueKey('mobile-address-refresh'));
      final title = find.byKey(const ValueKey('workspace-address-title'));
      final refreshBounds = tester.getRect(refresh);
      final titleBounds = tester.getRect(title);
      expect(titleBounds.contains(refreshBounds.center), isTrue);
      expect(refreshBounds.center.dx, greaterThan(titleBounds.center.dx));
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      expect(focus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      expect(refresh, findsNothing);
      focus.unfocus();
      await tester.pumpAndSettle();
      expect(refresh, findsOneWidget);
    },
  );
}
