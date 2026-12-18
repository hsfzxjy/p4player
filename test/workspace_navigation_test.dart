import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/browser_page_memory.dart';
import 'package:p4player/workspace_navigation.dart';
import 'package:p4player/workspace_residency.dart';
import 'package:p4player/workspace_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test(
    'a failed favorite direct link is replaced without a Back trap',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final registry = PageRegistry([extra], standard);
      final session = WorkspaceSession(preferences);
      final nav = session.restore(registry);
      final page = Uri.https('video.example.test', '/watch');
      final direct = Uri.parse(
        'p4p://video?source=https%3A%2F%2Fmedia.example.test%2Fclip.mp4',
      );
      const id = '4b13365b-7789-4c31-8dc6-e231853020ae';
      nav.open(favoritesAddress);
      nav.open(direct, title: 'Saved clip', referer: page, favoriteId: id);
      final failed = nav.active.page;
      expect(
        nav.replaceCurrent(failed, page, title: 'Saved clip')?.favoriteId,
        id,
      );
      expect(nav.replaceCurrent(failed, page), isNull);
      expect(nav.active.entries.map((entry) => entry.address), [
        homeAddress,
        favoritesAddress,
        page,
      ]);
      await session.flush();
      nav.dispose();

      final restored = WorkspaceSession(preferences).restore(registry);
      expect(restored.active.page.favoriteId, id);
      expect(restored.active.page.address, page);
      restored.step(-1);
      expect(restored.active.page.address, favoritesAddress);
      restored.dispose();
    },
  );

  test(
    'session restores tab order and both independent history stacks',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final registry = PageRegistry([extra], standard);
      final session = WorkspaceSession(preferences);
      final nav = session.restore(registry);
      final a = Uri.https('example.com', '/first');
      final b = Uri.https('example.com', '/second');
      final c = Uri.https('example.com', '/third');
      nav.open(b, title: 'Second visit');
      final web = nav.active.page;
      web.browserMemory = BrowserPageMemory.restored([a, b, c], 1);
      nav.open(settingsAddress);
      nav.step(-1);
      nav.newTab(favoritesAddress);
      nav.newTab(Uri.parse('file:///Videos/test.mp4'));
      nav.activate(nav.tabs[1]);
      await session.flush();
      nav.dispose();

      final restored = WorkspaceSession(preferences).restore(registry);
      expect(restored.tabs.map((tab) => tab.page.address), [
        b,
        favoritesAddress,
        Uri.parse('file:///Videos/test.mp4'),
      ]);
      expect(restored.active, same(restored.tabs[1]));
      final tab = restored.tabs[0];
      expect(tab.page.title, 'Second visit');
      expect(tab.page.restored, isTrue);
      expect(tab.entries.map((page) => page.address), [
        homeAddress,
        b,
        settingsAddress,
      ]);
      expect(tab.canBack, isTrue);
      expect(tab.canForward, isTrue);
      expect(tab.page.browserMemory!.history, [a, b, c]);
      expect(tab.page.browserMemory!.index, 1);
      expect(tab.page.browserMemory!.lastAddress, b);
      expect(restored.tabs.last.page.memo, isNull);
      restored.dispose();

      final external = WorkspaceSession(preferences)
          .restore(registry, initial: c);
      expect(external.tabs.length, 4);
      expect(external.active.page.address, c);
      expect(external.active.page.restored, isFalse);
      external.dispose();
    },
  );

  test(
    'a damaged session salvages valid pages and recovers to Start',
    () async {
      SharedPreferences.setMockInitialValues({
        WorkspaceSession.storageKey: '''
      {"version":1,"active":10,"tabs":[null,{"index":1,"pages":[
      {"address":"p4p://favorites"},{"address":"not a URL"},
      {"address":"https://example.com/b","web":{"index":1,"urls":[
      "https://example.com/a","file:///invalid","https://example.com/c"]}}]}]}
      ''',
      });
      final preferences = await SharedPreferences.getInstance();
      final registry = PageRegistry([extra], standard);
      final partial = WorkspaceSession(preferences).restore(registry);
      expect(partial.tabs, hasLength(1));
      expect(partial.active.page.address, favoritesAddress);
      expect(partial.active.entries.last.browserMemory!.address.path, '/a');
      expect(partial.active.entries.last.browserMemory!.canStep(1), isTrue);
      partial.dispose();

      await preferences.setString(WorkspaceSession.storageKey, '{broken');
      final start = WorkspaceSession(preferences).restore(registry);
      expect(start.active.page.address, homeAddress);
      start.dispose();
    },
  );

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
