import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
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
    }, variant: android);
  });
}
