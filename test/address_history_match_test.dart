import 'package:flutter_test/flutter_test.dart';
import 'package:p4player/address_history_match.dart';
import 'package:p4player/browser_history.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('matches titles and URLs, including abbreviations and typos', () async {
    SharedPreferences.setMockInitialValues({
      'embeddedBrowserHistory': ['https://legacy.example/archive'],
    });
    final history = BrowserHistory(await SharedPreferences.getInstance());
    final video = Uri.parse('https://media.example/2026/watch');
    history.record(video);
    history.updateTitle(video, 'Wildlife Documentary');
    final chinese = Uri.parse('https://example.net/%E9%BB%84%E9%87%91');
    history.record(chinese, title: '今日新闻');
    history.record(Uri.parse('https://example.org/%FF'));
    expect(
      matchAddressHistory(history, 'wildlife media').single.address,
      video,
    );
    expect(matchAddressHistory(history, 'wldlf').single.address, video);
    expect(matchAddressHistory(history, 'wildlfie').single.address, video);
    expect(matchAddressHistory(history, 'documntary').single.address, video);
    expect(matchAddressHistory(history, '今日').single.address, chinese);
    expect(matchAddressHistory(history, '黄金').single.address, chinese);
    expect(matchAddressHistory(history, 'legacy').single.title, isNull);
    expect(matchAddressHistory(history, '    '), isEmpty);
    expect(matchAddressHistory(history, 'wildlife absent'), isEmpty);
  });

  test('ranks stronger matches, breaks ties by recency, caps at five and persists titles', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final history = BrowserHistory(prefs);
    final exact = Uri.parse('https://exact.example/watch');
    history.record(exact, title: 'Concert');
    for (var i = 0; i < 7; i++) {
      history.record(
        Uri.parse('https://other.example/$i'),
        title: 'Live concert',
      );
    }
    final reopened = BrowserHistory(prefs);
    final results = matchAddressHistory(reopened, 'CONCERT');
    expect(results.first, (address: exact, title: 'Concert'));
    expect(results.skip(1).map((hit) => hit.address.path), [
      '/6',
      '/5',
      '/4',
      '/3',
    ]);
    reopened.clear();
    expect(matchAddressHistory(BrowserHistory(prefs), 'concert'), isEmpty);
    history.updateTitle(Uri.parse('https://not-visited.example'), 'Hidden');
    expect(history.titleFor(Uri.parse('https://not-visited.example')), isNull);
  });
}
