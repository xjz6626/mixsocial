import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/detail_media_gallery.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';

void main() {
  testWidgets('gallery swipes pages and saves or shares the selected image', (
    WidgetTester tester,
  ) async {
    const core = MethodChannel('mixsocial/core');
    const mediaChannel = MethodChannel('mixsocial/media_tools');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(core, (_) async => bytes);
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(core, null);
      messenger.setMockMethodCallHandler(mediaChannel, null);
    });
    const first = MediaItem(
      kind: 'image',
      url: 'https://sns-webpic.xhscdn.com/gallery-first.jpg',
    );
    const second = MediaItem(
      kind: 'image',
      url: 'https://sns-webpic.xhscdn.com/gallery-second.jpg',
    );
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaPreviewScreen(
          source: SourceId.xhs,
          media: first,
          mediaItems: [first, second],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    await tester.drag(find.byType(PageView), const Offset(-650, 0));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await tester.tap(find.byTooltip('保存图片'));
    await tester.pumpAndSettle();
    expect(calls.single.method, 'saveImage');
    expect((calls.single.arguments as Map)['urls'], [second.url]);
    await tester.longPress(
      find.byKey(const Key('media-preview-interactive-viewer')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享图片'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'shareImage');
    expect((calls.last.arguments as Map)['urls'], [second.url]);
  });

  testWidgets('media preview owns a full zoomable viewport and can reset', (
    WidgetTester tester,
  ) async {
    const channel = MethodChannel('mixsocial/core');
    final imageBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => imageBytes);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: MediaPreviewScreen(
          source: SourceId.xhs,
          media: MediaItem(
            kind: 'image',
            url: 'https://example.invalid/image.jpg',
            width: 1600,
            height: 900,
          ),
        ),
      ),
    );

    final viewer = tester.widget<InteractiveViewer>(
      find.byKey(const Key('media-preview-interactive-viewer')),
    );
    final image = tester.widget<ProgressiveSourceNetworkImage>(
      find.byType(ProgressiveSourceNetworkImage),
    );
    expect(viewer.constrained, isFalse);
    expect(viewer.minScale, 1);
    expect(viewer.maxScale, 8);
    expect(viewer.panEnabled, isTrue);
    expect(viewer.scaleEnabled, isTrue);
    expect(image.quality, MediaImageQuality.original);
    expect(image.maxDimension, 4096);

    final transformation = viewer.transformationController!;
    transformation.value = Matrix4.diagonal3Values(3, 3, 1);
    expect(transformation.value.getMaxScaleOnAxis(), 3);

    await tester.tap(find.byTooltip('复原图片'));
    await tester.pump();
    expect(transformation.value, Matrix4.identity());
  });
  group('fullscreen gestures', () {
    const first = MediaItem(kind: 'image', url: 'https://img.xhscdn.com/first');
    const second = MediaItem(
      kind: 'image',
      url: 'https://img.xhscdn.com/second',
    );
    const third = MediaItem(kind: 'image', url: 'https://img.xhscdn.com/third');
    const fourth = MediaItem(
      kind: 'image',
      url: 'https://img.xhscdn.com/fourth',
    );
    const items = [first, second, third, fourth];
    const channel = MethodChannel('mixsocial/core');
    final urls = <String>[];
    final viewer = find.byKey(const Key('media-preview-interactive-viewer'));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    setUp(() {
      MediaCacheInfo.clearMemory();
      urls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'media.fetchImage');
        urls.add(call.arguments['url']);
        return base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        );
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> open(WidgetTester tester, [MediaItem image = first]) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () =>
                    openDetailImage(context, SourceId.xhs, image, [image]),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(ModalRoute.of(tester.element(viewer))!.opaque, isFalse);
    }

    testWidgets('anchored double tap animates in and back to identity', (
      tester,
    ) async {
      await open(tester);
      final transform = tester
          .widget<InteractiveViewer>(viewer)
          .transformationController!;
      const tap = Offset(235, 185);
      Future<void> doubleTap() async {
        await tester.tapAt(tap);
        await tester.pump(const Duration(milliseconds: 70));
        await tester.tapAt(tap);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 90));
        expect(transform.value.getMaxScaleOnAxis(), inExclusiveRange(1, 2.75));
        await tester.pumpAndSettle();
      }

      await doubleTap();
      expect(transform.value.getMaxScaleOnAxis(), closeTo(2.75, .001));
      expect((transform.toScene(tap) - tap).distance, lessThan(.01));
      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );
      await doubleTap();
      expect(transform.value, Matrix4.identity());
      expect(tester.widget<PageView>(find.byType(PageView)).physics, isNull);
    });

    testWidgets('single tap hides and restores both bars', (tester) async {
      await open(tester);
      for (final opacity in [0.0, 1.0]) {
        await tester.tap(viewer);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        for (final key in ['media-top-bar', 'media-bottom-bar']) {
          expect(
            tester.widget<AnimatedOpacity>(find.byKey(Key(key))).opacity,
            opacity,
          );
        }
      }
    });

    testWidgets('two pointers lock page changes through final release', (
      tester,
    ) async {
      await open(tester);
      final a = await tester.startGesture(const Offset(210, 300));
      final b = await tester.startGesture(const Offset(550, 300));
      await tester.pump();
      ScrollPhysics? physics() =>
          tester.widget<PageView>(find.byType(PageView)).physics;
      expect(physics(), isA<NeverScrollableScrollPhysics>());
      await b.up();
      await tester.pump();
      expect(physics(), isA<NeverScrollableScrollPhysics>());
      await a.up();
      await tester.pumpAndSettle();
      expect(physics(), isNull);
    });

    testWidgets('pinch zoom keeps the selected page fixed while panning', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaPreviewScreen(
            source: SourceId.xhs,
            media: second,
            mediaItems: items,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final transform = tester
          .widget<InteractiveViewer>(viewer)
          .transformationController!;
      final a = await tester.startGesture(const Offset(310, 300));
      final b = await tester.startGesture(const Offset(490, 300));
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await a.moveBy(const Offset(-32, 0));
        await b.moveBy(const Offset(32, 0));
        await tester.pump(const Duration(milliseconds: 40));
      }
      await b.up();
      await a.up();
      await tester.pumpAndSettle();
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1.5));
      await tester.drag(viewer, const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.text('2/4'), findsOneWidget);
    });

    testWidgets('decoded dimensions enable long mode without metadata', (
      tester,
    ) async {
      // 1 x 5 PNG
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAAFCAYAAACEhIafAAAAC0lEQVR4nGNgwAEAABkAASXrHA4AAAAASUVORK5CYII=',
        ),
      );
      await open(tester);
      final image = find.byType(Image);
      final provider = tester.widget<Image>(image).image;
      await tester.runAsync(
        () => precacheImage(
          provider,
          tester.element(image),
        ).timeout(const Duration(seconds: 2)),
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(
        tester.getSize(find.byType(ProgressiveSourceNetworkImage)),
        const Size(800, 4000),
      );
    });

    testWidgets('short drag springs back, larger drag dismisses', (
      tester,
    ) async {
      await open(tester);
      final center = tester.getCenter(viewer);
      await tester.timedDrag(
        viewer,
        const Offset(0, 75),
        const Duration(milliseconds: 400),
      );
      await tester.pumpAndSettle();
      expect(tester.getCenter(viewer), center);
      await tester.drag(viewer, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('long image fits width, scrolls and only dismisses from top', (
      tester,
    ) async {
      await open(
        tester,
        const MediaItem(
          kind: 'image',
          url: 'https://img.xhscdn.com/tall',
          width: 400,
          height: 2000,
        ),
      );
      final scroll = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!;
      expect(scroll.offset, 0);
      expect(
        tester.getSize(find.byType(ProgressiveSourceNetworkImage)),
        const Size(800, 4000),
      );
      await tester.drag(viewer, const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(200));
      await tester.drag(viewer, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(viewer, findsOneWidget);
      scroll.jumpTo(0);
      await tester.pump();
      await tester.drag(viewer, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
    });

    testWidgets('preloads exactly the neighboring fullscreen pages', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaPreviewScreen(
            source: SourceId.xhs,
            media: second,
            mediaItems: items,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(urls, unorderedEquals([first.url, second.url, third.url]));
      await tester.drag(viewer, const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(urls, unorderedEquals(items.map((item) => item.url)));
      expect(find.text('3/4'), findsOneWidget);
    });

    testWidgets('detail preloads next image and flies the active Hero', (
      tester,
    ) async {
      const item = FeedItem(
        ref: ContentRef(source: SourceId.xhs, id: 'note'),
        title: 'gallery',
        author: Author(
          ref: ProfileRef(source: SourceId.xhs, id: 'op'),
          id: 'op',
          name: 'author',
        ),
        stats: ItemStats(),
        media: items,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => DetailMediaGallery(
                item: item,
                onOpenVideo: (_) {},
                onOpenImage: (media) =>
                    openDetailImage(context, SourceId.xhs, media, items),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(urls, unorderedEquals([first.url, second.url]));
      await tester.tap(find.byType(PageView));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(MediaPreviewScreen), findsOneWidget);
      await tester.pumpAndSettle();
      expect(viewer, findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
    });
  });
}
