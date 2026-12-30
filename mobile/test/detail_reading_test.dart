import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/reading_preferences.dart';
import 'package:mixsocial_mobile/src/reading_state_store.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:mixsocial_mobile/src/detail_screen.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _note = FeedItem(
  ref: ContentRef(source: SourceId.xhs, id: '66c900000000000000000123'),
  title: '阅读测试',
  author: Author(
    ref: ProfileRef(source: SourceId.xhs, id: 'author'),
    id: 'author',
    name: '作者',
  ),
  stats: ItemStats(favorites: 7),
);

FeedComment _comment(String text) => FeedComment(
  ref: ContentRef(source: SourceId.xhs, id: text),
  author: _note.author,
  body: text,
);

class _PendingReading extends ReadingStateStore {
  final result = Completer<ReadingState?>();
  bool started = false;

  @override
  Future<ReadingState?> get(String itemKey) {
    started = true;
    return result.future;
  }
}

class _PendingPreferences extends ReadingPreferencesStore {
  final result = Completer<ReadingPreferences>();
  bool started = false;

  @override
  Future<ReadingPreferences> read() {
    started = true;
    return result.future;
  }
}

class _Zhihu implements ZhihuSource {
  final body = Completer<FeedDetail>();
  final comments = Completer<FeedDetail>();
  final calls = <String>[];
  final cancelled = <String>[];

  @override
  Set<SourceCapability> get capabilities => {};

  @override
  Future<FeedDetail> detail(ContentRef ref) {
    calls.add('body');
    CoreRequest.current!.onCancel = () => cancelled.add('body');
    return body.future;
  }

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) {
    if (cursor.isEmpty) return detail(ref);
    CoreRequest.current!.onCancel = () => cancelled.add(cursor);
    calls.add(cursor);
    if (calls.length == 2) return comments.future;
    return Future.value(
      FeedDetail(item: _note, body: '', comments: [_comment('重试成功')]),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _XhsSource implements XhsWebSource {
  @override
  Set<SourceCapability> get capabilities => <SourceCapability>{
    SourceCapability.favorite,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TiebaSource implements TiebaSource {
  @override
  Set<SourceCapability> get capabilities => <SourceCapability>{};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends MixsocialController {
  _Controller()
    : super(
        xhs: _XhsSource(),
        tieba: _TiebaSource(),
        settings: LocalSettings(SharedPreferencesAsync()),
      );

  bool savedCopy = false;
  bool readLater = false;
  final List<bool> readLaterWrites = <bool>[];
  Future<void> Function()? onWriteReadLater;
  Future<bool> Function()? onReadLater;
  Future<FeedDetail> Function(String cursor)? onDetail;

  @override
  bool isSaved(FeedItem item) => savedCopy;

  @override
  Future<bool> isReadLater(FeedItem item) async =>
      onReadLater == null ? readLater : await onReadLater!();

  @override
  Future<void> setReadLater(FeedItem item, bool value) async {
    readLaterWrites.add(value);
    await onWriteReadLater?.call();
    readLater = value;
    notifyListeners();
  }

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) async => onDetail == null
      ? const FeedDetail(item: _note, body: '完整正文')
      : await onDetail!(cursor);
}

Future<void> _showDetail(WidgetTester tester, _Controller controller) async {
  await tester.pumpWidget(
    MaterialApp(
      home: DetailScreen(controller: controller, initialItem: _note),
    ),
  );
  await tester.pump();
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多操作'));
  await tester.pumpAndSettle();
}

Finder _readLaterEntry() => find.byWidgetPredicate(
  (Widget widget) =>
      widget is CheckedPopupMenuItem<String> && widget.value == 'readLater',
);

void main() {
  late _Controller controller;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    controller = _Controller();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('mixsocial/core'),
          (_) async => base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
  });
  tearDown(() {
    controller.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('mixsocial/core'), null);
    MediaCacheInfo.clearMemory();
  });

  testWidgets(
    'nested comment image opens its own gallery and preserves the parent',
    (tester) async {
      const parentImage = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/parent.png',
      );
      const replyImage = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/reply.png',
      );
      const replySecond = MediaItem(
        kind: 'image',
        url: 'https://sns-webpic.xhscdn.com/reply-second.png',
      );
      controller.onDetail = (_) async => FeedDetail(
        item: _note,
        body: '',
        comments: [
          _comment('根评论').copyWith(
            media: [parentImage],
            replies: [
              _comment('子回复').copyWith(media: [replyImage, replySecond]),
            ],
          ),
        ],
      );
      await _showDetail(tester, controller);
      await tester.pumpAndSettle();
      final image = find.byWidgetPredicate(
        (widget) =>
            widget is SourceNetworkImage && widget.url == replySecond.url,
      );
      await Scrollable.ensureVisible(tester.element(image), alignment: .3);
      await tester.pumpAndSettle();
      await tester.tap(image);
      await tester.pumpAndSettle();
      final gallery = tester.widget<MediaPreviewScreen>(
        find.byType(MediaPreviewScreen),
      );
      expect(gallery.media.url, replySecond.url);
      expect(gallery.mediaItems.map((media) => media.url), [
        replyImage.url,
        replySecond.url,
      ]);
      expect(find.text('2/2'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭图片'));
      await tester.pumpAndSettle();
      expect(find.byType(DetailScreen), findsOneWidget);
    },
  );

  testWidgets(
    'body images form one ordered gallery even when feed media is incomplete',
    (tester) async {
      controller.onDetail = (_) async => const FeedDetail(
        item: _note,
        body: '',
        contentHtml:
            '<p>前文</p><img src="https://pic.zhimg.com/one.jpg" width="100" height="50"><p>中间</p><img src="https://pic.zhimg.com/two.jpg" width="100" height="50">',
      );
      await _showDetail(tester, controller);
      await tester.pumpAndSettle();
      final secondImage = find.byWidgetPredicate(
        (widget) =>
            widget is ProgressiveSourceNetworkImage &&
            widget.media.url.endsWith('/two.jpg'),
      );
      await Scrollable.ensureVisible(
        tester.element(secondImage),
        alignment: .2,
      );
      await tester.pumpAndSettle();
      await tester.tap(secondImage);
      await tester.pumpAndSettle();
      final gallery = tester.widget<MediaPreviewScreen>(
        find.byType(MediaPreviewScreen),
      );
      expect(gallery.media.url, endsWith('/two.jpg'));
      expect(gallery.mediaItems.map((media) => media.url), [
        'https://pic.zhimg.com/one.jpg',
        'https://pic.zhimg.com/two.jpg',
      ]);
      await tester.tap(find.byTooltip('关闭图片'));
      await tester.pumpAndSettle();
    },
  );

  group('Zhihu detail', () {
    late _Zhihu source;
    late FeedItem item;

    Future<void> show(WidgetTester tester, String kind) async {
      source = _Zhihu();
      item = FeedItem(
        ref: ContentRef(source: SourceId.zhihu, id: '42', kind: kind),
        title: '知乎内容',
        author: _note.author,
        stats: const ItemStats(comments: 1),
      );
      final reader = MixsocialController(
        xhs: _XhsSource(),
        tieba: _TiebaSource(),
        zhihu: source,
        settings: LocalSettings(SharedPreferencesAsync()),
      );
      addTearDown(reader.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: DetailScreen(controller: reader, initialItem: item),
        ),
      );
    }

    void finishBody() => source.body.complete(
      FeedDetail(item: item, body: '知乎正文', commentsPending: true),
    );

    testWidgets(
      'answer renders while concurrent initial comments are pending',
      (tester) async {
        await show(tester, 'answer');
        expect(source.calls, ['body', 'initial-comments']);
        finishBody();
        await tester.pump();
        await tester.pump();
        expect(find.text('知乎正文', findRichText: true), findsOneWidget);
        source.comments.complete(
          FeedDetail(item: item, body: '', comments: [_comment('首条评论')]),
        );
        await tester.pumpAndSettle();
        expect(find.text('首条评论', findRichText: true), findsOneWidget);
        expect(source.calls, ['body', 'initial-comments']);
      },
    );

    testWidgets('early article comment failure retries independently', (
      tester,
    ) async {
      await show(tester, 'article');
      expect(source.calls, ['body', 'initial-comments']);
      source.comments.completeError(StateError('offline'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      finishBody();
      await tester.pumpAndSettle();
      expect(find.text('知乎正文', findRichText: true), findsOneWidget);
      expect(find.textContaining('评论加载失败'), findsOneWidget);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试成功', findRichText: true), findsOneWidget);
      expect(source.calls, ['body', 'initial-comments', 'initial-comments']);
    });

    testWidgets('disposing a pin cancels both pending requests', (
      tester,
    ) async {
      await show(tester, 'pin');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.cancelled, unorderedEquals(['body', 'initial-comments']));
      expect(tester.takeException(), isNull);
    });

    testWidgets('questions wait for commentsPending', (tester) async {
      await show(tester, 'question');
      expect(source.calls, ['body']);
      finishBody();
      await tester.pump();
      expect(source.calls, ['body', 'initial-comments']);
      source.comments.complete(FeedDetail(item: item, body: ''));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('XHS starts both reading stores and detail together', (
    tester,
  ) async {
    final reading = _PendingReading();
    final preferences = _PendingPreferences();
    var requested = false;
    controller.onDetail = (cursor) async {
      requested = true;
      return const FeedDetail(item: _note, body: '正文');
    };
    await tester.pumpWidget(
      MaterialApp(
        home: DetailScreen(
          controller: controller,
          initialItem: _note,
          readingStore: reading,
          preferencesStore: preferences,
        ),
      ),
    );
    expect(requested, isTrue);
    expect(reading.started, isTrue);
    expect(preferences.started, isTrue);
    reading.result.complete(null);
    preferences.result.complete(const ReadingPreferences());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'body remains readable when first comments fail and retry does not refetch body',
    (tester) async {
      var bodies = 0;
      var comments = 0;
      controller.onDetail = (cursor) async {
        if (cursor.isEmpty) {
          bodies++;
          return const FeedDetail(
            item: _note,
            body: '先显示完整正文',
            commentsPending: true,
          );
        }
        comments++;
        if (comments == 1) throw StateError('offline');
        return FeedDetail(
          item: _note,
          body: '',
          comments: [_comment('重试后的评论')],
        );
      };
      await _showDetail(tester, controller);
      await tester.pumpAndSettle();
      expect(find.text('先显示完整正文', findRichText: true), findsOneWidget);
      expect(find.text('还没有评论'), findsNothing);
      expect(find.textContaining('评论加载失败'), findsOneWidget);
      await tester.ensureVisible(find.text('重试'));
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(bodies, 1);
      expect(comments, 2);
      expect(find.text('重试后的评论', findRichText: true), findsOneWidget);
    },
  );

  testWidgets('read later stays independent from Xiaohongshu favorites', (
    WidgetTester tester,
  ) async {
    await _showDetail(tester, controller);
    await _openMenu(tester);
    await tester.tap(_readLaterEntry());
    await tester.pumpAndSettle();

    expect(controller.readLater, isTrue);
    expect(controller.savedCopy, isFalse);
    expect(find.byIcon(Icons.bookmark), findsNothing);
    expect(find.text('已加入稍后阅读，可在“我的”中查看'), findsOneWidget);

    await _openMenu(tester);
    expect(find.text('移出稍后阅读'), findsOneWidget);
    await tester.tap(_readLaterEntry());
    await tester.pumpAndSettle();
    expect(controller.readLaterWrites, <bool>[true, false]);
  });

  testWidgets('failed read later write preserves state and remains retryable', (
    WidgetTester tester,
  ) async {
    controller.onWriteReadLater = () async => throw StateError('disk full');
    await _showDetail(tester, controller);
    await _openMenu(tester);
    await tester.tap(_readLaterEntry());
    await tester.pumpAndSettle();

    expect(controller.readLater, isFalse);
    expect(find.textContaining('更新稍后阅读失败'), findsOneWidget);
    await _openMenu(tester);
    expect(find.text('加入稍后阅读'), findsOneWidget);
    controller.onWriteReadLater = null;
    await tester.tap(_readLaterEntry());
    await tester.pumpAndSettle();
    expect(controller.readLater, isTrue);
  });

  testWidgets('pending read later write prevents another toggle', (
    WidgetTester tester,
  ) async {
    final pending = Completer<void>();
    controller.onWriteReadLater = () => pending.future;
    await _showDetail(tester, controller);
    await _openMenu(tester);
    await tester.tap(_readLaterEntry());
    await tester.pumpAndSettle();
    await _openMenu(tester);

    final entry = tester.widget<CheckedPopupMenuItem<String>>(
      find.ancestor(
        of: find.text('正在更新稍后阅读…'),
        matching: find.byType(CheckedPopupMenuItem<String>),
      ),
    );
    expect(entry.enabled, isFalse);
    expect(controller.readLaterWrites, <bool>[true]);
    pending.complete();
    await tester.pumpAndSettle();
    expect(controller.readLater, isTrue);
  });

  testWidgets('late initial loads are harmless after the detail is disposed', (
    WidgetTester tester,
  ) async {
    final pendingState = Completer<bool>();
    final pendingDetail = Completer<FeedDetail>();
    controller.onReadLater = () => pendingState.future;
    controller.onDetail = (_) => pendingDetail.future;
    await _showDetail(tester, controller);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pendingState.complete(true);
    pendingDetail.complete(const FeedDetail(item: _note, body: '正文'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('saved XHS copy cannot mark the initial platform state saved', (
    WidgetTester tester,
  ) async {
    final pending = Completer<FeedDetail>();
    controller.savedCopy = true;
    controller.onDetail = (_) => pending.future;
    await _showDetail(tester, controller);
    expect(find.byIcon(Icons.bookmark), findsNothing);
    pending.complete(const FeedDetail(item: _note, body: '正文'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.bookmark), findsNothing);
  });

  testWidgets('refresh discards an earlier in-flight comment page', (
    WidgetTester tester,
  ) async {
    final oldPage = Completer<FeedDetail>();
    var firstPageRequests = 0;
    controller.onDetail = (String cursor) async {
      if (cursor.isNotEmpty) return oldPage.future;
      firstPageRequests++;
      return FeedDetail(
        item: _note,
        body: '正文',
        comments: <FeedComment>[
          _comment(firstPageRequests == 1 ? '原来的评论' : '刷新后的评论'),
        ],
        hasMore: firstPageRequests == 1,
        nextCursor: firstPageRequests == 1 ? 'page-2' : '',
      );
    };
    await _showDetail(tester, controller);
    await tester.tap(find.text('加载更多回复'));
    await tester.pump();
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    oldPage.complete(
      FeedDetail(
        item: _note,
        body: '正文',
        comments: <FeedComment>[_comment('过时分页评论')],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('刷新后的评论', findRichText: true), findsOneWidget);
    expect(find.text('过时分页评论', findRichText: true), findsNothing);
    expect(find.text('加载更多回复'), findsNothing);
  });

  testWidgets('comment paging failure pauses automatic requests until retry', (
    WidgetTester tester,
  ) async {
    var pageRequests = 0;
    controller.onDetail = (String cursor) async {
      if (cursor.isEmpty) {
        return FeedDetail(
          item: _note,
          body: '正文',
          comments: <FeedComment>[_comment('首条评论')],
          hasMore: true,
          nextCursor: 'page-2',
        );
      }
      pageRequests++;
      if (pageRequests == 1) throw StateError('offline');
      return FeedDetail(
        item: _note,
        body: '正文',
        comments: <FeedComment>[_comment('重试得到的评论')],
      );
    };
    await _showDetail(tester, controller);
    await tester.tap(find.text('加载更多回复'));
    await tester.pumpAndSettle();
    expect(find.textContaining('加载更多回复失败'), findsOneWidget);

    tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!
        .jumpTo(10);
    await tester.pumpAndSettle();
    expect(pageRequests, 1);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(pageRequests, 2);
    expect(find.text('重试得到的评论', findRichText: true), findsOneWidget);
  });
}
