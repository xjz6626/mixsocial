import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/comment_drafts.dart';
import 'package:mixsocial_mobile/src/detail_action_bar.dart';
import 'package:mixsocial_mobile/src/detail_comments.dart';
import 'package:mixsocial_mobile/src/detail_media_gallery.dart';
import 'package:mixsocial_mobile/src/detail_mutations.dart';
import 'package:mixsocial_mobile/src/detail_offline.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/offline_store.dart';
import 'package:mixsocial_mobile/src/reading_preferences.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _opAuthor = Author(
  ref: ProfileRef(source: SourceId.tieba, id: 'op-1'),
  id: 'op-1',
  name: '楼主作者',
);

const _readerAuthor = Author(
  ref: ProfileRef(source: SourceId.tieba, id: 'reader-2'),
  id: 'reader-2',
  name: '热心吧友',
);

const _xhsItem = FeedItem(
  ref: ContentRef(source: SourceId.xhs, id: 'note-1'),
  title: '小红书笔记',
  author: Author(
    ref: ProfileRef(source: SourceId.xhs, id: 'xhs-op'),
    id: 'xhs-op',
    name: '小红书作者',
  ),
  stats: ItemStats(likes: 12, comments: 4, favorites: 3),
);

const _tiebaItem = FeedItem(
  ref: ContentRef(source: SourceId.tieba, id: 'thread-1'),
  title: '贴吧主题',
  author: _opAuthor,
  stats: ItemStats(likes: 5, comments: 10),
);

final _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _FakeXhs implements XhsWebSource {
  @override
  Set<SourceCapability> get capabilities => const <SourceCapability>{
    SourceCapability.like,
    SourceCapability.favorite,
    SourceCapability.comment,
    SourceCapability.commentLike,
    SourceCapability.reply,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTieba implements TiebaSource {
  @override
  Set<SourceCapability> get capabilities => const <SourceCapability>{
    SourceCapability.commentLike,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestController extends MixsocialController {
  _TestController()
    : super(
        xhs: _FakeXhs(),
        tieba: _FakeTieba(),
        settings: LocalSettings(SharedPreferencesAsync()),
      );

  final List<(String, bool)> commentLikeCalls = <(String, bool)>[];
  Future<bool> Function(FeedItem item)? onReadLater;
  Future<FeedCommentPage> Function(ContentRef floor)? onFloorReplies;

  @override
  Future<bool> isReadLater(FeedItem item) async =>
      onReadLater != null ? await onReadLater!(item) : false;

  @override
  bool supportsFloorReplies(SourceId source) => source == SourceId.tieba;

  @override
  Future<FeedCommentPage> floorReplies(
    ContentRef floor, {
    String cursor = '',
  }) async => onFloorReplies != null
      ? await onFloorReplies!(floor)
      : const FeedCommentPage(comments: <FeedComment>[]);

  @override
  Future<void> commentLike(
    ContentRef ref,
    ContentRef comment,
    bool value,
  ) async {
    commentLikeCalls.add((comment.id, value));
  }
}

void main() {
  late _TestController controller;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    controller = _TestController();
  });

  tearDown(() => controller.dispose());

  group('DetailActionBar & DetailActionMenu & DetailAnswers', () {
    testWidgets('invokes like, favorite and comment callbacks and respects busy state', (
      WidgetTester tester,
    ) async {
      var likes = 0;
      var favorites = 0;
      var comments = 0;

      Future<void> pumpBar({
        required FeedItem item,
        bool working = false,
        bool canLike = true,
        bool canFavorite = true,
        bool canComment = true,
        VoidCallback? onOfficialInteraction,
      }) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: DetailActionBar(
              item: item,
              working: working,
              canLike: canLike,
              canFavorite: canFavorite,
              canComment: canComment,
              onLike: () => likes++,
              onFavorite: () => favorites++,
              onComment: () => comments++,
              onOfficialInteraction: onOfficialInteraction,
            ),
          ),
        ),
      );

      await pumpBar(
        item: _xhsItem.copyWith(liked: true, favorited: true),
      );

      expect(find.text('12'), findsOneWidget);
      expect(find.text('平台收藏'), findsOneWidget);
      expect(find.text('评论'), findsOneWidget);
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      expect(find.byIcon(Icons.bookmark), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.tap(find.text('12'));
      await tester.tap(find.text('平台收藏'));
      await tester.tap(find.text('评论'));
      expect(likes, 1);
      expect(favorites, 1);
      expect(comments, 1);

      await pumpBar(item: _xhsItem, working: true);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final buttons = tester.widgetList<TextButton>(find.byType(TextButton));
      expect(buttons, hasLength(3));
      for (final button in buttons) {
        expect(button.onPressed, isNull);
      }

      var official = 0;
      await pumpBar(
        item: _tiebaItem,
        canLike: false,
        canComment: false,
        onOfficialInteraction: () => official++,
      );
      expect(find.text('网页点赞'), findsOneWidget);
      expect(find.text('本地收藏'), findsOneWidget);
      expect(find.text('网页评论'), findsOneWidget);
      await tester.tap(find.text('网页点赞'));
      await tester.tap(find.text('网页评论'));
      expect(official, 2);
    });

    testWidgets('DetailActionMenu reloads read-later state when item changes', (
      WidgetTester tester,
    ) async {
      final firstLoad = Completer<bool>();
      const secondItem = FeedItem(
        ref: ContentRef(source: SourceId.xhs, id: 'note-2'),
        title: '第二篇笔记',
        author: Author(
          ref: ProfileRef(source: SourceId.xhs, id: 'xhs-op'),
          id: 'xhs-op',
          name: '小红书作者',
        ),
        stats: ItemStats(),
      );
      controller.onReadLater = (item) =>
          item.ref.id == 'note-1' ? firstLoad.future : Future<bool>.value(true);

      Future<void> pumpMenu(FeedItem item) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: <Widget>[
                DetailActionMenu(
                  controller: controller,
                  item: item,
                  detail: null,
                  working: false,
                  completed: false,
                  continueFloor: 0,
                  onContinue: () {},
                  onLocalSave: () {},
                  onReadingSettings: () {},
                  onCompleted: () {},
                  onTop: () {},
                  onForumTap: () {},
                  threadActions: const <PopupMenuEntry<String>>[],
                ),
              ],
            ),
          ),
        ),
      );

      await pumpMenu(_xhsItem);
      await pumpMenu(secondItem);
      // Stale result from item 1 must not overwrite item 2's loaded state.
      firstLoad.complete(false);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('移出稍后阅读'), findsOneWidget);
    });

    testWidgets('DetailAnswers updates rendered answers when detail updates', (
      WidgetTester tester,
    ) async {
      const question = FeedItem(
        ref: ContentRef(
          source: SourceId.zhihu,
          id: 'q1',
          kind: 'question',
          token: 'question',
        ),
        title: '知乎问题',
        author: Author(
          ref: ProfileRef(source: SourceId.zhihu, id: 'u1'),
          id: 'u1',
          name: '提问者',
        ),
        stats: ItemStats(),
      );
      const answer = FeedItem(
        ref: ContentRef(
          source: SourceId.zhihu,
          id: 'a1',
          parentId: 'q1',
          kind: 'answer',
          token: 'answer',
        ),
        title: '知乎问题',
        location: '江苏',
        summary: '更新后的高赞回答',
        author: Author(
          ref: ProfileRef(source: SourceId.zhihu, id: 'u2'),
          id: 'u2',
          name: '答主甲',
        ),
        stats: ItemStats(likes: 99, comments: 8),
      );
      FeedItem? opened;

      Future<void> pumpAnswers(FeedDetail? detail) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                DetailAnswers(
                  controller: controller,
                  item: question,
                  detail: detail,
                  onOpen: (item) => opened = item,
                ),
              ],
            ),
          ),
        ),
      );

      await pumpAnswers(null);
      expect(find.text('暂无可读取的回答'), findsOneWidget);

      await pumpAnswers(
        const FeedDetail(item: question, body: '', answers: <FeedItem>[answer]),
      );
      await tester.pumpAndSettle();
      expect(find.text('IP 属地：江苏'), findsOneWidget);
      expect(find.text('答主甲'), findsOneWidget);
      expect(find.text('更新后的高赞回答'), findsOneWidget);
      await tester.tap(find.text('答主甲'));
      expect(opened?.ref.id, 'a1');
    });
  });

  testWidgets('IP labels wrap on narrow screens and stay with their speaker', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(260, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final author = _opAuthor.copyWith(location: 'IP属地：湖南');
    final item = _tiebaItem.copyWith(author: author);
    final root = FeedComment(
      ref: const ContentRef(source: SourceId.tieba, id: 'root'),
      author: author.copyWith(name: '非常长的楼主显示名称'),
      body: '主回复',
      location: 'IP 属地：内蒙古自治区',
      publishedAt: DateTime(2025, 10, 12),
      floor: 12345,
      replies: [
        FeedComment(
          ref: const ContentRef(source: SourceId.tieba, id: 'first'),
          author: _readerAuthor.copyWith(location: '广西'),
          body: '楼中楼一',
        ),
        const FeedComment(
          ref: ContentRef(source: SourceId.tieba, id: 'second'),
          author: _readerAuthor,
          body: '楼中楼二',
        ),
      ],
    );
    Future<void> render(FeedItem value) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: DetailHeader(
                  item: value,
                  body: '正文',
                  onImage: (_) {},
                  following: false,
                  canFollow: true,
                  working: false,
                  onFollow: () {},
                  onForumTap: () {},
                  onAuthorTap: () {},
                  onTopicTap: (_) {},
                  readingPreferences: const ReadingPreferences(),
                  canOpenProfile: false,
                ),
              ),
              DetailComments(
                controller: controller,
                item: value,
                comments: [root],
                likes: CommentLikes(),
                drafts: CommentDraftStore(),
                onChoosePage: () {},
                onLoadMore: () {},
                onReply: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await render(item);
    expect(find.text('作者 IP 属地：湖南'), findsOneWidget);
    expect(find.text('IP 属地：内蒙古自治区'), findsOneWidget);
    expect(find.text('作者 IP 属地：广西'), findsOneWidget);
    expect(find.textContaining('IP 属地：'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
    await render(item.copyWith(location: '浙江'));
    expect(find.text('IP 属地：浙江'), findsOneWidget);
    expect(find.text('作者 IP 属地：湖南'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('DetailComments & thread page dialog', () {
    testWidgets('renders OP badge, filter chips, reply/like callbacks, and inline floor expansion', (
      WidgetTester tester,
    ) async {
      final likes = CommentLikes();
      final drafts = CommentDraftStore();
      final repliedTo = <FeedComment>[];
      var chosePage = 0;
      var loadedMore = 0;

      const opComment = FeedComment(
        ref: ContentRef(source: SourceId.tieba, id: 'c1'),
        author: _opAuthor,
        body: '楼主补充说明',
        floor: 2,
        likes: 3,
        liked: false,
        replyCount: 1,
      );
      const otherComment = FeedComment(
        ref: ContentRef(source: SourceId.tieba, id: 'c2'),
        author: _readerAuthor,
        body: '普通回复内容',
        floor: 3,
        likes: 1,
        liked: false,
      );
      const inlineReply = FeedComment(
        ref: ContentRef(source: SourceId.tieba, id: 'r1', parentId: 'c1'),
        author: _readerAuthor,
        body: '就地展开的楼中楼',
      );
      controller.onFloorReplies = (_) async =>
          const FeedCommentPage(comments: <FeedComment>[inlineReply]);

      Future<void> pumpComments({int generation = 0}) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                DetailComments(
                  controller: controller,
                  item: _tiebaItem,
                  comments: const <FeedComment>[opComment, otherComment],
                  likes: likes,
                  drafts: drafts,
                  generation: generation,
                  currentPage: 2,
                  totalPages: 5,
                  onlyOriginalPoster: true,
                  reverse: true,
                  hasMore: true,
                  onChoosePage: () => chosePage++,
                  onLoadMore: () => loadedMore++,
                  onReply: repliedTo.add,
                ),
              ],
            ),
          ),
        ),
      );

      await pumpComments();

      expect(find.text('2/5 页'), findsOneWidget);
      expect(find.text('只看楼主'), findsOneWidget);
      expect(find.text('倒序'), findsOneWidget);
      // Only the OP's comment receives the 楼主 badge.
      expect(find.text('楼主'), findsOneWidget);

      await tester.tap(find.text('2/5 页'));
      expect(chosePage, 1);

      await tester.tap(find.text('回复').first);
      expect(repliedTo.single.ref.id, 'c1');

      await tester.tap(find.byKey(const ValueKey<String>('comment-like-c2')));
      await tester.pumpAndSettle();
      expect(controller.commentLikeCalls, <(String, bool)>[('c2', true)]);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('comment-like-c2')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );

      // Expand inline Tieba floor reply and verify generation bump resets it.
      await tester.tap(find.text('就地展开 1 条回复'));
      await tester.pumpAndSettle();
      expect(find.textContaining('就地展开的楼中楼', findRichText: true), findsOneWidget);
      expect(find.text('收起回复'), findsOneWidget);

      await pumpComments(generation: 1);
      await tester.pump();
      expect(find.text('就地展开 1 条回复'), findsOneWidget);
      expect(find.textContaining('就地展开的楼中楼', findRichText: true), findsNothing);

      await tester.ensureVisible(find.text('加载更多回复'));
      await tester.tap(find.text('加载更多回复'));
      expect(loadedMore, 1);
    });

    testWidgets('showThreadPageDialog validates bounds and returns chosen page', (
      WidgetTester tester,
    ) async {
      int? selectedPage;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selectedPage = await showThreadPageDialog(context, 1, 5);
                },
                child: const Text('打开跳转'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开跳转'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('thread-page-input')), '9');
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(find.text('请输入 1～5 的整数'), findsOneWidget);
      expect(selectedPage, isNull);

      await tester.enterText(find.byKey(const Key('thread-page-input')), '3');
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(selectedPage, 3);
    });
  });

  group('DetailOfflineActions & OfflineSelectionDialog', () {
    test('offlineImages deduplicates media and HTML images and skips videos or blanks', () {
      const img1 = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/a.jpg',
      );
      const img1Dup = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/a.jpg',
      );
      const video = MediaItem(
        kind: 'video',
        url: 'https://sns-video.xhscdn.com/v.mp4',
      );
      const blank = MediaItem(kind: 'image', url: '');

      final detail = FeedDetail(
        item: _xhsItem.copyWith(media: const <MediaItem>[img1, img1Dup, video, blank]),
        body: '正文',
        contentHtml:
            '<p>hello</p><img src="https://sns-webpic.xhscdn.com/a.jpg"/><img src="https://sns-webpic.xhscdn.com/b.jpg"/>',
      );

      final result = offlineImages(detail);
      expect(
        result.map((m) => m.fullImageUrl).toList(),
        <String>[
          'https://sns-webpic.xhscdn.com/a.jpg',
          'https://sns-webpic.xhscdn.com/b.jpg',
        ],
      );
    });

    testWidgets('OfflineSelectionDialog caps selection at 6 images and returns chosen items', (
      WidgetTester tester,
    ) async {
      final images = List<MediaItem>.generate(
        7,
        (i) => MediaItem(
          kind: 'image',
          url: 'https://sns-webpic.xhscdn.com/img-$i.jpg',
          width: 800,
          height: 600,
        ),
      );
      List<MediaItem>? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await showDialog<List<MediaItem>>(
                    context: context,
                    builder: (_) => OfflineSelectionDialog(images: images),
                  );
                },
                child: const Text('选择'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('选择'));
      await tester.pumpAndSettle();

      for (var i = 1; i <= 7; i++) {
        await tester.ensureVisible(find.text('图片 $i'));
        await tester.tap(find.text('图片 $i'));
        await tester.pump();
      }
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      expect(picked, hasLength(6));
      expect(picked!.map((m) => m.url), isNot(contains(images[6].url)));
    });

    testWidgets('DetailOfflineActions disables download without detail and saves selected images', (
      WidgetTester tester,
    ) async {
      const coreChannel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(coreChannel, (_) async => _pngBytes);
      addTearDown(() => messenger.setMockMethodCallHandler(coreChannel, null));

      final tempDir = Directory.systemTemp.createTempSync('detail-offline-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final store = OfflineStore(directory: tempDir);
      final actions = DetailOfflineActions(store: store);
      addTearDown(actions.dispose);

      const image = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/offline-1.jpg',
        width: 100,
        height: 100,
      );
      final detail = FeedDetail(
        item: _xhsItem.copyWith(media: const <MediaItem>[image]),
        body: '可离线阅读的正文',
      );

      Future<void> pumpMenu(FeedDetail? currentDetail) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: <Widget>[
                Builder(
                  builder: (context) => PopupMenuButton<String>(
                    tooltip: '离线菜单',
                    itemBuilder: (_) =>
                        actions.entries(context, controller, currentDetail),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await pumpMenu(null);
      await tester.tap(find.byTooltip('离线菜单'));
      await tester.pumpAndSettle();
      final disabledEntry = tester.widget<PopupMenuItem<String>>(
        find.ancestor(
          of: find.text('下载离线正文与图片'),
          matching: find.byType(PopupMenuItem<String>),
        ),
      );
      expect(disabledEntry.enabled, isFalse);

      // Dismiss popup menu before updating with loaded detail.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await pumpMenu(detail);
      await tester.tap(find.byTooltip('离线菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载离线正文与图片'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('图片 1'));
      await tester.pump();
      await tester.tap(find.text('下载'));
      for (
        var i = 0;
        i < 20 && find.text('已保存离线副本').evaluate().isEmpty;
        i++
      ) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('已保存离线副本'), findsOneWidget);
      final saved = await tester.runAsync(() => store.read(detail.item.key));

      expect(saved, isNotNull);
      expect(saved!.detail.body, '可离线阅读的正文');
      expect(saved.images.keys, <String>[image.fullImageUrl]);
    });

    testWidgets('DetailOfflineActions reports image fetch failure without saving', (
      WidgetTester tester,
    ) async {
      const coreChannel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        coreChannel,
        (_) async => throw PlatformException(code: 'ERR', message: 'network'),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(coreChannel, null));

      final tempDir = Directory.systemTemp.createTempSync('detail-offline-err-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final store = OfflineStore(directory: tempDir);
      final actions = DetailOfflineActions(store: store);
      addTearDown(actions.dispose);

      const image = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/offline-fail.jpg',
        width: 100,
        height: 100,
      );
      final detail = FeedDetail(
        item: _xhsItem.copyWith(media: const <MediaItem>[image]),
        body: '正文',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: <Widget>[
                Builder(
                  builder: (context) => PopupMenuButton<String>(
                    tooltip: '离线菜单',
                    itemBuilder: (_) =>
                        actions.entries(context, controller, detail),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('离线菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载离线正文与图片'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('图片 1'));
      await tester.pump();
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();

      expect(find.text('有图片下载失败，原有离线副本保留，请稍后重试'), findsOneWidget);
      final saved = await tester.runAsync(() => store.read(detail.item.key));
      expect(saved, isNull);
    });
  });

  group('DetailMediaGallery', () {
    testWidgets('renders empty cleanly, navigates pages, invokes image/video callbacks, and clamps bounds', (
      WidgetTester tester,
    ) async {
      const coreChannel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(coreChannel, (_) async => _pngBytes);
      addTearDown(() => messenger.setMockMethodCallHandler(coreChannel, null));

      const image1 = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/g1.jpg',
      );
      const video = MediaItem(
        kind: 'video',
        url: 'https://sns-video.xhscdn.com/g2.mp4',
        previewUrl: 'https://sns-webpic.xhscdn.com/g2-cover.jpg',
      );
      const image3 = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/g3.jpg',
      );

      final openedImages = <MediaItem>[];
      final openedVideos = <MediaItem>[];

      Future<void> pumpGallery(FeedItem item) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: DetailMediaGallery(
                  item: item,
                  onOpenImage: openedImages.add,
                  onOpenVideo: openedVideos.add,
                ),
              ),
            ),
          ),
        ),
      );

      // Empty media collapses to SizedBox.shrink.
      await pumpGallery(_xhsItem.copyWith(media: const <MediaItem>[]));
      expect(find.byType(PageView), findsNothing);

      final threeMedia = _xhsItem.copyWith(
        media: const <MediaItem>[image1, video, image3],
      );
      await pumpGallery(threeMedia);
      await tester.pumpAndSettle();
      expect(find.text('1/3'), findsOneWidget);

      // Tap first image.
      await tester.tap(find.byType(PageView));
      expect(openedImages.single.url, image1.url);

      // Swipe to video item (page 2) and tap it.
      await tester.drag(find.byType(PageView), const Offset(-350, 0));
      await tester.pumpAndSettle();
      expect(find.text('2/3'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
      await tester.tap(find.byType(PageView));
      expect(openedVideos.single.url, video.url);

      // Swipe to page 3, then shrink media list to 2 items -> clamps cleanly to 2/2.
      await tester.drag(find.byType(PageView), const Offset(-350, 0));
      await tester.pumpAndSettle();
      expect(find.text('3/3'), findsOneWidget);

      await pumpGallery(
        _xhsItem.copyWith(media: const <MediaItem>[image1, image3]),
      );
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);

      // Switching to a different item resets page indicator back to 1/2.
      await pumpGallery(
        _tiebaItem.copyWith(media: const <MediaItem>[image1, image3]),
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      // Disposing cleans up PageController cleanly.
      final pageController = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      await tester.pumpWidget(const SizedBox.shrink());
      expect(() => pageController.addListener(() {}), throwsFlutterError);
    });
  });
}
