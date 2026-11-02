import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'media_tools.dart';
import 'models.dart';
import 'network_media.dart';

/// All entry points use the same transparent route so dragging an image down
/// reveals the reading position underneath it.
Future<void> openMediaPreview(
  BuildContext context, {
  required SourceId source,
  required MediaItem media,
  List<MediaItem> images = const [],
}) => Navigator.of(context).push<void>(
  PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 180),
    reverseTransitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (_, _, _) =>
        MediaPreviewScreen(source: source, media: media, mediaItems: images),
    transitionsBuilder: (_, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  ),
);

class MediaPreviewScreen extends StatefulWidget {
  const MediaPreviewScreen({
    super.key,
    required this.source,
    required this.media,
    this.mediaItems = const [],
    this.initialIndex,
  });

  final SourceId source;
  final MediaItem media;
  final List<MediaItem> mediaItems;
  final int? initialIndex;

  @override
  State<MediaPreviewScreen> createState() => _MediaPreviewScreenState();
}

class _MediaPreviewScreenState extends State<MediaPreviewScreen>
    with SingleTickerProviderStateMixin {
  late final List<MediaItem> _images;
  late final PageController _pages;
  final ScrollController _thumbnails = ScrollController();
  final Map<int, GlobalKey<_ZoomableImageState>> _imageKeys = {};
  late final AnimationController _settle;
  double _settleFrom = 0;
  double _drag = 0;
  late int _index;
  bool _busy = false;
  bool _zoomed = false;
  bool _chromeVisible = true;
  Timer? _prefetchTimer;
  int _prefetchVersion = 0;
  bool _prefetching = false;

  @override
  void initState() {
    super.initState();
    final seen = <String>{};
    _images = widget.mediaItems
        .where((item) => item.kind == 'image')
        .where((item) => seen.add(normalizeMediaUrl(item.fullImageUrl)))
        .toList();
    var selected = _images.indexWhere(
      (item) =>
          normalizeMediaUrl(item.fullImageUrl) ==
          normalizeMediaUrl(widget.media.fullImageUrl),
    );
    // A nested reply/HTML image may be absent from an older parent's gallery.
    // Always keep the image the user actually tapped reachable.
    if (selected < 0) {
      _images.add(widget.media);
      selected = _images.length - 1;
    }
    final requested = widget.initialIndex;
    _index =
        requested != null &&
            requested >= 0 &&
            requested < _images.length &&
            _images[requested].fullImageUrl == widget.media.fullImageUrl
        ? requested
        : selected;
    _pages = PageController(initialPage: _index);
    _settle =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 180),
        )..addListener(() {
          setState(
            () => _drag =
                _settleFrom *
                (1 - Curves.easeOutCubic.transform(_settle.value)),
          );
        });
    _schedulePrefetch();
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealThumbnail());
  }

  @override
  void dispose() {
    _prefetchVersion++;
    _prefetchTimer?.cancel();
    _settle.dispose();
    _pages.dispose();
    _thumbnails.dispose();
    super.dispose();
  }

  void _schedulePrefetch() {
    final version = ++_prefetchVersion;
    _prefetchTimer?.cancel();
    // Let the selected image start first. Rapid flings do not enqueue every
    // crossed page; at most one speculative download is running at a time.
    _prefetchTimer = Timer(const Duration(milliseconds: 240), () async {
      if (!mounted || _prefetching) return;
      _prefetching = true;
      try {
        for (final index in [_index + 1, _index - 1]) {
          if (!mounted || version != _prefetchVersion) break;
          if (index < 0 || index >= _images.length) continue;
          await MediaCacheInfo.prefetchMedia(
            _images[index],
            widget.source,
            maxDimension: galleryDecodeDimension(_images[index]),
          );
        }
      } finally {
        _prefetching = false;
        if (mounted && version != _prefetchVersion) _schedulePrefetch();
      }
    });
  }

  void _revealThumbnail() {
    if (!mounted || !_thumbnails.hasClients) return;
    final position = _thumbnails.position;
    _thumbnails.animateTo(
      (_index * 60 - position.viewportDimension / 2 + 26).clamp(
        0,
        position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  void _pageChanged(int index) {
    _imageKeys[_index]?.currentState?.reset(animate: false);
    _settle.stop();
    setState(() {
      _index = index;
      _zoomed = false;
      _drag = 0;
    });
    _schedulePrefetch();
    _revealThumbnail();
  }

  void _dragImage(double distance) {
    _settle.stop();
    setState(() => _drag = math.max(0, distance));
  }

  void _finishDrag(double velocity) {
    if (_drag > 110 || (_drag > 32 && velocity > 850)) {
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
        return;
      }
    }
    _settleFrom = _drag;
    _settle.forward(from: 0);
  }

  Future<void> _action(bool save) async {
    if (_busy) return;
    final media = _images[_index];
    setState(() => _busy = true);
    try {
      await MediaTools.image(media, widget.source, save: save);
      if (mounted && save) _message('图片已保存');
    } on PlatformException catch (error) {
      if (error.code != 'cancelled') _message(error.message ?? '图片操作失败，请重试');
    } catch (_) {
      _message('图片操作失败，请检查网络后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String value) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(value)));
    }
  }

  Future<void> _showActions() async {
    if (_busy) return;
    unawaited(HapticFeedback.selectionClick());
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('保存图片'),
              onTap: () => Navigator.pop(context, 'save'),
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: const Text('分享图片'),
              onTap: () => Navigator.pop(context, 'share'),
            ),
            ListTile(
              leading: const Icon(Icons.fit_screen_rounded),
              title: const Text('复原缩放'),
              onTap: () => Navigator.pop(context, 'reset'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'reset') {
      _imageKeys[_index]?.currentState?.reset();
    } else {
      await _action(action == 'save');
    }
  }

  Widget _chrome(Widget child) => IgnorePointer(
    ignoring: !_chromeVisible || _drag > 0,
    child: AnimatedOpacity(
      opacity: _chromeVisible && _drag == 0 ? 1 : 0,
      duration: const Duration(milliseconds: 160),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final progress = (_drag / 320).clamp(0.0, 1.0);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: Colors.black.withValues(alpha: 1 - progress * .8),
            ),
            Transform.translate(
              offset: Offset(0, _drag),
              child: Transform.scale(
                scale: 1 - progress * .15,
                child: SafeArea(
                  child: PageView.builder(
                    controller: _pages,
                    physics: _zoomed || _drag > 0
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    onPageChanged: _pageChanged,
                    itemCount: _images.length,
                    itemBuilder: (_, index) => _ZoomableImage(
                      key: _imageKeys.putIfAbsent(index, () => GlobalKey()),
                      media: _images[index],
                      source: widget.source,
                      onTap: () =>
                          setState(() => _chromeVisible = !_chromeVisible),
                      onLongPress: _showActions,
                      onZoom: (value) {
                        if (index == _index && value != _zoomed) {
                          setState(() => _zoomed = value);
                        }
                      },
                      onDismissDrag: _dragImage,
                      onDismissEnd: _finishDrag,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: _chrome(
                Material(
                  color: Colors.black54,
                  child: SafeArea(
                    bottom: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconTheme(
                          data: const IconThemeData(color: Colors.white),
                          child: Row(
                            children: [
                              IconButton(
                                tooltip: '关闭图片',
                                onPressed: () =>
                                    Navigator.of(context).maybePop(),
                                icon: const Icon(Icons.close),
                              ),
                              Expanded(
                                child: Text(
                                  _images.length > 1
                                      ? '${_index + 1}/${_images.length}'
                                      : '查看图片',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 18,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: '复原图片',
                                onPressed: () =>
                                    _imageKeys[_index]?.currentState?.reset(),
                                icon: const Icon(Icons.fit_screen_rounded),
                              ),
                              IconButton(
                                tooltip: '保存图片',
                                onPressed: _busy ? null : () => _action(true),
                                icon: const Icon(Icons.download_outlined),
                              ),
                              IconButton(
                                tooltip: '分享图片',
                                onPressed: _busy ? null : () => _action(false),
                                icon: const Icon(Icons.share_outlined),
                              ),
                            ],
                          ),
                        ),
                        if (_busy) const LinearProgressIndicator(minHeight: 2),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (_images.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _chrome(
                  Material(
                    color: Colors.black54,
                    child: SafeArea(
                      top: false,
                      child: SizedBox(
                        height: 76,
                        child: ListView.separated(
                          controller: _thumbnails,
                          padding: const EdgeInsets.all(10),
                          scrollDirection: Axis.horizontal,
                          itemCount: _images.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (_, index) => Semantics(
                            button: true,
                            selected: index == _index,
                            label: '查看第 ${index + 1} 张图片',
                            child: InkWell(
                              key: ValueKey('media-preview-thumb-$index'),
                              onTap: () {
                                _imageKeys[_index]?.currentState?.reset(
                                  animate: false,
                                );
                                _pages.jumpToPage(index);
                              },
                              child: Container(
                                width: 52,
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: index == _index
                                        ? Colors.white
                                        : Colors.white24,
                                    width: 2,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: SourceNetworkImage(
                                    url: _images[index].previewImageUrl,
                                    source: widget.source,
                                    fit: BoxFit.cover,
                                    maxDimension: 256,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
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

/// One scale recognizer owns zoom/pan/dismiss. At base scale it yields a
/// horizontal drag to PageView; there is no competing InteractiveViewer pan.
class _GalleryScaleRecognizer extends ScaleGestureRecognizer {
  bool Function() canPage = () => true;
  Offset? _origin;
  Offset? singleOrigin;
  bool _decided = false;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent) {
      if (pointerCount == 0) {
        _origin = event.position;
        singleOrigin = event.localPosition;
        _decided = false;
      } else {
        singleOrigin = null;
        _decided = true;
      }
    } else if (event is PointerMoveEvent && !_decided && _origin != null) {
      final delta = event.position - _origin!;
      if (delta.distance > computePanSlop(event.kind, gestureSettings)) {
        _decided = true;
        if (pointerCount == 1 && canPage() && delta.dx.abs() > delta.dy.abs()) {
          resolve(GestureDisposition.rejected);
          return;
        }
      }
    }
    super.handleEvent(event);
  }
}

class _ZoomableImage extends StatefulWidget {
  const _ZoomableImage({
    super.key,
    required this.media,
    required this.source,
    required this.onTap,
    required this.onLongPress,
    required this.onZoom,
    required this.onDismissDrag,
    required this.onDismissEnd,
  });
  final MediaItem media;
  final SourceId source;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<bool> onZoom;
  final ValueChanged<double> onDismissDrag;
  final ValueChanged<double> onDismissEnd;
  @override
  State<_ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<_ZoomableImage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation;
  Animation<Matrix4>? _matrixAnimation;
  Matrix4 _matrix = Matrix4.identity();
  Size _viewport = Size.zero;
  Size? _decodedSize;
  Offset _tap = Offset.zero;
  Offset _sceneFocal = Offset.zero;
  Offset _startFocal = Offset.zero;
  double _startScale = 1;
  bool _canDismiss = false;
  bool _dismissing = false;
  bool _hadMultiplePointers = false;

  double get _scale => _matrix.getMaxScaleOnAxis();
  Size get _sourceSize => widget.media.width > 0 && widget.media.height > 0
      ? Size(widget.media.width.toDouble(), widget.media.height.toDouble())
      : _decodedSize ?? _viewport;
  bool get _isLong =>
      _sourceSize.width > 0 && _sourceSize.height / _sourceSize.width >= 2.35;
  double get _contentHeight => _isLong
      ? math.max(
          _viewport.height,
          _viewport.width * _sourceSize.height / _sourceSize.width,
        )
      : _viewport.height;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() => _setMatrix(_matrixAnimation!.value));
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  void _setMatrix(Matrix4 value) {
    final wasZoomed = _scale > 1.02;
    setState(() => _matrix = value);
    if (wasZoomed != (_scale > 1.02)) widget.onZoom(_scale > 1.02);
  }

  Matrix4 _clamped(double scale, Offset offset) =>
      Matrix4.diagonal3Values(scale, scale, 1)..setTranslationRaw(
        offset.dx.clamp(math.min(0, _viewport.width * (1 - scale)), 0),
        offset.dy.clamp(
          math.min(0, _viewport.height - _contentHeight * scale),
          0,
        ),
        0,
      );

  void _animateTo(Matrix4 target) {
    _animation.stop();
    _matrixAnimation = Matrix4Tween(
      begin: _matrix.clone(),
      end: target,
    ).animate(CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic));
    _animation.forward(from: 0);
  }

  void reset({bool animate = true}) {
    if (animate) {
      _animateTo(Matrix4.identity());
    } else {
      _animation.stop();
      _setMatrix(Matrix4.identity());
    }
  }

  Offset _toScene(Offset point) => Offset(
    (point.dx - _matrix.storage[12]) / _scale,
    (point.dy - _matrix.storage[13]) / _scale,
  );

  void _doubleTap() {
    if (_scale > 1.02) {
      // Preserve the current long-image reading position when zooming out.
      final scene = _toScene(_tap);
      _animateTo(_clamped(1, _tap - scene));
    } else {
      _animateTo(_clamped(2.5, _tap - _toScene(_tap) * 2.5));
    }
  }

  void _start(ScaleStartDetails details, Offset? origin) {
    _animation.stop();
    _startScale = _scale;
    _startFocal = origin ?? details.localFocalPoint;
    _sceneFocal = _toScene(_startFocal);
    _hadMultiplePointers = details.pointerCount > 1;
    _canDismiss = _scale <= 1.02 && _matrix.storage[13] >= -.5;
    _dismissing = false;
  }

  void _update(ScaleUpdateDetails details) {
    _hadMultiplePointers |= details.pointerCount > 1;
    final delta = details.localFocalPoint - _startFocal;
    if (!_hadMultiplePointers && _canDismiss && (_dismissing || delta.dy > 0)) {
      _dismissing = true;
      widget.onDismissDrag(delta.dy * .85);
      return;
    }
    if (_dismissing) {
      _dismissing = false;
      widget.onDismissDrag(0);
    }
    final scale = (_startScale * details.scale).clamp(1.0, 8.0);
    _setMatrix(_clamped(scale, details.localFocalPoint - _sceneFocal * scale));
  }

  void _end(ScaleEndDetails details) {
    if (_dismissing) {
      widget.onDismissEnd(details.velocity.pixelsPerSecond.dy);
      _dismissing = false;
    } else if (_scale <= 1.02 && _scale != 1) {
      _animateTo(_clamped(1, Offset(0, _matrix.storage[13])));
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = constraints.biggest;
      if (_viewport != viewport) {
        _viewport = viewport;
        _matrix = _clamped(
          _scale,
          Offset(_matrix.storage[12], _matrix.storage[13]),
        );
      }
      return Semantics(
        label: '帖子图片，可双击或双指缩放，左右翻图，下拉关闭，长按保存或分享',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onDoubleTapDown: (details) => _tap = details.localPosition,
          onDoubleTap: _doubleTap,
          child: RawGestureDetector(
            key: const Key('media-preview-gesture-area'),
            behavior: HitTestBehavior.opaque,
            gestures: {
              _GalleryScaleRecognizer:
                  GestureRecognizerFactoryWithHandlers<_GalleryScaleRecognizer>(
                    _GalleryScaleRecognizer.new,
                    (recognizer) => recognizer
                      ..canPage = (() => _scale <= 1.02)
                      ..onStart = ((details) =>
                          _start(details, recognizer.singleOrigin))
                      ..onUpdate = _update
                      ..onEnd = _end,
                  ),
            },
            child: ClipRect(
              child: Transform(
                key: const Key('media-preview-transform'),
                transform: _matrix,
                alignment: Alignment.topLeft,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  maxHeight: _contentHeight,
                  child: SizedBox(
                    width: viewport.width,
                    height: _contentHeight,
                    child: ProgressiveSourceNetworkImage(
                      media: widget.media,
                      source: widget.source,
                      quality: MediaImageQuality.original,
                      fit: _isLong ? BoxFit.fitWidth : BoxFit.contain,
                      alignment: _isLong
                          ? Alignment.topCenter
                          : Alignment.center,
                      maxDimension: galleryDecodeDimension(
                        widget.media,
                        decodedSize: _decodedSize,
                      ),
                      previewMaxDimension: 1280,
                      onImageSize: (size) {
                        if (mounted && _decodedSize != size) {
                          setState(() => _decodedSize = size);
                        }
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
