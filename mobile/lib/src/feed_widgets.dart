import 'dart:math' as math;
import 'package:flutter/material.dart';

import 'design_system.dart';
import 'models.dart';
import 'network_media.dart';

class FeedMediaPreview extends StatelessWidget {
  const FeedMediaPreview({
    super.key,
    required this.item,
    this.borderRadius = BorderRadius.zero,
    this.maxDimension = 0,
  });

  final FeedItem item;
  final BorderRadius borderRadius;
  final int maxDimension;

  @override
  Widget build(BuildContext context) {
    final media = item.media.firstOrNull;
    final ratio = (media?.aspectRatio ?? 4 / 3).clamp(0.62, 1.8);
    return ClipRRect(
      borderRadius: borderRadius,
      child: AspectRatio(
        aspectRatio: ratio,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final candidates = media == null
                  ? const <String>[]
                  : mediaImageCandidates(
                      media,
                      item.ref.source,
                      MediaImageQuality.thumbnail,
                      targetWidth:
                          (constraints.maxWidth *
                                  MediaQuery.devicePixelRatioOf(context))
                              .ceil(),
                    );
              final actualRatio = media?.aspectRatio ?? ratio;
              // BoxFit.cover crops long images: size the decode for the visible
              // width as well as the original image's longer edge.
              final automaticDimension =
                  (math.max(
                            constraints.maxWidth * math.max(1, 1 / actualRatio),
                            constraints.maxHeight * math.max(1, actualRatio),
                          ) *
                          MediaQuery.devicePixelRatioOf(context))
                      .ceil()
                      .clamp(480, 2560);
              final decodeDimension = maxDimension > 0
                  ? maxDimension
                  : automaticDimension;
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (media != null && candidates.isNotEmpty)
                    SourceNetworkImage(
                      url: candidates.first,
                      fallbackUrls: candidates.skip(1).toList(),
                      source: item.ref.source,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.high,
                      maxDimension: decodeDimension,
                      semanticLabel: media.kind == 'video' ? '视频预览' : '图片预览',
                      errorBuilder: (context, error, stackTrace) =>
                          const _MediaFallback(),
                    )
                  else
                    const _MediaFallback(),
                  if (media?.kind == 'video')
                    const Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: Padding(
                          padding: EdgeInsets.all(9),
                          child: Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 30,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: SourceBadge(source: item.ref.source),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class SourceBadge extends StatelessWidget {
  const SourceBadge({super.key, required this.source});

  final SourceId source;

  @override
  Widget build(BuildContext context) {
    final colors = switch (source) {
      SourceId.xhs => (AppSourceColors.xhs, Colors.white),
      SourceId.tieba => (AppSourceColors.tieba, Colors.white),
      SourceId.zhihu => (AppSourceColors.zhihu, Colors.white),
      SourceId.all => (
        Theme.of(context).colorScheme.primaryContainer,
        Theme.of(context).colorScheme.onPrimaryContainer,
      ),
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.$1,
        borderRadius: BorderRadius.circular(7),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Colors.black12, blurRadius: 3),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          source.label,
          style: TextStyle(
            color: colors.$2,
            fontSize: 10,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class AuthorAvatar extends StatelessWidget {
  const AuthorAvatar({super.key, required this.author, this.radius = 12});

  final Author author;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final fallback = Text(
      author.name.isEmpty ? '?' : author.name.characters.first,
      style: TextStyle(fontSize: radius * .9),
    );
    final avatars = avatarImageCandidates(author);
    if (avatars.isEmpty) {
      return CircleAvatar(radius: radius, child: fallback);
    }
    return CircleAvatar(
      radius: radius,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: ClipOval(
        child: SourceNetworkImage(
          url: avatars.first,
          fallbackUrls: avatars.skip(1).toList(),
          source: author.ref.source,
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          maxDimension: (radius * 2 * MediaQuery.devicePixelRatioOf(context))
              .ceil()
              .clamp(128, 512),
          errorBuilder: (context, error, stackTrace) => Center(child: fallback),
        ),
      ),
    );
  }
}

class CompactStat extends StatelessWidget {
  const CompactStat({super.key, required this.icon, required this.value});

  final IconData icon;
  final int value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(
          icon,
          size: 15,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 3),
        Text(
          compactCount(value),
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ],
    );
  }
}

String compactCount(int value) {
  if (value >= 100000000) return '${(value / 100000000).toStringAsFixed(1)}亿';
  if (value >= 10000) {
    return '${(value / 10000).toStringAsFixed(value >= 100000 ? 0 : 1)}万';
  }
  return value.toString();
}

class _MediaFallback extends StatelessWidget {
  const _MediaFallback();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Icon(
        Icons.image_not_supported_outlined,
        color: Theme.of(context).colorScheme.outline,
        size: 34,
      ),
    );
  }
}
