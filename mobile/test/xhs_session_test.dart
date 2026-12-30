import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/xhs_account_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fake_web_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mixsocial/core');
  const marker = 'xhs.unverifiedTransfer';
  const session = {'name': 'web_session', 'value': 'new'};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late FakeWebView web;
  late SharedPreferencesAsync prefs;
  late List<MethodCall> calls;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
    web = FakeWebView();
    WebViewPlatform.instance = web;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      web.cookies.clear();
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('guest cookies leave an existing XHS WebView session intact', () async {
    web.cookies.add(
      const WebViewCookie(
        name: 'web_session',
        value: 'original',
        domain: 'www.xiaohongshu.com',
      ),
    );
    final source = await XhsWebSource.create();
    await source.importCookiesFromTransfer([
      {'name': 'guest', 'value': 'guest'},
    ]);
    expect(calls, isEmpty);
    expect(web.requests, isEmpty);
    expect(
      (await source.exportCookiesForTransfer()).single['value'],
      'original',
    );
    expect(await prefs.getBool(marker), isNull);
  });

  testWidgets(
    'interrupted import clears cookies before making startup reads available',
    (tester) async {
      await prefs.setBool(marker, true);
      final clear = Completer<void>();
      final started = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'web.clearSession');
        expect(call.arguments, {'source': 'xhs'});
        calls.add(call);
        if (!started.isCompleted) started.complete();
        await clear.future;
        return null;
      });
      const ref = ContentRef(source: SourceId.xhs, id: 'note');
      final open = XhsWebSource.create().then((source) async {
        await source.openContentPage(ref);
        return source;
      });
      await started.future;
      expect(await prefs.getBool(marker), isTrue);
      expect(web.requests, isEmpty);
      clear.complete();
      final source = await open;
      expect(web.requests.single.path, '/explore/note');
      expect(await prefs.getBool(marker), isNull);
      web.result = (_) => false;
      final status = source.isLoggedIn();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(await status, isFalse);
      expect(web.scripts, contains(xhsLoginStatusScript));
      await XhsWebSource.create();
      expect(calls, hasLength(1));
    },
  );

  test('failed startup cookie cleanup prevents source creation', () async {
    await prefs.setBool(marker, true);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'AUTH'),
    );
    await expectLater(XhsWebSource.create(), throwsA(isA<PlatformException>()));
    expect(web.requests, isEmpty);
    expect(await prefs.getBool(marker), isTrue);
  });

  testWidgets(
    'a cancelled explore callback cannot verify the imported session',
    (tester) async {
      web.autoFinish = false;
      web.result = (_) => '{"id":"99"}';
      final source = await XhsWebSource.create();
      final stale = expectLater(
        source.browse(FeedChannel.recommend),
        throwsA(isA<MixsocialCoreException>()),
      );
      await tester.pump();
      final original = web.requests.single;
      final importing = source.importCookiesFromTransfer([session]);
      await tester.pump();
      await stale;
      final fresh = web.requests.last;
      expect(fresh.queryParameters['_'], isNotEmpty);
      web.finish(original.toString());
      web.finish(fresh.replace(queryParameters: {'_': 'stale'}).toString());
      web.finish('about:blank');
      await tester.pump();
      expect(web.scripts, isEmpty);
      expect(await prefs.getBool(marker), isTrue);
      web.finish(fresh.toString());
      await tester.pump();
      await importing;
      expect(web.scripts, [xhsCurrentProfileScript]);
      expect(await prefs.getBool(marker), isNull);
    },
  );

  testWidgets(
    'search pagination retry resumes confirmed filters within its next deadline',
    (tester) async {
      web.autoFinish = false;
      final feed = xhsFeedScript.replaceAll('state.feed', 'state.search');
      web.result = (script) {
        if (script != feed) return true;
        return jsonEncode({
          'hasMore': true,
          'items': [
            for (var i = 0; i <= web.scrolls; i++)
              {
                'ref': {'source': 'xhs', 'id': '$i'},
              },
          ],
        });
      };
      final source = await XhsWebSource.create();
      source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
      Future<FeedPage> page() => CoreRequest(
        const Duration(seconds: 2),
      ).run(() => source.search('cats', cursor: '1'));
      final timeout = expectLater(page(), throwsA(isA<TimeoutException>()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      web.finish(web.requests.single.toString());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await timeout;
      final retry = page();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 580));
      await tester.pump(const Duration(milliseconds: 250));
      expect(web.requests, hasLength(1));
      expect(
        web.scripts.where(
          (s) => s == xhsSelectSearchFilterScript('排序依据', '最新'),
        ),
        hasLength(1),
      );
      expect(web.scrolls, 1);
      expect((await retry).nextCursor, '2');
    },
  );

  testWidgets('navigate timeout stops loading unconditionally', (tester) async {
    web.autoFinish = false;
    final source = await XhsWebSource.create();
    final detail = source.controller.platform as FakeWebViewController;
    final pending = expectLater(
      source.openContentPage(const ContentRef(source: SourceId.xhs, id: 'n1')),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 45));
    await pending;
    expect(detail.commands, contains('window.stop()'));
  });

  testWidgets(
    'ignores stale callbacks before onPageStarted and matches profile tab query',
    (tester) async {
      web.autoStart = false;
      web.autoFinish = false;
      web.result = (script) => script == xhsProfileScript('u1', '', 'fav')
          ? '{"ref":{"source":"xhs","id":"u1"}}'
          : 'false';
      final source = await XhsWebSource.create();
      final detail = source.controller.platform as FakeWebViewController;
      const profile = ProfileRef(source: SourceId.xhs, id: 'u1');
      final loading = source.profile(profile, section: ProfileSection.favorites);
      await tester.pump();
      final target = detail.requests.single;
      final wrongTab = target.replace(
        queryParameters: Map<String, String>.from(target.queryParameters)
          ..remove('tab'),
      );
      // Stale callbacks before onPageStarted must be ignored even for the exact URL.
      detail.finish(target.toString());
      detail.fail(
        WebResourceError(
          errorCode: -2,
          description: 'stale error',
          isForMainFrame: true,
          url: target.toString(),
        ),
      );
      // Wrong tab query must not start or finish the navigation.
      detail.start(wrongTab.toString());
      detail.finish(wrongTab.toString());
      await tester.pump();
      expect(detail.scripts, isEmpty);
      // Once the matching target starts, wrong tab still cannot finish it.
      detail.start(target.toString());
      detail.finish(wrongTab.toString());
      await tester.pump();
      expect(detail.scripts, isEmpty);
      detail.finish(target.toString());
      await tester.pump();
      expect((await loading).ref.id, 'u1');
    },
  );

  testWidgets('awaits pending window.stop before dispatching next loadRequest', (
    tester,
  ) async {
    web.autoFinish = false;
    final stopGate = Completer<void>();
    web.onRunJavaScript = (script) =>
        script == 'window.stop()' ? stopGate.future : Future<void>.value();
    final source = await XhsWebSource.create();
    final detail = source.controller.platform as FakeWebViewController;
    final first = expectLater(
      source.openContentPage(const ContentRef(source: SourceId.xhs, id: 'n1')),
      throwsA(isA<MixsocialCoreException>()),
    );
    await tester.pump();
    expect(detail.requests.map((u) => u.path), ['/explore/n1']);
    final second = source.openContentPage(
      const ContentRef(source: SourceId.xhs, id: 'n2'),
    );
    await tester.pump();
    await first;
    // Second navigation must wait until the previous window.stop() completes.
    expect(detail.requests.map((u) => u.path), ['/explore/n1']);
    web.autoFinish = true;
    stopGate.complete();
    await tester.pump();
    await second;
    expect(detail.requests.map((u) => u.path), ['/explore/n1', '/explore/n2']);
  });
}
