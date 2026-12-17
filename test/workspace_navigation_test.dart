import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/browser_page_memory.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:p4player/workspace_residency.dart';

Widget blank(PageEntry _, bool _) => const SizedBox.shrink();

final standard = PageDefinition(
  matches: (_) => true,
  title: (uri) => uri.host,
  build: blank,
);
final extra = PageDefinition(
  matches: (uri) => uri.scheme == 'custom' || uri.scheme == 'https',
  title: (uri) => 'Custom content',
  build: blank,
  retainsResources: true,
);

void main() {
  test(
    'address parsing supports internal, file, web and additional schemes',
    () {
      expect(workspaceAddress('p4p://settings'), settingsAddress);
      expect(
        workspaceAddress('file:///Videos/a%20b.mp4')!.pathSegments.last,
        'a b.mp4',
      );
      expect(
        workspaceAddress('example.com/watch').toString(),
        'https://example.com/watch',
      );
      expect(workspaceAddress('custom://library/shelf')!.scheme, 'custom');
      expect(workspaceAddress('https://user:secret@example.com/'), isNull);
      expect(workspaceAddress('not an address'), isNull);
    },
  );

  test('tabs own independent histories and accept open-ended handlers', () {
    final nav = WorkspaceNavigation(PageRegistry([extra], standard));
    final start = nav.active;
    final custom = Uri.parse('custom://library/shelf');
    nav.open(custom);
    final page = nav.active.page;
    expect(page.definition, same(extra));
    nav.newTab(settingsAddress);
    final settings = nav.active;
    expect(settings.canBack, isFalse);
    nav.activate(start);
    nav.step(-1);
    expect(start.page.address, homeAddress);
    expect(start.canForward, isTrue);
    nav.step(1);
    expect(start.page, same(page));
    nav.openInternal(settingsAddress);
    expect(nav.active, same(settings));
    nav.close(settings);
    expect(nav.active, same(start));
    nav.close(start);
    expect(nav.tabs.single.page.address, homeAddress);
    nav.dispose();
  });

  testWidgets('warm views expire or are reclaimed under pressure', (
    tester,
  ) async {
    final nav = WorkspaceNavigation(PageRegistry([extra], standard));
    final a = Uri.parse('https://a.example');
    final b = Uri.parse('https://b.example');
    final c = Uri.parse('https://c.example');
    var expired = 0;
    final resident = WorkspaceResidency(
      () => expired++,
      linger: const Duration(seconds: 10),
      maxWarm: 1,
    );
    nav.open(a);
    final first = nav.active.page;
    resident.update(first, nav.entries);
    nav.newTab(b);
    final second = nav.active.page;
    resident.update(second, nav.entries);
    expect(resident.pages, [first, second]);
    nav.newTab(c);
    final third = nav.active.page;
    resident.update(third, nav.entries);
    expect(resident.pages, [second, third]);
    await tester.pump(const Duration(seconds: 11));
    expect(resident.pages, [third]);
    expect(expired, 1);
    nav.step(-1);
    resident.dispose();
    nav.dispose();
  });

  test(
    'a reclaimed WebView retains surrounding URL history until branching',
    () {
      final a = Uri.https('example.com', '/a');
      final b = Uri.https('example.com', '/b');
      final c = Uri.https('example.com', '/c');
      final d = Uri.https('example.com', '/d');
      final memory = BrowserPageMemory(a);
      BrowserLiveHistory(memory).update([a, b, c], 1);
      expect(memory.address, b);
      final fresh = BrowserLiveHistory(memory);
      fresh.update([b], 0);
      expect(memory.canStep(-1), isTrue);
      expect(memory.canStep(1), isTrue);
      expect(fresh.canStep(1), isFalse);
      fresh.update([b, d], 1);
      expect(memory.history, [a, b, d]);
      expect(memory.address, d);
      expect(fresh.canStep(-1), isTrue);
      memory.restoreStep(-1);
      expect(memory.address, b);
    },
  );
}
