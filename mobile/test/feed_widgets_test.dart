import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/design_system.dart';
import 'package:mixsocial_mobile/src/feed_widgets.dart';
import 'package:mixsocial_mobile/src/home_screen.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';

const _item = FeedItem(
  ref: ContentRef(source: SourceId.xhs, id: 'note-1'),
  title: '一条用于组件测试的内容',
  summary: '摘要',
  author: Author(
    ref: ProfileRef(source: SourceId.xhs, id: 'author-1'),
    id: 'author-1',
    name: '测试作者',
  ),
  stats: ItemStats(likes: 12800, comments: 34),
);

const _itemWithMedia = FeedItem(
  ref: ContentRef(source: SourceId.tieba, id: 'thread-1'),
  title: '带图片的主题',
  author: Author(
    ref: ProfileRef(source: SourceId.tieba, id: 'tieba-author'),
    id: 'tieba-author',
    name: '贴吧作者',
  ),
  stats: ItemStats(),
  media: <MediaItem>[
    MediaItem(
      kind: 'image',
      url: 'https://example.com/preview.jpg',
      width: 1200,
      height: 900,
    ),
  ],
);

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: Center(child: SizedBox(width: 360, child: child)),
  ),
);

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('mixsocial/core'),
          (_) async => base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
          ),
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('mixsocial/core'), null);
    MediaCacheInfo.clearMemory();
  });
  testWidgets('list grid opens the tapped index without opening the thread', (
    tester,
  ) async {
    var openedThread = false;
    MediaItem? selected;
    int? selectedIndex;
    final images = List.generate(
      4,
      (index) => MediaItem(
        kind: 'image',
        url: 'https://example.com/$index.jpg',
        width: 1200,
        height: 800,
      ),
    );
    await tester.pumpWidget(
      _host(
        ListFeedCard(
          item: _itemWithMedia.copyWith(media: images),
          onTap: () => openedThread = true,
          onOpenMedia: (image, index) {
            selected = image;
            selectedIndex = index;
          },
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('grid-media-tieba-1')));
    expect(selected, images[1]);
    expect(selectedIndex, 1);
    expect(openedThread, isFalse);
    expect(find.text('+1'), findsOneWidget);
    await tester.tap(find.text('带图片的主题'));
    await tester.pumpAndSettle();
    expect(openedThread, isTrue);
  });

  testWidgets(
    'masonry cover opens image while the title still opens the thread',
    (tester) async {
      var openedThread = false;
      var openedImage = false;
      await tester.pumpWidget(
        _host(
          MasonryFeedCard(
            item: _itemWithMedia,
            onTap: () => openedThread = true,
            onOpenMedia: (_, _) => openedImage = true,
          ),
        ),
      );
      await tester.tap(find.byType(FeedMediaPreview));
      expect(openedImage, isTrue);
      expect(openedThread, isFalse);
      await tester.tap(find.text('带图片的主题'));
      await tester.pumpAndSettle();
      expect(openedThread, isTrue);
    },
  );

  testWidgets('masonry card exposes source, title, author and like count', (
    WidgetTester tester,
  ) async {
    var tapped = false;
    await tester.pumpWidget(
      _host(MasonryFeedCard(item: _item, onTap: () => tapped = true)),
    );

    expect(find.byKey(const Key('masonry-xhs-note-1')), findsOneWidget);
    expect(find.text('小红书'), findsOneWidget);
    expect(find.text('一条用于组件测试的内容'), findsOneWidget);
    expect(find.text('测试作者'), findsOneWidget);
    expect(find.text('1.3万'), findsOneWidget);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsNothing);

    await tester.tap(find.byKey(const Key('masonry-xhs-note-1')));
    expect(tapped, isTrue);
  });

  testWidgets('list card exposes both interaction counters', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_host(ListFeedCard(item: _item, onTap: () {})));

    expect(find.byKey(const Key('list-xhs-note-1')), findsOneWidget);
    expect(find.text('摘要'), findsOneWidget);
    expect(find.text('1.3万'), findsOneWidget);
    expect(find.text('34'), findsOneWidget);
    expect(find.byIcon(Icons.image_not_supported_outlined), findsNothing);
  });

  testWidgets('feed cards expose a separate author action', (
    WidgetTester tester,
  ) async {
    var openedAuthor = false;
    var openedNote = false;
    await tester.pumpWidget(
      _host(
        ListFeedCard(
          item: _item,
          onTap: () => openedNote = true,
          onAuthorTap: () => openedAuthor = true,
        ),
      ),
    );

    await tester.tap(find.text('测试作者'));
    expect(openedAuthor, isTrue);
    expect(openedNote, isFalse);
  });

  testWidgets('feed preview uses a bounded decode size and image semantics', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        _host(const FeedMediaPreview(item: _itemWithMedia, maxDimension: 480)),
      );

      final image = tester.widget<SourceNetworkImage>(
        find.byType(SourceNetworkImage),
      );
      expect(image.maxDimension, 480);
      expect(image.semanticLabel, '图片预览');
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'XHS portrait cover uses high URL and enough pixels after crop on a 3x screen',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final portrait = _item.copyWith(
          media: const [
            MediaItem(
              kind: 'image',
              url: 'https://sns-webpic.xhscdn.com/high.jpg',
              previewUrl: 'https://sns-webpic.xhscdn.com/preview.jpg',
              width: 600,
              height: 2400,
            ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(devicePixelRatio: 3),
                child: SizedBox(
                  width: 200,
                  child: FeedMediaPreview(item: portrait),
                ),
              ),
            ),
          ),
        );
        final image = tester.widget<SourceNetworkImage>(
          find.byType(SourceNetworkImage),
        );
        expect(image.url, endsWith('/high.jpg'));
        expect(image.maxDimension, 2400);
        expect(image.filterQuality, FilterQuality.high);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('compactCount formats Chinese large-number units', () {
    expect(compactCount(9999), '9999');
    expect(compactCount(10000), '1.0万');
    expect(compactCount(123000), '12万');
    expect(compactCount(100000000), '1.0亿');
  });

  test('source accents keep Tieba and Zhihu visually distinct', () {
    expect(AppSourceColors.tieba, isNot(AppSourceColors.zhihu));
    expect(AppSourceColors.tieba, const Color(0xffc45414));
  });
}
