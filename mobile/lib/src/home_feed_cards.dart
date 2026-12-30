import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'feed_widgets.dart';
import 'local_settings.dart';
import 'models.dart';
import 'relationship_actions.dart';
import 'source_diagnostics.dart';

final _viewedOnceBySettings = Expando<Set<String>>('adViewedOnce');

Set<String> _viewedOnceFor(LocalSettings settings) =>
    _viewedOnceBySettings[settings] ??= <String>{};

class HomeFeedCards extends StatelessWidget {
  const HomeFeedCards({
    super.key,
    required this.controller,
    required this.onOpen,
    this.onOpenMedia,
    required this.onAuthorTap,
    required this.onForumTap,
    required this.onAuthorActions,
  });

  final MixsocialController controller;
  final ValueChanged<FeedItem> onOpen;
  final void Function(FeedItem item, MediaItem media, int index)? onOpenMedia;
  final ValueChanged<Author> onAuthorTap;
  final ValueChanged<String> onForumTap;
  final ValueChanged<Author> onAuthorActions;

  Future<void> _blockForum(BuildContext context, FeedItem item) async {
    final forum = item.forumName;
    if (forum.isEmpty) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('屏蔽 $forum吧？'),
        content: const Text('该吧的内容将从首页、搜索和本地列表中隐藏。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('屏蔽'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        await controller.setForumBlocked(forum, true);
      } catch (error) {
        sourceDiagnostics.record(item.ref.source, '屏蔽贴吧', error);
        if (messenger != null && messenger.mounted) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('屏蔽贴吧失败：${safeLocalMessage(error)}')),
            );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = controller.items;
    final masonry = controller.layout == FeedLayout.masonry;
    final buildCard = masonry ? MasonryFeedCard.new : ListFeedCard.new;
    Widget itemBuilder(BuildContext context, int index) {
      final item = items[index];
      final canOpenAuthor =
          controller.supportsProfile(item.ref.source) &&
          item.author.ref.id.isNotEmpty;
      final card = _AdCard(
        key: ValueKey(item.key),
        controller: controller,
        item: item,
        child: buildCard(
          item: item,
          density: controller.density,
          isRead: controller.isRead(item),
          onTap: () => onOpen(item),
          onOpenMedia: onOpenMedia == null
              ? null
              : (media, mediaIndex) => onOpenMedia!(item, media, mediaIndex),
          onAuthorTap: canOpenAuthor ? () => onAuthorTap(item.author) : null,
          onForumTap: onForumTap,
          onBlockForum: () => unawaited(_blockForum(context, item)),
          onAuthorActions: () => onAuthorActions(item.author),
          quickActions: _LibraryActions(controller: controller, item: item),
        ),
      );
      if (masonry) return card;
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: card,
          ),
        ),
      );
    }

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 24),
      sliver: masonry
          ? SliverLayoutBuilder(
              builder: (BuildContext context, SliverConstraints constraints) =>
                  SliverMasonryGrid.count(
                    crossAxisCount: feedColumnCountForWidth(
                      constraints.crossAxisExtent,
                    ),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childCount: items.length,
                    itemBuilder: itemBuilder,
                  ),
            )
          : SliverList.builder(
              itemCount: items.length,
              itemBuilder: itemBuilder,
            ),
    );
  }
}

class _AdCard extends StatefulWidget {
  const _AdCard({
    super.key,
    required this.controller,
    required this.item,
    required this.child,
  });
  final MixsocialController controller;
  final FeedItem item;
  final Widget child;

  @override
  State<_AdCard> createState() => _AdCardState();
}

class _AdCardState extends State<_AdCard> {
  Future<void> _allow(BuildContext context, LocalSettings settings) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      _viewedOnceFor(settings).remove(widget.item.key);
      await settings.adFeedback.allow(widget.item);
    } catch (error) {
      sourceDiagnostics.record(widget.item.ref.source, '更新软广状态', error);
      if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('更新软广状态失败：${safeLocalMessage(error)}')),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.controller.settings;
    return ValueListenableBuilder<int>(
      valueListenable: settings.adFilterVersion,
      child: widget.child,
      builder: (context, _, child) {
        final verdict = settings.classifyAd(widget.item);
        final viewedOnce = _viewedOnceFor(settings);
        if (!verdict.collapsed || viewedOnce.contains(widget.item.key)) {
          return child!;
        }
        final colors = Theme.of(context).colorScheme;
        return Card(
          color: colors.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '疑似软广（命中：${verdict.reasons.join('、')}）',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () =>
                          setState(() => viewedOnce.add(widget.item.key)),
                      child: const Text('查看一次'),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_allow(context, settings)),
                      child: const Text('不是广告'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _LibraryAction { save, readLater, markAd, undoAd }

class _LibraryActions extends StatelessWidget {
  const _LibraryActions({required this.controller, required this.item});

  final MixsocialController controller;
  final FeedItem item;

  Future<void> _open(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final feedback = controller.settings.adFeedback;
    final marked = feedback.isConfirmed(item.key);
    final saved = controller.isSaved(item);
    final bool later;
    try {
      later = await controller.isReadLater(item);
    } catch (error) {
      sourceDiagnostics.record(item.ref.source, '读取稍后阅读状态', error);
      if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('读取稍后阅读状态失败：${safeLocalMessage(error)}')),
          );
      }
      return;
    }
    if (!context.mounted) return;
    final action = await showModalBottomSheet<_LibraryAction>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(
                saved
                    ? Icons.bookmark_remove_outlined
                    : Icons.bookmark_add_outlined,
              ),
              title: Text(saved ? '取消本地收藏' : '本地收藏'),
              onTap: () => Navigator.pop(context, _LibraryAction.save),
            ),
            ListTile(
              leading: const Icon(Icons.schedule_outlined),
              title: Text(later ? '移出稍后阅读' : '稍后阅读'),
              onTap: () => Navigator.pop(context, _LibraryAction.readLater),
            ),
            ListTile(
              leading: const Icon(Icons.flag_outlined),
              title: Text(marked ? '撤销软广标记' : '标记为软广'),
              onTap: () => Navigator.pop(
                context,
                marked ? _LibraryAction.undoAd : _LibraryAction.markAd,
              ),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;
    try {
      switch (action) {
        case _LibraryAction.markAd:
          _viewedOnceFor(controller.settings).remove(item.key);
          await feedback.mark(item);
          if (messenger != null && messenger.mounted) {
            messenger
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: const Text('已标记为软广'),
                  action: SnackBarAction(
                    label: '撤销',
                    onPressed: () => unawaited(
                      feedback.undo(item).catchError((Object error) {
                        sourceDiagnostics.record(
                          item.ref.source,
                          '撤销软广标记',
                          error,
                        );
                        if (messenger.mounted) {
                          messenger
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  '撤销软广标记失败：${safeLocalMessage(error)}',
                                ),
                              ),
                            );
                        }
                      }),
                    ),
                  ),
                ),
              );
          }
        case _LibraryAction.undoAd:
          await feedback.undo(item);
        case _LibraryAction.save:
          await controller.setLocalSaved(item, !saved);
        case _LibraryAction.readLater:
          await controller.setReadLater(item, !later);
      }
    } catch (error) {
      sourceDiagnostics.record(item.ref.source, '更新卡片操作', error);
      if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('操作失败：${safeLocalMessage(error)}')),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '收藏与稍后阅读',
    icon: Icon(
      item.localSaved ? Icons.bookmark : Icons.bookmark_outline,
      size: 18,
    ),
    visualDensity: VisualDensity.compact,
    onPressed: () => unawaited(_open(context)),
  );
}

class MasonryFeedCard extends StatelessWidget {
  const MasonryFeedCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onOpenMedia,
    this.isRead = false,
    this.density = FeedDensity.standard,
    this.onAuthorTap,
    this.onForumTap,
    this.onBlockForum,
    this.onAuthorActions,
    this.quickActions,
  });

  final FeedItem item;
  final VoidCallback onTap;
  final void Function(MediaItem selected, int index)? onOpenMedia;
  final bool isRead;
  final FeedDensity density;
  final VoidCallback? onAuthorTap;
  final ValueChanged<String>? onForumTap;
  final VoidCallback? onBlockForum;
  final VoidCallback? onAuthorActions;
  final Widget? quickActions;

  @override
  Widget build(BuildContext context) {
    final title = item.title.isNotEmpty ? item.title : item.summary;
    final colors = Theme.of(context).colorScheme;
    return Card(
      key: Key('masonry-${item.ref.source.id}-${item.ref.id}'),
      child: InkWell(
        onTap: onTap,
        onLongPress: onAuthorActions,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (item.media.isNotEmpty)
              FeedMediaPreview(
                item: item,
                onTap: item.media.first.kind == 'image' && onOpenMedia != null
                    ? () => onOpenMedia!(item.media.first, 0)
                    : null,
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
                child: SourceBadge(source: item.ref.source),
              ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                10,
                density == FeedDensity.compact ? 7 : 9,
                10,
                density == FeedDensity.comfortable ? 14 : 10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title.isEmpty ? '无标题' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: isRead
                                    ? colors.onSurfaceVariant
                                    : colors.onSurface,
                              ),
                        ),
                      ),
                      ?quickActions,
                    ],
                  ),
                  if (item.forumName.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 5),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: InkWell(
                            onTap: onForumTap == null
                                ? null
                                : () => onForumTap!(item.forumName),
                            child: Text(
                              '${item.forumName}吧',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                            ),
                          ),
                        ),
                        if (onBlockForum != null)
                          SizedBox.square(
                            dimension: 28,
                            child: IconButton(
                              tooltip: '屏蔽此吧',
                              padding: EdgeInsets.zero,
                              onPressed: onBlockForum,
                              icon: const Icon(Icons.hide_source, size: 17),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 9),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: InkWell(
                          onTap: onAuthorTap,
                          child: Row(
                            children: <Widget>[
                              AuthorAvatar(author: item.author, radius: 10),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  item.author.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (onAuthorActions != null &&
                          hasAuthorIdentity(item.author))
                        IconButton(
                          tooltip: '关注与屏蔽作者',
                          onPressed: onAuthorActions,
                          icon: const Icon(Icons.more_horiz, size: 18),
                        ),
                      CompactStat(
                        icon: Icons.favorite_border,
                        value: item.stats.likes,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ListFeedCard extends StatelessWidget {
  const ListFeedCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onOpenMedia,
    this.isRead = false,
    this.density = FeedDensity.standard,
    this.onAuthorTap,
    this.onForumTap,
    this.onBlockForum,
    this.onAuthorActions,
    this.quickActions,
  });

  final FeedItem item;
  final VoidCallback onTap;
  final void Function(MediaItem selected, int index)? onOpenMedia;
  final bool isRead;
  final FeedDensity density;
  final VoidCallback? onAuthorTap;
  final ValueChanged<String>? onForumTap;
  final VoidCallback? onBlockForum;
  final VoidCallback? onAuthorActions;
  final Widget? quickActions;

  @override
  Widget build(BuildContext context) {
    final title = item.title.isNotEmpty ? item.title : item.summary;
    final hasMedia = item.media.isNotEmpty;
    final imageItems = item.media.where((m) => m.kind != 'video').toList();
    final showMultiImageGrid = imageItems.length >= 2;
    final colors = Theme.of(context).colorScheme;
    return Card(
      key: Key('list-${item.ref.source.id}-${item.ref.id}'),
      child: InkWell(
        onTap: onTap,
        onLongPress: onAuthorActions,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            14,
            density == FeedDensity.compact ? 8 : 12,
            14,
            density == FeedDensity.comfortable ? 16 : 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  SourceBadge(source: item.ref.source),
                  if (item.tags.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        onTap: item.forumName.isEmpty || onForumTap == null
                            ? null
                            : () => onForumTap!(item.forumName),
                        child: Text(
                          item.tags.first,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelMedium
                              ?.copyWith(
                                color: item.forumName.isEmpty
                                    ? Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant
                                    : Theme.of(context).colorScheme.primary,
                              ),
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  if (onAuthorActions != null && hasAuthorIdentity(item.author))
                    IconButton(
                      tooltip: '关注与屏蔽作者',
                      onPressed: onAuthorActions,
                      icon: const Icon(Icons.more_horiz, size: 19),
                    ),
                  if (item.publishedAt != null)
                    Text(
                      _relativeTime(item.publishedAt!),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  if (item.forumName.isNotEmpty && onBlockForum != null)
                    SizedBox.square(
                      dimension: 32,
                      child: IconButton(
                        tooltip: '屏蔽此吧',
                        padding: EdgeInsets.zero,
                        onPressed: onBlockForum,
                        icon: const Icon(Icons.more_horiz, size: 19),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          title.isEmpty ? '无标题' : title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: isRead
                                    ? colors.onSurfaceVariant
                                    : colors.onSurface,
                              ),
                        ),
                        if (item.summary.isNotEmpty &&
                            item.summary != title) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            item.summary,
                            maxLines: switch (density) {
                              FeedDensity.compact => 2,
                              FeedDensity.standard =>
                                hasMedia && !showMultiImageGrid ? 3 : 4,
                              FeedDensity.comfortable =>
                                hasMedia && !showMultiImageGrid ? 4 : 6,
                            },
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                  height: 1.35,
                                ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (hasMedia && !showMultiImageGrid) ...<Widget>[
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 108,
                      height: 92,
                      child: FeedMediaPreview(
                        item: item,
                        borderRadius: BorderRadius.circular(10),
                        maxDimension: 480,
                        showSourceBadge: false,
                        onTap:
                            onOpenMedia != null &&
                                item.media.first.kind == 'image'
                            ? () => onOpenMedia!(imageItems.first, 0)
                            : null,
                      ),
                    ),
                  ],
                ],
              ),
              if (showMultiImageGrid) ...<Widget>[
                const SizedBox(height: 10),
                FeedMediaGridStrip(
                  media: imageItems,
                  source: item.ref.source,
                  onOpenMedia: onOpenMedia,
                  height: density == FeedDensity.compact ? 94 : 112,
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: InkWell(
                      onTap: onAuthorTap,
                      child: Row(
                        children: <Widget>[
                          AuthorAvatar(author: item.author, radius: 10),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.author.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  ?quickActions,
                  CompactStat(
                    icon: Icons.thumb_up_alt_outlined,
                    value: item.stats.likes,
                  ),
                  const SizedBox(width: 12),
                  CompactStat(
                    icon: Icons.chat_bubble_outline,
                    value: item.stats.comments,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _relativeTime(DateTime value) {
  final difference = DateTime.now().difference(value.toLocal());
  if (difference.isNegative || difference.inMinutes < 1) return '刚刚';
  if (difference.inHours < 1) return '${difference.inMinutes}分钟前';
  if (difference.inDays < 1) return '${difference.inHours}小时前';
  if (difference.inDays < 30) return '${difference.inDays}天前';
  final local = value.toLocal();
  return '${local.month}月${local.day}日';
}
