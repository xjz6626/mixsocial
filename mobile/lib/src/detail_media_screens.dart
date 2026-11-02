import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'models.dart';
import 'network_media.dart';
import 'source_diagnostics.dart';

class TiebaInteractionScreen extends StatefulWidget {
  const TiebaInteractionScreen({
    super.key,
    required this.controller,
    required this.item,
  });

  final MixsocialController controller;
  final FeedItem item;

  @override
  State<TiebaInteractionScreen> createState() => _TiebaInteractionScreenState();
}

class _TiebaInteractionScreenState extends State<TiebaInteractionScreen> {
  WebViewController? _webController;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _webController = null;
        _error = null;
      });
    }
    try {
      final controller = await widget.controller.tieba.interactionController(
        widget.item.ref,
      );
      if (mounted) setState(() => _webController = controller);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _webController;
    return Scaffold(
      appBar: AppBar(
        title: const Text('贴吧官方页面互动'),
        actions: <Widget>[
          IconButton(
            tooltip: '刷新网页',
            onPressed: controller?.reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          MaterialBanner(
            content: const Text('点赞、发表评论和回复由贴吧官方页面完成；应用内收藏仍保存在本机。'),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('返回阅读'),
              ),
            ],
          ),
          Expanded(
            child: _error != null
                ? AppStateView(
                    icon: Icons.public_off_rounded,
                    title: '贴吧页面打开失败',
                    message: safeSourceMessage(_error!),
                    actionLabel: '重试',
                    onAction: _load,
                  )
                : controller == null
                ? const Center(child: CircularProgressIndicator())
                : WebViewWidget(
                    key: const Key('tieba-interaction-webview'),
                    controller: controller,
                  ),
          ),
        ],
      ),
    );
  }
}

class VideoScreen extends StatefulWidget {
  const VideoScreen({
    super.key,
    required this.controller,
    required this.item,
    required this.media,
  });

  final MixsocialController controller;
  final FeedItem item;
  final MediaItem media;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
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
    unawaited(_playerController?.dispose());
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      if (_usesContentPage) {
        await widget.controller.xhs.openContentPage(widget.item.ref);
      } else {
        final playerController = await _initializeNativePlayer();
        if (!mounted) {
          await playerController.dispose();
          return;
        }
        setState(() => _playerController = playerController);
      }
    } catch (error) {
      if (widget.item.ref.source == SourceId.xhs && !_webFallback) {
        try {
          await widget.controller.xhs.openContentPage(widget.item.ref);
          if (mounted) {
            setState(() {
              _webFallback = true;
              _error = null;
            });
          }
        } catch (fallbackError) {
          if (mounted) setState(() => _error = fallbackError);
        }
      } else if (mounted) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<VideoPlayerController> _initializeNativePlayer() async {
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
      try {
        await playerController.initialize();
        await playerController.play();
        return playerController;
      } on Object catch (error) {
        lastError = error;
        await playerController.dispose();
      }
    }
    throw StateError('视频播放器初始化失败：$lastError');
  }

  Future<void> _retry() async {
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
    final player = _playerController;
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
