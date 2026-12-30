import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/xhs_interaction_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

const _readyPage = '''{"items":[{"ref":{"source":"xhs","id":"ready"},
  "title":"结果","author":{"id":"author","name":"作者"},"stats":{}}],"hasMore":false}''';

String _feedResult(List<String> ids) => jsonEncode({
  'items': [
    for (final id in ids)
      {
        'ref': {'source': 'xhs', 'id': id},
        'title': id,
        'author': {'id': 'author', 'name': '作者'},
        'stats': <String, Object?>{},
      },
  ],
  'hasMore': true,
});

class _WebPlatform extends WebViewPlatform {
  final controllers = <_WebController>[];
  bool automaticNavigation = true;

  _WebController detailController(XhsWebSource source) =>
      source.controller.platform as _WebController;

  _WebController listController(XhsWebSource source) {
    final detail = detailController(source);
    return controllers.singleWhere((controller) => controller != detail);
  }

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final controller = _WebController(this);
    controllers.add(controller);
    return controller;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => _Navigation();

  @override
  PlatformWebViewCookieManager createPlatformCookieManager(
    PlatformWebViewCookieManagerCreationParams params,
  ) => _Cookies();
}

class _Cookies extends PlatformWebViewCookieManager {
  _Cookies()
    : super.implementation(const PlatformWebViewCookieManagerCreationParams());
}

class _Navigation extends PlatformNavigationDelegate {
  _Navigation()
    : super.implementation(const PlatformNavigationDelegateCreationParams());
  late PageEventCallback finished;
  late PageEventCallback started;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback callback,
  ) async {}
  @override
  Future<void> setOnPageFinished(PageEventCallback callback) async =>
      finished = callback;
  @override
  Future<void> setOnPageStarted(PageEventCallback callback) async =>
      started = callback;
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback callback) async {}
}

class _WebController extends PlatformWebViewController {
  _WebController(this.platform)
    : super.implementation(const PlatformWebViewControllerCreationParams());

  final _WebPlatform platform;
  late _Navigation navigation;
  final pages = Queue<String>();
  final events = <String>[];
  int filterOpenAttempts = 0;
  bool filterOpen = false;
  String feedPage = _readyPage;
  String? nextFeedPage;
  int feedScrollTop = 0;
  int feedScrollHeight = 4600;
  int? nextFeedHeight;
  int feedScrolls = 0;
  int loadMoreScripts = 0;
  String pageUrl = '';
  int interactionReads = 0;
  int clicks = 0;
  String interactionStatus = 'success';

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {}
  @override
  Future<void> setUserAgent(String? userAgent) async {}
  @override
  Future<void> enableZoom(bool enabled) async {}
  @override
  Future<void> setBackgroundColor(Color color) async {}
  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {
    navigation = handler as _Navigation;
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    pageUrl = params.uri.toString();
    if (platform.automaticNavigation) {
      navigation.started(pageUrl);
      navigation.finished(pageUrl);
    }
  }

  void _advanceScroll(int delta) {
    feedScrollTop += delta;
    if (feedScrollTop >= feedScrollHeight && nextFeedHeight != null) {
      feedScrollHeight = nextFeedHeight!;
      nextFeedHeight = null;
    }
    if (feedScrollTop >= feedScrollHeight && nextFeedPage != null) {
      feedPage = nextFeedPage!;
    }
  }

  @override
  Future<void> runJavaScript(String script) async {
    if (script == xhsLoadMoreFeedScript) {
      loadMoreScripts++;
      _advanceScroll(feedScrollHeight - feedScrollTop);
    }
  }

  @override
  Future<void> scrollBy(int x, int y) async {
    feedScrolls++;
    _advanceScroll(y);
  }

  @override
  Future<Object> runJavaScriptReturningResult(String script) async {
    if (script == xhsFeedScript) return feedPage;
    if (script == xhsCurrentInteractionStateScript('note-1', 'collected')) {
      interactionReads++;
      return 'false';
    }
    if (script.startsWith('window.__mixsocialXhsInteraction.begin(')) {
      return true;
    }
    if (script == xhsClickInteractionScript('favorite')) {
      clicks++;
      return true;
    }
    if (script.startsWith('window.__mixsocialXhsInteraction?.result(')) {
      return jsonEncode({
        'status': interactionStatus,
        'sent': true,
        'message': interactionStatus == 'error' ? '操作失败' : '',
      });
    }
    if (script == xhsSearchFeedScript('Flutter')) {
      final result = pages.isEmpty ? _readyPage : pages.removeFirst();
      events.add(result.isEmpty ? 'waiting' : 'page');
      return result;
    }
    if (script == "document.querySelector('div.filter-panel') !== null") {
      return filterOpen;
    }
    if (script == xhsOpenSearchFiltersScript) {
      events.add('open-filter');
      // A mounted search result can precede its filter controls.
      filterOpen = ++filterOpenAttempts >= 2;
      return filterOpen;
    }
    if (script == xhsSelectSearchFilterScript('排序依据', '最新')) {
      events.add('select-latest');
      return true;
    }
    throw StateError('Unexpected script in test');
  }
}

void main() {
  late _WebPlatform platform;
  setUp(() {
    final previousWeb = WebViewPlatform.instance;
    final previousPrefs = SharedPreferencesAsyncPlatform.instance;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    platform = _WebPlatform();
    WebViewPlatform.instance = platform;
    addTearDown(() {
      if (previousWeb != null) WebViewPlatform.instance = previousWeb;
      if (previousPrefs != null) {
        SharedPreferencesAsyncPlatform.instance = previousPrefs;
      }
    });
  });

  testWidgets('late finish from the same URL cannot start an interaction', (
    tester,
  ) async {
    platform.automaticNavigation = false;
    final source = await XhsWebSource.create();
    final detail = platform.detailController(source);
    final list = platform.listController(source);
    const ref = ContentRef(source: SourceId.xhs, id: 'note-1');
    var complete = false;
    final result = source.favorite(ref, true).then((_) => complete = true);
    await tester.pump();

    // Android can finish the old page after loadRequest, before page-start.
    detail.navigation.finished(detail.pageUrl);
    await tester.pump();
    expect(detail.interactionReads, 0);
    expect(detail.clicks, 0);
    expect(complete, isFalse);

    // A start callback for an unrelated note must not arm this navigation.
    detail.navigation.started('https://www.xiaohongshu.com/explore/other');
    detail.navigation.finished(detail.pageUrl);
    await tester.pump();
    expect(detail.interactionReads, 0);
    expect(complete, isFalse);

    // Once the target starts, a mismatched finish must still be ignored.
    detail.navigation.started(detail.pageUrl);
    detail.navigation.finished('https://www.xiaohongshu.com/explore/other');
    await tester.pump();
    expect(detail.interactionReads, 0);
    expect(complete, isFalse);

    detail.navigation.finished(detail.pageUrl);
    await tester.pump();
    await result;
    expect(complete, isTrue);
    expect(detail.interactionReads, 1);
    expect(detail.clicks, 1);
    expect(list.pageUrl, isEmpty);
  });

  testWidgets(
    'feed refresh ignores stale finish and reads on list session after page finish',
    (tester) async {
      platform.automaticNavigation = false;
      final source = await XhsWebSource.create();
      final detail = platform.detailController(source);
      final list = platform.listController(source);
      var complete = false;
      final result = source.browse(FeedChannel.recommend).then((page) {
        complete = true;
        return page;
      });
      await tester.pump();

      list.navigation.finished(list.pageUrl);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        complete,
        isFalse,
        reason: 'old document finish before page-start must not satisfy refresh',
      );

      list.navigation.started(list.pageUrl);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        complete,
        isFalse,
        reason: 'page-start alone does not finish navigation',
      );

      list.navigation.finished(list.pageUrl);
      await tester.pump();
      expect(complete, isTrue);
      expect((await result).items.single.ref.id, 'ready');
      expect(list.clicks, 0);
      expect(detail.pageUrl, isEmpty);
    },
  );

  testWidgets('a refused interaction is not retried after navigation', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final detail = platform.detailController(source);
    detail.interactionStatus = 'error';
    await expectLater(
      source.favorite(
        const ContentRef(source: SourceId.xhs, id: 'note-1'),
        true,
      ),
      throwsStateError,
    );
    expect(detail.clicks, 1);
  });

  testWidgets('pagination reaches the end of a tall website feed', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final list = platform.listController(source);
    list.feedPage = _feedResult(['first']);
    list.nextFeedPage = _feedResult(['first', 'second']);
    final first = await source.browse(FeedChannel.recommend);
    final check = expectLater(
      source.browse(FeedChannel.recommend, cursor: first.nextCursor),
      completion(
        isA<FeedPage>()
            .having((page) => page.items.single.ref.id, 'new item', 'second')
            .having((page) => page.nextCursor, 'cursor', '2'),
      ),
    );
    await tester.pump();
    for (var step = 0; step < 24; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await check;
    expect(list.loadMoreScripts, 1);
  });

  testWidgets('retry returns a page that arrived after the previous timeout', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final list = platform.listController(source);
    list.feedPage = _feedResult(['first']);
    final first = await source.browse(FeedChannel.recommend);
    list.feedPage = _feedResult(['first', 'late']);
    final check = expectLater(
      source.browse(FeedChannel.recommend, cursor: first.nextCursor),
      completion(
        isA<FeedPage>().having(
          (page) => page.items.last.ref.id,
          'last id',
          'late',
        ),
      ),
    );
    await tester.pump();
    for (var step = 0; step < 24; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await check;
    expect(list.feedScrolls, 0);
    expect(list.loadMoreScripts, 0);
  });

  testWidgets('pagination follows a list that grows after the initial scroll', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final list = platform.listController(source);
    list.feedPage = _feedResult(['first']);
    list.nextFeedPage = _feedResult(['first', 'second']);
    list.nextFeedHeight = 8000;
    final first = await source.browse(FeedChannel.recommend);
    final check = expectLater(
      source.browse(FeedChannel.recommend, cursor: first.nextCursor),
      completion(
        isA<FeedPage>()
            .having((page) => page.items.single.ref.id, 'new item', 'second')
            .having((page) => page.nextCursor, 'cursor', '2'),
      ),
    );
    await tester.pump();
    for (var step = 0; step < 24; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await check;
    expect(list.feedScrolls, 2);
    expect(list.loadMoreScripts, 2);
  });

  testWidgets('login requirement is surfaced before applying search filters', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final list = platform.listController(source);
    list.pages.add('{"sourceError":"login"}');
    source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
    await expectLater(
      source.search('Flutter'),
      throwsA(
        predicate<Object>(
          (error) => SourceFailure.from(error).kind == SourceFailureKind.login,
        ),
      ),
    );
    expect(list.filterOpenAttempts, 0);
  });

  testWidgets('search waits for results and late filter controls', (
    tester,
  ) async {
    final source = await XhsWebSource.create();
    final detail = platform.detailController(source);
    final list = platform.listController(source);
    list.pages.addAll(['', '', _readyPage, _readyPage]);
    source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
    final result = source.search('Flutter');
    for (var step = 0; step < 16; step++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final page = await result;
    expect(Uri.parse(list.pageUrl).scheme, 'https');
    expect(Uri.parse(list.pageUrl).path, '/search_result/');
    expect(page.items.single.ref.id, 'ready');
    expect(detail.pageUrl, isEmpty);
    expect(list.events, [
      'waiting',
      'waiting',
      'page',
      'open-filter',
      'open-filter',
      'select-latest',
      'page',
    ]);
  });
}
