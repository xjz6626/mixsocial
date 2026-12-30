import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/media_cache_screen.dart';
import 'package:mixsocial_mobile/src/media_tools.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';

const _channel = MethodChannel('mixsocial/core');
const _primary = 'https://img.xhscdn.com/full';
const _preview = 'https://img.xhscdn.com/preview';
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQAB'
  'DQottAAAAABJRU5ErkJggg==',
);

Widget _host(Widget child) => MaterialApp(
  home: MediaQuery(
    data: const MediaQueryData(devicePixelRatio: 2),
    child: Center(child: SizedBox(width: 120, height: 160, child: child)),
  ),
);

void main() {
  test(
    'long screenshot decode retains readable width within the dimension limit',
    () {
      const long = MediaItem(
        kind: 'image',
        width: 1200,
        height: 12000,
        url: 'https://pic.zhimg.com/long.jpg',
      );
      expect(galleryDecodeDimension(long), 12000);
      const enormous = MediaItem(kind: 'image', width: 1000, height: 100000);
      expect(galleryDecodeDimension(enormous), 16384);
      expect(
        galleryDecodeDimension(
          const MediaItem(kind: 'image', width: 4000, height: 3000),
        ),
        4096,
      );
    },
  );

  test('GIF URL identification is independent of the preview URL', () {
    expect(
      const MediaItem(
        kind: 'image',
        url: 'https://img.example/a.gif',
        previewUrl: 'https://img.example/a.jpg',
      ).isGif,
      isTrue,
    );
    expect(
      const MediaItem(kind: 'video', url: 'https://img.example/a.gif').isGif,
      isFalse,
    );
  });

  test(
    'Zhihu original upgrade keeps host and signing query and retains fallback',
    () {
      const media = MediaItem(
        kind: 'image',
        url: 'https://pic.zhimg.com/v2-abc_720w.jpg?token=signed',
      );
      final urls = mediaImageCandidates(
        media,
        SourceId.zhihu,
        MediaImageQuality.original,
      );
      expect(urls.first, 'https://pic.zhimg.com/v2-abc_r.jpg?token=signed');
      expect(urls, contains(media.url));
      expect(
        zhihuOriginalImageUrl('https://example.com/x_b.jpg'),
        'https://example.com/x_b.jpg',
      );
    },
  );

  test('XHS video cover also prefers high-quality image candidates', () {
    const media = MediaItem(
      kind: 'video',
      url: 'https://sns-video.xhscdn.com/video.mp4',
      previewUrl: 'https://sns-webpic.xhscdn.com/preview.jpg',
      imageUrls: ['https://sns-webpic.xhscdn.com/high.jpg'],
    );
    final candidates = mediaImageCandidates(
      media,
      SourceId.xhs,
      MediaImageQuality.thumbnail,
    );
    expect(candidates.first, endsWith('/high.jpg'));
    expect(candidates, isNot(contains(media.url)));
  });

  test('normalizes protocol-relative and escaped media URLs', () {
    expect(
      normalizeMediaUrl('//sns-webpic.xhscdn.com/a.webp?x=1&amp;y=2'),
      'https://sns-webpic.xhscdn.com/a.webp?x=1&y=2',
    );
    expect(
      normalizeMediaUrl(r'https:\/\/imgsa.baidu.com\/forum\/pic.jpg'),
      'https://imgsa.baidu.com/forum/pic.jpg',
    );
  });

  test('rejects non-network media URLs', () {
    expect(mediaUri(''), isNull);
    expect(mediaUri('/relative/image.jpg'), isNull);
    expect(mediaUri('javascript:alert(1)'), isNull);
    expect(mediaUri('https://img.example/image.jpg')?.host, 'img.example');
    expect(
      mediaUri('http://video.example/clip.mp4', preferHttps: true)?.scheme,
      'https',
    );
  });

  test('uses source-specific anti-hotlink headers', () {
    expect(
      mediaRequestHeaders(SourceId.xhs)['Referer'],
      'https://www.xiaohongshu.com/',
    );
    expect(
      mediaRequestHeaders(SourceId.tieba)['Referer'],
      'https://tieba.baidu.com/',
    );
    expect(
      mediaRequestHeaders(SourceId.zhihu)['Referer'],
      'https://www.zhihu.com/',
    );
    expect(mediaRequestHeaders(SourceId.all).containsKey('Referer'), isFalse);
    expect(
      mediaRequestHeaders(SourceId.xhs, video: true)['Accept'],
      contains('video/*'),
    );
  });

  test('builds a safe original XHS candidate without CDN resize suffix', () {
    const transformed =
        'http://sns-webpic-qc.xhscdn.com/notes/image.jpg!nd_dft_wlteh_webp_3?token=abc';
    expect(
      xhsOriginalImageUrl(transformed),
      'https://sns-webpic-qc.xhscdn.com/notes/image.jpg?token=abc',
    );
    expect(
      xhsOriginalImageUrl('https://example.com/image.jpg!nd_dft_webp_3'),
      'https://example.com/image.jpg!nd_dft_webp_3',
    );
    expect(
      xhsOriginalImageUrl(
        'https://sns-webpic.xhscdn.com/image.jpg!custom_signature',
      ),
      'https://sns-webpic.xhscdn.com/image.jpg!custom_signature',
    );
  });

  test('orders thumbnail, detail and original candidates by use case', () {
    const media = MediaItem(
      kind: 'image',
      url: 'https://sns-webpic.xhscdn.com/image.jpg!nd_dft_webp_3',
      previewUrl: 'https://sns-webpic.xhscdn.com/image.jpg!nd_prv_webp_3',
    );
    expect(
      mediaImageCandidates(media, SourceId.xhs, MediaImageQuality.thumbnail),
      <String>[media.url, media.previewUrl],
    );
    expect(
      mediaImageCandidates(media, SourceId.xhs, MediaImageQuality.detail),
      <String>[media.url, media.previewUrl],
    );
    expect(
      mediaImageCandidates(media, SourceId.xhs, MediaImageQuality.original),
      <String>[
        'https://sns-webpic.xhscdn.com/image.jpg',
        media.url,
        media.previewUrl,
      ],
    );
  });
  test('small feed tiles use previews and retain high-quality fallback', () {
    const media = MediaItem(kind: 'image', url: _primary, previewUrl: _preview);
    expect(
      mediaImageCandidates(
        media,
        SourceId.xhs,
        MediaImageQuality.thumbnail,
        targetWidth: 320,
      ),
      [_preview, _primary],
    );
    expect(
      mediaImageCandidates(
        media,
        SourceId.xhs,
        MediaImageQuality.thumbnail,
        targetWidth: 900,
      ),
      [_primary, _preview],
    );
  });

  testWidgets('disk cache stats refresh after confirmed clear', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      if (call.method == 'media.clearDiskCache') return null;
      expect(call.method, 'media.cacheStats');
      return calls.length == 1
          ? {'bytes': 3 * 1024 * 1024, 'fileCount': 7}
          : {'bytes': 0, 'fileCount': 0};
    });
    messenger.setMockMethodCallHandler(
      MediaTools.channel,
      (call) async => call.method == 'cacheBytes' ? 0 : null,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(_channel, null);
      messenger.setMockMethodCallHandler(MediaTools.channel, null);
    });
    await tester.pumpWidget(const MaterialApp(home: MediaCacheScreen()));
    await tester.pumpAndSettle();
    expect(find.text('3.0 MiB'), findsOneWidget);
    expect(find.text('7 项 · 上限 256 MiB'), findsOneWidget);
    await tester.tap(find.text('清理图片缓存'));
    await tester.pumpAndSettle();
    expect(calls, ['media.cacheStats']);
    await tester.tap(find.text('清理'));
    await tester.pumpAndSettle();
    expect(calls, [
      'media.cacheStats',
      'media.clearDiskCache',
      'media.cacheStats',
    ]);
    expect(find.text('0 项 · 上限 256 MiB'), findsOneWidget);
    expect(find.text('图片缓存已清理'), findsOneWidget);
  });

  group('Android media', () {
    final android = TargetPlatformVariant.only(TargetPlatform.android);
    final calls = <MethodCall>[];
    final pending = <String, Completer<Uint8List>>{};
    final cancelled = <String>[];

    setUp(() {
      MediaCacheInfo.clearMemory();
      calls.clear();
      pending.clear();
      cancelled.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
            final id = call.arguments['requestId'] as String;
            if (call.method == 'media.cancel') {
              cancelled.add(id);
              pending[id]!.completeError(PlatformException(code: 'CANCELLED'));
              return null;
            }
            expect(call.method, 'media.fetchImage');
            calls.add(call);
            final response = Completer<Uint8List>();
            pending[id] = response;
            return response.future;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    testWidgets('shares higher resolution pending and cached normalized URLs', (
      tester,
    ) async {
      const full = SourceNetworkImage(
        url: _primary,
        source: SourceId.xhs,
        maxDimension: 4096,
      );
      const small = SourceNetworkImage(
        url: '//img.xhscdn.com/full#ignored',
        source: SourceId.xhs,
        maxDimension: 480,
        fallbackUrls: [_preview],
      );
      await tester.pumpWidget(_host(const Stack(children: [full, small])));
      expect(calls, hasLength(1));
      pending.values.single.complete(_png);
      await tester.pumpAndSettle();
      await tester.pumpWidget(_host(small));
      expect(find.byType(Image), findsOneWidget);
      expect(calls, hasLength(1));
      expect(MediaCacheInfo.nativeEntries, 1);
      expect(MediaCacheInfo.nativeBytes, _png.length);
    }, variant: android);

    testWidgets(
      'fullscreen paints cached lower variant until original decodes',
      (tester) async {
        await tester.pumpWidget(
          _host(
            const SourceNetworkImage(
              url: _primary,
              source: SourceId.xhs,
              maxDimension: 640,
            ),
          ),
        );
        pending.values.single.complete(_png);
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          _host(
            const ProgressiveSourceNetworkImage(
              media: MediaItem(kind: 'image', url: _primary),
              source: SourceId.xhs,
              quality: MediaImageQuality.original,
              width: 120,
              height: 160,
              maxDimension: 4096,
            ),
          ),
        );
        expect(find.byType(Image), findsOneWidget);
        expect(calls.last.arguments['maxDimension'], 4096);
        pending.values.last.complete(_png);
        await tester.pump();
        await tester.pump();
        final images = find.byType(Image);
        final provider = tester.widget<Image>(images.last).image;
        expect(provider, isA<ResizeImage>());
        expect((provider as ResizeImage).policy, ResizeImagePolicy.fit);
        expect(provider.width, 4096);
        expect(provider.height, 4096);
        await tester.runAsync(
          () => precacheImage(
            provider,
            tester.element(images.last),
          ).timeout(const Duration(seconds: 2)),
        );
        await tester.pumpAndSettle();
        expect(images, findsOneWidget);
        expect(MediaCacheInfo.nativeEntries, 1);
        expect(calls, hasLength(2));
      },
      variant: android,
    );

    testWidgets(
      'only tries distinct HTTPS URLs and respects native rejection',
      (tester) async {
        await tester.pumpWidget(
          _host(
            const SourceNetworkImage(
              url: 'http://img.xhscdn.com/full',
              fallbackUrls: [_primary, 'http://img.xhscdn.com/preview'],
              source: SourceId.xhs,
            ),
          ),
        );
        expect(calls.single.arguments['source'], 'xhs');
        pending.values.single.completeError(
          PlatformException(code: 'INVALID_ARGUMENT'),
        );
        await tester.pump();
        pending.values.last.completeError(
          PlatformException(code: 'INVALID_ARGUMENT'),
        );
        await tester.pumpAndSettle();
        expect(calls.map((call) => call.arguments['url']), [
          _primary,
          _preview,
        ]);
        expect(find.byType(Image), findsNothing);
        expect(find.byIcon(Icons.refresh), findsOneWidget);
      },
      variant: android,
    );

    testWidgets(
      'only the final disposal cancels a shared request and stops fallback',
      (tester) async {
        const image = SourceNetworkImage(
          url: _primary,
          source: SourceId.xhs,
          fallbackUrls: [_preview],
        );
        await tester.pumpWidget(_host(const Stack(children: [image, image])));
        final id = pending.keys.single;
        await tester.pumpWidget(_host(const Stack(children: [image])));
        expect(cancelled, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(cancelled, [id]);
        expect(calls, hasLength(1));
      },
      variant: android,
    );

    testWidgets(
      'changing URL cancels the old request and preserves the replacement',
      (tester) async {
        Widget image(String url) =>
            _host(SourceNetworkImage(url: url, source: SourceId.xhs));
        await tester.pumpWidget(image(_primary));
        final first = pending.keys.single;
        await tester.pumpWidget(image(_preview));
        expect(cancelled, [first]);
        expect(calls.last.arguments['url'], _preview);
        pending.values.last.complete(_png);
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(cancelled, [first]);
        expect(MediaCacheInfo.nativeEntries, 1);
      },
      variant: android,
    );

    testWidgets('timeout cancels the matching ID at 20 seconds', (
      tester,
    ) async {
      final result = MixsocialCore.fetchImage(
        _primary,
        source: 'xhs',
        requestId: 'timeout',
      );
      final check = expectLater(result, throwsA(isA<TimeoutException>()));
      await tester.pump(const Duration(seconds: 19));
      expect(cancelled, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await check;
      expect(cancelled, ['timeout']);
    }, variant: android);

    testWidgets('bounds memory decodes by physical dimensions and feed width', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SourceNetworkImage(
            url: _primary,
            source: SourceId.xhs,
            width: 80.2,
            height: 140,
            maxDimension: 256,
          ),
        ),
      );
      pending.values.single.complete(_png);
      await tester.pumpAndSettle();
      ResizeImage provider() =>
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      expect(provider().width, 161);
      expect(provider().height, 256);
      await tester.pumpWidget(
        _host(
          const SourceNetworkImage(
            url: _primary,
            source: SourceId.xhs,
            maxDimension: 256,
            fit: BoxFit.cover,
          ),
        ),
      );
      expect(provider().width, 240);
      expect(provider().height, isNull);
      expect(calls, hasLength(1));
    }, variant: android);

    const progressive = ProgressiveSourceNetworkImage(
      media: MediaItem(kind: 'image', url: _primary, previewUrl: _preview),
      source: SourceId.xhs,
      quality: MediaImageQuality.detail,
      maxDimension: 2048,
    );

    testWidgets(
      'first decoded primary frame unmounts and cancels the preview',
      (tester) async {
        await tester.pumpWidget(_host(progressive));
        expect(find.byType(SourceNetworkImage), findsNWidgets(2));
        expect(calls.first.arguments['url'], _preview);
        pending.values.last.complete(_png);
        await tester.pumpAndSettle();
        final image = find.byType(Image);
        await tester.runAsync(
          () => precacheImage(
            tester.widget<Image>(image).image,
            tester.element(image),
          ).timeout(const Duration(seconds: 2)),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<SourceNetworkImage>(find.byType(SourceNetworkImage))
              .url,
          _primary,
        );
        expect(cancelled, [pending.keys.first]);
        expect(calls, hasLength(2));
      },
      variant: android,
    );

    testWidgets('failed primary keeps the preview mounted', (tester) async {
      await tester.pumpWidget(_host(progressive));
      pending.values.first.complete(_png);
      pending.values.last.completeError(PlatformException(code: 'CORE'));
      await tester.pumpAndSettle();
      expect(find.byType(SourceNetworkImage), findsNWidgets(2));
      expect(find.text('高清加载失败，点按重试'), findsOneWidget);
      expect(cancelled, isEmpty);
      final labelRect = tester.getRect(find.text('高清加载失败，点按重试'));
      final refreshRect = tester.getRect(find.byIcon(Icons.refresh));
      expect(labelRect.right, lessThanOrEqualTo(refreshRect.left));
    }, variant: android);

    testWidgets(
      'removes onImageSize stream listener when image decoding fails',
      (tester) async {
        final sizes = <Size>[];
        await tester.pumpWidget(
          _host(
            SourceNetworkImage(
              url: _primary,
              source: SourceId.xhs,
              onImageSize: sizes.add,
            ),
          ),
        );
        pending.values.single.complete(Uint8List.fromList([1, 2, 3, 4]));
        await tester.pump();
        final imageFinder = find.byType(Image);
        expect(imageFinder, findsOneWidget);
        final completer = tester
            .widget<Image>(imageFinder)
            .image
            .resolve(createLocalImageConfiguration(tester.element(imageFinder)))
            .completer!;
        final failed = Completer<void>();
        late final ImageStreamListener probe;
        probe = ImageStreamListener(
          (_, _) {},
          onError: (_, _) {
            completer.removeListener(probe);
            if (!failed.isCompleted) failed.complete();
          },
        );
        completer.addListener(probe);
        await tester.runAsync(
          () => failed.future.timeout(const Duration(seconds: 2)),
        );
        await tester.pumpAndSettle();
        expect(sizes, isEmpty);
        expect(find.byIcon(Icons.refresh), findsOneWidget);

        // Retry unmounts the failed Image widget while SourceNetworkImage stays mounted.
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pump();
        // Clear ImageCache's own pending listener so only leaked _sizeListener could remain.
        PaintingBinding.instance.imageCache.clear();
        expect(completer.hasListeners, isFalse);
      },
      variant: android,
    );
  });
}
