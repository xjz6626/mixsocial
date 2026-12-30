import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/xhs_account_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_interaction_scripts.dart';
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
  const cookies = [
    {'name': 'web_session', 'value': 'new'},
  ];
  const note = ContentRef(source: SourceId.xhs, id: 'note');
  const author = ProfileRef(source: SourceId.xhs, id: 'author');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late FakeWebView web;
  late XhsWebSource source;
  late FakeWebViewController list;
  late FakeWebViewController detail;

  setUp(() async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    web = FakeWebView();
    WebViewPlatform.instance = web;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'web.clearSession');
      expect(call.arguments, {'source': 'xhs'});
      web.cookies.clear();
      return null;
    });
    source = await XhsWebSource.create();
    expect(web.controllers, hasLength(2));
    detail = source.controller.platform as FakeWebViewController;
    list = web.controllers.singleWhere((c) => c != detail);
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  void expectStorageClears(int count) {
    for (final controller in web.controllers) {
      final clears = controller.commands.where(
        (script) => script.contains('localStorage.clear();'),
      );
      expect(clears, hasLength(count));
      expect(clears, everyElement(contains('sessionStorage.clear();')));
      expect(
        clears,
        everyElement(
          contains("location.origin === 'https://www.xiaohongshu.com'"),
        ),
      );
    }
  }

  testWidgets('body renders before comments and reuses the open note', (
    tester,
  ) async {
    var reads = 0;
    web.result = (script) {
      expectSync(script, xhsDetailScript('note', ''));
      reads++;
      return jsonEncode({
        'ref': {'source': 'xhs', 'id': 'note'},
        'body': '正文',
        'location': '江苏',
        'stats': {'comments': 2},
        'comments': [
          if (reads >= 4) {'id': 'c', 'body': '第一条', 'location': '广东'},
          if (reads >= 5) {'id': 'd', 'body': '第二条'},
        ],
        'hasMore': reads == 4,
        'nextCursor': reads == 4 ? 'next' : '',
      });
    };
    final first = source.detail(note);
    await tester.pump();
    expect(reads, 1);
    expect(detail.commands, isNot(contains(xhsLoadMoreCommentsScript)));
    final body = await first;
    expect(body.body, '正文');
    expect(body.item.location, '江苏');
    expect(body.commentsPending, isTrue);
    expect(body.nextCursor, 'initial-comments');
    final pending = source.detailPage(note, cursor: body.nextCursor);
    await tester.pump();
    expect(reads, 2);
    expect(detail.commands, contains(xhsLoadMoreCommentsScript));
    await tester.pump(const Duration(milliseconds: 50));
    expect(reads, 3);
    await tester.pump(const Duration(milliseconds: 100));
    final initial = await pending;
    expect(initial.commentsPending, isFalse);
    expect(initial.comments.single.location, '广东');
    expect(initial.nextCursor, 'next');
    final last = await source.detailPage(note, cursor: initial.nextCursor);
    expect(last.comments, hasLength(2));
    expect(last.hasMore, isFalse);
    expect(detail.requests, hasLength(1));
    expect(list.requests, isEmpty);
  });

  testWidgets('following waits for changed feed IDs with adaptive polling', (
    tester,
  ) async {
    var snapshots = 0;
    web.result = (script) {
      if (script == xhsFeedIdsScript) return ++snapshots < 3 ? 'old' : 'new';
      if (script == xhsActivateChannelScript('关注')) return true;
      expectSync(script, xhsFeedScript);
      return '{"items":[{"ref":{"source":"xhs","id":"new"}}]}';
    };
    final pending = source.browse(FeedChannel.following);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(list.scripts, isNot(contains(xhsFeedScript)));
    await tester.pump(const Duration(milliseconds: 100));
    expect((await pending).items.single.ref.id, 'new');
    expect(detail.requests, isEmpty);
  });

  test('both controllers restrict navigation to HTTPS Xiaohongshu', () async {
    for (final controller in web.controllers) {
      for (final url in [
        'http://www.xiaohongshu.com/explore',
        'https://xiaohongshu.com.example.org/',
        'https://notxiaohongshu.com/',
        'javascript:alert(1)',
        'about:blank',
      ]) {
        expect(
          await controller.onNavigationRequest(
            NavigationRequest(url: url, isMainFrame: true),
          ),
          NavigationDecision.prevent,
        );
      }
      expect(
        await controller.onNavigationRequest(
          const NavigationRequest(
            url: 'https://www.xiaohongshu.com/explore',
            isMainFrame: true,
          ),
        ),
        NavigationDecision.navigate,
      );
    }
  });

  testWidgets('detail, profile, like and video preserve the live feed', (
    tester,
  ) async {
    web.result = (script) {
      if (script == xhsFeedScript) {
        return jsonEncode({
          'hasMore': true,
          'items': [
            for (var i = 0; i <= list.scrolls; i++)
              {
                'ref': {'source': 'xhs', 'id': '$i'},
              },
          ],
        });
      }
      if (script == xhsDetailScript('note', '')) {
        return '{"ref":{"source":"xhs","id":"note"}}';
      }
      if (script == xhsProfileScript('author', '', 'note')) {
        return '{"ref":{"source":"xhs","id":"author"}}';
      }
      if (script == xhsCurrentInteractionStateScript('note', 'liked')) {
        return false;
      }
      if (script.startsWith('window.__mixsocialXhsInteraction?.result(')) {
        return '{"status":"success"}';
      }
      return true;
    };
    final first = await source.browse(FeedChannel.recommend);
    expect(first.nextCursor, '1');
    expect((await source.detail(note)).item.ref.id, note.id);
    expect((await source.profile(author)).ref.id, author.id);
    await source.like(note, true);
    await source.openContentPage(note);
    expect(detail.scripts, contains(xhsClickInteractionScript('like')));
    expect(detail.requests.map((uri) => uri.path), [
      '/explore/note',
      '/user/profile/author',
      '/explore/note',
      '/explore/note',
    ]);
    final next = source.browse(FeedChannel.recommend, cursor: first.nextCursor);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect((await next).nextCursor, '2');
    expect(list.requests.single.path, '/explore');
    expect(list.scripts, everyElement(xhsFeedScript));
    expect(list.scrolls, 1);
    expect(detail.scrolls, 0);
  });

  test(
    'list emits new IDs across equal-size replacement, shrink, reorder and navigation',
    () async {
      var ids = ['a', 'b'];
      web.result = (script) => script == xhsFeedScript
          ? jsonEncode({
              'hasMore': true,
              'items': [
                for (final id in ids)
                  {
                    'ref': {'source': 'xhs', 'id': id},
                  },
              ],
            })
          : true;
      final first = await source.browse(FeedChannel.recommend);
      ids = ['b', 'c'];
      final second = await source.browse(
        FeedChannel.recommend,
        cursor: first.nextCursor,
      );
      expect(second.items.single.ref.id, 'c');
      ids = ['d'];
      final third = await source.browse(
        FeedChannel.recommend,
        cursor: second.nextCursor,
      );
      expect(third.items.single.ref.id, 'd');
      ids = ['c', 'a', 'e', 'e', 'd'];
      final fourth = await source.browse(
        FeedChannel.recommend,
        cursor: third.nextCursor,
      );
      expect(fourth.items.single.ref.id, 'e');
      expect(list.scrolls, 0);
      ids = ['a', 'b'];
      final fresh = await source.browse(FeedChannel.recommend);
      expect(fresh.items, hasLength(2));
      expect(fresh.nextCursor, isNot(first.nextCursor));
    },
  );

  testWidgets('content navigation leaves a pending filtered search intact', (
    tester,
  ) async {
    final feed = xhsFeedScript.replaceAll('state.feed', 'state.search');
    final select = xhsSelectSearchFilterScript('排序依据', '最新');
    web.result = (script) => script == feed ? '{"items":[]}' : true;
    source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
    final search = source.search('cats');
    await tester.pump();
    expect(list.scripts, contains(select));
    await source.openContentPage(note);
    await tester.pump(const Duration(milliseconds: 1080));
    await search;
    await source.search('cats', cursor: '1');
    expect(list.requests.single.path, '/search_result');
    expect(list.scripts.where((s) => s == select), hasLength(1));
    expect(detail.requests.single.path, '/explore/note');
    expect(detail.scripts, isEmpty);
  });

  testWidgets('import cancels both reads and holds list until verification', (
    tester,
  ) async {
    final cleared = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      await cleared.future;
      web.cookies.clear();
      return null;
    });
    web.autoFinish = false;
    web.result = (script) =>
        script == xhsCurrentProfileScript ? '{"id":"99"}' : '{"items":[]}';
    final cancelled = throwsA(
      isA<MixsocialCoreException>().having(
        (e) => e.cancelled,
        'cancelled',
        true,
      ),
    );
    final pendingList = expectLater(
      source.browse(FeedChannel.recommend),
      cancelled,
    );
    final pendingDetail = expectLater(source.detail(note), cancelled);
    await tester.pump();
    expect(list.requests.single.path, '/explore');
    expect(detail.requests.single.path, '/explore/note');
    final importing = source.importCookiesFromTransfer(cookies);
    final next = source.browse(FeedChannel.recommend);
    await tester.pump();
    await Future.wait([pendingList, pendingDetail]);
    for (final controller in web.controllers) {
      expect(controller.commands, contains('window.stop()'));
      expect(controller.requests, hasLength(1));
    }
    expectStorageClears(1);
    expect(web.cookies, isEmpty);
    expect(await SharedPreferencesAsync().getBool(marker), isTrue);
    cleared.complete();
    await tester.pump();
    expect(web.cookies.single.value, 'new');
    final verification = detail.requests.last;
    expect(verification.queryParameters['_'], isNotEmpty);
    list.finish(verification.toString());
    await tester.pump();
    expect(list.requests, hasLength(1));
    expect(web.scripts, isEmpty);
    await expectLater(source.like(note, true), throwsStateError);
    expect(await source.exportCookiesForTransfer(), isEmpty);
    web.autoFinish = true;
    detail.finish(verification.toString());
    await tester.pump();
    await importing;
    await next;
    expect(await SharedPreferencesAsync().getBool(marker), isNull);
    expect(detail.scripts, [xhsCurrentProfileScript]);
    expect(list.requests, hasLength(2));
    expect(list.scripts, [xhsFeedScript]);
  });

  test(
    'failed verification rolls back both sessions and blocks reads and writes',
    () async {
      web.result = (_) => '{"id":"0"}';
      await expectLater(
        source.importCookiesFromTransfer(cookies),
        throwsStateError,
      );
      expectStorageClears(2);
      expect(detail.unloads, 2);
      expect(list.unloads, 2);
      expect(await SharedPreferencesAsync().getBool(marker), isTrue);
      expect(web.cookies, isEmpty);
      await expectLater(source.browse(FeedChannel.recommend), throwsStateError);
      await expectLater(source.search('cats'), throwsStateError);
      await expectLater(source.openContentPage(note), throwsStateError);
      await expectLater(source.currentProfile(), throwsStateError);
      await expectLater(source.detailPage(note), throwsStateError);
      await expectLater(
        source.floorReplies(
          const ContentRef(source: SourceId.xhs, id: 'c1', parentId: 'note'),
        ),
        throwsStateError,
      );
      await expectLater(source.profile(author), throwsStateError);
      await expectLater(source.like(note, true), throwsStateError);
      expect(list.requests, isEmpty);
      expect(detail.requests, hasLength(1));
      web.result = (script) => script == xhsOpenLoginScript ? 'ready' : true;
      await source.openLogin();
      expect(detail.requests, hasLength(2));
    },
  );

  testWidgets(
    'failed account change normalizes errors for concurrent list and detail reads',
    (tester) async {
      final cleared = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (!cleared.isCompleted) await cleared.future;
        web.cookies.clear();
        return null;
      });
      final badCookies = [
        {'name': 'web_session', 'value': 'bad\nvalue'},
      ];
      final importing = expectLater(
        source.importCookiesFromTransfer(badCookies),
        throwsFormatException,
      );
      final waitingList = expectLater(
        source.browse(FeedChannel.recommend),
        throwsStateError,
      );
      final waitingDetail = expectLater(
        source.detailPage(note),
        throwsStateError,
      );
      final waitingProfile = expectLater(
        source.profile(author),
        throwsStateError,
      );
      await tester.pump();
      cleared.complete();
      await tester.pump();
      await Future.wait([
        importing,
        waitingList,
        waitingDetail,
        waitingProfile,
      ]);
      expect(list.requests, isEmpty);
      expect(detail.requests, isEmpty);
    },
  );

  test(
    'revocation and manual login clear both documents and invalidate the cursor',
    () async {
      web.result = (script) {
        if (script == xhsOpenLoginScript) return 'ready';
        if (script == xhsLoginStatusScript) return true;
        if (script == xhsCurrentProfileScript) return '{"id":"99"}';
        return '{"items":[]}';
      };
      await source.browse(FeedChannel.recommend);
      await source.revokeSession();
      expectStorageClears(1);
      await source.openLogin();
      expectStorageClears(2);
      await expectLater(source.browse(FeedChannel.recommend), throwsStateError);
      expect(list.requests, hasLength(1));
      expect(await source.isLoggedIn(), isTrue);
      expect(await SharedPreferencesAsync().getBool(marker), isNull);
      await source.browse(FeedChannel.recommend, cursor: '1');
      expect(list.requests, hasLength(2));
    },
  );

  testWidgets(
    'non-numeric cursor like more scrolls without throwing FormatException',
    (tester) async {
      web.result = (script) {
        if (script == xhsFeedScript) {
          return jsonEncode({
            'hasMore': true,
            'items': [
              for (var i = 0; i <= list.scrolls; i++)
                {
                  'ref': {'source': 'xhs', 'id': 'n$i'},
                },
            ],
          });
        }
        return true;
      };
      final first = await source.browse(FeedChannel.recommend);
      expect(first.items.single.ref.id, 'n0');
      final next = source.browse(FeedChannel.recommend, cursor: 'more');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final page = await next;
      expect(page.items.single.ref.id, 'n1');
      expect(list.scrolls, 1);
    },
  );

  testWidgets(
    'restored search session scrolls past page 1 instead of fast-returning stale generation',
    (tester) async {
      final searchScript = xhsFeedScript.replaceAll(
        'state.feed',
        'state.search',
      );
      var searchScrolls = 0;
      web.result = (script) {
        if (script == searchScript) {
          final scrolled = list.scrolls > searchScrolls;
          return jsonEncode({
            'hasMore': true,
            'items': [
              {
                'ref': {'source': 'xhs', 'id': 's1'},
              },
              {
                'ref': {'source': 'xhs', 'id': 's2'},
              },
              if (scrolled)
                {
                  'ref': {'source': 'xhs', 'id': 's3'},
                },
            ],
          });
        }
        if (script == xhsFeedScript) {
          return '{"items":[{"ref":{"source":"xhs","id":"home"}}]}';
        }
        return true;
      };

      final first = await source.search('cats');
      expect(first.items.map((item) => item.ref.id), ['s1', 's2']);
      expect(first.hasMore, isTrue);

      await source.browse(FeedChannel.recommend);
      searchScrolls = list.scrolls;

      final restoredNext = source.search('cats', cursor: first.nextCursor);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final page = await restoredNext;
      expect(list.scrolls, searchScrolls + 1);
      expect(page.items.map((item) => item.ref.id), contains('s3'));
    },
  );

  testWidgets(
    'initialComments stops polling immediately on reachedEnd or commentsSettled',
    (tester) async {
      var reads = 0;
      web.result = (script) {
        expectSync(script, xhsDetailScript('note', ''));
        reads++;
        return jsonEncode({
          'ref': {'source': 'xhs', 'id': 'note'},
          'body': '正文',
          'stats': {'comments': 3},
          'comments': const [],
          'hasMore': true,
          if (reads >= 3) 'reachedEnd': true,
        });
      };

      final first = await source.detail(note);
      expect(first.commentsPending, isTrue);
      expect(first.nextCursor, 'initial-comments');

      final pending = source.detailPage(note, cursor: first.nextCursor);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final settled = await pending;
      expect(settled.comments, isEmpty);
      expect(settled.hasMore, isFalse);
      expect(settled.commentsPending, isFalse);
      expect(reads, 3);

      // Direct commentsSettled payload settles immediately without commentsPending.
      const otherNote = ContentRef(source: SourceId.xhs, id: 'note2');
      reads = 0;
      web.result = (script) {
        expectSync(script, xhsDetailScript('note2', ''));
        reads++;
        return jsonEncode({
          'ref': {'source': 'xhs', 'id': 'note2'},
          'body': '无可见评论',
          'stats': {'comments': 5},
          'comments': const [],
          'hasMore': true,
          'commentsSettled': true,
        });
      };
      final direct = await source.detail(otherNote);
      expect(direct.comments, isEmpty);
      expect(direct.hasMore, isFalse);
      expect(direct.commentsPending, isFalse);
      expect(reads, 1);
    },
  );
}
