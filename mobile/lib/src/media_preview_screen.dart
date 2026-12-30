import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import 'media_tools.dart';
import 'models.dart';
import 'network_media.dart';

Object mediaHeroTag(SourceId source, MediaItem media) => (source, media);

/// All entry points use the same transparent route so dragging an image down
/// reveals the reading position underneath it.
Future<void> openMediaPreview(
  BuildContext context, {
  required SourceId source,
  required MediaItem media,
  List<MediaItem> images = const [],
  int? initialIndex,
}) => Navigator.of(context).push<void>(
  PageRouteBuilder<void>(
    opaque: false,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 220),
    reverseTransitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (_, _, _) => MediaPreviewScreen(
      source: source,
      media: media,
      mediaItems: images,
      initialIndex: initialIndex,
    ),
    transitionsBuilder: (_, animation, _, child) => FadeTransition(
      opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
      child: child,
    ),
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
    with TickerProviderStateMixin {
  late final AnimationController _zoom =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 220),
      )..addListener(() {
        _transforms[_index].value = _tween.transform(
          Curves.easeOutCubic.transform(_zoom.value),
        );
      });
  late Matrix4Tween _tween;
  late final _drag = AnimationController.unbounded(vsync: this)
    ..addListener(() {
      if (mounted) _syncLock();
    });
  late final List<ScrollController> _scrolls;
  final _sizes = <int, Size>{};
  final _pointers = <int>{};
  bool _locked = false;
  bool _chrome = true;
  Offset _tap = Offset.zero;
  int? _dragPointer;
  Offset? _origin;
  VelocityTracker? _velocity;
  late final List<MediaItem> _images;
  late final PageController _pages;
  late final List<TransformationController> _transforms;
  late int _index;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final seen = <String>{};
    _images = widget.mediaItems
        .where((item) => item.kind != 'video')
        .where((item) {
          final normalized = normalizeMediaUrl(item.fullImageUrl);
          return normalized.isEmpty || seen.add(normalized);
        })
        .toList();
    var selected = _images.contains(widget.media)
        ? _images.indexOf(widget.media)
        : _images.indexWhere(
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
            normalizeMediaUrl(_images[requested].fullImageUrl) ==
                normalizeMediaUrl(widget.media.fullImageUrl)
        ? requested
        : selected;
    _pages = PageController(initialPage: _index);
    _scrolls = List.generate(_images.length, (_) => ScrollController());
    _transforms = List.generate(
      _images.length,
      (_) => TransformationController(),
    );
    for (var index = 0; index < _transforms.length; index++) {
      _transforms[index].addListener(() {
        if (!mounted || index != _index) return;
        _syncLock();
      });
    }
  }

  @override
  void dispose() {
    _drag.dispose();
    _zoom.dispose();
    _pages.dispose();
    for (final scroll in _scrolls) {
      scroll.dispose();
    }
    for (final transform in _transforms) {
      transform.dispose();
    }
    super.dispose();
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
      _reset();
    } else {
      await _action(action == 'save');
    }
  }

  TransformationController get _transform => _transforms[_index];
  bool get _zoomed => _transform.value.getMaxScaleOnAxis() > 1.01;

  void _syncLock() {
    final lock =
        _zoomed ||
        _pointers.length >= 2 ||
        _drag.value != 0 ||
        (_locked && _pointers.isNotEmpty);
    if (_locked != lock) setState(() => _locked = lock);
  }

  void _animateZoom(Offset anchor, double scale) {
    final target = scale <= 1
        ? Matrix4.identity()
        : () {
            final viewport = MediaQuery.sizeOf(context);
            final scene = _transform.toScene(anchor);
            final tx = (anchor.dx - scale * scene.dx).clamp(
              viewport.width * (1 - scale),
              0.0,
            );
            final ty = (anchor.dy - scale * scene.dy).clamp(
              viewport.height * (1 - scale),
              0.0,
            );
            return Matrix4.identity()
              ..translateByDouble(tx, ty, 0, 1)
              ..scaleByDouble(scale, scale, 1, 1);
          }();
    _tween = Matrix4Tween(begin: _transform.value, end: target);
    _zoom.forward(from: 0);
  }

  void _reset() {
    _animateZoom(Offset.zero, 1);
    final scroll = _scrolls[_index];
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void _abortDrag() {
    _dragPointer = null;
    _origin = null;
    _velocity = null;
    if (_drag.value != 0) _drag.value = 0;
    _syncLock();
  }

  void _pointerDown(PointerDownEvent event) {
    _zoom.stop();
    _pointers.add(event.pointer);
    if (_pointers.length >= 2) {
      _abortDrag();
      return;
    }
    _syncLock();
    final scroll = _scrolls[_index];
    if (_zoomed ||
        _dragPointer != null ||
        scroll.hasClients && scroll.offset > 0) {
      _abortDrag();
      return;
    }
    _drag.stop();
    _dragPointer = event.pointer;
    _origin = event.position - Offset(0, _drag.value);
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _dragPointer) return;
    final origin = _origin;
    if (origin == null || _zoomed || _pointers.length >= 2) return;
    final scroll = _scrolls[_index];
    final long = scroll.hasClients;
    if (long && scroll.offset > 0) {
      _abortDrag();
      return;
    }
    _velocity!.addPosition(event.timeStamp, event.position);
    final delta = event.position - origin;
    if (_drag.value == 0) {
      if (long && delta.dy < 0) {
        _abortDrag();
        return;
      }
      if (delta.distance < kTouchSlop) return;
      if (delta.dx.abs() >= delta.dy.abs()) {
        _abortDrag();
        return;
      }
    }
    _drag.value = long && delta.dy < 0 ? 0 : delta.dy;
  }

  void _pointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (event.pointer != _dragPointer) {
      _syncLock();
      return;
    }
    final origin = _origin;
    final velocity = _velocity;
    _dragPointer = null;
    _origin = null;
    _velocity = null;
    _syncLock();
    if (origin == null || _drag.value == 0) return;
    final speed = velocity!.getVelocity().pixelsPerSecond.dy;
    final height = MediaQuery.sizeOf(context).height;
    if (event is PointerUpEvent &&
        (_drag.value.abs() > height * .22 || speed * _drag.value.sign > 900) &&
        Navigator.canPop(context)) {
      Navigator.pop(context);
      return;
    }
    _drag.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 340, damping: 36),
        _drag.value,
        0,
        0,
        snapToEnd: true,
      ),
    );
  }

  Size _imageSize(int index, Size viewport) {
    final media = _images[index];
    if (media.width > 0 && media.height > 0) {
      return Size(media.width.toDouble(), media.height.toDouble());
    }
    return _sizes[index] ?? viewport;
  }

  Widget _page(BuildContext context, int index) => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = constraints.biggest;
      final media = _images[index];
      final source = _imageSize(index, viewport);
      final height = viewport.width / source.aspectRatio;
      final long = height > 1.5 * viewport.height;
      final image = HeroMode(
        enabled: index == _index,
        child: Hero(
          tag: mediaHeroTag(widget.source, media),
          child: ProgressiveSourceNetworkImage(
            media: media,
            source: widget.source,
            quality: MediaImageQuality.original,
            fit: long ? BoxFit.fitWidth : BoxFit.contain,
            alignment: long ? Alignment.topCenter : Alignment.center,
            maxDimension: galleryDecodeDimension(
              media,
              decodedSize: _sizes[index],
            ),
            previewMaxDimension: 1280,
            onImageSize: _sizes.containsKey(index)
                ? null
                : (size) {
                    if (mounted && !_sizes.containsKey(index)) {
                      setState(() => _sizes[index] = size);
                    }
                  },
            semanticLabel: '帖子图片，可双指缩放和拖动，长按保存或分享',
            errorBuilder: (_, _, _) => const Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: Colors.white54,
                size: 54,
              ),
            ),
          ),
        ),
      );
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: _showActions,
        onTap: () => setState(() => _chrome = !_chrome),
        onDoubleTapDown: (details) => _tap = details.localPosition,
        onDoubleTap: () => _animateZoom(_tap, _zoomed ? 1 : 2.75),
        child: InteractiveViewer(
          key: ValueKey<String>('media-preview-$index'),
          transformationController: _transforms[index],
          constrained: false,
          minScale: 1,
          maxScale: 8,
          trackpadScrollCausesScale: true,
          child: SizedBox.fromSize(
            size: viewport,
            child: long
                ? SingleChildScrollView(
                    key: PageStorageKey('media-long-$index'),
                    controller: _scrolls[index],
                    physics: _locked
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    child: SizedBox(
                      width: viewport.width,
                      height: height,
                      child: image,
                    ),
                  )
                : image,
          ),
        ),
      );
    },
  );

  Widget _bar({required bool top, required List<Widget> children}) {
    final visible = _chrome && _drag.value == 0;
    return Align(
      alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          key: Key(top ? 'media-top-bar' : 'media-bottom-bar'),
          opacity: visible ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: top ? Alignment.topCenter : Alignment.bottomCenter,
                end: top ? Alignment.bottomCenter : Alignment.topCenter,
                colors: const [Colors.black87, Colors.transparent],
              ),
            ),
            child: SafeArea(
              top: top,
              bottom: !top,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _originalSize() {
    final viewport = MediaQuery.sizeOf(context);
    final size = _sizes[_index] ?? _imageSize(_index, viewport);
    final height = viewport.width / size.aspectRatio;
    final width = height > viewport.height * 1.5
        ? viewport.width
        : applyBoxFit(BoxFit.contain, size, viewport).destination.width;
    final scale = size.width / (width * MediaQuery.devicePixelRatioOf(context));
    _animateZoom(viewport.center(Offset.zero), scale.clamp(1.0, 8.0));
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: Scaffold(
      backgroundColor: Colors.transparent,
      body: IconTheme(
        data: const IconThemeData(color: Colors.white),
        child: AnimatedBuilder(
          animation: _drag,
          builder: (context, child) {
            final progress =
                (_drag.value.abs() / MediaQuery.sizeOf(context).height).clamp(
                  0.0,
                  1.0,
                );
            return ColoredBox(
              color: Colors.black.withValues(alpha: 1 - progress),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Transform.translate(
                    offset: Offset(0, _drag.value),
                    child: Transform.scale(
                      scale: 1 - progress * .22,
                      child: child,
                    ),
                  ),
                  _bar(
                    top: true,
                    children: [
                      const Tooltip(
                        message: '关闭图片',
                        child: BackButton(color: Colors.white),
                      ),
                      Text(
                        _images.length > 1
                            ? '${_index + 1}/${_images.length}'
                            : '查看图片',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                        ),
                      ),
                      IconButton(
                        tooltip: '复原图片',
                        onPressed: _reset,
                        icon: const Icon(Icons.fit_screen_rounded),
                      ),
                    ],
                  ),
                  _bar(
                    top: false,
                    children: [
                      TextButton(
                        onPressed: _originalSize,
                        child: const Text(
                          '原图',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      const Spacer(),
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
                  if (_busy)
                    const Align(
                      alignment: Alignment.bottomCenter,
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                ],
              ),
            );
          },
          child: Listener(
            onPointerDown: _pointerDown,
            onPointerMove: _pointerMove,
            onPointerUp: _pointerEnd,
            onPointerCancel: _pointerEnd,
            child: PageView.builder(
              controller: _pages,
              allowImplicitScrolling: true,
              physics: _locked ? const NeverScrollableScrollPhysics() : null,
              itemCount: _images.length,
              onPageChanged: (index) {
                _zoom.stop();
                setState(() => _index = index);
                _syncLock();
              },
              itemBuilder: _page,
            ),
          ),
        ),
      ),
    ),
  );
}
