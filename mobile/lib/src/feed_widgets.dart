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
    this.showSourceBadge = true,
    this.onTap,
  });

  final FeedItem item;
  final BorderRadius borderRadius;
  final int maxDimension;
  final bool showSourceBadge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final media = item.media.firstOrNull;
    final ratio = (media?.aspectRatio ?? 4 / 3).clamp(0.62, 1.8);
    final imageCount = item.media.where((m) => m.kind != 'video').length;
    final badgeText = media == null
        ? ''
        : media.kind == 'video'
        ? media.formattedDuration
        : <String>[
            if (media.isGif) 'GIF' else if (media.isLongImage) '长图',
            if (imageCount > 1) '$imageCount图',
          ].join(' · ');

    Widget content = AspectRatio(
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
                    alignment: media.isLongImage
                        ? Alignment.topCenter
                        : Alignment.center,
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
                if (showSourceBadge)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: SourceBadge(source: item.ref.source),
                  ),
                if (badgeText.isNotEmpty)
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: MediaCornerBadge(label: badgeText),
                  ),
              ],
            );
          },
        ),
      ),
    );

    if (onTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: content,
      );
    }

    return ClipRRect(borderRadius: borderRadius, child: content);
  }
}

class MediaCornerBadge extends StatelessWidget {
  const MediaCornerBadge({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.w700,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

/// TiebaLite-style multi-image grid strip for list & forum cards.
/// Allows tapping individual thumbnails directly into full-screen gallery at
/// that exact image index without entering the thread first.
class FeedMediaGridStrip extends StatelessWidget {
  const FeedMediaGridStrip({
    super.key,
    required this.media,
    required this.source,
    this.onOpenMedia,
    this.height = 108,
  });

  final List<MediaItem> media;
  final SourceId source;
  final void Function(MediaItem selected, int index)? onOpenMedia;
  final double height;

  @override
  Widget build(BuildContext context) {
    final images = media.where((m) => m.kind != 'video').toList();
    if (images.isEmpty) return const SizedBox.shrink();
    final visible = images.take(3).toList();
    final extraCount = images.length - visible.length;

    return SizedBox(
      height: height,
      child: Row(
        children: <Widget>[
          for (var idx = 0; idx < visible.length; idx++) ...<Widget>[
            if (idx > 0) const SizedBox(width: 6),
            Expanded(
              child: _GridImageCell(
                key: ValueKey('grid-media-${source.id}-$idx'),
                media: visible[idx],
                source: source,
                extraCount: idx == visible.length - 1 ? extraCount : 0,
                onTap: onOpenMedia == null
                    ? null
                    : () => onOpenMedia!(visible[idx], idx),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _GridImageCell extends StatelessWidget {
  const _GridImageCell({
    super.key,
    required this.media,
    required this.source,
    this.extraCount = 0,
    this.onTap,
  });

  final MediaItem media;
  final SourceId source;
  final int extraCount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final candidates = mediaImageCandidates(
      media,
      source,
      MediaImageQuality.thumbnail,
    );
    final tag = media.isGif
        ? 'GIF'
        : media.isLongImage
        ? '长图'
        : '';

    Widget cell = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (candidates.isNotEmpty)
              SourceNetworkImage(
                url: candidates.first,
                fallbackUrls: candidates.skip(1).toList(),
                source: source,
                fit: BoxFit.cover,
                alignment: media.isLongImage
                    ? Alignment.topCenter
                    : Alignment.center,
                filterQuality: FilterQuality.medium,
                maxDimension: 640,
                semanticLabel: '帖子缩略图',
                errorBuilder: (_, _, _) => const _MediaFallback(),
              )
            else
              const _MediaFallback(),
            if (tag.isNotEmpty && extraCount <= 0)
              Positioned(
                right: 5,
                bottom: 5,
                child: MediaCornerBadge(label: tag),
              ),
            if (extraCount > 0)
              ColoredBox(
                color: Colors.black.withValues(alpha: 0.45),
                child: Center(
                  child: Text(
                    '+$extraCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (onTap != null) {
      cell = Semantics(
        button: true,
        label: '直接查看图片',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: cell,
        ),
      );
    }
    return cell;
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
        size: 30,
      ),
    );
  }
}
