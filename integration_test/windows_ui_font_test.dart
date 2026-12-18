import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:p4player/app_settings.dart';
import 'package:p4player/app_theme.dart';
import 'package:p4player/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows renders the bundled text font without a system install',
    (tester) async {
      final asset = await rootBundle.load(windowsUiFontAsset);
      expect(asset.getUint32(0), 0x00010000);
      expect(
        await rootBundle.loadString('fonts/OFL.txt'),
        contains('SIL Open Font License'),
      );
      await loadWindowsUiFont();

      double width(String family) {
        final painter = TextPainter(
          text: TextSpan(
            text: 'Hamburger123',
            style: TextStyle(
              fontFamily: family,
              fontSize: 35,
              fontWeight: FontWeight.w400,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final result = painter.width;
        painter.dispose();
        return result;
      }

      expect(
        width(windowsUiFontFamily),
        isNot(closeTo(width('Segoe UI'), 0.1)),
      );
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettings(await SharedPreferences.getInstance());
      await tester.pumpWidget(P4PlayerApp(settings: settings));
      final home = tester.element(
        find.text('Open a video or browse to a page.'),
      );
      expect(DefaultTextStyle.of(home).style.fontFamily, windowsUiFontFamily);
      await tester.pumpWidget(const SizedBox.shrink());
      settings.dispose();
    },
    skip: !Platform.isWindows,
  );
}
