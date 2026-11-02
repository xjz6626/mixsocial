import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/media_cache_screen.dart';
import 'package:mixsocial_mobile/src/media_tools.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/network_media.dart';

void main() {
  for (final recovery in [
    'third candidate',
    'without Referer',
    'prefetch success',
    'ordinary failure',
    'promoted recovery exhausted',
  ]) {
    testWidgets('concurrent viewers share native recovery: $recovery', (
      tester,
    ) async {
      MediaCacheInfo.clearMemory();
      const channel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final pending = Completer<Uint8List>();
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      const first = 'https://example.invalid/first.png';
      const second = 'https://example.invalid/second.png';
      const third = 'https://example.invalid/third.png';
      final requests = <(String, bool)>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        final url = args['url'] as String;
        final hasHeaders = (args['headers'] as Map).isNotEmpty;
        requests.add((url, hasHeaders));
        if (requests.length == 1) return pending.future;
        if ((recovery == 'third candidate' && url == third) ||
            (recovery == 'without Referer' && !hasHeaders)) {
          return bytes;
        }
        throw PlatformException(code: 'HTTP', message: 'unavailable');
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        MediaCacheInfo.clearMemory();
      });
      final prefetch = recovery == 'ordinary failure'
          ? Future<void>.value()
          : MediaCacheInfo.prefetchMedia(
              const MediaItem(
                kind: 'image',
                url: first,
                imageUrls: [second, third],
              ),
              SourceId.tieba,
            );
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              for (var index = 0; index < 2; index++)
                const SizedBox(
                  width: 100,
                  height: 100,
                  child: SourceNetworkImage(
                    url: first,
                    fallbackUrls: [second, third],
                    source: SourceId.tieba,
                    maxDimension: 4096,
                  ),
                ),
            ],
          ),
        ),
      );
      expect(requests, [(first, true)]);
      if (recovery == 'prefetch success') {
        pending.complete(bytes);
      } else {
        pending.completeError(
          PlatformException(code: 'HTTP', message: 'unavailable'),
        );
      }
      await tester.pumpAndSettle();
      await prefetch;
      final fullAttempts = [
        (first, true),
        (first, false),
        (second, true),
        (second, false),
        (third, true),
        (third, false),
      ];
      expect(requests, switch (recovery) {
        'third candidate' => [
          (first, true),
          (second, true),
          ...fullAttempts.take(5),
        ],
        'without Referer' => [
          (first, true),
          (second, true),
          ...fullAttempts.take(2),
        ],
        'prefetch success' => [(first, true)],
        'promoted recovery exhausted' => [
          (first, true),
          (second, true),
          ...fullAttempts,
        ],
        _ => fullAttempts,
      });
      if (recovery != 'ordinary failure' &&
          recovery != 'promoted recovery exhausted') {
        expect(
          tester
              .widgetList<Image>(find.byType(Image))
              .where((image) => image.image is MemoryImage),
          hasLength(2),
        );
        expect(MediaCacheInfo.nativeEntries, 1);
      } else {
        expect(MediaCacheInfo.nativeEntries, 0);
      }
    });
  }

  testWidgets('prefetch without viewers retains its two-candidate limit', (
    tester,
  ) async {
    MediaCacheInfo.clearMemory();
    const channel = MethodChannel('mixsocial/core');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add((call.arguments as Map)['url'] as String);
      throw PlatformException(code: 'HTTP', message: 'unavailable');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      MediaCacheInfo.clearMemory();
    });
    const media = MediaItem(
      kind: 'image',
      url: 'https://example.invalid/first.png',
      imageUrls: [
        'https://example.invalid/second.png',
        'https://example.invalid/third.png',
      ],
    );
    await MediaCacheInfo.prefetchMedia(media, SourceId.tieba);
    expect(requests, [media.url, media.imageUrls.first]);
    expect(MediaCacheInfo.nativeEntries, 0);
  });

  testWidgets(
    'old promoted request cannot overwrite or remove a newer cache generation',
    (tester) async {
      MediaCacheInfo.clearMemory();
      const channel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final speculative = Completer<Uint8List>();
      final promoted = Completer<Uint8List>();
      final fresh = Completer<Uint8List>();
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      var requests = 0;
      messenger.setMockMethodCallHandler(channel, (_) {
        requests++;
        return switch (requests) {
          1 => speculative.future,
          2 => promoted.future,
          _ => fresh.future,
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        MediaCacheInfo.clearMemory();
      });
      const media = MediaItem(
        kind: 'image',
        url: 'https://example.invalid/generation.png',
      );
      Widget viewers(String name, {int count = 1}) => MaterialApp(
        home: Column(
          children: [
            for (var index = 0; index < count; index++)
              SizedBox(
                width: 100,
                height: 100,
                child: SourceNetworkImage(
                  key: ValueKey('$name-$index'),
                  url: media.url,
                  source: SourceId.tieba,
                  maxDimension: 4096,
                ),
              ),
          ],
        ),
      );
      final prefetch = MediaCacheInfo.prefetchMedia(media, SourceId.tieba);
      await tester.pump();
      await tester.pumpWidget(viewers('old'));
      speculative.completeError(
        PlatformException(code: 'HTTP', message: 'unavailable'),
      );
      await tester.pumpAndSettle();
      expect(requests, 2);
      MediaCacheInfo.clearMemory();
      await tester.pumpWidget(viewers('new'));
      expect(requests, 3);
      promoted.complete(bytes);
      await tester.pumpAndSettle();
      await prefetch;
      expect(MediaCacheInfo.nativeEntries, 0);
      await tester.pumpWidget(viewers('new', count: 2));
      expect(
        requests,
        3,
        reason: 'old completion must not remove the newer pending request',
      );
      fresh.complete(bytes);
      await tester.pumpAndSettle();
      expect(MediaCacheInfo.nativeEntries, 1);
      expect(MediaCacheInfo.nativeBytes, bytes.length);
    },
  );

  testWidgets('prefetched original is reused by the progressive viewer', (
    tester,
  ) async {
    MediaCacheInfo.clearMemory();
    const core = MethodChannel('mixsocial/core');
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final requests = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(core, (call) async {
      requests.add((call.arguments as Map)['url'] as String);
      return bytes;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(core, null);
      MediaCacheInfo.clearMemory();
    });
    const media = MediaItem(
      kind: 'image',
      url: 'https://pic.zhimg.com/prefetch_r.jpg',
      previewUrl: 'https://pic.zhimg.com/prefetch_b.jpg',
    );
    await MediaCacheInfo.prefetchMedia(media, SourceId.zhihu);
    await tester.pumpWidget(
      const MaterialApp(
        home: SizedBox(
          width: 300,
          height: 300,
          child: ProgressiveSourceNetworkImage(
            media: media,
            source: SourceId.zhihu,
            quality: MediaImageQuality.original,
            maxDimension: 4096,
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => precacheImage(
        MemoryImage(bytes),
        tester.element(find.byType(ProgressiveSourceNetworkImage)),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests.where((url) => url == media.url), hasLength(1));
    expect(find.byType(RawImage), findsNWidgets(2));
    expect(
      tester.widget<RawImage>(find.byType(RawImage).last).image,
      isNotNull,
    );
  });

  testWidgets(
    'clearing memory prevents an old pending download repopulating cache',
    (tester) async {
      MediaCacheInfo.clearMemory();
      const core = MethodChannel('mixsocial/core');
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final pending = Completer<Uint8List>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(core, (_) => pending.future);
      addTearDown(() {
        messenger.setMockMethodCallHandler(core, null);
        MediaCacheInfo.clearMemory();
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: SourceNetworkImage(
            url: 'https://sns-webpic.xhscdn.com/cache-pending.png',
            source: SourceId.xhs,
          ),
        ),
      );
      expect(MediaCacheInfo.nativeBytes, 0);
      MediaCacheInfo.clearMemory();
      pending.complete(bytes);
      await tester.pumpAndSettle();
      expect(MediaCacheInfo.nativeBytes, 0);
      expect(MediaCacheInfo.nativeEntries, 0);
    },
  );

  testWidgets(
    'cache cleanup requires confirmation and only calls owned cache method',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final methods = <String>[];
      messenger.setMockMethodCallHandler(MediaTools.channel, (call) async {
        methods.add(call.method);
        return call.method == 'cacheBytes' ? 1024 : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(MediaTools.channel, null),
      );
      await tester.pumpWidget(const MaterialApp(home: MediaCacheScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清理图片缓存'));
      await tester.pumpAndSettle();
      expect(methods, ['cacheBytes']);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(methods, ['cacheBytes']);
      await tester.tap(find.text('清理图片缓存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('清理'));
      await tester.pumpAndSettle();
      expect(methods, ['cacheBytes', 'clearCache', 'cacheBytes']);
      expect(find.text('图片缓存已清理'), findsOneWidget);
    },
  );
}
