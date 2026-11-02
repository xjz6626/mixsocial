import 'dart:collection';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'models.dart';
import 'source_diagnostics.dart';

enum MediaImageQuality { thumbnail, detail, original }

// A long screenshot needs enough pixels across its width to remain legible.
// Android additionally enforces a total decoded-pixel budget.
int galleryDecodeDimension(MediaItem media, {Size? decodedSize}) {
  final width = media.width > 0
      ? media.width.toDouble()
      : decodedSize?.width ?? 0;
  final height = media.height > 0
      ? media.height.toDouble()
      : decodedSize?.height ?? 0;
  return width > 0 && height / width >= 2.35
      ? (1200 * height / width).ceil().clamp(4096, 16384)
      : 4096;
}

const String mediaUserAgent =
    'Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

String normalizeMediaUrl(String rawUrl) {
  var value = rawUrl.trim();
  if (value.isEmpty) return '';
  value = value
      .replaceAll('&amp;', '&')
      .replaceAll('&#38;', '&')
      .replaceAll(r'\u0026', '&')
      .replaceAll(r'\/', '/');
  if (value.startsWith('//')) return 'https:$value';
  return value;
}

List<String> avatarImageCandidates(Author author) {
  final seen = <String>{};
  return <String>[author.avatar, ...author.avatarUrls]
      .map((url) => mediaUri(url)?.toString())
      .whereType<String>()
      .where(seen.add)
      .toList();
}

Uri? mediaUri(String rawUrl, {bool preferHttps = false}) {
  final value = normalizeMediaUrl(rawUrl);
  if (value.isEmpty) return null;
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return preferHttps && uri.scheme == 'http'
      ? uri.replace(scheme: 'https')
      : uri;
}

String xhsOriginalImageUrl(String rawUrl) {
  final normalized = normalizeMediaUrl(rawUrl);
  final uri = mediaUri(normalized, preferHttps: true);
  if (uri == null ||
      !(uri.host == 'xhscdn.com' || uri.host.endsWith('.xhscdn.com'))) {
    return normalized;
  }
  final marker = uri.path.lastIndexOf('!');
  if (marker <= uri.path.lastIndexOf('/')) return uri.toString();
  final transformation = uri.path.substring(marker + 1).toLowerCase();
  final isKnownVariant = RegExp(
    r'(^|_)(prv|dft|wm|webp|jpeg|jpg|png|heif|avif)(_|$)',
  ).hasMatch(transformation);
  if (!isKnownVariant) return uri.toString();
  return uri.replace(path: uri.path.substring(0, marker)).toString();
}

String zhihuOriginalImageUrl(String rawUrl) {
  final normalized = normalizeMediaUrl(rawUrl);
  final uri = mediaUri(normalized, preferHttps: true);
  if (uri == null ||
      !(uri.host == 'zhimg.com' || uri.host.endsWith('.zhimg.com'))) {
    return normalized;
  }
  final upgradedPath = uri.path.replaceFirstMapped(
    RegExp(
      r'_(?:b|hd|l|qhd|xs|s|m|720w|1440w)\.(jpg|jpeg|png|webp|gif)$',
      caseSensitive: false,
    ),
    (Match m) => '_r.${m.group(1)}',
  );
  return uri.replace(path: upgradedPath).toString();
}

List<String> mediaImageCandidates(
  MediaItem media,
  SourceId source,
  MediaImageQuality quality,
) {
  final high = normalizeMediaUrl(media.fullImageUrl);
  final preview = normalizeMediaUrl(media.previewImageUrl);
  final values = <String>[
    if (quality == MediaImageQuality.original && source == SourceId.xhs)
      xhsOriginalImageUrl(high),
    if (quality == MediaImageQuality.original && source == SourceId.zhihu)
      zhihuOriginalImageUrl(high),
    // The website's preview is often only 360px wide. A higher decode limit
    // cannot recover its detail on a 3x/4x phone display.
    if (quality != MediaImageQuality.thumbnail || source == SourceId.xhs) high,
    if (quality != MediaImageQuality.thumbnail || source == SourceId.xhs)
      ...media.imageUrls.map(normalizeMediaUrl),
    preview,
    if (quality == MediaImageQuality.thumbnail) high,
  ];
  final seen = <String>{};
  return values.where((value) => value.isNotEmpty && seen.add(value)).toList();
}

Map<String, String> mediaRequestHeaders(
  SourceId source, {
  bool video = false,
}) => <String, String>{
  'User-Agent': mediaUserAgent,
  'Accept': video
      ? 'video/*,application/vnd.apple.mpegurl,application/x-mpegURL,*/*;q=0.8'
      : 'image/jpeg,image/png,image/webp,image/*,*/*;q=0.8',
  if (source == SourceId.xhs) 'Referer': 'https://www.xiaohongshu.com/',
  if (source == SourceId.tieba) 'Referer': 'https://tieba.baidu.com/',
  if (source == SourceId.zhihu) 'Referer': 'https://www.zhihu.com/',
};

class SourceNetworkImage extends StatefulWidget {
  const SourceNetworkImage({
    super.key,
    required this.url,
    required this.source,
    this.width,
    this.height,
    this.fit,
    this.alignment = Alignment.center,
    this.errorBuilder,
    this.loadingBuilder,
    this.filterQuality = FilterQuality.medium,
    this.maxDimension = 1600,
    this.semanticLabel,
    this.fallbackUrls = const <String>[],
    this.onImageSize,
  });

  final String url;
  final SourceId source;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final ImageErrorWidgetBuilder? errorBuilder;
  final ImageLoadingBuilder? loadingBuilder;
  final FilterQuality filterQuality;
  final int maxDimension;
  final String? semanticLabel;
  final List<String> fallbackUrls;
  final ValueChanged<Size>? onImageSize;

  @override
  State<SourceNetworkImage> createState() => _SourceNetworkImageState();
}

class _SourceNetworkImageState extends State<SourceNetworkImage> {
  Future<Uint8List>? _nativeBytes;
  Object? _lastError;
  ImageProvider? _measuredProvider;
  ImageStream? _sizeStream;
  ImageStreamListener? _sizeListener;

  void _measure(ImageProvider provider) {
    if (widget.onImageSize == null || _measuredProvider == provider) return;
    if (_sizeListener != null) _sizeStream?.removeListener(_sizeListener!);
    _measuredProvider = provider;
    _sizeStream = provider.resolve(createLocalImageConfiguration(context));
    _sizeListener = ImageStreamListener((info, _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      if (_sizeListener != null) _sizeStream?.removeListener(_sizeListener!);
      _sizeListener = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _measuredProvider == provider) {
          widget.onImageSize?.call(size);
        }
      });
    }, onError: (Object _, StackTrace? _) {});
    _sizeStream!.addListener(_sizeListener!);
  }

  @override
  void dispose() {
    if (_sizeListener != null) _sizeStream?.removeListener(_sizeListener!);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant SourceNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.source != widget.source ||
        oldWidget.maxDimension != widget.maxDimension ||
        !listEquals(oldWidget.fallbackUrls, widget.fallbackUrls)) {
      _startLoad();
    }
  }

  void _startLoad({bool evict = false}) {
    _lastError = null;
    final uris = _candidateUris(preferHttps: true);
    if (uris.isEmpty ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      _nativeBytes = null;
      return;
    }
    final source = widget.source;
    final maxDimension = widget.maxDimension;
    final original = _candidateUris(preferHttps: false);
    final key = _nativeImageKey(source, maxDimension, uris);
    if (evict) _NativeImageCache.evict(key);
    _nativeBytes = _NativeImageCache.load(
      key,
      () => _loadNativeWithFallback(uris, original, source, maxDimension),
    );
  }

  List<Uri> _candidateUris({required bool preferHttps}) {
    final seen = <String>{};
    return <String>[widget.url, ...widget.fallbackUrls]
        .map((value) => mediaUri(value, preferHttps: preferHttps))
        .whereType<Uri>()
        .where((uri) => seen.add(uri.toString()))
        .toList();
  }

  Future<Uint8List> _loadNativeWithFallback(
    List<Uri> preferred,
    List<Uri> original,
    SourceId source,
    int maxDimension,
  ) async {
    final attempts = <({Uri uri, Map<String, String> headers})>[
      for (final uri
          in preferred) ...<({Uri uri, Map<String, String> headers})>[
        (uri: uri, headers: mediaRequestHeaders(source)),
        (uri: uri, headers: const <String, String>{}),
      ],
      for (final uri in original)
        if (!preferred.contains(uri))
          (uri: uri, headers: mediaRequestHeaders(source)),
    ];
    Object? lastError;
    for (final attempt in attempts) {
      try {
        return await MixsocialCore.fetchImage(
          attempt.uri.toString(),
          headers: attempt.headers,
          maxDimension: maxDimension,
        );
      } on Object catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? StateError('媒体加载失败');
  }

  @override
  Widget build(BuildContext context) {
    final uris = _candidateUris(preferHttps: true);
    if (uris.isEmpty) {
      return widget.errorBuilder?.call(
            context,
            StateError('无效的媒体地址'),
            StackTrace.current,
          ) ??
          const SizedBox.shrink();
    }
    final nativeBytes = _nativeBytes;
    if (nativeBytes != null) {
      return FutureBuilder<Uint8List>(
        key: ValueKey('${widget.source.id}:${uris.join('|')}'),
        future: nativeBytes,
        builder: (BuildContext context, AsyncSnapshot<Uint8List> snapshot) {
          if (snapshot.hasData) {
            _measure(MemoryImage(snapshot.requireData));
            return Image.memory(
              snapshot.requireData,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              alignment: widget.alignment,
              filterQuality: widget.filterQuality,
              gaplessPlayback: true,
              semanticLabel: widget.semanticLabel,
              frameBuilder: (context, child, frame, synchronous) =>
                  frame != null || synchronous
                  ? child
                  : widget.loadingBuilder?.call(context, child, null) ?? child,
              errorBuilder: (context, error, stackTrace) =>
                  _error(context, error, stackTrace),
            );
          }
          if (snapshot.hasError) {
            _lastError = snapshot.error;
            return _networkFallback(uris);
          }
          return widget.loadingBuilder?.call(
                context,
                SizedBox(width: widget.width, height: widget.height),
                null,
              ) ??
              Semantics(
                label: widget.semanticLabel == null
                    ? '正在加载媒体'
                    : '正在加载${widget.semanticLabel}',
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.45),
                  ),
                  child: Center(
                    child: Icon(
                      Icons.image_outlined,
                      size: 22,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
              );
        },
      );
    }
    return _networkFallback(uris);
  }

  Widget _networkFallback(List<Uri> uris, [int index = 0]) {
    _measure(
      NetworkImage(
        uris[index].toString(),
        headers: mediaRequestHeaders(widget.source),
      ),
    );
    return Image.network(
      key: ValueKey('${uris[index]}:$_retryVersion'),
      uris[index].toString(),
      headers: mediaRequestHeaders(widget.source),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      alignment: widget.alignment,
      filterQuality: widget.filterQuality,
      gaplessPlayback: true,
      semanticLabel: widget.semanticLabel,
      errorBuilder: (context, error, stackTrace) {
        if (index + 1 < uris.length) return _networkFallback(uris, index + 1);
        final nativeError = _lastError;
        return _error(
          context,
          StateError(safeSourceMessage(nativeError ?? error)),
          stackTrace,
        );
      },
      frameBuilder: (context, child, frame, synchronous) =>
          frame != null || synchronous
          ? child
          : widget.loadingBuilder?.call(context, child, null) ?? child,
      loadingBuilder: widget.loadingBuilder == null
          ? null
          : (context, child, progress) => progress == null
                ? child
                : widget.loadingBuilder!(context, child, progress),
    );
  }

  int _retryVersion = 0;

  Widget _error(BuildContext context, Object error, StackTrace? stackTrace) {
    final fallback =
        widget.errorBuilder?.call(
          context,
          error,
          stackTrace ?? StackTrace.current,
        ) ??
        const Center(child: Icon(Icons.broken_image_outlined));
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(child: fallback),
        Positioned(
          right: 0,
          bottom: 0,
          child: IconButton(
            tooltip: '重试加载图片',
            onPressed: () => setState(() {
              _retryVersion++;
              _startLoad(evict: true);
            }),
            icon: const CircleAvatar(
              radius: 14,
              backgroundColor: Colors.black54,
              child: Icon(Icons.refresh, size: 18, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}

class ProgressiveSourceNetworkImage extends StatelessWidget {
  const ProgressiveSourceNetworkImage({
    super.key,
    required this.media,
    required this.source,
    required this.quality,
    this.width,
    this.height,
    this.fit,
    this.alignment = Alignment.center,
    this.errorBuilder,
    this.filterQuality = FilterQuality.high,
    required this.maxDimension,
    this.previewMaxDimension = 960,
    this.semanticLabel,
    this.onImageSize,
  });

  final MediaItem media;
  final SourceId source;
  final MediaImageQuality quality;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final ImageErrorWidgetBuilder? errorBuilder;
  final FilterQuality filterQuality;
  final int maxDimension;
  final int previewMaxDimension;
  final String? semanticLabel;
  final ValueChanged<Size>? onImageSize;

  @override
  Widget build(BuildContext context) {
    final candidates = mediaImageCandidates(media, source, quality);
    if (candidates.isEmpty) {
      return errorBuilder?.call(
            context,
            StateError('无可用的媒体地址'),
            StackTrace.current,
          ) ??
          const SizedBox.shrink();
    }
    final preview = mediaUri(media.previewImageUrl)?.toString();
    final primary = candidates.first;
    if (preview == null || preview == primary) {
      return SourceNetworkImage(
        url: primary,
        fallbackUrls: candidates.skip(1).toList(),
        source: source,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        errorBuilder: errorBuilder,
        filterQuality: filterQuality,
        maxDimension: maxDimension,
        semanticLabel: semanticLabel,
        onImageSize: onImageSize,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        SourceNetworkImage(
          url: preview,
          source: source,
          width: width,
          height: height,
          fit: fit,
          alignment: alignment,
          errorBuilder: errorBuilder,
          maxDimension: previewMaxDimension,
          semanticLabel: semanticLabel,
          onImageSize: onImageSize,
        ),
        SourceNetworkImage(
          url: primary,
          fallbackUrls: candidates.skip(1).toList(),
          source: source,
          width: width,
          height: height,
          fit: fit,
          alignment: alignment,
          loadingBuilder: (_, _, _) => const SizedBox.shrink(),
          errorBuilder: (_, _, _) => const Align(
            alignment: Alignment.bottomRight,
            child: DecoratedBox(
              decoration: BoxDecoration(color: Colors.black54),
              child: Padding(
                padding: EdgeInsets.fromLTRB(6, 6, 48, 6),
                child: Text(
                  '高清暂不可用',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
          ),
          filterQuality: filterQuality,
          maxDimension: maxDimension,
          semanticLabel: semanticLabel,
          onImageSize: onImageSize,
        ),
      ],
    );
  }
}

String _nativeImageKey(SourceId source, int dimension, List<Uri> uris) =>
    '${source.id}:$dimension:${uris.join('|')}';

class _NativeImageRequest {
  _NativeImageRequest({required this.prefetch});

  final bool prefetch;
  late final Future<Uint8List> future;
  Future<Uint8List> Function()? viewerLoader;
}

class _NativeImageCache {
  static const int _maximumBytes = 48 * 1024 * 1024;
  static final LinkedHashMap<String, Uint8List> _values =
      LinkedHashMap<String, Uint8List>();
  static final Map<String, _NativeImageRequest> _pending = {};
  static int _currentBytes = 0;
  static int _generation = 0;

  static Future<Uint8List> load(
    String key,
    Future<Uint8List> Function() loader, {
    bool prefetch = false,
  }) {
    final cached = _values.remove(key);
    if (cached != null) {
      _values[key] = cached;
      return SynchronousFuture<Uint8List>(cached);
    }
    final existing = _pending[key];
    if (existing != null) {
      // A speculative request has a smaller fallback budget. If it fails,
      // all viewers joining it share one complete on-demand attempt.
      if (existing.prefetch && !prefetch) existing.viewerLoader ??= loader;
      return existing.future;
    }
    final generation = _generation;
    final request = _NativeImageRequest(prefetch: prefetch);
    request.future = Future<Uint8List>.sync(loader)
        .onError<Object>((error, stack) {
          final viewerLoader = request.viewerLoader;
          if (viewerLoader != null) return viewerLoader();
          Error.throwWithStackTrace(error, stack);
        })
        .then((value) {
          if (generation == _generation && identical(_pending[key], request)) {
            _put(key, value);
          }
          return value;
        })
        .whenComplete(() {
          if (identical(_pending[key], request)) _pending.remove(key);
        });
    _pending[key] = request;
    return request.future;
  }

  static void clear() {
    _generation++;
    _values.clear();
    _pending.clear();
    _currentBytes = 0;
  }

  static void evict(String key) {
    final value = _values.remove(key);
    if (value != null) _currentBytes -= value.lengthInBytes;
    _pending.remove(key);
  }

  static void _put(String key, Uint8List value) {
    if (value.lengthInBytes > _maximumBytes) return;
    final previous = _values.remove(key);
    if (previous != null) _currentBytes -= previous.lengthInBytes;
    _values[key] = value;
    _currentBytes += value.lengthInBytes;
    while (_currentBytes > _maximumBytes && _values.isNotEmpty) {
      final oldestKey = _values.keys.first;
      final removed = _values.remove(oldestKey)!;
      _currentBytes -= removed.lengthInBytes;
    }
  }
}

/// Counts decoded/native in-memory images only; does not touch sessions or data.
class MediaCacheInfo {
  static int get nativeBytes => _NativeImageCache._currentBytes;
  static int get flutterBytes =>
      PaintingBinding.instance.imageCache.currentSizeBytes;
  static int get nativeEntries => _NativeImageCache._values.length;

  /// Warms Android's encoded image cache using the same key as the viewer.
  static Future<void> prefetchMedia(
    MediaItem media,
    SourceId source, {
    MediaImageQuality quality = MediaImageQuality.original,
    int maxDimension = 4096,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final candidates = mediaImageCandidates(media, source, quality);
    final seen = <String>{};
    final uris = candidates
        .map((url) => mediaUri(url, preferHttps: true))
        .whereType<Uri>()
        .where((uri) => seen.add(uri.toString()))
        .toList();
    if (uris.isEmpty) return;
    final key = _nativeImageKey(source, maxDimension, uris);
    try {
      await _NativeImageCache.load(key, () async {
        Object? lastError;
        for (final uri in uris.take(2)) {
          try {
            return await MixsocialCore.fetchImage(
              uri.toString(),
              headers: mediaRequestHeaders(source),
              maxDimension: maxDimension,
            );
          } on Object catch (error) {
            lastError = error;
          }
        }
        throw lastError ?? StateError('媒体预取失败');
      }, prefetch: true);
    } catch (_) {
      // Prefetch failures are non-fatal; actual view will retry on demand.
    }
  }

  static void clearMemory() {
    _NativeImageCache.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }
}
