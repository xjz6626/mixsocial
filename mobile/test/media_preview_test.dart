import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/detail_screen.dart';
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
    messenger.setMockMethodCallHandler(channel, (_) async => bytes);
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
    await tester.runAsync(
      () => precacheImage(
        MemoryImage(bytes!),
        tester.element(find.byType(MediaPreviewScreen)),
      ),
    );
    await tester.pumpAndSettle();
    final image = tester.widget<ProgressiveSourceNetworkImage>(
      find.byType(ProgressiveSourceNetworkImage),
    );
    expect(image.fit, BoxFit.fitWidth);
    expect(image.maxDimension, 7200);
    await tester.dragFrom(const Offset(350, 450), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Transform>(find.byKey(const Key('media-preview-transform')))
          .transform
          .storage[13],
      lessThan(-200),
    );
  });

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
      find.byKey(const Key('media-preview-gesture-area')).first,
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

    await tester.pumpAndSettle();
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
    final matrix = tester
        .widget<Transform>(find.byKey(const Key('media-preview-transform')))
        .transform;
    expect(matrix.getMaxScaleOnAxis(), closeTo(2.5, .01));
    expect(matrix.storage[12] + point.dx * 2.5, closeTo(point.dx, .01));
    await tester.tap(find.byTooltip('复原图片'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Transform>(find.byKey(const Key('media-preview-transform')))
          .transform,
      Matrix4.identity(),
    );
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
    messenger.setMockMethodCallHandler(
      const MethodChannel('mixsocial/core'),
      (_) async => bytes,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('mixsocial/core'),
        null,
      ),
    );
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
        find.byType(ProgressiveSourceNetworkImage).first,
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
      await tester.dragFrom(const Offset(350, 400), const Offset(0, -250));
      await tester.pumpAndSettle();
      Matrix4 matrix() => tester
          .widget<Transform>(
            find.byKey(const Key('media-preview-transform')).first,
          )
          .transform;
      expect(matrix().storage[13], lessThan(-150));
      final before = matrix().storage[13];
      await tester.tapAt(const Offset(350, 300));
      await tester.pumpAndSettle();
      expect(matrix().storage[13], before);
      await tester.dragFrom(const Offset(350, 300), const Offset(0, 100));
      await tester.pumpAndSettle();
      expect(find.byType(MediaPreviewScreen), findsOneWidget);
      expect(matrix().storage[13], greaterThan(before));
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
    expect(
      tester
          .widget<Transform>(
            find.byKey(const Key('media-preview-transform')).first,
          )
          .transform
          .getMaxScaleOnAxis(),
      greaterThan(1.1),
    );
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
}
