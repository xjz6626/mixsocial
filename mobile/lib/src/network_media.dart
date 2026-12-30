import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'models.dart';
import 'source_diagnostics.dart';

enum MediaImageQuality { thumbnail, detail, original }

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
    this.frameBuilder,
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
    _load?.release();
    super.dispose();
  }

  void _startLoad({bool evict = false}) {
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
    final key = '${widget.source.id}:${widget.maxDimension}:${_uris.join('|')}';
    if (!evict && _load?.key == key) return;
    _load?.release();
    if (evict) _NativeImageCache.evict(key);
    _load = _NativeImageCache.acquire(
      key,
      _uris,
      widget.source,
      widget.maxDimension,
    );
  }

  Widget _memoryImage(BuildContext context, Uint8List bytes, double? width) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    int? pixels(double? size) => size != null && size.isFinite && size > 0
        ? (size * ratio).ceil().clamp(1, widget.maxDimension)
        : null;

    return Image.memory(
      bytes,
      width: widget.width,
      height: widget.height,
      cacheWidth: pixels(width),
      cacheHeight: pixels(widget.height),
      fit: widget.fit,
      alignment: widget.alignment,
      filterQuality: widget.filterQuality,
      frameBuilder: widget.frameBuilder,
      gaplessPlayback: true,
      semanticLabel: widget.semanticLabel,
      errorBuilder: _error,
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
        key: ObjectKey(load),
        future: load.bytes,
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
                child: Center(
                  child: Icon(
                    Icons.image_outlined,
                    size: 24,
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
              );
        },
      );
    }
    return _networkFallback(uris);
  }

  Widget _networkFallback(List<Uri> uris, [int index = 0]) => Image.network(
    uris[index].toString(),
    headers: mediaRequestHeaders(widget.source),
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
      return _error(context, StateError(safeSourceMessage(error)), stackTrace);
    },
    loadingBuilder: widget.loadingBuilder,
  );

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
        onTap: () => setState(() => _startLoad(evict: true)),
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
  final String? semanticLabel;

  @override
  State<ProgressiveSourceNetworkImage> createState() =>
      _ProgressiveSourceNetworkImageState();
}

class _ProgressiveSourceNetworkImageState
    extends State<ProgressiveSourceNetworkImage> {
  Key? _decoded;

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
    final progressive =
        preview != null &&
        preview != mediaUri(primary, preferHttps: true)?.toString();
    final fallbackUrls = candidates
        .skip(1)
        .where(
          (url) =>
              !progressive ||
              mediaUri(url, preferHttps: true)?.toString() != preview,
        )
        .toList();
    final key = ValueKey((
      widget.source,
      widget.maxDimension,
      primary,
      fallbackUrls.join('|'),
    ));
    final image = SourceNetworkImage(
      key: key,
      url: primary,
      fallbackUrls: fallbackUrls,
      source: widget.source,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      alignment: widget.alignment,
      loadingBuilder: progressive ? (_, child, _) => child : null,
      frameBuilder: !progressive || _decoded == key
          ? null
          : (context, child, frame, _) {
              if (frame != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted && mounted) {
                    setState(() => _decoded = key);
                  }
                });
              }
              return child;
            },
      errorBuilder: !progressive
          ? widget.errorBuilder
          : (_, _, _) => const Align(
              alignment: Alignment.bottomRight,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54),
                child: Padding(
                  padding: EdgeInsets.all(6),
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
    if (!progressive) return image;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_decoded != key)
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

class _NativeImageLoad {
  _NativeImageLoad(this.key);

  final String key;
  late final Future<Uint8List> bytes;
  int users = 1;
  String? _requestId;

  void release() {
    if (--users != 0) return;
    _NativeImageCache.removePending(this);
    final id = _requestId;
    if (id != null) unawaited(MixsocialCore.cancelImageFetch(id));
  }

  Future<Uint8List> _loadNativeWithFallback(
    List<Uri> uris,
    SourceId source,
    int maxDimension,
  ) async {
    for (final uri in uris) {
      // Retry a socket failure once. Policy errors and timeouts move directly
      // to the next distinct HTTPS candidate.
      for (var attempt = 0; attempt < 2; attempt++) {
        final id = _requestId = MixsocialCore.newImageRequestId();
        try {
          return await MixsocialCore.fetchImage(
            uri.toString(),
            source: source.id,
            requestId: id,
            headers: mediaRequestHeaders(source),
            maxDimension: maxDimension,
          );
        } on Exception catch (error) {
          if (users == 0 ||
              error is PlatformException && error.code == 'CANCELLED') {
            rethrow;
          }
          if (attempt == 0 &&
              error is PlatformException &&
              error.code == 'IMAGE_DOWNLOAD_FAILED') {
            continue;
          }
          if (uri == uris.last) rethrow;
          break;
        } finally {
          _requestId = null;
        }
      }
    }
    throw StateError('无可用的媒体地址');
  }
}

class _NativeImageCache {
  static const int _maximumBytes = 48 * 1024 * 1024;
  static final LinkedHashMap<String, Uint8List> _values =
      LinkedHashMap<String, Uint8List>();
  static final Map<String, _NativeImageLoad> _pending = {};
  static int _currentBytes = 0;

  static _NativeImageLoad acquire(
    String key,
    List<Uri> uris,
    SourceId source,
    int maxDimension,
  ) {
    final pending = _pending[key];
    if (pending != null) {
      pending.users++;
      return pending;
    }
    final load = _NativeImageLoad(key);
    final cached = _values.remove(key);
    if (cached != null) {
      _values[key] = cached;
      load.bytes = SynchronousFuture<Uint8List>(cached);
      return load;
    }
    _pending[key] = load;
    load.bytes = load
        ._loadNativeWithFallback(uris, source, maxDimension)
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

  static void evict(String key) {
    final value = _values.remove(key);
    if (value != null) _currentBytes -= value.lengthInBytes;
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

  static void clearMemory() {
    _NativeImageCache.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }
}
