import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/home_screen.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

FeedPage _page(SourceId source, String prefix) => FeedPage(
  items: List.generate(
    8,
    (index) => FeedItem(
      ref: ContentRef(source: source, id: '$prefix-$index'),
      title: '$prefix 内容 $index',
      author: Author(ref: ProfileRef(source: source, id: ''), id: '', name: '作者'),
      stats: const ItemStats(),
    ),
  ),
);

class _Tieba implements TiebaSource {
  final queries = <String>[];
  FeedPage searchPage = _page(SourceId.tieba, '贴吧搜索');

  @override
  SourceId get id => SourceId.tieba;
  @override
  Set<SourceCapability> get capabilities => {};
  @override
  Future<bool> hasCredential() async => false;
  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      _page(id, '贴吧首页');
  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async {
    queries.add(query);
    return searchPage;
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Xhs implements XhsWebSource {
  final queries = <String>[];
  Object? searchError = StateError('需要登录');
  Completer<FeedPage>? pending;
  bool loggedIn = false;
  int loginOpens = 0;

  @override
  SourceId get id => SourceId.xhs;
  @override
  Set<SourceCapability> get capabilities => {};
  @override
  XhsSearchFilters get searchFilters => const XhsSearchFilters();
  @override
  void setSearchFilters(XhsSearchFilters value) {}
  @override
  Future<bool> isLoggedIn() async => loggedIn;
  @override
  Future<void> openLogin() async => loginOpens++;
  @override
  Widget webView({Key? key}) => SizedBox(key: key);
  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      _page(id, '小红书首页');
  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async {
    queries.add(query);
    if (pending != null) return pending!.future;
    if (searchError != null) throw searchError!;
    return _page(id, '小红书搜索');
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Tieba tieba;
  late _Xhs xhs;
  late MixsocialController controller;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    tieba = _Tieba();
    xhs = _Xhs();
    controller = MixsocialController(
      xhs: xhs,
      tieba: tieba,
      settings: LocalSettings(SharedPreferencesAsync()),
    )..layout = FeedLayout.list;
  });
  tearDown(() => controller.dispose());

  test('partial search failures remain actionable after returning from home', () async {
    await controller.refresh();
    controller.enterSearch();
    await controller.search('Flutter');
    final failures = Map.of(controller.sourceErrors);
    expect(failures[SourceId.xhs], contains('登录'));

    await controller.restoreFeed();
    expect(controller.sourceErrors, isEmpty);
    controller.enterSearch();
    expect(controller.sourceErrors, failures);
    expect(controller.items.first.title, startsWith('贴吧搜索'));
    expect(xhs.queries, ['Flutter']);
    expect(tieba.queries, ['Flutter']);
  });

  test('an empty failed search session retains its query and failures', () async {
    tieba.searchPage = const FeedPage(items: []);
    await controller.refresh();
    controller.enterSearch();
    await controller.search('Flutter');
    await controller.restoreFeed();
    controller.enterSearch();
    expect(controller.searchQuery, 'Flutter');
    expect(controller.sourceErrors[SourceId.xhs], contains('登录'));
    expect(controller.items, isEmpty);
    expect(xhs.queries, ['Flutter']);
  });

  Future<void> showSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await controller.refresh();
    await tester.pumpWidget(MaterialApp(home: HomeScreen(controller: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), 'Flutter');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets('mixed search does not claim no results while a source failed', (tester) async {
    tieba.searchPage = const FeedPage(items: []);
    await showSearch(tester);
    expect(find.text('没有找到相关内容'), findsNothing);
    expect(find.text('内容尚未完整加载'), findsOneWidget);
    expect(find.text('处理小红书加载问题'), findsOneWidget);
  });

  testWidgets('in-place login recovery retries only the failed source and keeps existing items', (tester) async {
    await showSearch(tester);
    expect(find.text('贴吧搜索 内容 0'), findsOneWidget);
    expect(find.text('小红书 登录 ↗'), findsOneWidget);

    await tester.tap(find.text('小红书 登录 ↗'));
    await tester.pumpAndSettle();
    expect(find.text('小红书登录'), findsOneWidget);
    expect(xhs.loginOpens, 1);

    xhs.loggedIn = true;
    xhs.searchError = null;
    await tester.tap(find.text('我已完成'));
    await tester.pumpAndSettle();

    expect(find.text('小红书登录'), findsNothing);
    expect(find.text('贴吧搜索 内容 0'), findsOneWidget);
    expect(find.text('小红书 8 条'), findsOneWidget);
    expect(controller.items.any((item) => item.title == '小红书搜索 内容 0'), isTrue);
    expect(tieba.queries, ['Flutter']);
    expect(xhs.queries, ['Flutter', 'Flutter']);
  });
}
