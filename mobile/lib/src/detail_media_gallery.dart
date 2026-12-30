import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'app_controller.dart';
import 'feed_widgets.dart';
import 'media_preview_screen.dart';
import 'models.dart';
import 'network_media.dart';
import 'source_diagnostics.dart';

export 'media_preview_screen.dart';

void openDetailImage(
  BuildContext context,
  SourceId source,
  MediaItem media,
  List<MediaItem> items,
) {
  Navigator.push<void>(
    context,
    PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: const Duration(milliseconds: 250),
      reverseTransitionDuration: const Duration(milliseconds: 210),
      transitionsBuilder: (_, animation, _, child) => FadeTransition(
        opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
        child: child,
      ),
      pageBuilder: (_, _, _) =>
          MediaPreviewScreen(source: source, media: media, mediaItems: items),
    ),
  );
}

class DetailMediaGallery extends StatefulWidget {
  const DetailMediaGallery({
    super.key,
    required this.item,
    required this.onOpenImage,
    required this.onOpenVideo,
  });

  final FeedItem item;
  final ValueChanged<MediaItem> onOpenImage;
  final ValueChanged<MediaItem> onOpenVideo;

  @override
  State<DetailMediaGallery> createState() => _DetailMediaGalleryState();
}

class _DetailMediaGalleryState extends State<DetailMediaGallery> {
  final PageController _pageController = PageController();
  int _page = 0;

  @override
  void didUpdateWidget(covariant DetailMediaGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    final count = widget.item.media.length;
    if (widget.item.key != oldWidget.item.key) {
      _page = 0;
      if (count > 0 && _pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
      return;
    }
    final clamped = count == 0 ? 0 : _page.clamp(0, count - 1);
    if (clamped != _page) {
      _page = clamped;
      if (count > 0 && _pageController.hasClients) {
        _pageController.jumpToPage(clamped);
      }
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = widget.item.media;
    if (media.isEmpty) return const SizedBox.shrink();
    return AspectRatio(
      aspectRatio: 1,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          PageView.builder(
            controller: _pageController,
            // Keep one viewport on either side mounted in the shared image cache.
            allowImplicitScrolling: true,
            itemCount: media.length,
            onPageChanged: (int value) => setState(() => _page = value),
            itemBuilder: (BuildContext context, int index) {
              final item = media[index];
              final imageUrl = item.fullImageUrl;
              return Material(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: InkWell(
                  onTap: () => item.kind == 'video'
                      ? widget.onOpenVideo(item)
                      : widget.onOpenImage(item),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      if (imageUrl.isNotEmpty)
                        HeroMode(
                          enabled: index == _page && item.kind != 'video',
                          child: Hero(
                            tag: mediaHeroTag(widget.item.ref.source, item),
                            child: ProgressiveSourceNetworkImage(
                              media: item,
                              source: widget.item.ref.source,
                              quality: MediaImageQuality.detail,
                              fit: BoxFit.contain,
                              maxDimension: 2560,
                              errorBuilder: (context, error, stackTrace) =>
                                  const _MediaUnavailable(),
                            ),
                          ),
                        )
                      else
                        const _MediaUnavailable(),
                      if (item.kind == 'video')
                        const Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(12),
                              child: Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 42,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          Positioned(
            left: 12,
            top: 12,
            child: SourceBadge(source: widget.item.ref.source),
          ),
          if (media.length > 1)
            Positioned(
              right: 12,
              top: 12,
              child: Chip(
                visualDensity: VisualDensity.compact,
                label: Text('${_page + 1}/${media.length}'),
              ),
            ),
        ],
      ),
    );
  }
}

class _MediaUnavailable extends StatelessWidget {
  const _MediaUnavailable();

  @override
  Widget build(BuildContext context) => Center(
    child: Icon(
      Icons.broken_image_outlined,
      size: 54,
      color: Theme.of(context).colorScheme.outline,
    ),
  );
}

class DetailVideoScreen extends StatefulWidget {
  const DetailVideoScreen({
    super.key,
    required this.controller,
    required this.item,
    required this.media,
  });

  final MixsocialController controller;
  final FeedItem item;
  final MediaItem media;

  @override
  State<DetailVideoScreen> createState() => _DetailVideoScreenState();
}

class _DetailVideoScreenState extends State<DetailVideoScreen> {
  VideoPlayerController? _playerController;
  bool _loading = true;
  bool _webFallback = false;
  Object? _error;

  bool get _usesContentPage =>
      _webFallback ||
      (widget.media.url.isEmpty && widget.item.ref.source == SourceId.xhs);

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  @override
  void dispose() {
    final player = _playerController;
    _playerController = null;
    unawaited(player?.dispose());
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      if (!_usesContentPage) {
        try {
          await _initializeNativePlayer();
          return;
        } catch (error) {
          if (!mounted) return;
          if (widget.item.ref.source != SourceId.xhs) rethrow;
          _webFallback = true;
        }
      }
      await widget.controller.xhs.openContentPage(widget.item.ref);
    } catch (error) {
      if (mounted) _error = error;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _initializeNativePlayer() async {
    final preferred = mediaUri(widget.media.url, preferHttps: true);
    final original = mediaUri(widget.media.url);
    if (preferred == null) throw StateError('当前内容没有有效的可播放地址');
    final attempts = <({Uri uri, Map<String, String> headers})>[
      (
        uri: preferred,
        headers: mediaRequestHeaders(widget.item.ref.source, video: true),
      ),
      (uri: preferred, headers: const <String, String>{}),
      if (original != null && original != preferred)
        (
          uri: original,
          headers: mediaRequestHeaders(widget.item.ref.source, video: true),
        ),
    ];
    Object? lastError;
    for (final attempt in attempts) {
      final playerController = VideoPlayerController.networkUrl(
        attempt.uri,
        httpHeaders: attempt.headers,
      );

      // The route owns the player even while initialization is pending.
      _playerController = playerController;
      try {
        await playerController.initialize();
        if (!mounted) return;
        await playerController.play();
        return;
      } catch (error) {
        if (!mounted) return;
        lastError = error;
        _playerController = null;
        await playerController.dispose();
        if (!mounted) return;
      }
    }
    throw StateError('视频播放器初始化失败：$lastError');
  }

  Future<void> _retry() async {
    if (_loading) return;
    final previous = _playerController;
    _playerController = null;
    await previous?.dispose();
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    await _prepare();
  }

  @override
  Widget build(BuildContext context) {
    final player = _loading ? null : _playerController;
    final child = _usesContentPage
        ? widget.controller.xhs.webView(key: const Key('xhs-content-webview'))
        : player == null
        ? const SizedBox.expand()
        : _VideoPlayerSurface(controller: player);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        foregroundColor: Colors.white,
        backgroundColor: Colors.black,
        title: const Text('视频'),
      ),
      body: Stack(
        children: <Widget>[
          Positioned.fill(child: child),
          if (_loading) const Center(child: CircularProgressIndicator()),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      safeSourceMessage(_error!),
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () => unawaited(_retry()),
                      icon: const Icon(Icons.refresh),
                      label: const Text('重试播放'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VideoPlayerSurface extends StatelessWidget {
  const _VideoPlayerSurface({required this.controller});

  final VideoPlayerController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (BuildContext context, VideoPlayerValue value, Widget? child) {
        final ratio = value.aspectRatio > 0 ? value.aspectRatio : 16 / 9;
        return Center(
          child: AspectRatio(
            aspectRatio: ratio,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(
                value.isPlaying ? controller.pause() : controller.play(),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  VideoPlayer(controller),
                  if (value.isBuffering)
                    const Center(child: CircularProgressIndicator()),
                  if (!value.isPlaying && !value.isBuffering)
                    const Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: Padding(
                          padding: EdgeInsets.all(12),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 46,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: VideoProgressIndicator(
                      controller,
                      allowScrubbing: true,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      colors: const VideoProgressColors(
                        playedColor: Colors.redAccent,
                        bufferedColor: Colors.white38,
                        backgroundColor: Colors.white24,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
