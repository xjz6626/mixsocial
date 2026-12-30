import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:mixsocial_mobile/src/home_screen.dart';
import 'package:mixsocial_mobile/src/detail_screen.dart';
import 'package:mixsocial_mobile/src/login_screen.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _XhsSource implements XhsWebSource {
  Completer<FeedPage>? nextBrowse;
  final actions = <SourceCapability>[];
  var pending = Completer<void>();

  @override
  Set<SourceCapability> get capabilities => const {
    SourceCapability.favorite,
    SourceCapability.commentLike,
  };

  Future<void> _send(SourceCapability kind) {
    actions.add(kind);
    return pending.future;
  }

  @override
  Future<void> like(ContentRef ref, bool value) => _send(SourceCapability.like);
  @override
  Future<void> favorite(ContentRef ref, bool value) =>
      _send(SourceCapability.favorite);
  @override
  Future<void> comment(ContentRef ref, String body) =>
      _send(SourceCapability.comment);
  @override
  Future<void> reply(ContentRef ref, ContentRef comment, String body) =>
      _send(SourceCapability.reply);
  @override
  Future<void> commentLike(ContentRef ref, ContentRef comment, bool value) =>
      _send(SourceCapability.commentLike);

  @override
  void setSearchFilters(XhsSearchFilters value) {}
  @override
  Future<FeedPage> search(String query, {String cursor = ''}) =>
      browse(FeedChannel.recommend, cursor: cursor);
  final cursors = <String>[];
  final pages = <String, FeedPage>{};
  final errors = <String, Object>{};

  @override
  SourceId get id => SourceId.xhs;

  @override
  XhsSearchFilters get searchFilters => const XhsSearchFilters();

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) {
    cursors.add(cursor);
    if (errors.containsKey(cursor)) {
      return Future<FeedPage>.error(errors[cursor]!);
    }
    if (pages.containsKey(cursor)) return Future.value(pages[cursor]!);
    return nextBrowse!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TiebaSource implements TiebaSource {
  Completer<FeedPage>? nextBrowse;

  @override
  SourceId get id => SourceId.tieba;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      nextBrowse!.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ZhihuSource implements ZhihuSource {
  final nextBrowse = Completer<FeedPage>();
  @override
  bool get enabled => true;
  @override
  SourceId get id => SourceId.zhihu;
  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      nextBrowse.future;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FeedItem _item(SourceId source, String id) => FeedItem(
  ref: ContentRef(source: source, id: id),
  title: id,
  author: Author(
    ref: ProfileRef(source: source, id: 'author-$id'),
    id: 'author-$id',
    name: '作者',
  ),
  stats: const ItemStats(),
);

class _HomeSettings extends LocalSettings {
  _HomeSettings() : super(SharedPreferencesAsync());
  final offsets = <SourceId>[];
  final history = Completer<void>();

  @override
  Future<double> scrollOffsetFor(SourceId source) async {
    offsets.add(source);
    return 0;
  }

  @override
  Future<void> addHistory(FeedItem item) => history.future;
}

class _HomeXhs extends _XhsSource {
  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) async => FeedDetail(item: _item(ref.source, ref.id), body: '完整正文');
}

class _DelayedSave extends LocalSettings {
  _DelayedSave() : super(SharedPreferencesAsync());
  final started = Completer<void>();
  final done = Completer<void>();
  @override
  Future<void> setSaved(FeedItem item, bool value) {
    started.complete();
    return done.future;
  }
}

class _DelayedCache extends LocalSettings {
  _DelayedCache() : super(SharedPreferencesAsync());
  final write = Completer<void>();
  @override
  Future<void> saveFeedCache(
    SourceId source,
    FeedChannel channel,
    Iterable<FeedItem> items,
  ) => write.future;
}

void main() {
  late _XhsSource xhs;
  late _TiebaSource tieba;
  late LocalSettings settings;
  late MixsocialController controller;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    xhs = _XhsSource();
    tieba = _TiebaSource();
    settings = LocalSettings(SharedPreferencesAsync());
    controller = MixsocialController(
      xhs: xhs,
      tieba: tieba,
      settings: settings,
    );
  });

  tearDown(() => controller.dispose());

  final accountChanged = throwsA(
    isA<StateError>().having((e) => e.message, 'message', contains('账号已切换')),
  );

  FeedPage page(String id, String next, {SourceId source = SourceId.xhs}) =>
      FeedPage(
        items: [_item(source, id)],
        nextCursor: next,
        hasMore: next.isNotEmpty,
      );

  test(
    'repeated manual refresh stays visible until hiding is enabled',
    () async {
      controller.source = SourceId.xhs;
      xhs.pages[''] = page('same', '');
      await controller.manualRefresh();
      controller.recordExposure(controller.items.single);
      await controller.manualRefresh();
      expect(controller.items.single.title, 'same');
      await controller.setHideSeen(true);
      expect(controller.items, isEmpty);
      expect(controller.hiddenSeenItems.single.title, 'same');
      controller.showSeenTemporarily();
      expect(controller.items.single.title, 'same');
      expect(controller.hideSeen, isTrue);
      expect(xhs.cursors, ['', '']);
      await controller.manualRefresh();
      expect(controller.items, isEmpty);
      await controller.setHideSeen(false);
      expect(controller.items.single.title, 'same');
    },
  );

  test(
    'three rejected pages stop, reveal without network, and resume at next cursor',
    () async {
      controller.source = SourceId.xhs;
      await controller.setHideSeen(true);
      for (var i = 0; i < 3; i++) {
        controller.recordExposure(_item(SourceId.xhs, 'seen$i'));
        xhs.pages[i == 0 ? '' : '$i'] = page('seen$i', '${i + 1}');
      }
      xhs.pages['3'] = page('new', '');
      await controller.refresh();
      expect(xhs.cursors, ['', '1', '2']);
      expect(controller.items, isEmpty);
      expect(controller.hiddenSeenItems, hasLength(3));
      expect(controller.hasMore, isTrue);
      controller.showSeenTemporarily();
      expect(controller.items.map((e) => e.title), ['seen0', 'seen1', 'seen2']);
      expect(xhs.cursors, hasLength(3));
      await controller.loadMore();
      expect(xhs.cursors.last, '3');
      expect(controller.items.last.title, 'new');
      expect(controller.hasMore, isFalse);
    },
  );

  test(
    'blocked pages top up until visible, cursor cycles and repeated raw sets stop early',
    () async {
      controller.source = SourceId.xhs;
      await controller.setKeywordBlocked('skip', true);
      xhs.pages[''] = page('skip1', 'a');
      xhs.pages['a'] = page('skip2', 'b');
      xhs.pages['b'] = page('ok', 'c');
      await controller.refresh();
      expect(controller.items.single.title, 'ok');
      expect(controller.hiddenSeenItems, isEmpty);
      xhs.pages['c'] = page('skip3', 'd');
      xhs.pages['d'] = page('skip4', 'c');
      await controller.loadMore();
      expect(xhs.cursors, ['', 'a', 'b', 'c', 'd']);
      expect(controller.paginationError, isNotNull);
      xhs.cursors.clear();
      xhs.pages['a'] = page('skip1', 'b');
      await controller.manualRefresh();
      expect(xhs.cursors, ['', 'a']);
      expect(controller.items, isEmpty);
    },
  );

  test(
    'a stalled provider leaves healthy automatic pagination active',
    () async {
      xhs.pages[''] = page('x', 'a');
      xhs.pages['a'] = page('x', 'a');
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(page('t1', 'b', source: SourceId.tieba));
      await controller.refresh();
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(page('t2', 'c', source: SourceId.tieba));
      await controller.loadMore(automatic: true);
      expect(controller.paginationError, isNotNull);
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(page('t3', '', source: SourceId.tieba));
      await controller.loadMore(automatic: true);
      expect(controller.items.map((e) => e.title), ['t1', 'x', 't2', 't3']);
      expect(xhs.cursors, ['', 'a']);
    },
  );

  testWidgets(
    'only visible home cards qualify after 800ms and caught-up actions reveal without fetching',
    (tester) async {
      controller.source = SourceId.xhs;
      controller.layout = FeedLayout.list;
      final items = List.generate(20, (i) => _item(SourceId.xhs, 'card$i'));
      controller.items = items;
      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(controller.seenStore.isSeen(items.first), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.seenStore.isSeen(items.first), isTrue);
      expect(controller.seenStore.isSeen(items.last), isFalse);
      controller.items = [items.first];
      await tester.tap(find.text('隐藏已看'));
      await tester.pumpAndSettle();
      expect(find.text('已隐藏 1 条看过的内容'), findsOneWidget);
      expect(find.text('已经刷完最新内容'), findsOneWidget);
      expect(find.text('继续加载'), findsOneWidget);
      await tester.tap(find.text('显示已看内容'));
      await tester.pumpAndSettle();
      expect(find.text('card0'), findsOneWidget);
      expect(xhs.cursors, isEmpty);
    },
  );

  testWidgets(
    'inactive time breaks a masonry exposure and reporting is once per generation',
    (tester) async {
      controller.source = SourceId.xhs;
      final card = _item(SourceId.xhs, 'visible');
      controller.items = [card];
      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 1));
      expect(controller.seenStore.isSeen(card), isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(controller.seenStore.isSeen(card), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.seenStore.isSeen(card), isTrue);
      controller.markUnread(card);
      await controller.setHideSeen(false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(controller.seenStore.isSeen(card), isFalse);
      xhs.pages[''] = page('visible', '');
      await controller.manualRefresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
      expect(controller.seenStore.isSeen(card), isTrue);
    },
  );

  test('old account mutations cannot update a replacement feed', () async {
    final item = _item(SourceId.xhs, 'same');
    const comment = ContentRef(source: SourceId.xhs, id: 'comment');
    controller.items = [item];
    final stale = [
      expectLater(controller.like(item.ref, true), accountChanged),
      expectLater(controller.favorite(item, true), accountChanged),
      expectLater(controller.comment(item.ref, 'body'), accountChanged),
      expectLater(controller.reply(item.ref, comment, 'body'), accountChanged),
      expectLater(
        controller.commentLike(item.ref, comment, true),
        accountChanged,
      ),
    ];
    expect(xhs.actions, hasLength(5));
    await controller.accountChanged(SourceId.xhs);
    final replacement = _item(SourceId.xhs, 'same');
    controller.items = [replacement];
    final previous = xhs.pending;
    xhs.pending = Completer<void>();
    final current = controller.like(replacement.ref, true);
    previous.complete();
    await Future.wait(stale);
    expect(controller.items.single, same(replacement));
    expect(controller.isSaved(replacement), isFalse);
    expect(await settings.savedItems(), isEmpty);
    await expectLater(controller.like(replacement.ref, true), throwsStateError);
    xhs.pending.complete();
    await current;
    expect(controller.items.single.liked, isTrue);
  });

  test(
    'failed writes release the action and report a revoked account',
    () async {
      final item = _item(SourceId.xhs, 'post');
      final failure = StateError('offline');
      final first = expectLater(
        controller.like(item.ref, true),
        throwsA(same(failure)),
      );
      xhs.pending.completeError(failure);
      await first;
      xhs.pending = Completer<void>();
      final retry = expectLater(
        controller.like(item.ref, true),
        accountChanged,
      );
      await controller.accountChanged(SourceId.xhs);
      xhs.pending.completeError(StateError('cancelled'));
      await retry;
      expect(xhs.actions, [SourceCapability.like, SourceCapability.like]);
    },
  );

  test(
    'changing accounts during a local save blocks its feed update',
    () async {
      final delayed = _DelayedSave();
      controller.dispose();
      controller = MixsocialController(
        xhs: xhs,
        tieba: tieba,
        settings: delayed,
      );
      final item = _item(SourceId.xhs, 'post');
      xhs.pending.complete();
      final saved = expectLater(
        controller.favorite(item, true),
        accountChanged,
      );
      await delayed.started.future;
      await controller.accountChanged(SourceId.xhs);
      controller.items = [item];
      delayed.done.complete();
      await saved;
      expect(controller.items.single, same(item));
      expect(controller.isSaved(item), isTrue);
    },
  );

  test(
    'rapid taps dispatch once per item and action until completion',
    () async {
      final item = _item(SourceId.xhs, 'post');
      final other = _item(SourceId.xhs, 'other');
      controller.items = [item, other];
      final like = controller.like(item.ref, true);
      final favorite = controller.favorite(item, true);
      final otherLike = controller.like(other.ref, true);
      await expectLater(controller.like(item.ref, true), throwsStateError);
      await expectLater(controller.favorite(item, true), throwsStateError);
      expect(xhs.actions, [
        SourceCapability.like,
        SourceCapability.favorite,
        SourceCapability.like,
      ]);
      await controller.accountChanged(SourceId.tieba);
      xhs.pending.complete();
      await Future.wait<void>([like, favorite, otherLike]);
      expect(controller.items.first.liked, isTrue);
      expect(controller.isSaved(item), isTrue);
      await controller.like(item.ref, false);
      expect(controller.items.first.liked, isFalse);
    },
  );

  test(
    'dispose releases both notifiers and invalidates pending writes',
    () async {
      final owner = MixsocialController(
        xhs: xhs,
        tieba: tieba,
        settings: settings,
      );
      final item = _item(SourceId.xhs, 'post');
      owner.items = [item];
      final pending = owner.like(item.ref, true);
      owner.dispose();
      expect(
        () => owner.themePreferenceNotifier.addListener(() {}),
        throwsFlutterError,
      );
      expect(
        () => owner.searchNavigationNotifier.addListener(() {}),
        throwsFlutterError,
      );
      xhs.pending.complete();
      await expectLater(pending, throwsStateError);
      expect(owner.items.single, same(item));
    },
  );

  test(
    'cache writes do not delay rendering and record a sanitized failure',
    () async {
      final cache = _DelayedCache();
      controller.dispose();
      controller = MixsocialController(xhs: xhs, tieba: tieba, settings: cache)
        ..source = SourceId.tieba;
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'ready')]));
      await controller.manualRefresh();
      expect(controller.loading, isFalse);
      expect(controller.items.single.title, 'ready');
      cache.write.completeError(StateError('private content'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.error, isNull);
      expect(sourceDiagnostics.events.first.operation, '缓存写入');
      expect(
        sourceDiagnostics.events.first.safeText,
        isNot(contains('private content')),
      );
    },
  );

  test(
    'switching source during partial publication discards the obsolete late page',
    () async {
      final late = Completer<FeedPage>();
      xhs.nextBrowse = late;
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'early')]));
      final mixed = controller.manualRefresh();
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.single.title, 'early');
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'selected')]));
      await controller.selectSource(SourceId.tieba);
      await mixed;
      late.complete(FeedPage(items: [_item(SourceId.xhs, 'late')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.source, SourceId.tieba);
      expect(controller.items.single.title, 'selected');
      expect(controller.sourceErrors, isEmpty);
    },
  );

  test(
    'mixed pagination publishes fast additions and preserves the previous prefix',
    () async {
      FeedPage page(SourceId source, String title) => FeedPage(
        items: [_item(source, title)],
        hasMore: true,
        nextCursor: 'next',
      );
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(page(SourceId.xhs, 'x1'));
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(page(SourceId.tieba, 't1'));
      await controller.manualRefresh();
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(page(SourceId.xhs, 'x2'));
      tieba.nextBrowse = Completer<FeedPage>();
      final more = controller.loadMore();
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.map((i) => i.title), ['t1', 'x1', 'x2']);
      tieba.nextBrowse!.complete(page(SourceId.tieba, 't2'));
      await more;
      expect(controller.items.map((i) => i.title), ['t1', 'x1', 't2', 'x2']);
    },
  );

  test('mixed pagination keeps a concurrent source retry result', () async {
    xhs.nextBrowse = Completer<FeedPage>()
      ..complete(
        FeedPage(
          items: [_item(SourceId.xhs, 'x1')],
          hasMore: true,
          nextCursor: '2',
        ),
      );
    tieba.nextBrowse = Completer<FeedPage>()
      ..completeError(StateError('offline'));
    await controller.manualRefresh();
    expect(controller.sourceErrors, contains(SourceId.tieba));
    tieba.nextBrowse = Completer<FeedPage>();
    xhs.nextBrowse = Completer<FeedPage>();
    final retry = controller.retrySource(SourceId.tieba);
    final more = controller.loadMore();
    tieba.nextBrowse!.complete(
      FeedPage(items: [_item(SourceId.tieba, 'retry')]),
    );
    await retry;
    expect(controller.loadingMore, isTrue);
    expect(controller.items.map((item) => item.title), ['x1', 'retry']);
    xhs.nextBrowse!.complete(FeedPage(items: [_item(SourceId.xhs, 'x2')]));
    await more;
    expect(controller.items.map((item) => item.title), ['x1', 'retry', 'x2']);
  });

  test(
    'leaving mid-pagination restores completed pages and original cursors',
    () async {
      FeedPage page(SourceId source, String id, String cursor) => FeedPage(
        items: [_item(source, id)],
        hasMore: true,
        nextCursor: cursor,
      );
      void prepare(int n) {
        xhs.nextBrowse = Completer<FeedPage>()
          ..complete(page(SourceId.xhs, 'x$n', 'x-next-$n'));
        tieba.nextBrowse = Completer<FeedPage>()
          ..complete(page(SourceId.tieba, 't$n', 't-next-$n'));
      }

      prepare(1);
      await controller.manualRefresh();
      prepare(2);
      await controller.loadMore();
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(page(SourceId.xhs, 'partial', 'advanced'));
      final slow = tieba.nextBrowse = Completer<FeedPage>();
      final pending = controller.loadMore();
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.last.title, 'partial');
      controller.enterSearch();
      await pending;
      slow.complete(page(SourceId.tieba, 'late', 'late'));
      await controller.restoreFeed();
      expect(controller.items.map((item) => item.title), [
        't1',
        'x1',
        't2',
        'x2',
      ]);
      prepare(3);
      await controller.loadMore();
      expect(xhs.cursors, ['', 'x-next-1', 'x-next-2', 'x-next-2']);
      expect(controller.items.map((item) => item.title), [
        't1',
        'x1',
        't2',
        'x2',
        't3',
        'x3',
      ]);
    },
  );

  test(
    'mixed refresh publishes each ready source in deterministic order',
    () async {
      final zhihu = _ZhihuSource();
      controller.dispose();
      controller = MixsocialController(
        xhs: xhs,
        tieba: tieba,
        zhihu: zhihu,
        settings: settings,
      );
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(
          FeedPage(
            items: [_item(SourceId.xhs, 'x1'), _item(SourceId.xhs, 'x2')],
          ),
        );
      tieba.nextBrowse = Completer<FeedPage>();
      final refresh = controller.manualRefresh();
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.map((item) => item.ref.id), ['x1', 'x2']);
      expect(controller.sourceLoading, {SourceId.tieba, SourceId.zhihu});
      tieba.nextBrowse!.complete(
        FeedPage(
          items: [_item(SourceId.tieba, 't1'), _item(SourceId.tieba, 't2')],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.items.map((item) => item.ref.id), [
        't1',
        'x1',
        't2',
        'x2',
      ]);
      expect(controller.sourceLoading, {SourceId.zhihu});
      await controller.loadMore();
      expect(xhs.cursors, ['']);
      zhihu.nextBrowse.complete(
        FeedPage(
          items: [_item(SourceId.zhihu, 'z1'), _item(SourceId.zhihu, 'z2')],
        ),
      );
      await refresh;
      expect(controller.items.map((item) => item.ref.id), [
        't1',
        'x1',
        'z1',
        't2',
        'x2',
        'z2',
      ]);
      expect(controller.loading, false);
    },
  );

  testWidgets(
    'home restores only the active offset and opens detail before history completes',
    (tester) async {
      final storage = _HomeSettings();
      final home = MixsocialController(
        xhs: _HomeXhs(),
        tieba: tieba,
        settings: storage,
      )..items = [_item(SourceId.xhs, '立即打开')];
      addTearDown(home.dispose);
      await tester.pumpWidget(MaterialApp(home: HomeScreen(controller: home)));
      await tester.pumpAndSettle();
      expect(storage.offsets, [home.source]);
      expect(find.byType(AccountScreen, skipOffstage: false), findsNothing);
      await tester.tap(find.text('立即打开'));
      await tester.pumpAndSettle();
      expect(find.byType(DetailScreen), findsOneWidget);
      expect(find.text('完整正文', findRichText: true), findsOneWidget);
      expect(storage.history.isCompleted, isFalse);
      storage.history.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('source status stays in one compact row without large chips', (
    tester,
  ) async {
    controller.sourceLoading.add(SourceId.xhs);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: FeedSourceStatusBar(
              controller: controller,
              onOpenLogin: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(find.byType(ActionChip), findsNothing);
    expect(
      tester.getSize(find.byType(FeedSourceStatusBar)).height,
      lessThanOrEqualTo(36),
    );
    expect(find.text('小红书 加载中'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'manual refresh releases ready sources at 2 seconds and ignores a late response',
    (tester) async {
      final late = Completer<FeedPage>();
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.xhs, 'ready')]));
      tieba.nextBrowse = late;
      final refresh = controller.manualRefresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1999));
      expect(controller.items.single.ref.id, 'ready');
      expect(controller.loading, true);
      await tester.pump(const Duration(milliseconds: 1));
      await refresh;
      expect(controller.loading, false);
      expect(controller.items.single.ref.id, 'ready');
      expect(controller.sourceErrors[SourceId.tieba], contains('超时'));
      late.complete(FeedPage(items: [_item(SourceId.tieba, 'late')]));
      await tester.pump();
      expect(controller.items.single.ref.id, 'ready');
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'retry')]));
      await controller.retrySource(SourceId.tieba);
      expect(controller.items.map((item) => item.ref.id), ['ready', 'retry']);
      expect(controller.sourceErrors, isEmpty);
    },
  );

  testWidgets(
    'manual refresh publishes native items before the six-second XHS deadline',
    (tester) async {
      final zhihu = _ZhihuSource();
      controller.dispose();
      controller = MixsocialController(
        xhs: xhs,
        tieba: tieba,
        zhihu: zhihu,
        settings: settings,
      );
      xhs.nextBrowse = Completer<FeedPage>();
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'first')]));
      final refresh = controller.manualRefresh();
      await tester.pump();
      expect(controller.items.single.title, 'first');
      await tester.pump(const Duration(seconds: 2));
      expect(controller.sourceErrors[SourceId.zhihu], contains('2.0 秒'));
      expect(controller.sourceLoading, {SourceId.xhs});
      await tester.pump(const Duration(milliseconds: 3999));
      expect(controller.loading, isTrue);
      await tester.pump(const Duration(milliseconds: 1));
      await refresh;
      expect(controller.sourceErrors[SourceId.xhs], contains('6.0 秒'));
      expect(controller.items.single.title, 'first');
    },
  );

  testWidgets('XHS retry and pagination each get a fresh six seconds', (
    tester,
  ) async {
    controller.source = SourceId.xhs;
    xhs.nextBrowse = Completer<FeedPage>();
    final retry = controller.retrySource(SourceId.xhs);
    await tester.pump(const Duration(seconds: 5));
    expect(controller.sourceLoading, {SourceId.xhs});
    xhs.nextBrowse!.complete(
      FeedPage(
        items: [_item(SourceId.xhs, 'first')],
        nextCursor: 'next',
        hasMore: true,
      ),
    );
    await tester.pump();
    await retry;
    xhs.nextBrowse = Completer<FeedPage>();
    final more = controller.loadMore();
    await tester.pump(const Duration(seconds: 5));
    expect(controller.loadingMore, isTrue);
    await tester.pump(const Duration(seconds: 1));
    await more;
    expect(controller.paginationError, contains('6.0 秒'));
    expect(xhs.cursors, ['', 'next']);
  });

  testWidgets(
    'initial load accepts XHS after four seconds and ends as soon as it arrives',
    (tester) async {
      xhs.nextBrowse = Completer<FeedPage>();
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.tieba, 'ready')]));
      final refresh = controller.refresh();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(controller.items.single.ref.source, SourceId.tieba);
      xhs.nextBrowse!.complete(FeedPage(items: [_item(SourceId.xhs, 'ready')]));
      await tester.pump();
      await refresh;
      expect(controller.items, hasLength(2));
      expect(controller.loading, false);
      expect(controller.sourceErrors, isEmpty);
    },
  );

  testWidgets('manual refresh and source retry allow a slower WebView read', (
    tester,
  ) async {
    tieba.nextBrowse = Completer<FeedPage>()
      ..complete(FeedPage(items: [_item(SourceId.tieba, 'tieba-ready')]));
    xhs.nextBrowse = Completer<FeedPage>();
    final refresh = controller.manualRefresh();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(controller.sourceErrors[SourceId.xhs], isNull);
    xhs.nextBrowse!.complete(
      FeedPage(items: [_item(SourceId.xhs, 'xhs-ready')]),
    );
    await tester.pump();
    await refresh;
    expect(controller.items.map((item) => item.ref.id), [
      'tieba-ready',
      'xhs-ready',
    ]);

    xhs.nextBrowse = Completer<FeedPage>();
    final retry = controller.retrySource(SourceId.xhs);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(controller.sourceErrors[SourceId.xhs], isNull);
    xhs.nextBrowse!.complete(
      FeedPage(items: [_item(SourceId.xhs, 'xhs-retry')]),
    );
    await tester.pump();
    await retry;
    expect(controller.items.last.ref.id, 'xhs-retry');
  });

  testWidgets('WebView pagination gets the same bounded read budget', (
    tester,
  ) async {
    controller.source = SourceId.xhs;
    xhs.nextBrowse = Completer<FeedPage>()
      ..complete(
        FeedPage(
          items: [_item(SourceId.xhs, 'first')],
          hasMore: true,
          nextCursor: '1',
        ),
      );
    await controller.refresh();
    xhs.nextBrowse = Completer<FeedPage>();
    final more = controller.loadMore();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(controller.paginationError, isNull);
    xhs.nextBrowse!.complete(FeedPage(items: [_item(SourceId.xhs, 'second')]));
    await tester.pump();
    await more;
    expect(controller.items.map((item) => item.ref.id), ['first', 'second']);
  });

  test(
    'duplicate page preserves explicit retry instead of declaring the end',
    () async {
      controller.source = SourceId.xhs;
      final page = FeedPage(
        items: [_item(SourceId.xhs, 'same')],
        nextCursor: 'more',
        hasMore: true,
      );
      xhs.nextBrowse = Completer<FeedPage>()..complete(page);
      await controller.refresh();
      xhs.nextBrowse = Completer<FeedPage>()..complete(page);
      await controller.loadMore();
      expect(controller.hasMore, true);
      expect(controller.paginationError, isNotNull);
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.xhs, 'new')]));
      await controller.loadMore();
      expect(controller.items, hasLength(2));
      expect(controller.hasMore, false);
    },
  );

  test(
    'search and home restore independent snapshots without fetching again',
    () async {
      controller.source = SourceId.xhs;
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.xhs, 'home')]));
      await controller.refresh();
      final homeKey = controller.sessionKey;
      controller.enterSearch();
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.xhs, 'search')]));
      await controller.search('cats');
      final searchKey = controller.sessionKey;
      await controller.restoreFeed();
      expect(controller.sessionKey, homeKey);
      expect(controller.items.single.ref.id, 'home');
      controller.enterSearch();
      expect(controller.sessionKey, searchKey);
      expect(controller.items.single.ref.id, 'search');
      expect(xhs.cursors, hasLength(2));
    },
  );

  test(
    'account changes invalidate source and mixed cache, preserving local saved items',
    () async {
      final item = _item(SourceId.xhs, 'old-account');
      await settings.setSaved(item, true);
      await settings.saveFeedCache(SourceId.all, FeedChannel.recommend, [item]);
      await settings.saveFeedCache(SourceId.xhs, FeedChannel.recommend, [item]);
      await settings.setFollowing(item.author.ref, true);
      controller.items = [item];
      await controller.accountChanged(SourceId.xhs);
      expect(controller.items, isEmpty);
      expect(
        await settings.feedCache(SourceId.all, FeedChannel.recommend),
        isEmpty,
      );
      expect(await settings.followingProfiles(), isEmpty);
      expect(await settings.savedItems(), hasLength(1));
    },
  );

  test(
    'account change during a read releases source status and permits retry',
    () async {
      controller.source = SourceId.xhs;
      final oldRead = xhs.nextBrowse = Completer<FeedPage>();
      final refresh = controller.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(controller.sourceLoading, contains(SourceId.xhs));
      await controller.accountChanged(SourceId.xhs);
      expect(controller.sourceLoading, isEmpty);
      oldRead.complete(FeedPage(items: [_item(SourceId.xhs, 'old-account')]));
      await refresh;
      expect(controller.items, isEmpty);
      xhs.nextBrowse = Completer<FeedPage>()
        ..complete(FeedPage(items: [_item(SourceId.xhs, 'new-account')]));
      await controller.retrySource(SourceId.xhs);
      expect(controller.items.single.ref.id, 'new-account');
    },
  );

  testWidgets('WebView read budget remains bounded and ignores late results', (
    tester,
  ) async {
    controller.source = SourceId.xhs;
    xhs.nextBrowse = Completer<FeedPage>();
    final refresh = controller.manualRefresh();
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await refresh;
    expect(controller.sourceErrors[SourceId.xhs], contains('6.0 秒'));
    expect(controller.loading, isFalse);
    xhs.nextBrowse!.complete(FeedPage(items: [_item(SourceId.xhs, 'late')]));
    await tester.pump();
    expect(controller.items, isEmpty);
  });

  for (final source in <SourceId>[SourceId.xhs, SourceId.tieba]) {
    test(
      'manual refresh clears the previous ${source.id} page immediately',
      () async {
        final result = Completer<FeedPage>();
        if (source == SourceId.xhs) {
          xhs.nextBrowse = result;
        } else {
          tieba.nextBrowse = result;
        }
        controller
          ..source = source
          ..items = <FeedItem>[_item(source, 'old')];

        final refresh = controller.manualRefresh();

        expect(controller.loading, isTrue);
        expect(controller.items, isEmpty);

        result.complete(FeedPage(items: <FeedItem>[_item(source, 'fresh')]));
        await refresh;

        expect(controller.items.single.ref.id, 'fresh');
        expect(controller.loading, isFalse);
      },
    );
  }

  test(
    'manual refresh failure does not restore the previous feed cache',
    () async {
      controller
        ..source = SourceId.xhs
        ..items = <FeedItem>[_item(SourceId.xhs, 'old')];
      await settings.saveFeedCache(
        SourceId.xhs,
        FeedChannel.recommend,
        <FeedItem>[_item(SourceId.xhs, 'cached')],
      );
      xhs.nextBrowse = Completer<FeedPage>()
        ..completeError(StateError('offline'));

      await controller.manualRefresh();

      expect(controller.items, isEmpty);
      expect(controller.error, contains('网络暂时不可用'));
    },
  );

  test(
    'a partial mixed refresh retains failed source items and cache',
    () async {
      final oldXhs = _item(SourceId.xhs, 'xhs-old');
      final oldTieba = _item(SourceId.tieba, 'tieba-old');
      controller.items = <FeedItem>[oldTieba, oldXhs];
      await settings.saveFeedCache(
        SourceId.all,
        FeedChannel.recommend,
        <FeedItem>[oldTieba, oldXhs],
      );
      xhs.nextBrowse = Completer<FeedPage>()
        ..completeError(StateError('request to private URL failed: offline'));
      tieba.nextBrowse = Completer<FeedPage>()
        ..complete(
          FeedPage(items: <FeedItem>[_item(SourceId.tieba, 'tieba-new')]),
        );

      await controller.refresh();

      expect(controller.items.map((item) => item.key).toSet(), {
        _item(SourceId.tieba, 'tieba-new').key,
        oldXhs.key,
      });
      expect(controller.sourceErrors[SourceId.xhs], contains('网络暂时不可用'));
      expect(controller.notices.join(), isNot(contains('private URL')));
      expect(
        (await settings.feedCache(
          SourceId.all,
          FeedChannel.recommend,
        )).map((item) => item.key).toList(),
        [oldTieba.key, oldXhs.key],
      );
    },
  );

  test('a failed mixed source keeps its previous pagination cursor', () async {
    xhs.nextBrowse = Completer<FeedPage>()
      ..complete(
        FeedPage(
          items: <FeedItem>[_item(SourceId.xhs, 'xhs-first')],
          nextCursor: 'xhs-next',
          hasMore: true,
        ),
      );
    tieba.nextBrowse = Completer<FeedPage>()
      ..complete(
        FeedPage(items: <FeedItem>[_item(SourceId.tieba, 'tieba-first')]),
      );
    await controller.refresh();

    xhs.nextBrowse = Completer<FeedPage>()
      ..completeError(StateError('offline'));
    tieba.nextBrowse = Completer<FeedPage>()
      ..complete(
        FeedPage(items: <FeedItem>[_item(SourceId.tieba, 'tieba-new')]),
      );
    await controller.refresh();
    expect(controller.hasMore, isTrue);

    xhs.nextBrowse = Completer<FeedPage>()
      ..complete(FeedPage(items: <FeedItem>[_item(SourceId.xhs, 'xhs-next')]));
    await controller.loadMore();
    expect(xhs.cursors.last, 'xhs-next');
    expect(controller.items.map((item) => item.ref.id), contains('xhs-next'));
  });

  test(
    'top-up failure after an all-seen page preserves page-2 cursor and surfaces paginationError',
    () async {
      controller.source = SourceId.xhs;
      xhs.pages[''] = page('initial', 'old-cursor');
      await controller.refresh();
      await controller.setHideSeen(true);
      final seen = _item(SourceId.xhs, 'seen1');
      controller.recordExposure(seen);
      xhs.cursors.clear();
      xhs.pages
        ..clear()
        ..[''] = page('seen1', 'page2');
      xhs.errors['page2'] = StateError('offline');

      await controller.refresh();

      expect(controller.items, isEmpty);
      expect(controller.hiddenSeenItems.single.ref.id, 'seen1');
      expect(controller.error, isNull);
      expect(controller.paginationError, contains('小红书'));
      expect(controller.notices, isNot(contains('当前频道没有内容')));
      expect(controller.hasMore, isTrue);

      xhs.errors.remove('page2');
      xhs.nextBrowse = Completer<FeedPage>()..complete(page('fresh', ''));
      await controller.loadMore();
      expect(xhs.cursors, ['', 'page2', 'page2']);
      expect(controller.items.single.ref.id, 'fresh');
      expect(controller.paginationError, isNull);
    },
  );

  test(
    'refresh failure preserves error when restored cache is completely hidden by seen filter',
    () async {
      controller.source = SourceId.xhs;
      final cached = _item(SourceId.xhs, 'cached-seen');
      controller.recordExposure(cached);
      await controller.setHideSeen(true);
      await settings.saveFeedCache(SourceId.xhs, FeedChannel.recommend, [
        cached,
      ]);
      xhs.nextBrowse = Completer<FeedPage>()
        ..completeError(StateError('offline'));

      await controller.refresh();

      expect(controller.items, isEmpty);
      expect(controller.hiddenSeenItems.single.ref.id, 'cached-seen');
      expect(controller.error, contains('网络暂时不可用'));
      expect(controller.notices, const ['网络更新失败']);
    },
  );

  test('manualRefresh failure does not restore previous cursors', () async {
    controller.source = SourceId.xhs;
    xhs.pages[''] = page('first', 'page2');
    await controller.refresh();
    expect(controller.hasMore, isTrue);

    xhs.pages.clear();
    xhs.nextBrowse = Completer<FeedPage>()
      ..completeError(StateError('offline'));
    await controller.manualRefresh();

    expect(controller.items, isEmpty);
    expect(controller.hasMore, isFalse);
    expect(controller.error, contains('网络暂时不可用'));
    expect(controller.notices, const ['网络更新失败']);
  });

  testWidgets(
    'HomeFeedBody surfaces paginationError on empty feed even with hidden seen items and retries loadMore',
    (tester) async {
      controller.source = SourceId.xhs;
      await controller.setHideSeen(true);
      final seen = _item(SourceId.xhs, 'seen1');
      controller.recordExposure(seen);
      xhs.pages[''] = page('seen1', 'page2');
      xhs.errors['page2'] = StateError('offline');
      await controller.refresh();

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pumpAndSettle();

      expect(find.text('内容加载失败'), findsOneWidget);
      expect(find.text(controller.paginationError!), findsOneWidget);
      expect(find.text('已经刷完最新内容'), findsNothing);
      expect(find.text('已隐藏 1 条看过的内容'), findsOneWidget);

      xhs.errors.remove('page2');
      xhs.nextBrowse = Completer<FeedPage>()..complete(page('recovered', ''));
      await tester.tap(find.text('重新加载'));
      await tester.pumpAndSettle();

      expect(find.text('recovered'), findsOneWidget);
      expect(find.text('内容加载失败'), findsNothing);
    },
  );

  testWidgets(
    'collapsed ad stubs are skipped from viewport exposure until revealed and adFilterVersion updates tracking',
    (tester) async {
      controller.source = SourceId.xhs;
      controller.layout = FeedLayout.list;
      final ad = FeedItem(
        ref: const ContentRef(source: SourceId.xhs, id: 'ad1'),
        title: '品牌合作广告内容',
        commercialSignals: const CommercialSignals(explicitAd: true),
        author: const Author(
          ref: ProfileRef(source: SourceId.xhs, id: 'ad-author'),
          id: 'ad-author',
          name: '广告主',
        ),
        stats: const ItemStats(),
      );
      final normal = _item(SourceId.xhs, 'normal1');
      controller.items = [ad, normal];

      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));

      expect(controller.seenStore.isSeen(normal), isTrue);
      expect(controller.seenStore.isSeen(ad), isFalse);

      await tester.tap(find.text('查看一次'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 799));
      expect(controller.seenStore.isSeen(ad), isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.seenStore.isSeen(ad), isTrue);
    },
  );
}
