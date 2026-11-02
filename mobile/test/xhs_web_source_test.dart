import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/xhs_interaction_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_scripts.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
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
  final web = _WebController();

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) => web;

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
  _WebController()
    : super.implementation(const PlatformWebViewControllerCreationParams());
  late _Navigation navigation;
  final pages = Queue<String>();
  final events = <String>[];
  int filterOpenAttempts = 0;
  bool filterOpen = false;
  bool automaticNavigation = true;
  bool oldDocument = true;
  bool documentComplete = true;
  bool feedReady = false;
  String feedPage = _readyPage;
  String? nextFeedPage;
  int feedScrollTop = 0;
  int feedScrollHeight = 4600;
  int? nextFeedHeight;
  int feedScrolls = 0;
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
    if (automaticNavigation) {
      navigation.started(pageUrl);
      oldDocument = false;
      navigation.finished(pageUrl);
    }
  }

  @override
  Future<void> runJavaScript(String script) async {
    if (script.startsWith('window.__mixsocialXhsNavigationMarker =')) {
      oldDocument = true;
    }
  }

  @override
  Future<void> scrollBy(int x, int y) async {
    feedScrolls++;
    feedScrollTop += y;
    if (feedScrollTop >= feedScrollHeight && nextFeedHeight != null) {
      feedScrollHeight = nextFeedHeight!;
      nextFeedHeight = null;
    }
    if (feedScrollTop >= feedScrollHeight && nextFeedPage != null) {
      feedPage = nextFeedPage!;
    }
  }

  @override
  Future<Object> runJavaScriptReturningResult(String script) async {
    if (script.startsWith('(() => { /* readable-feed */')) {
      return !oldDocument && feedReady;
    }
    if (script == xhsFeedScript) return feedPage;
    if (script == xhsLoadMoreFeedScript) {
      await scrollBy(0, feedScrollHeight - feedScrollTop);
      return true;
    }
    if (script.startsWith('document.readyState === "complete"')) {
      return documentComplete && !oldDocument;
    }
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
    final previous = WebViewPlatform.instance;
    platform = _WebPlatform();
    WebViewPlatform.instance = platform;
    addTearDown(() {
      if (previous != null) WebViewPlatform.instance = previous;
    });
  });

  testWidgets('late finish from the same URL cannot start an interaction', (
    tester,
  ) async {
    platform.web.automaticNavigation = false;
    final source = await XhsWebSource.create();
    const ref = ContentRef(source: SourceId.xhs, id: 'note-1');
    var complete = false;
    final result = source.favorite(ref, true).then((_) => complete = true);
    await tester.pump();
    final web = platform.web;

    // Android can finish the old page after loadRequest, before page-start.
    web.navigation.finished(web.pageUrl);
    await tester.pump();
    expect(web.interactionReads, 0);
    expect(web.clicks, 0);
    expect(complete, isFalse);

    // A start callback alone still does not prove that JS sees a new document.
    web.navigation.started(web.pageUrl);
    web.navigation.finished(web.pageUrl);
    await tester.pump();
    expect(web.interactionReads, 0);

    web.oldDocument = false;
    web.documentComplete = false;
    web.navigation.finished(web.pageUrl);
    await tester.pump();
    expect(web.interactionReads, 0);

    web.documentComplete = true;
    web.navigation.finished(web.pageUrl);
    await tester.pump();
    await result;
    expect(complete, isTrue);
    expect(web.interactionReads, 1);
    expect(web.clicks, 1);
  });

  testWidgets(
    'feed reads new document data before unrelated resources finish',
    (tester) async {
      platform.web.automaticNavigation = false;
      final source = await XhsWebSource.create();
      var complete = false;
      final result = source.browse(FeedChannel.recommend).then((page) {
        complete = true;
        return page;
      });
      await tester.pump();
      final web = platform.web;
      web.feedReady = true;
      web.documentComplete = false;
      web.navigation.finished(web.pageUrl);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        complete,
        isFalse,
        reason: 'old document must never satisfy a refresh',
      );
      web.navigation.started(web.pageUrl);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        complete,
        isFalse,
        reason: 'page-start alone does not replace the document',
      );
      web.oldDocument = false;
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        complete,
        isTrue,
        reason: 'ready feed must not wait for page-finished',
      );
      if (!complete) {
        web.documentComplete = true;
        web.navigation.finished(web.pageUrl);
        await tester.pump();
      }
      expect((await result).items.single.ref.id, 'ready');
      expect(web.clicks, 0);
    },
  );

  testWidgets('a refused interaction is not retried after navigation', (
    tester,
  ) async {
    platform.web.interactionStatus = 'error';
    final source = await XhsWebSource.create();
    await expectLater(
      source.favorite(
        const ContentRef(source: SourceId.xhs, id: 'note-1'),
        true,
      ),
      throwsStateError,
    );
    expect(platform.web.clicks, 1);
  });

  testWidgets('pagination reaches the end of a tall website feed', (
    tester,
  ) async {
    final web = platform.web;
    web.feedPage = _feedResult(['first']);
    web.nextFeedPage = _feedResult(['first', 'second']);
    final source = await XhsWebSource.create();
    final first = await source.browse(FeedChannel.recommend);
    final check = expectLater(
      source.browse(FeedChannel.recommend, cursor: first.nextCursor),
      completion(
        isA<FeedPage>()
            .having((page) => page.items.length, 'item count', 2)
            .having((page) => page.nextCursor, 'cursor', '2'),
      ),
    );
    await tester.pump();
    for (var step = 0; step < 24; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await check;
  });

  testWidgets('retry returns a page that arrived after the previous timeout', (
    tester,
  ) async {
    final web = platform.web;
    web.feedPage = _feedResult(['first']);
    final source = await XhsWebSource.create();
    final first = await source.browse(FeedChannel.recommend);
    web.feedPage = _feedResult(['first', 'late']);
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
    expect(web.feedScrolls, 0);
  });

  testWidgets('pagination follows a list that grows after the initial scroll', (
    tester,
  ) async {
    final web = platform.web;
    web.feedPage = _feedResult(['first']);
    web.nextFeedPage = _feedResult(['first', 'second']);
    web.nextFeedHeight = 8000;
    final source = await XhsWebSource.create();
    final first = await source.browse(FeedChannel.recommend);
    final check = expectLater(
      source.browse(FeedChannel.recommend, cursor: first.nextCursor),
      completion(
        isA<FeedPage>().having((page) => page.items.length, 'count', 2),
      ),
    );
    await tester.pump();
    for (var step = 0; step < 24; step++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await check;
    expect(web.feedScrolls, 2);
  });

  testWidgets('login requirement is surfaced before applying search filters', (
    tester,
  ) async {
    platform.web.pages.add('{"sourceError":"login"}');
    final source = await XhsWebSource.create();
    source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
    await expectLater(
      source.search('Flutter'),
      throwsA(
        predicate<Object>(
          (error) => SourceFailure.from(error).kind == SourceFailureKind.login,
        ),
      ),
    );
    expect(platform.web.filterOpenAttempts, 0);
  });

  testWidgets('search waits for results and late filter controls', (
    tester,
  ) async {
    platform.web.pages.addAll(['', '', _readyPage, _readyPage]);
    final source = await XhsWebSource.create();
    source.setSearchFilters(const XhsSearchFilters(sortBy: '最新'));
    final result = source.search('Flutter');
    for (var step = 0; step < 16; step++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    final page = await result;
    expect(Uri.parse(platform.web.pageUrl).scheme, 'https');
    expect(Uri.parse(platform.web.pageUrl).path, '/search_result/');
    expect(page.items.single.ref.id, 'ready');
    expect(platform.web.events, [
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
