import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final normalized = uri.removeFragment();
  return preferHttps && normalized.scheme == 'http'
      ? normalized.replace(scheme: 'https')
      : normalized;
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
  MediaImageQuality quality, {
  int? targetWidth,
}) {
  final high = normalizeMediaUrl(media.fullImageUrl);
  final preview = normalizeMediaUrl(media.previewImageUrl);
  final preferPreview =
      quality == MediaImageQuality.thumbnail &&
      (source != SourceId.xhs || targetWidth != null && targetWidth <= 360);
  final values = <String>[
    if (preferPreview) preview,
    if (quality == MediaImageQuality.original && source == SourceId.xhs)
      xhsOriginalImageUrl(high),
    if (quality == MediaImageQuality.original && source == SourceId.zhihu)
      zhihuOriginalImageUrl(high),
    high,
    ...media.imageUrls.map(normalizeMediaUrl),
    if (!preferPreview) preview,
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
    this.frameBuilder,
    this.onImageSize,
    this.fullResolution = false,
    this.filterQuality = FilterQuality.medium,
    this.maxDimension = 1600,
    this.semanticLabel,
    this.fallbackUrls = const <String>[],
  });

  final String url;
  final SourceId source;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final ImageErrorWidgetBuilder? errorBuilder;
  final ImageLoadingBuilder? loadingBuilder;
  final ImageFrameBuilder? frameBuilder;
  final ValueChanged<Size>? onImageSize;
  final bool fullResolution;
  final FilterQuality filterQuality;
  final int maxDimension;
  final String? semanticLabel;
  final List<String> fallbackUrls;

  @override
  State<SourceNetworkImage> createState() => _SourceNetworkImageState();
}

class _SourceNetworkImageState extends State<SourceNetworkImage> {
  _NativeImageLoad? _load;
  late List<Uri> _uris;
  late Future<Uint8List> _bytes;
  int _candidate = 0;
  int _retryVersion = 0;
  ImageStream? _stream;
  late final ImageStreamListener _sizeListener = ImageStreamListener(
    (info, _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      _stream?.removeListener(_sizeListener);
      final stream = _stream;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _stream == stream) widget.onImageSize?.call(size);
      });
    },
    onError: (_, _) => _stream?.removeListener(_sizeListener),
  );

  Image _observe(Image image) {
    if (widget.onImageSize != null) {
      final stream = image.image.resolve(
        createLocalImageConfiguration(context),
      );
      if (stream.key != _stream?.key) {
        _stream?.removeListener(_sizeListener);
        _stream = stream;
        stream.addListener(_sizeListener);
      }
    }
    return image;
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

  @override
  void dispose() {
    _stream?.removeListener(_sizeListener);
    _load?.release();
    super.dispose();
  }

  void _startLoad({bool evict = false}) {
    if (evict && _load != null) {
      _NativeImageCache.evict(widget.source, _uris[_candidate]);
    }
    _uris = <String>[widget.url, ...widget.fallbackUrls]
        .map((value) => mediaUri(value, preferHttps: true))
        .whereType<Uri>()
        .toSet()
        .toList();
    if (_uris.isEmpty ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      _load?.release();
      _load = null;
      return;
    }
    _load?.release();
    _bytes = _tryCandidate(0);
  }

  Future<Uint8List> _tryCandidate(int index) {
    _candidate = index;
    final load = _load = _NativeImageCache.acquire(
      _uris[index],
      widget.source,
      widget.maxDimension,
    );
    if (index == _uris.length - 1 ||
        load.bytes is SynchronousFuture<Uint8List>) {
      return load.bytes;
    }
    return load.bytes.catchError((Object error, StackTrace trace) {
      if (!mounted ||
          _load != load ||
          error is PlatformException && error.code == 'CANCELLED') {
        Error.throwWithStackTrace(error, trace);
      }
      load.release();
      return _tryCandidate(index + 1);
    }, test: (error) => error is Exception);
  }

  Widget _memoryImage(BuildContext context, Uint8List bytes, double? width) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    int? pixels(double? size) => size != null && size.isFinite && size > 0
        ? (size * ratio).ceil().clamp(1, widget.maxDimension)
        : null;

    final memory = MemoryImage(bytes);
    return _observe(
      Image(
        image: widget.fullResolution
            ? _zoomProvider(memory)
            : ResizeImage.resizeIfNeeded(
                pixels(width),
                pixels(widget.height),
                memory,
              ),
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        filterQuality: widget.filterQuality,
        frameBuilder: widget.frameBuilder,
        gaplessPlayback: true,
        semanticLabel: widget.semanticLabel,
        errorBuilder: _error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final uris = _uris;
    if (uris.isEmpty) {
      return widget.errorBuilder?.call(
            context,
            StateError('无效的媒体地址'),
            StackTrace.current,
          ) ??
          const SizedBox.shrink();
    }
    final load = _load;
    if (load != null) {
      return FutureBuilder<Uint8List>(
        key: ObjectKey(_bytes),
        future: _bytes,
        builder: (BuildContext context, AsyncSnapshot<Uint8List> snapshot) {
          if (snapshot.hasData) {
            // Feed covers get tight constraints from StackFit.expand. Decode
            // by width alone there so that BoxFit.cover can crop the original.
            if (widget.width == null &&
                widget.height == null &&
                widget.fit == BoxFit.cover) {
              return LayoutBuilder(
                builder: (context, constraints) => _memoryImage(
                  context,
                  snapshot.requireData,
                  constraints.maxWidth,
                ),
              );
            }
            return _memoryImage(context, snapshot.requireData, widget.width);
          }
          if (snapshot.hasError) {
            return _error(context, snapshot.error!, snapshot.stackTrace);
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

  // Keep the native zoom budget, including for animated originals that
  // bypass Android bitmap normalization. Preserve the intrinsic aspect ratio.
  ImageProvider _zoomProvider(ImageProvider provider) => ResizeImage(
    provider,
    width: widget.maxDimension,
    height: widget.maxDimension,
    policy: ResizeImagePolicy.fit,
  );

  Widget _networkFallback(List<Uri> uris, [int index = 0]) {
    final network = NetworkImage(
      uris[index].toString(),
      headers: mediaRequestHeaders(widget.source),
    );
    return _observe(
      Image(
        key: ValueKey('${uris[index]}:$_retryVersion'),
        image: widget.fullResolution ? _zoomProvider(network) : network,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        alignment: widget.alignment,
        filterQuality: widget.filterQuality,
        frameBuilder: widget.frameBuilder,
        gaplessPlayback: true,
        semanticLabel: widget.semanticLabel,
        errorBuilder: (context, error, stackTrace) {
          if (index + 1 < uris.length) return _networkFallback(uris, index + 1);
          return _error(
            context,
            StateError(safeSourceMessage(error)),
            stackTrace,
          );
        },
        loadingBuilder: widget.loadingBuilder,
      ),
    );
  }

  Widget _error(BuildContext context, Object error, StackTrace? stackTrace) {
    final fallback =
        widget.errorBuilder?.call(
          context,
          error,
          stackTrace ?? StackTrace.current,
        ) ??
        const Center(child: Icon(Icons.broken_image_outlined));
    return Semantics(
      button: true,
      label: '媒体加载失败，点按重试',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          _retryVersion++;
          _startLoad(evict: true);
        }),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            fallback,
            Positioned(
              right: 5,
              bottom: 5,
              child: Tooltip(
                message: safeSourceMessage(error),
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.refresh, size: 15, color: Colors.white),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ProgressiveSourceNetworkImage extends StatefulWidget {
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
    this.onImageSize,
    this.semanticLabel,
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
  final ValueChanged<Size>? onImageSize;
  final String? semanticLabel;

  @override
  State<ProgressiveSourceNetworkImage> createState() =>
      _ProgressiveSourceNetworkImageState();
}

class _ProgressiveSourceNetworkImageState
    extends State<ProgressiveSourceNetworkImage> {
  Key? _decoded;
  Key? _previewKey;
  Uint8List? _cachedPreview;

  @override
  Widget build(BuildContext context) {
    final candidates = mediaImageCandidates(
      widget.media,
      widget.source,
      widget.quality,
    );
    if (candidates.isEmpty) {
      return widget.errorBuilder?.call(
            context,
            StateError('无可用的媒体地址'),
            StackTrace.current,
          ) ??
          const SizedBox.shrink();
    }
    final preview = mediaUri(
      widget.media.previewImageUrl,
      preferHttps: true,
    )?.toString();
    final primary = candidates.first;
    final key = ValueKey((
      widget.source,
      widget.maxDimension,
      candidates.join('|'),
    ));
    final fullscreen = widget.quality == MediaImageQuality.original;
    final primaryUri = mediaUri(primary, preferHttps: true);
    if (_previewKey != key) {
      _previewKey = key;
      _decoded = null;
      _cachedPreview = null;
      if (fullscreen) {
        for (final url in candidates) {
          final uri = mediaUri(url, preferHttps: true);
          if (uri == null) continue;
          final cached = _NativeImageCache.peek(widget.source, uri);
          if (cached == null) continue;
          if (uri != primaryUri || cached.dimension < widget.maxDimension) {
            _cachedPreview = cached.bytes;
          } else {
            _decoded = key;
          }
          break;
        }
      }
    }
    final separatePreview =
        preview != null && preview != primaryUri?.toString();
    final progressive =
        _decoded != key && (separatePreview || _cachedPreview != null);
    final fallbackUrls = candidates
        .skip(1)
        .where(
          (url) =>
              !separatePreview ||
              mediaUri(url, preferHttps: true)?.toString() != preview,
        )
        .toList();
    final image = SourceNetworkImage(
      key: key,
      url: primary,
      fullResolution: fullscreen,
      onImageSize: widget.onImageSize,
      fallbackUrls: fallbackUrls,
      source: widget.source,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      alignment: widget.alignment,
      loadingBuilder: progressive ? (_, child, _) => child : null,
      frameBuilder: !progressive
          ? null
          : (context, child, frame, _) {
              if (frame == null) return const SizedBox.expand();
              return TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: const Duration(milliseconds: 150),
                onEnd: () {
                  if (mounted && _previewKey == key) {
                    setState(() {
                      _decoded = key;
                      _cachedPreview = null;
                    });
                  }
                },
                builder: (_, opacity, child) =>
                    Opacity(opacity: opacity, child: child),
                child: child,
              );
            },
      errorBuilder: !progressive
          ? widget.errorBuilder
          : (_, _, _) => const Align(
              alignment: Alignment.bottomRight,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(6, 6, 32, 6),
                  child: Text(
                    '高清加载失败，点按重试',
                    style: TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
              ),
            ),
      filterQuality: widget.filterQuality,
      maxDimension: widget.maxDimension,
      semanticLabel: widget.semanticLabel,
    );
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_cachedPreview != null)
          Image.memory(
            _cachedPreview!,
            fit: widget.fit,
            alignment: widget.alignment,
            errorBuilder: widget.errorBuilder,
          )
        else if (progressive && preview != null)
          SourceNetworkImage(
            url: preview,
            source: widget.source,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            alignment: widget.alignment,
            errorBuilder: widget.errorBuilder,
            maxDimension: widget.previewMaxDimension,
            semanticLabel: widget.semanticLabel,
          ),
        image,
      ],
    );
  }
}

typedef _Variant = ({String url, int dimension});
typedef _CachedImage = ({Uint8List bytes, int dimension});

class _NativeImageLoad {
  _NativeImageLoad(this.key);

  final _Variant key;
  late final Future<Uint8List> bytes;
  int users = 1;
  String? _requestId;

  void release() {
    if (--users != 0) return;
    _NativeImageCache.removePending(this);
    final id = _requestId;
    if (id != null) unawaited(MixsocialCore.cancelImageFetch(id));
  }

  Future<Uint8List> fetch(Uri uri, SourceId source) async {
    for (var attempt = 0; ; attempt++) {
      final id = _requestId = MixsocialCore.newImageRequestId();
      try {
        return await MixsocialCore.fetchImage(
          uri.toString(),
          source: source.id,
          requestId: id,
          headers: mediaRequestHeaders(source),
          maxDimension: key.dimension,
        );
      } on PlatformException catch (error) {
        if (users == 0 ||
            attempt > 0 ||
            error.code != 'IMAGE_DOWNLOAD_FAILED') {
          rethrow;
        }
      } finally {
        _requestId = null;
      }
    }
  }
}

class _NativeImageCache {
  static const int _maximumBytes = 48 * 1024 * 1024;
  static final _values = <String, _CachedImage>{};
  static final Map<_Variant, _NativeImageLoad> _pending = {};
  static int _currentBytes = 0;

  static String _url(SourceId source, Uri uri) => '${source.id}:$uri';
  static _CachedImage? peek(SourceId source, Uri uri) =>
      _values[_url(source, uri)];

  static _NativeImageLoad acquire(Uri uri, SourceId source, int maxDimension) {
    final url = _url(source, uri);
    final key = (url: url, dimension: maxDimension.clamp(256, 16384));
    final cached = _values[url];
    if (cached != null && cached.dimension >= key.dimension) {
      _values.remove(url);
      _values[url] = cached;
      return _NativeImageLoad(key)..bytes = SynchronousFuture(cached.bytes);
    }
    for (final pending in _pending.values) {
      if (pending.key.url == url && pending.key.dimension >= key.dimension) {
        pending.users++;
        return pending;
      }
    }
    final load = _pending[key] = _NativeImageLoad(key);
    load.bytes = load
        .fetch(uri, source)
        .then((value) {
          if (_pending[key] == load) _put(key, value);
          return value;
        })
        .whenComplete(() => removePending(load));
    return load;
  }

  static void removePending(_NativeImageLoad load) {
    if (_pending[load.key] == load) _pending.remove(load.key);
  }

  static void clear() {
    _values.clear();
    _pending.clear();
    _currentBytes = 0;
  }

  static void evict(SourceId source, Uri uri) => _remove(_url(source, uri));

  static void _remove(String url) {
    final value = _values.remove(url);
    if (value != null) _currentBytes -= value.bytes.lengthInBytes;
  }

  static void _put(_Variant key, Uint8List value) {
    if (value.lengthInBytes > _maximumBytes ||
        (_values[key.url]?.dimension ?? 0) >= key.dimension) {
      return;
    }
    _remove(key.url);
    _values[key.url] = (bytes: value, dimension: key.dimension);
    _currentBytes += value.lengthInBytes;
    while (_currentBytes > _maximumBytes) {
      _remove(_values.keys.first);
    }
  }
}

class MediaCacheInfo {
  static Future<({int bytes, int fileCount})> diskStats() =>
      MixsocialCore.cacheStats();
  static Future<void> clearDiskCache() => MixsocialCore.clearDiskCache();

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
    for (final uri in uris.take(2)) {
      final load = _NativeImageCache.acquire(uri, source, maxDimension);
      try {
        await load.bytes;
        return;
      } catch (_) {
        // Prefetch failures are non-fatal; actual view will retry on demand.
      } finally {
        load.release();
      }
    }
  }

  static void clearMemory() {
    _NativeImageCache.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }
}
