import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/app.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/forum_preferences.dart';
import 'package:mixsocial_mobile/src/home_screen.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

FeedPage _page(String prefix, {SourceId source = SourceId.tieba}) => FeedPage(
  items: List.generate(
    50,
    (index) => FeedItem(
      ref: ContentRef(source: source, id: '$prefix-$index'),
      title: '$prefix 主题 $index',
      summary: '用于验证阅读位置的主题正文',
      author: Author(
        ref: ProfileRef(source: source, id: ''),
        id: '',
        name: '作者',
      ),
      stats: const ItemStats(),
    ),
  ),
);

class _Tieba extends _TiebaSourceFake {
  final requests = <String>[];
  Completer<FeedPage>? pendingHot;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async {
    requests.add('${channel.id}:$cursor');
    if (channel == FeedChannel.hot && pendingHot != null) {
      return pendingHot!.future;
    }
    return _page('${channel.id}:$cursor');
  }

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async =>
      _page(query);
}

class _TiebaSourceFake implements TiebaSource {
  @override
  SourceId get id => SourceId.tieba;
  @override
  Set<SourceCapability> get capabilities => {};
  @override
  Future<bool> hasCredential() async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Xhs implements XhsWebSource {
  XhsSearchFilters _filters = const XhsSearchFilters();
  @override
  void setSearchFilters(XhsSearchFilters value) => _filters = value;
  @override
  Set<SourceCapability> get capabilities => {};
  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      _page(channel.id, source: id);
  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async =>
      _page('$query:${_filters.key}', source: id);
  @override
  SourceId get id => SourceId.xhs;
  @override
  Future<bool> isLoggedIn() async => false;
  @override
  XhsSearchFilters get searchFilters => _filters;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Tieba tieba;
  late LocalSettings settings;
  late MixsocialController controller;
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    tieba = _Tieba();
    settings = LocalSettings(SharedPreferencesAsync());
    controller =
        MixsocialController(xhs: _Xhs(), tieba: tieba, settings: settings)
          ..source = SourceId.tieba
          ..layout = FeedLayout.list;
  });
  tearDown(() => controller.dispose());

  Future<void> showHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await controller.refresh();
    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
  }

  ScrollController scroll(WidgetTester tester) => tester
      .widget<CustomScrollView>(find.byType(CustomScrollView))
      .controller!;

  testWidgets(
    'startup keeps the restored reading list until explicit refresh',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      controller.items = _page('缓存内容').items;
      await settings.setFeedSessionOffsets({
        'home:${controller.sessionKey}': 900,
      });
      await tester.pumpWidget(MixsocialApp(controller: controller));
      await tester.pumpAndSettle();
      expect(controller.items.first.title, startsWith('缓存内容'));
      expect(tieba.requests, isEmpty);
      expect(scroll(tester).offset, closeTo(900, 1));

      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('首页'));
      await tester.pumpAndSettle();
      expect(controller.items.first.title, startsWith('缓存内容'));
      expect(scroll(tester).offset, closeTo(900, 1));
      scroll(tester).jumpTo(scroll(tester).position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('刷新获取新内容'));
      await tester.pumpAndSettle();
      expect(tieba.requests, ['recommend:']);
      expect(controller.items.first.title, startsWith('recommend'));
      expect(find.text('刷新获取新内容'), findsNothing);
    },
  );

  testWidgets('search filter changes restore their own reading positions', (
    tester,
  ) async {
    controller.source = SourceId.xhs;
    await showHome(tester);
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), '长图');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    scroll(tester).jumpTo(900);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('小红书搜索筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('最新').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(controller.xhsSearchFilters.sortBy, '最新');
    expect(scroll(tester).offset, 0);
    scroll(tester).jumpTo(350);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('小红书搜索筛选（已启用）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(controller.xhsSearchFilters.isDefault, isTrue);
    expect(scroll(tester).offset, closeTo(900, 1));
  });

  testWidgets('startup still refreshes at the top or without cached content', (
    tester,
  ) async {
    controller.items = _page('上次内容').items;
    await controller.loadInitialFeed();
    expect(tieba.requests, ['recommend:']);
    expect(controller.items.first.title, startsWith('recommend'));
    expect(controller.readingRestoredFeed, isFalse);

    controller.items = [];
    await settings.setFeedSessionOffsets({
      'home:${controller.sessionKey}': 900,
    });
    await controller.loadInitialFeed();
    expect(tieba.requests, ['recommend:', 'recommend:']);
    expect(controller.items, isNotEmpty);
    expect(controller.readingRestoredFeed, isFalse);
  });

  testWidgets('swiping restores each channel and search reading position', (
    tester,
  ) async {
    await showHome(tester);
    scroll(tester).jumpTo(1200);
    await tester.pumpAndSettle();
    expect(find.byTooltip('回到顶部'), findsOneWidget);
    expect(find.byTooltip('打开帖子链接').hitTestable(), findsNothing);
    await tester.dragFrom(const Offset(330, 440), const Offset(-260, 0));
    await tester.pumpAndSettle();
    expect(controller.channel, FeedChannel.hot);
    expect(scroll(tester).offset, 0);
    scroll(tester).jumpTo(650);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(50, 440), const Offset(260, 0));
    await tester.pumpAndSettle();
    expect(controller.channel, FeedChannel.recommend);
    expect(scroll(tester).offset, closeTo(1200, 1));
    expect(tieba.requests, ['recommend:', 'hot:']);
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), '搜索内容');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    scroll(tester).jumpTo(900);
    await tester.pumpAndSettle();
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(scroll(tester).offset, closeTo(1200, 1));
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    expect(scroll(tester).offset, closeTo(900, 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(
      (await settings.feedSessionOffsets()).values,
      containsAll([1200.0, 650.0, 900.0]),
    );
    await controller.restoreFeed();
    await tester.pumpWidget(
      MaterialApp(home: HomeScreen(controller: controller)),
    );
    await tester.pumpAndSettle();
    expect(scroll(tester).offset, closeTo(1200, 1));
    await tester.tap(find.byTooltip('回到顶部'));
    await tester.pumpAndSettle();
    expect(scroll(tester).offset, 0);
    await tester.tap(find.text('首页'));
    await tester.pumpAndSettle();
    expect(tieba.requests, ['recommend:', 'hot:', 'recommend:']);
  });

  testWidgets('late channel response cannot reset a newer reading session', (
    tester,
  ) async {
    await showHome(tester);
    scroll(tester).jumpTo(1000);
    await tester.pumpAndSettle();
    tieba.pendingHot = Completer<FeedPage>();
    await tester.tap(find.byKey(const Key('channel-hot')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('channel-recommend')));
    await tester.pumpAndSettle();
    scroll(tester).jumpTo(1300);
    await tester.pumpAndSettle();
    tieba.pendingHot!.complete(_page('过期热榜'));
    await tester.pumpAndSettle();
    expect(controller.channel, FeedChannel.recommend);
    expect(controller.items.first.title, startsWith('recommend'));
    expect(scroll(tester).offset, closeTo(1300, 1));
  });

  testWidgets(
    'forum shortcuts prioritize pins, filter blocked forums and own horizontal scrolling',
    (tester) async {
      final preferences = ForumPreferencesStore();
      await preferences.setPinned('置顶示例', true);
      await preferences.setPinned('屏蔽示例', true);
      await settings.addRecentForum('最近示例');
      for (var index = 0; index < 8; index++) {
        await settings.addRecentForum('常逛示例$index');
      }
      await controller.setForumBlocked('屏蔽示例', true);
      await showHome(tester);
      expect(find.byKey(const Key('forum-shortcut-置顶示例')), findsOneWidget);
      expect(find.byKey(const Key('forum-shortcut-屏蔽示例')), findsNothing);
      expect(find.byKey(const Key('forum-shortcut-最近示例')), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const Key('forum-shortcut-置顶示例'))).dx,
        lessThan(
          tester.getTopLeft(find.byKey(const Key('forum-shortcut-常逛示例7'))).dx,
        ),
      );
      await tester.drag(
        find.byKey(const Key('forum-shortcuts')),
        const Offset(-250, 0),
      );
      await tester.pumpAndSettle();
      expect(controller.channel, FeedChannel.recommend);
      expect(tieba.requests, ['recommend:']);
    },
  );

  testWidgets(
    'following modes retain distinct offsets on a narrow large-text screen',
    (tester) async {
      await showHome(tester);
      await tester.tap(find.byKey(const Key('channel-following')));
      await tester.pumpAndSettle();
      scroll(tester).jumpTo(950);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tieba-following-mode-authors')));
      await tester.pumpAndSettle();
      expect(scroll(tester).offset, 0);
      scroll(tester).jumpTo(400);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tieba-following-mode-forums')));
      await tester.pumpAndSettle();
      expect(scroll(tester).offset, closeTo(950, 1));
      expect(tieba.requests, ['recommend:', 'following:', 'following:authors']);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: HomeScreen(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
