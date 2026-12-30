import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/detail_media_gallery.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';

void main() {
  testWidgets('decoded dimensions make an unknown long image readable', (
    tester,
  ) async {
    MediaCacheInfo.clearMemory();
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 120, 720),
        Paint()..color = Colors.blue,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(120, 720);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      return data!.buffer.asUint8List();
    });
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('mixsocial/core');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'media.cancel') return null;
      return bytes;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      MediaCacheInfo.clearMemory();
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaPreviewScreen(
          source: SourceId.zhihu,
          media: MediaItem(
            kind: 'image',
            url: 'https://pic.zhimg.com/unknown-long.png',
          ),
        ),
      ),
    );
    await tester.pump();
    final rawImage = find.byType(Image);
    final provider = tester.widget<Image>(rawImage).image;
    await tester.runAsync(
      () => precacheImage(
        provider,
        tester.element(rawImage),
      ).timeout(const Duration(seconds: 2)),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    final image = tester.widget<ProgressiveSourceNetworkImage>(
      find.byType(ProgressiveSourceNetworkImage),
    );
    expect(image.fit, BoxFit.fitWidth);
    expect(image.maxDimension, 7200);
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    await tester.dragFrom(const Offset(350, 450), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(200));
  });

  testWidgets('gallery swipes pages and saves or shares the selected image', (
    WidgetTester tester,
  ) async {
    MediaCacheInfo.clearMemory();
    const core = MethodChannel('mixsocial/core');
    const mediaChannel = MethodChannel('mixsocial/media_tools');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(core, (call) async {
      if (call.method == 'media.cancel') return null;
      return bytes;
    });
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(core, null);
      messenger.setMockMethodCallHandler(mediaChannel, null);
      MediaCacheInfo.clearMemory();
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
      find.byKey(const ValueKey<String>('media-preview-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享图片'));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'shareImage');
    expect((calls.last.arguments as Map)['urls'], [second.url]);
  });

  testWidgets('double tap zooms around the tapped point and reset is animated', (
    WidgetTester tester,
  ) async {
    MediaCacheInfo.clearMemory();
    const channel = MethodChannel('mixsocial/core');
    final imageBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'media.cancel') return null;
          return imageBytes;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      MediaCacheInfo.clearMemory();
    });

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
    await tester.pumpAndSettle();

    final viewer = tester.widget<InteractiveViewer>(
      find.byKey(const ValueKey<String>('media-preview-0')),
    );
    final transform = viewer.transformationController!;
    final image = tester.widget<ProgressiveSourceNetworkImage>(
      find.byType(ProgressiveSourceNetworkImage),
    );
    expect(image.quality, MediaImageQuality.original);
    expect(image.maxDimension, 4096);
    const point = Offset(250, 260);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(point);
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), closeTo(2.75, .01));
    expect((transform.toScene(point) - point).distance, lessThan(.01));
    await tester.tap(find.byTooltip('复原图片'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(transform.value.getMaxScaleOnAxis(), inExclusiveRange(1, 2.75));
    await tester.pumpAndSettle();
    expect(transform.value, Matrix4.identity());
  });

  const first = MediaItem(
    kind: 'image',
    url: 'https://pic.zhimg.com/first.jpg',
    width: 1200,
    height: 800,
  );
  const second = MediaItem(
    kind: 'image',
    url: 'https://pic.zhimg.com/second.jpg',
    width: 1200,
    height: 800,
  );
  const longImage = MediaItem(
    kind: 'image',
    url: 'https://pic.zhimg.com/long.jpg',
    width: 1200,
    height: 7200,
  );
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  Future<void> open(
    WidgetTester tester,
    MediaItem selected,
    List<MediaItem> images,
  ) async {
    MediaCacheInfo.clearMemory();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('mixsocial/core'), (
      call,
    ) async {
      if (call.method == 'media.cancel') return null;
      return bytes;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel('mixsocial/core'),
        null,
      );
      MediaCacheInfo.clearMemory();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => openMediaPreview(
                context,
                source: SourceId.zhihu,
                media: selected,
                images: images,
              ),
              child: const Text('打开画廊'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开画廊'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a missing nested image opens itself instead of the parent image',
    (tester) async {
      await open(tester, second, [first]);
      expect(find.text('2/2'), findsOneWidget);
      final image = tester.widget<ProgressiveSourceNetworkImage>(
        find.byType(ProgressiveSourceNetworkImage).last,
      );
      expect(image.media.url, second.url);
    },
  );

  testWidgets(
    'short dismiss drag springs back and a deliberate downward drag closes',
    (tester) async {
      await open(tester, first, [first, second]);
      await tester.timedDragFrom(
        const Offset(350, 250),
        const Offset(0, 70),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MediaPreviewScreen), findsOneWidget);
      await tester.dragFrom(const Offset(350, 250), const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(find.byType(MediaPreviewScreen), findsNothing);
      expect(find.text('打开画廊'), findsOneWidget);
    },
  );

  testWidgets(
    'long image scrolls fully, keeps position on tap, and still pages sideways',
    (tester) async {
      await open(tester, longImage, [longImage, second]);
      final scroll = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!;
      await tester.dragFrom(const Offset(350, 400), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(150));
      final before = scroll.offset;
      await tester.tapAt(const Offset(350, 300));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(scroll.offset, before);
      await tester.dragFrom(const Offset(350, 300), const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(find.byType(MediaPreviewScreen), findsOneWidget);
      expect(scroll.offset, lessThan(before));
      await tester.dragFrom(const Offset(650, 300), const Offset(-600, 0));
      await tester.pumpAndSettle();
      final page = tester.widget<PageView>(find.byType(PageView));
      expect(page.controller!.page, closeTo(1, .01));
    },
  );

  testWidgets('pinch zoom keeps paging and dismiss disabled until reset', (
    tester,
  ) async {
    await open(tester, first, [first, second]);
    final transform = tester
        .widget<InteractiveViewer>(
          find.byKey(const ValueKey<String>('media-preview-0')),
        )
        .transformationController!;
    final left = await tester.startGesture(const Offset(300, 300), pointer: 1);
    final right = await tester.startGesture(const Offset(500, 300), pointer: 2);
    await left.moveTo(const Offset(200, 300));
    await right.moveTo(const Offset(600, 300));
    await tester.pump();
    await left.moveTo(const Offset(150, 300));
    await right.moveTo(const Offset(650, 300));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1.1));
    await tester.dragFrom(const Offset(500, 260), const Offset(-300, 200));
    await tester.pumpAndSettle();
    expect(find.byType(MediaPreviewScreen), findsOneWidget);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 0);
    await tester.tap(find.byTooltip('复原图片'));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(650, 300), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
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
    Finder viewerAt(int index) =>
        find.byKey(ValueKey<String>('media-preview-$index'));
    final viewer = viewerAt(0);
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
          .widget<InteractiveViewer>(viewerAt(1))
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
      await tester.drag(viewerAt(1), const Offset(-500, 0));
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
      await tester.drag(viewerAt(1), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(urls, unorderedEquals(items.map((item) => item.url)));
      expect(find.text('3/4'), findsOneWidget);
    });

    testWidgets(
      'swiping to a preloaded neighbor keeps its InteractiveViewer and in-flight fetch',
      (tester) async {
        final png = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        );
        final secondFetch = Completer<Uint8List>();
        final fetchedUrls = <String>[];
        final cancelled = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'media.cancel') {
            cancelled.add(call.arguments['requestId'] as String);
            return null;
          }
          expect(call.method, 'media.fetchImage');
          final url = call.arguments['url'] as String;
          fetchedUrls.add(url);
          if (url == second.url) return secondFetch.future;
          return png;
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: MediaPreviewScreen(
              source: SourceId.xhs,
              media: first,
              mediaItems: [first, second],
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(fetchedUrls, unorderedEquals([first.url, second.url]));
        final preloadedElement = tester.element(
          find.byKey(
            const ValueKey<String>('media-preview-1'),
            skipOffstage: false,
          ),
        );

        await tester.drag(viewerAt(0), const Offset(-600, 0));
        await tester.pumpAndSettle();
        expect(find.text('2/2'), findsOneWidget);
        expect(identical(tester.element(viewerAt(1)), preloadedElement), isTrue);
        expect(cancelled, isEmpty);
        expect(fetchedUrls.where((url) => url == second.url), hasLength(1));

        secondFetch.complete(png);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'vertical dismiss locks scrolling, isolates pointers, and aborts on upward long drag',
      (tester) async {
        await open(
          tester,
          const MediaItem(
            kind: 'image',
            url: 'https://img.xhscdn.com/tall-lock',
            width: 400,
            height: 2000,
          ),
        );
        ScrollPhysics? pagePhysics() =>
            tester.widget<PageView>(find.byType(PageView)).physics;
        ScrollPhysics? longPhysics() => tester
            .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
            .physics;
        final scroll = tester
            .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
            .controller!;

        // Upward drag on a long image before committing dismiss aborts dismiss even if reversed.
        final upward = await tester.startGesture(const Offset(400, 300));
        await upward.moveBy(const Offset(0, -10));
        await tester.pump();
        await upward.moveBy(const Offset(0, 220));
        await tester.pump();
        await upward.up();
        await tester.pumpAndSettle();
        expect(viewer, findsOneWidget);
        expect(scroll.offset, 0);

        // Downward drag from top locks both PageView and SingleChildScrollView while dismissing,
        // ignores stray pointer events from other pointers, and unlocks after spring-back.
        final dismiss = await tester.startGesture(const Offset(400, 200));
        await dismiss.moveBy(const Offset(0, 60));
        await tester.pump();
        expect(pagePhysics(), isA<NeverScrollableScrollPhysics>());
        expect(longPhysics(), isA<NeverScrollableScrollPhysics>());

        tester.binding.handlePointerEvent(
          const PointerMoveEvent(pointer: 999, position: Offset(400, 500)),
        );
        tester.binding.handlePointerEvent(
          const PointerUpEvent(pointer: 999, position: Offset(400, 500)),
        );
        await tester.pump();
        expect(viewer, findsOneWidget);
        expect(pagePhysics(), isA<NeverScrollableScrollPhysics>());

        await dismiss.up();
        await tester.pumpAndSettle();
        expect(viewer, findsOneWidget);
        expect(pagePhysics(), isNull);
        expect(longPhysics(), isA<ClampingScrollPhysics>());
      },
    );

    testWidgets(
      'animated zoom clamps translation within viewport bounds',
      (tester) async {
        await open(
          tester,
          const MediaItem(
            kind: 'image',
            url: 'https://img.xhscdn.com/large',
            width: 4800,
            height: 3600,
          ),
        );
        final transform = tester
            .widget<InteractiveViewer>(viewer)
            .transformationController!;
        // Zoomed to 4x and panned to bottom-right corner on default 800x600 surface.
        transform.value = Matrix4.identity()
          ..translateByDouble(-2400, -1800, 0, 1)
          ..scaleByDouble(4, 4, 1, 1);
        await tester.pump();

        // Tapping 原图 animates from 4x to 2x (4800 / (800 * dpr 3.0) = 2.0);
        // unclamped translation would be (-1000, -750), exposing black void.
        await tester.tap(find.text('原图'));
        await tester.pumpAndSettle();
        final scale = transform.value.getMaxScaleOnAxis();
        final tx = transform.value.storage[12];
        final ty = transform.value.storage[13];
        expect(scale, closeTo(2.0, 0.01));
        expect(tx, inInclusiveRange(800 * (1 - scale) - 0.01, 0.01));
        expect(ty, inInclusiveRange(600 * (1 - scale) - 0.01, 0.01));
        expect(tx, closeTo(-800.0, 0.01));
        expect(ty, closeTo(-600.0, 0.01));
      },
    );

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
