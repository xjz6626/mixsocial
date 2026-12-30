import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/design_system.dart';
import 'package:mixsocial_mobile/src/detail_screen.dart';
import 'package:mixsocial_mobile/src/home_feed_cards.dart' show HomeFeedCards;
import 'package:mixsocial_mobile/src/home_screen.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/login_screen.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/reader_tools_screen.dart';
import 'package:mixsocial_mobile/src/settings_preferences_section.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fake_web_view.dart';

const _post = FeedItem(
  ref: ContentRef(source: SourceId.tieba, id: '101'),
  title: '周末骑行',
  tags: ['单车吧'],
  author: Author(
    ref: ProfileRef(source: SourceId.tieba, id: '42'),
    id: '42',
    name: '骑手',
  ),
  stats: ItemStats(likes: 25, comments: 7),
);

class _Tieba implements TiebaSource {
  late final page = Completer<FeedPage>();
  bool credential = false;
  TiebaSessionStatus status = const TiebaSessionStatus(
    TiebaSessionState.signedOut,
  );
  Future<void> Function()? onLogout;
  Future<void> Function(
    String credential,
    Future<void> Function(SourceId)? onRevoked,
  )?
  onLoginWithCredential;

  @override
  Set<SourceCapability> get capabilities => const <SourceCapability>{};

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      page.future;

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) async => const FeedDetail(item: _post, body: '立即购买');

  @override
  Future<bool> hasCredential() async => credential;

  @override
  TiebaSessionStatus get sessionStatus => status;

  @override
  Future<void> logout() async {
    if (onLogout != null) {
      await onLogout!();
      return;
    }
    credential = false;
    status = const TiebaSessionStatus(TiebaSessionState.signedOut);
  }

  @override
  Future<void> loginWithCredential(
    String value, {
    Future<void> Function(SourceId)? onRevoked,
  }) async {
    if (onLoginWithCredential != null) {
      await onLoginWithCredential!(value, onRevoked);
      return;
    }
    credential = true;
    status = const TiebaSessionStatus(TiebaSessionState.verified);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Xhs implements XhsWebSource {
  late final opening = Completer<void>();
  Future<bool> Function()? loginCheck;
  Future<FeedDetail> Function(String cursor)? onDetailPage;
  Future<void> Function(ContentRef ref, ContentRef comment, bool value)?
  onCommentLike;

  @override
  Set<SourceCapability> get capabilities => onCommentLike != null
      ? const {SourceCapability.commentLike}
      : const <SourceCapability>{};

  @override
  XhsSearchFilters searchFilters = const XhsSearchFilters();

  @override
  void setSearchFilters(XhsSearchFilters value) => searchFilters = value;

  @override
  Future<void> openLogin() => opening.future;

  @override
  Widget webView({Key? key}) => SizedBox(key: key);

  @override
  Future<bool> isLoggedIn() => loginCheck?.call() ?? Future<bool>.value(false);

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      const FeedPage(items: <FeedItem>[]);

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) => onDetailPage!(cursor);

  @override
  Future<void> commentLike(ContentRef ref, ContentRef comment, bool value) =>
      onCommentLike!(ref, comment, value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Zhihu implements ZhihuSource {
  @override
  bool get enabled => true;

  @override
  Future<bool> hasCredential() async => true;

  @override
  TiebaSessionStatus get sessionStatus =>
      const TiebaSessionStatus(TiebaSessionState.verified);

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      const FeedPage(items: <FeedItem>[]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FlakyWebView extends FakeWebView {
  bool failCreate = false;
  bool failLoad = false;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    if (failCreate) throw StateError('webview init failed');
    final controller = _FlakyWebViewController(params, this);
    controllers.add(controller);
    return controller;
  }
}

class _FlakyWebViewController extends FakeWebViewController {
  _FlakyWebViewController(super.params, _FlakyWebView super.web) : flaky = web;

  final _FlakyWebView flaky;

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    if (flaky.failLoad) throw StateError('load failed');
    await super.loadRequest(params);
  }
}

class _FailingWritePreferences extends SharedPreferencesAsync {
  @override
  Future<void> setBool(String key, bool value) =>
      Future<void>.error(StateError('prefs write failed'));

  @override
  Future<void> setString(String key, String value) =>
      Future<void>.error(StateError('prefs write failed'));
}

void main() {
  MixsocialController createController() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final controller = MixsocialController(
      tieba: _Tieba(),
      xhs: _Xhs(),
      zhihu: _Zhihu(),
      settings: LocalSettings(SharedPreferencesAsync()),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  testWidgets('detail combines original evidence, marks and allows the post', (
    tester,
  ) async {
    final controller = createController();
    final card = _post.copyWith(
      commercialSignals: const CommercialSignals(productCard: true),
    );
    expect(controller.settings.classifyAd(card).collapsed, isFalse);
    Future<void> showDetail() async {
      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(
            key: UniqueKey(),
            controller: controller,
            initialItem: card,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await showDetail();
    expect(find.textContaining('商品卡或购物标签、引导购买'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭提示'));
    await tester.pumpAndSettle();
    expect(find.text('不是广告'), findsNothing);
    expect(find.text('立即购买'), findsOneWidget);
    await showDetail();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('标记为软广'));
    await tester.pumpAndSettle();
    expect(controller.settings.adFeedback.isConfirmed(card.key), isTrue);
    await tester.tap(find.text('不是广告'));
    await tester.pumpAndSettle();
    expect(find.textContaining('疑似软广'), findsNothing);
    expect(controller.settings.adFeedback.isConfirmed(card.key), isFalse);
  });

  for (final layout in FeedLayout.values) {
    testWidgets('${layout.name} soft ads can be revealed, marked and allowed', (
      tester,
    ) async {
      final item = _post.copyWith(
        commercialSignals: const CommercialSignals(sponsored: true),
      );
      final controller = createController()
        ..layout = layout
        ..items = [item];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFeedCards(
                  controller: controller,
                  onOpen: (_) {},
                  onAuthorTap: (_) {},
                  onForumTap: (_) {},
                  onAuthorActions: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.textContaining('疑似软广（命中：'), findsOneWidget);
      expect(find.text(_post.title), findsNothing);
      await tester.tap(find.text('查看一次'));
      await tester.pumpAndSettle();
      expect(find.text(_post.title), findsOneWidget);
      expect(controller.settings.classifyAd(item).collapsed, isTrue);
      await tester.tap(find.byTooltip('收藏与稍后阅读'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标记为软广'));
      await tester.pumpAndSettle();
      expect(controller.settings.adFeedback.isConfirmed(item.key), isTrue);
      expect(find.text('不是广告'), findsOneWidget);
      await tester.tap(find.text('不是广告'));
      await tester.pumpAndSettle();
      expect(find.text(_post.title), findsOneWidget);
      expect(controller.settings.classifyAd(item).collapsed, isFalse);
      expect(controller.settings.adFeedback.isConfirmed(item.key), isFalse);
      expect(controller.items.single, item);
    });

    testWidgets(
      '${layout.name} keeps post, author, forum and library actions separate',
      (tester) async {
        final controller = createController()
          ..layout = layout
          ..items = [_post];
        final taps = <Object>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => CustomScrollView(
                  slivers: [
                    HomeFeedCards(
                      controller: controller,
                      onOpen: taps.add,
                      onAuthorTap: taps.add,
                      onForumTap: taps.add,
                      onAuthorActions: (_) {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        expect(
          find.byType(
            layout == FeedLayout.masonry ? MasonryFeedCard : ListFeedCard,
          ),
          findsOneWidget,
        );
        expect(find.text('贴吧'), findsOneWidget);
        expect(find.text('25'), findsOneWidget);
        await tester.tap(find.text('单车吧'));
        await tester.tap(find.text('骑手'));
        await tester.tap(find.text('周末骑行'));
        expect(taps, ['单车', _post.author, _post]);

        Future<void> selectAction(String action) async {
          await tester.tap(find.byTooltip('收藏与稍后阅读'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(action));
          await tester.pumpAndSettle();
        }

        await selectAction('本地收藏');
        expect(controller.isSaved(_post), isTrue);
        await selectAction('稍后阅读');
        expect(await controller.isReadLater(_post), isTrue);
        await selectAction('取消本地收藏');
        expect(controller.isSaved(_post), isFalse);
        await selectAction('移出稍后阅读');
        expect(await controller.isReadLater(_post), isFalse);

        await tester.tap(find.byTooltip('屏蔽此吧'));
        await tester.pumpAndSettle();
        expect(find.text('屏蔽 单车吧？'), findsOneWidget);
        await tester.tap(find.text('屏蔽'));
        await tester.pumpAndSettle();
        expect(controller.isForumBlocked('单车'), isTrue);
        expect(find.text('周末骑行'), findsNothing);
        expect(taps, hasLength(3));
      },
    );
  }

  testWidgets(
    'retry updates just the failed source through loading and success',
    (tester) async {
      final controller = createController();
      final tieba = controller.tieba as _Tieba;
      controller.sourceErrors.addAll({
        SourceId.tieba: '读取失败',
        SourceId.xhs: '等待验证',
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: controller,
              builder: (_, _) => FeedSourceStatusBar(controller: controller),
            ),
          ),
        ),
      );
      expect(find.byTooltip('读取失败'), findsOneWidget);
      await tester.tap(find.text('贴吧 重试 ↻'));
      await tester.pump();
      expect(find.text('贴吧 加载中'), findsOneWidget);
      tieba.page.complete(const FeedPage(items: [_post]));
      await tester.pumpAndSettle();
      expect(find.text('贴吧 1 条'), findsOneWidget);
      expect(find.text('小红书 重试 ↻'), findsOneWidget);
      expect(controller.sourceErrors, {SourceId.xhs: '等待验证'});
    },
  );

  testWidgets('XHS filters apply and reset from the search tab', (
    tester,
  ) async {
    final controller = createController()..source = SourceId.xhs;
    final xhs = controller.xhs;
    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
    final feed = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    final input = tester.widget<SearchBar>(find.byType(SearchBar)).controller!;
    expect(find.byType(SearchHistoryView), findsOneWidget);
    await tester.tap(find.byTooltip('小红书搜索筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('综合'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最新').last);
    await tester.pumpAndSettle();
    expect(xhs.searchFilters.isDefault, isTrue);
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(xhs.searchFilters.sortBy, '最新');
    await tester.tap(find.byTooltip('小红书搜索筛选（已启用）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(xhs.searchFilters.isDefault, isTrue);
    expect(find.byTooltip('小红书搜索筛选'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => input.addListener(() {}), throwsFlutterError);
    expect(() => feed.addListener(() {}), throwsFlutterError);
  });

  testWidgets(
    'preferences opened from account tools persist and filter content',
    (tester) async {
      final controller = createController();
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(home: AccountScreen(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPreferencesSection), findsOneWidget);
      await tester.tap(find.text('内容与阅读设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色'));
      await tester.tap(find.text('优先显示未读内容'));
      await tester.tap(find.text('紧凑'));
      await tester.tap(find.text('隐藏视频内容'));
      await tester.tap(find.text('隐藏全部媒体'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ListTile, '贴吧混排权重'),
          matching: find.byType(DropdownButton<int>),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 倍').last);
      await tester.pumpAndSettle();
      expect(
        await controller.settings.themePreference(),
        AppThemePreference.dark,
      );
      expect(await controller.settings.feedDensity(), FeedDensity.compact);
      expect(await controller.settings.unreadFirst(), isTrue);
      expect((await controller.settings.sourceWeights())[SourceId.tieba], 3);
      expect(controller.hideMedia, isTrue);
      expect(controller.hideVideos, isTrue);
    },
  );

  testWidgets('Zhihu logout identifies exactly what is retained on cancel', (
    tester,
  ) async {
    final controller = createController();
    await tester.pumpWidget(
      MaterialApp(home: AccountScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('退出知乎登录'));
    await tester.pumpAndSettle();
    expect(find.text('退出知乎登录？'), findsOneWidget);
    expect(
      find.text('这会从本机安全存储中删除知乎 Cookie。系统 WebView 中的网页登录状态不会被清除。'),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('zhihu-verify-login')), findsOneWidget);
  });

  testWidgets('leaving XHS during page load does not start a login timer', (
    tester,
  ) async {
    final controller = createController();
    final xhs = controller.xhs as _Xhs;
    await tester.pumpWidget(
      MaterialApp(home: XhsLoginScreen(controller: controller)),
    );
    expect(find.byKey(const Key('xhs-login-webview')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    xhs.opening.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('XhsLoginScreen pops once across concurrent poll and finish', (
    tester,
  ) async {
    final controller = createController();
    final xhs = controller.xhs as _Xhs;
    final checks = <Completer<bool>>[];
    xhs.loginCheck = () {
      final completer = Completer<bool>();
      checks.add(completer);
      return completer.future;
    };
    bool? loginResult;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () {
                  Navigator.push<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (inner) => Scaffold(
                        body: FilledButton(
                          onPressed: () async {
                            loginResult = await Navigator.push<bool>(
                              inner,
                              MaterialPageRoute<bool>(
                                builder: (_) =>
                                    XhsLoginScreen(controller: controller),
                              ),
                            );
                          },
                          child: const Text('open-xhs'),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('open-host'),
              ),
            ),
          ),
        ),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await tester.tap(find.text('open-host'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open-xhs'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    xhs.opening.complete();
    await tester.pump();

    // Trigger first poll check.
    await tester.pump(const Duration(milliseconds: 1200));
    expect(checks, hasLength(1));

    // User taps finish while the poll check is still in flight.
    await tester.tap(find.text('我已完成'));
    await tester.pump();
    expect(checks, hasLength(2));

    // PopScope blocks system back while checking.
    final popScope = tester.widget<PopScope>(find.byType(PopScope));
    expect(popScope.canPop, isFalse);

    // Poll completes true first; must bail because _checking is active.
    checks[0].complete(true);
    await tester.pump();
    expect(find.byType(XhsLoginScreen), findsOneWidget);

    // Finish completes true; pops XhsLoginScreen once and keeps host route.
    checks[1].complete(true);
    await tester.pumpAndSettle();
    expect(loginResult, isTrue);
    expect(find.byType(XhsLoginScreen), findsNothing);
    expect(find.text('open-xhs'), findsOneWidget);
    expect(navigator.canPop(), isTrue);
  });

  testWidgets(
    'confirmed card actions persist after feed refresh or layout switch',
    (tester) async {
      final controller = createController()
        ..layout = FeedLayout.masonry
        ..items = [_post];
      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      // Open library sheet, then unmount the card by clearing items before confirming.
      await tester.tap(find.byTooltip('收藏与稍后阅读'));
      await tester.pumpAndSettle();
      controller.items = const <FeedItem>[];
      controller.notifyListeners();
      await tester.pump();
      await tester.tap(find.text('本地收藏'));
      await tester.pumpAndSettle();
      expect(controller.isSaved(_post), isTrue);

      // Restore item, open block-forum dialog, switch layout before confirming.
      controller.items = [_post];
      controller.notifyListeners();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('屏蔽此吧'));
      await tester.pumpAndSettle();
      await controller.toggleLayout();
      await tester.pump();
      await tester.tap(find.text('屏蔽'));
      await tester.pumpAndSettle();
      expect(controller.isForumBlocked('单车'), isTrue);

      // Restore item under a different forum, open author actions, switch layout
      // before tapping block so the sliver context is unmounted while HomeScreen stays mounted.
      const otherPost = FeedItem(
        ref: ContentRef(source: SourceId.tieba, id: '102'),
        title: '另一条帖子',
        tags: ['跑步吧'],
        author: Author(
          ref: ProfileRef(source: SourceId.tieba, id: '42'),
          id: '42',
          name: '骑手',
        ),
        stats: ItemStats(likes: 3, comments: 1),
      );
      controller.items = [otherPost];
      controller.notifyListeners();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关注与屏蔽作者'));
      await tester.pumpAndSettle();
      await controller.toggleLayout();
      await tester.pump();
      await tester.tap(find.text('屏蔽作者'));
      await tester.pumpAndSettle();
      expect(find.text('屏蔽 骑手？'), findsOneWidget);
      await tester.tap(find.text('屏蔽'));
      await tester.pumpAndSettle();
      expect(controller.isAuthorBlocked(otherPost.author.ref), isTrue);
      expect(find.text('已屏蔽 骑手'), findsOneWidget);
    },
  );

  testWidgets(
    'cookie login reload recovers from init failure and handles loadRequest errors',
    (tester) async {
      final previousPlatform = WebViewPlatform.instance;
      final web = _FlakyWebView()..failCreate = true;
      WebViewPlatform.instance = web;
      if (previousPlatform != null) {
        addTearDown(() => WebViewPlatform.instance = previousPlatform);
      }

      final controller = createController();
      await tester.pumpWidget(
        MaterialApp(home: TiebaLoginScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      // Initial _prepare() failed before assigning _webViewController.
      expect(find.text('百度登录页加载失败'), findsOneWidget);
      expect(find.byKey(const Key('tieba-login-webview')), findsNothing);

      // Retry should re-run _prepare() and succeed.
      web.failCreate = false;
      await tester.tap(find.text('重新加载'));
      await tester.pumpAndSettle();
      expect(find.text('百度登录页加载失败'), findsNothing);
      expect(find.byKey(const Key('tieba-login-webview')), findsOneWidget);

      // Reload with loadRequest throwing should surface error instead of hanging loading.
      web.failLoad = true;
      await tester.tap(find.byTooltip('重新加载'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('百度登录页加载失败'), findsOneWidget);
      expect(find.text('正在打开百度登录'), findsNothing);

      // Retrying again recovers cleanly.
      web.failLoad = false;
      await tester.tap(find.text('重新加载'));
      await tester.pumpAndSettle();
      expect(find.text('百度登录页加载失败'), findsNothing);
      expect(find.byKey(const Key('tieba-login-webview')), findsOneWidget);
    },
  );

  testWidgets(
    'AccountScreen keeps _checking active when a newer refresh supersedes _withProgress recovery',
    (tester) async {
      final controller = createController();
      final tieba = controller.tieba as _Tieba
        ..credential = true
        ..status = const TiebaSessionStatus(TiebaSessionState.verified)
        ..onLogout = () async => throw StateError('logout boom');
      final xhs = controller.xhs as _Xhs;
      final refreshChecks = <Completer<bool>>[];
      var interceptChecks = false;
      xhs.loginCheck = () {
        if (!interceptChecks) return Future<bool>.value(false);
        final completer = Completer<bool>();
        refreshChecks.add(completer);
        return completer.future;
      };

      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(home: AccountScreen(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // Logout fails -> _withProgress catch triggers _refreshStatus #1.
      interceptChecks = true;
      await tester.tap(find.byTooltip('退出登录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '退出登录'));
      await tester.pump();
      await tester.pump();
      expect(refreshChecks, hasLength(1));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Start _refreshStatus #2 concurrently (e.g. via transfer completion callback).
      final section = tester.widget<SettingsPreferencesSection>(
        find.byType(SettingsPreferencesSection),
      );
      final secondRefresh = section.onTransferComplete();
      await tester.pump();
      expect(refreshChecks, hasLength(2));

      // Completing #1 finishes _withProgress's catch/finally, but #2 is still active.
      refreshChecks[0].complete(false);
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Completing #2 clears _checking.
      refreshChecks[1].complete(true);
      await secondRefresh;
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // Successful manual import that triggers onRevoked must still clear _checking.
      interceptChecks = false;
      tieba.onLoginWithCredential = (value, onRevoked) async {
        tieba.status = const TiebaSessionStatus(TiebaSessionState.unverified);
        await onRevoked?.call(SourceId.tieba);
        tieba.credential = true;
        tieba.status = const TiebaSessionStatus(TiebaSessionState.verified);
      };
      tieba.page.complete(const FeedPage(items: <FeedItem>[]));
      await tester.tap(find.text('更换 BDUSS'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('tieba-bduss-input')),
        'fresh-bduss',
      );
      await tester.tap(find.text('校验并保存'));
      await tester.pumpAndSettle();
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // Calling _refreshStatus after unmount is a safe no-op.
      await tester.pumpWidget(const SizedBox.shrink());
      await section.onTransferComplete();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'detail banner stays readable on narrow screens and menu mark/undo shows SnackBar and resets dismiss',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = createController();
      final card = _post.copyWith(
        commercialSignals: const CommercialSignals(productCard: true),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(controller: controller, initialItem: card),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('疑似软广'), findsOneWidget);

      // Dismiss banner, then explicitly mark as soft-ad -> banner reappears + SnackBar Undo.
      await tester.tap(find.byTooltip('关闭提示'));
      await tester.pumpAndSettle();
      expect(find.textContaining('疑似软广'), findsNothing);

      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标记为软广'));
      await tester.pumpAndSettle();
      expect(controller.settings.adFeedback.isConfirmed(card.key), isTrue);
      expect(find.textContaining('疑似软广'), findsOneWidget);
      expect(find.text('已标记为软广'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(controller.settings.adFeedback.isConfirmed(card.key), isFalse);

      // Mark again, then undo via menu -> SnackBar with Undo re-marks.
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('标记为软广'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('撤销软广标记'));
      await tester.pumpAndSettle();
      expect(controller.settings.adFeedback.isConfirmed(card.key), isFalse);
      expect(find.text('已撤销软广标记'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(controller.settings.adFeedback.isConfirmed(card.key), isTrue);
    },
  );

  testWidgets(
    'detail deferred initial comments reconcile CommentLikes snapshot on refresh',
    (tester) async {
      final controller = createController();
      final xhs = controller.xhs as _Xhs;
      const note = FeedItem(
        ref: ContentRef(source: SourceId.xhs, id: 'n1'),
        title: '笔记标题',
        author: Author(
          ref: ProfileRef(source: SourceId.xhs, id: 'u1'),
          id: 'u1',
          name: '作者',
        ),
        stats: ItemStats(likes: 10, comments: 1),
      );
      var serverLiked = false;
      var serverLikes = 1;
      xhs.onCommentLike = (_, _, value) async {
        serverLiked = value;
        serverLikes = value ? 2 : 1;
      };
      xhs.onDetailPage = (cursor) async {
        if (cursor == 'initial-comments') {
          return FeedDetail(
            item: note,
            body: '正文',
            comments: [
              FeedComment(
                ref: const ContentRef(source: SourceId.xhs, id: 'c1'),
                body: '第一条评论',
                author: note.author,
                likes: serverLikes,
                liked: serverLiked,
              ),
            ],
          );
        }
        return const FeedDetail(
          item: note,
          body: '正文',
          commentsPending: true,
          hasMore: true,
          nextCursor: 'initial-comments',
        );
      };

      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(controller: controller, initialItem: note),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第一条评论'), findsOneWidget);
      final likeButton = find.byKey(const ValueKey<String>('comment-like-c1'));
      expect(
        find.descendant(of: likeButton, matching: find.text('1')),
        findsOneWidget,
      );

      await tester.tap(likeButton);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: likeButton, matching: find.text('2')),
        findsOneWidget,
      );

      // Server state changes externally before refresh; deferred initial comments must reconcile.
      serverLiked = false;
      serverLikes = 5;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: likeButton, matching: find.text('5')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'HomeFeedCards keeps viewed-once card expanded across offscreen scroll and unrelated ad feedback',
    (tester) async {
      final adItem = _post.copyWith(
        commercialSignals: const CommercialSignals(sponsored: true),
      );
      final otherAd = FeedItem(
        ref: const ContentRef(source: SourceId.tieba, id: '999'),
        title: '另一条广告',
        tags: _post.tags,
        author: _post.author,
        stats: _post.stats,
        commercialSignals: const CommercialSignals(sponsored: true),
      );
      final fillers = [
        for (var i = 0; i < 20; i++)
          FeedItem(
            ref: ContentRef(source: SourceId.tieba, id: 'filler-$i'),
            title: '普通内容 $i',
            tags: _post.tags,
            author: _post.author,
            stats: _post.stats,
          ),
      ];
      final controller = createController()
        ..layout = FeedLayout.list
        ..items = [adItem, ...fillers, otherAd];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFeedCards(
                  controller: controller,
                  onOpen: (_) {},
                  onAuthorTap: (_) {},
                  onForumTap: (_) {},
                  onAuthorActions: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('周末骑行'), findsNothing);
      await tester.tap(find.text('查看一次').first);
      await tester.pumpAndSettle();
      expect(find.text('周末骑行'), findsOneWidget);

      // Unrelated ad feedback update for another card must not re-collapse adItem.
      await controller.settings.adFeedback.allow(otherAd);
      await tester.pumpAndSettle();
      expect(find.text('周末骑行'), findsOneWidget);

      // Scroll far away so adItem leaves viewport, then scroll back.
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(find.text('周末骑行'), findsNothing);
      scroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('周末骑行'), findsOneWidget);
    },
  );

  testWidgets(
    'ContentSettingsScreen catches async errors on preference callbacks cleanly',
    (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final controller = MixsocialController(
        tieba: _Tieba(),
        xhs: _Xhs(),
        zhihu: _Zhihu(),
        settings: LocalSettings(_FailingWritePreferences()),
      );
      addTearDown(controller.dispose);
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(home: ContentSettingsScreen(controller: controller)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('屏蔽盐选/付费内容'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('保存设置失败'), findsOneWidget);
    },
  );
}
