import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'comment_composer.dart';
import 'comment_drafts.dart';
import 'design_system.dart';
import 'detail_action_bar.dart';
import 'detail_media_gallery.dart';
import 'detail_mutations.dart';
import 'feed_widgets.dart';
import 'models.dart';
import 'profile_screen.dart';
import 'relationship_actions.dart';
import 'network_media.dart';
import 'reading_preferences.dart';
import 'social_text.dart';
import 'source_diagnostics.dart';

List<PopupMenuEntry<String>> threadMenuEntries({
  required int currentPage,
  required int totalPages,
  required bool loading,
  required bool reverse,
  required bool onlyOriginalPoster,
  required VoidCallback onChoosePage,
  required ValueChanged<bool> onReverse,
  required ValueChanged<bool> onOnlyOriginalPoster,
}) => [
  PopupMenuItem<String>(
    value: 'jumpPage',
    onTap: onChoosePage,
    enabled: !loading,
    child: Text(
      totalPages > 0
          ? '跳转页码（$currentPage/$totalPages）'
          : '跳转页码（第 $currentPage 页）',
    ),
  ),
  CheckedPopupMenuItem<String>(
    value: 'reverse',
    onTap: () => onReverse(!reverse),
    enabled: !loading,
    checked: reverse,
    child: const Text('倒序浏览'),
  ),
  CheckedPopupMenuItem<String>(
    value: 'onlyOriginalPoster',
    onTap: () => onOnlyOriginalPoster(!onlyOriginalPoster),
    enabled: !loading,
    checked: onlyOriginalPoster,
    child: const Text('只看楼主'),
  ),
];

Future<int?> showThreadPageDialog(
  BuildContext context,
  int currentPage,
  int totalPages,
) {
  var input = '$currentPage';
  final maxPage = totalPages > 0 ? totalPages : 100000;
  String? error;
  return showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('跳转页码'),
        content: TextFormField(
          key: const Key('thread-page-input'),
          initialValue: input,
          onChanged: (value) => input = value,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: totalPages > 0
                ? '第 1～$totalPages 页'
                : '总页数未知（最多 100000 页）',
            errorText: error,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final value = int.tryParse(input);
              if (value == null || value < 1 || value > maxPage) {
                update(() => error = '请输入 1～$maxPage 的整数');
                return;
              }
              Navigator.pop(context, value);
            },
            child: const Text('跳转'),
          ),
        ],
      ),
    ),
  );
}

class DetailComments extends StatefulWidget {
  const DetailComments({
    super.key,
    required this.controller,
    required this.item,
    required this.comments,
    required this.likes,
    required this.drafts,
    required this.onLoadMore,
    required this.onChoosePage,
    this.onReply,
    this.anchorKey,
    this.generation = 0,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = false,
    this.paginationError,
    this.currentPage = 1,
    this.totalPages = 0,
    this.previousCount = 0,
    this.onlyOriginalPoster = false,
    this.reverse = false,
    this.readingPreferences = const ReadingPreferences(),
  });

  final MixsocialController controller;
  final FeedItem item;
  final List<FeedComment> comments;
  final CommentLikes likes;
  final CommentDraftStore drafts;
  final VoidCallback onLoadMore;
  final VoidCallback onChoosePage;
  final ValueChanged<FeedComment>? onReply;
  final Key Function(String id)? anchorKey;
  final int generation;
  final bool loading;
  final bool loadingMore;
  final bool hasMore;
  final Object? paginationError;
  final int currentPage;
  final int totalPages;
  final int previousCount;
  final bool onlyOriginalPoster;
  final bool reverse;
  final ReadingPreferences readingPreferences;

  @override
  State<DetailComments> createState() => _DetailCommentsState();
}

class _DetailCommentsState extends State<DetailComments> {
  final Map<String, List<FeedComment>> _inlineReplies = {};
  final Set<String> _expandedReplies = {};
  final Set<String> _loadingReplies = {};
  final Set<String> _longReplies = {};

  @override
  void didUpdateWidget(covariant DetailComments oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.generation != oldWidget.generation) {
      _inlineReplies.clear();
      _expandedReplies.clear();
      _longReplies.clear();
      _loadingReplies.clear();
    }
  }

  Future<void> _toggleInlineReplies(FeedComment comment) async {
    final id = comment.ref.id;
    if (_loadingReplies.contains(id)) return;
    if (_expandedReplies.remove(id)) {
      setState(() {});
      return;
    }
    if (_inlineReplies.containsKey(id)) {
      setState(() => _expandedReplies.add(id));
      return;
    }
    final generation = widget.generation;
    setState(() => _loadingReplies.add(id));
    try {
      final page = await widget.controller.floorReplies(comment.ref);
      if (!mounted || generation != widget.generation) return;
      if (page.hasMore || page.comments.length > 5) {
        _longReplies.add(id);
        _openFloorReplies(comment);
        return;
      }
      setState(() {
        _inlineReplies[id] = widget.controller.prepareComments(page.comments);
        _expandedReplies.add(id);
      });
    } catch (error) {
      if (mounted && generation == widget.generation) {
        showDetailMessage(
          context,
          '楼中楼加载失败，可再次点按重试：${safeSourceMessage(error)}',
          error: true,
        );
      }
    } finally {
      if (mounted && generation == widget.generation) {
        setState(() => _loadingReplies.remove(id));
      }
    }
  }

  void _openFloorReplies(FeedComment comment) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      clipBehavior: Clip.antiAlias,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: .82,
        minChildSize: .45,
        maxChildSize: .95,
        expand: false,
        snap: true,
        builder: (_, scrollController) => _FloorRepliesScreen(
          scrollController: scrollController,
          controller: widget.controller,
          contentRef: widget.item.ref,
          comment: comment,
          originalPosterId: widget.item.author.id,
          likes: widget.likes,
          onCommentLikeStatusChanged: _commentLikeStatusChanged,
          drafts: widget.drafts,
          readingPreferences: widget.readingPreferences,
        ),
      ),
    );
  }

  void _commentLikeStatusChanged(Object? error) {
    if (!mounted) return;
    setState(() {});
    if (error != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
    }
  }

  Future<void> _likeComment(FeedComment comment) async {
    try {
      await widget.likes.toggle(
        comment,
        send: (value) =>
            widget.controller.commentLike(widget.item.ref, comment.ref, value),
        changed: () => _commentLikeStatusChanged(null),
      );
    } catch (error) {
      _commentLikeStatusChanged(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final tiebaThread = item.ref.source == SourceId.tieba;
    final canLike = widget.controller.supports(
      item.ref.source,
      SourceCapability.commentLike,
    );
    final floorReplies = widget.controller.supportsFloorReplies(
      item.ref.source,
    );
    final comments = widget.controller.prepareComments(
      widget.comments
          .map(
            (comment) => _expandedReplies.contains(comment.ref.id)
                ? comment.copyWith(replies: _inlineReplies[comment.ref.id])
                : comment,
          )
          .map(widget.likes.apply),
    );

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 10),
            child: Row(
              children: <Widget>[
                Text('评论', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 6),
                Text(
                  '${comments.length}',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const Spacer(),
                if (tiebaThread)
                  TextButton(
                    onPressed: widget.loading ? null : widget.onChoosePage,
                    child: Text(
                      widget.totalPages > 0
                          ? '${widget.currentPage}/${widget.totalPages} 页'
                          : '第 ${widget.currentPage} 页',
                    ),
                  ),
                if (widget.onlyOriginalPoster)
                  const Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('只看楼主'),
                  ),
                if (widget.reverse) ...<Widget>[
                  const SizedBox(width: 6),
                  const Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('倒序'),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (tiebaThread &&
            widget.previousCount > 0 &&
            item.stats.comments > widget.previousCount)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '回复数比上次打开多 ${item.stats.comments - widget.previousCount} 条',
              ),
            ),
          ),
        if (comments.isEmpty &&
            !widget.loading &&
            !widget.loadingMore &&
            widget.paginationError == null)
          const SliverToBoxAdapter(
            child: AppStateView(
              icon: Icons.chat_bubble_outline_rounded,
              title: '还没有评论',
              message: '这里暂时没有加载到回复，稍后可以下拉刷新再看看。',
              compact: true,
            ),
          )
        else
          SliverList.builder(
            itemCount: comments.length,
            itemBuilder: (BuildContext context, int index) {
              final comment = comments[index];

              final id = comment.ref.id;
              final inline =
                  tiebaThread &&
                  comment.replyCount <= 5 &&
                  !_longReplies.contains(id);
              return KeyedSubtree(
                key: id.isEmpty ? null : widget.anchorKey?.call(id),
                child: _CommentTile(
                  controller: widget.controller,
                  comment: comment,
                  originalPosterId: item.author.id,
                  canReply: widget.onReply != null,
                  canLike: canLike,
                  likeWorking: widget.likes.pending(id),
                  onLike: () => _likeComment(comment),
                  onReply: (target) => widget.onReply!(target),
                  readingPreferences: widget.readingPreferences,
                  repliesLabel: _loadingReplies.contains(id)
                      ? '正在加载…'
                      : _expandedReplies.contains(id)
                      ? '收起回复'
                      : inline
                      ? '就地展开 ${comment.replyCount} 条回复'
                      : null,
                  onOpenReplies: !floorReplies || comment.replyCount <= 0
                      ? null
                      : inline
                      ? () => _toggleInlineReplies(comment)
                      : () => _openFloorReplies(comment),
                ),
              );
            },
          ),
        if (widget.loadingMore)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            ),
          )
        else if (widget.paginationError != null)
          SliverToBoxAdapter(
            child: DetailInlineLoadFailure(
              message:
                  '${comments.isEmpty ? '评论加载失败' : '加载更多回复失败'}：${safeSourceMessage(widget.paginationError!)}',
              onRetry: widget.loading ? null : widget.onLoadMore,
            ),
          )
        else if (widget.hasMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
              child: OutlinedButton(
                onPressed: widget.loading ? null : widget.onLoadMore,
                child: const Text('加载更多回复'),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 92)),
      ],
    );
  }
}

class _CommentTile extends StatelessWidget {
  const _CommentTile({
    required this.controller,
    required this.comment,
    required this.originalPosterId,
    required this.canReply,
    required this.onReply,
    this.onOpenReplies,
    this.repliesLabel,
    this.canLike = false,
    this.likeWorking = false,
    this.onLike,
    this.readingPreferences = const ReadingPreferences(),
  });

  final FeedComment comment;
  final MixsocialController controller;
  final String originalPosterId;
  final bool canReply;
  final ValueChanged<FeedComment> onReply;
  final VoidCallback? onOpenReplies;
  final String? repliesLabel;
  final bool canLike;
  final bool likeWorking;
  final VoidCallback? onLike;
  final ReadingPreferences readingPreferences;

  Future<void> _showCommentActions(
    BuildContext context, {
    FeedComment? target,
  }) async {
    final selected = target ?? comment;
    unawaited(HapticFeedback.selectionClick());
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('复制评论内容'),
                onTap: () => Navigator.pop(sheetContext, 'copy'),
              ),
              ListTile(
                leading: const Icon(Icons.format_quote),
                title: const Text('复制带作者与楼层的引用'),
                onTap: () => Navigator.pop(sheetContext, 'quote'),
              ),
              if (controller.supportsProfile(selected.ref.source) &&
                  selected.author.ref.isIdentifiable)
                ListTile(
                  leading: const Icon(Icons.person_outline),
                  title: const Text('查看作者主页'),
                  onTap: () => Navigator.pop(sheetContext, 'profile'),
                ),
              if (canReply)
                ListTile(
                  leading: const Icon(Icons.reply_rounded),
                  title: Text('回复 ${selected.author.name}'),
                  onTap: () => Navigator.pop(sheetContext, 'reply'),
                ),
              if (hasAuthorIdentity(selected.author))
                ListTile(
                  leading: const Icon(Icons.manage_accounts_outlined),
                  title: const Text('关注或屏蔽该作者'),
                  onTap: () => Navigator.pop(sheetContext, 'author'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    if (action == 'copy' || action == 'quote') {
      try {
        await Clipboard.setData(
          ClipboardData(
            text: action == 'copy'
                ? selected.body
                : '${selected.author.name}${selected.floor > 0 ? '（${selected.floor}楼）' : ''}：${selected.body}',
          ),
        );
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('复制失败，请重试')));
        }
        return;
      }
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('评论已复制')));
      }
    } else if (action == 'reply') {
      onReply(selected);
    } else if (action == 'profile') {
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) =>
              ProfileScreen(controller: controller, author: selected.author),
        ),
      );
    } else if (action == 'author') {
      await showAuthorActions(context, controller, selected.author);
    }
  }

  @override
  Widget build(BuildContext context) {
    final density = controller.density;
    final onTopicTap = comment.ref.source == SourceId.xhs
        ? (String topic) =>
              controller.requestSearchNavigation(SourceId.xhs, topic)
        : null;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        density == FeedDensity.compact ? 5 : 8,
        16,
        density == FeedDensity.comfortable ? 18 : 12,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          AuthorAvatar(author: comment.author, radius: 17),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            comment.author.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          if (comment.author.id.isNotEmpty &&
                              comment.author.id == originalPosterId)
                            const Badge(label: Text('楼主')),
                          if (comment.floor > 0 || comment.publishedAt != null)
                            Text(
                              <String>[
                                if (comment.floor > 0) '${comment.floor}楼',
                                if (comment.publishedAt != null)
                                  _commentTime(comment.publishedAt!),
                              ].join(' · '),
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outline,
                                  ),
                            ),
                          ?detailLocation(
                            context,
                            comment.location,
                            comment.author,
                          ),
                        ],
                      ),
                    ),
                    if (hasAuthorIdentity(comment.author))
                      IconButton(
                        tooltip: '关注与屏蔽评论作者',
                        onPressed: () => showAuthorActions(
                          context,
                          controller,
                          comment.author,
                        ),
                        icon: const Icon(Icons.more_horiz, size: 18),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: canReply ? () => onReply(comment) : null,
                  onLongPress: () => _showCommentActions(context),
                  child: SocialRichText(
                    text: comment.body,
                    source: comment.ref.source,
                    style: TextStyle(
                      fontSize: readingPreferences.fontSize,
                      height: readingPreferences.lineHeight,
                    ),
                    onTopicTap: onTopicTap,
                  ),
                ),
                if (comment.media.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  _CommentMediaStrip(
                    media: comment.media,
                    source: comment.ref.source,
                    onOpenImage: (media) => openDetailImage(
                      context,
                      comment.ref.source,
                      media,
                      comment.media,
                    ),
                  ),
                ],
                if (comment.replies.isNotEmpty ||
                    onOpenReplies != null) ...<Widget>[
                  const SizedBox(height: 8),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          for (final reply in comment.replies)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 5),
                              child: GestureDetector(
                                onTap: canReply ? () => onReply(reply) : null,
                                onLongPress: () =>
                                    _showCommentActions(context, target: reply),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    SocialRichText(
                                      text: reply.body,
                                      source: reply.ref.source,
                                      style: TextStyle(
                                        fontSize: readingPreferences.fontSize,
                                        height: readingPreferences.lineHeight,
                                      ),
                                      onTopicTap: onTopicTap,
                                      leading:
                                          reply.author.name.trim().isNotEmpty
                                          ? <InlineSpan>[
                                              TextSpan(
                                                text:
                                                    '${reply.author.name.trim()}：',
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ]
                                          : const <InlineSpan>[],
                                    ),
                                    ?detailLocation(
                                      context,
                                      reply.location,
                                      reply.author,
                                    ),
                                    if (reply.media.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 6),
                                      _CommentMediaStrip(
                                        media: reply.media,
                                        source: reply.ref.source,
                                        onOpenImage: (media) => openDetailImage(
                                          context,
                                          reply.ref.source,
                                          media,
                                          reply.media,
                                        ),
                                        dimension: 68,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          if (onOpenReplies != null)
                            TextButton(
                              onPressed: onOpenReplies,
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                              ),
                              child: Text(
                                repliesLabel ??
                                    (comment.replyCount > comment.replies.length
                                        ? '查看全部 ${comment.replyCount} 条回复'
                                        : '查看楼中楼'),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 5),
                Row(
                  children: <Widget>[
                    if (canLike)
                      TextButton.icon(
                        key: ValueKey<String>('comment-like-${comment.ref.id}'),
                        onPressed: likeWorking ? null : onLike,
                        icon: likeWorking
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                comment.liked == true
                                    ? Icons.thumb_up_alt
                                    : Icons.thumb_up_alt_outlined,
                                size: 17,
                              ),
                        label: Text(
                          '${comment.likes}',
                          semanticsLabel:
                              '${comment.liked == true ? '取消评论点赞' : '点赞评论'}，${comment.likes}个赞',
                        ),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: comment.liked == true
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      )
                    else
                      CompactStat(
                        icon: Icons.thumb_up_alt_outlined,
                        value: comment.likes,
                      ),
                    if (canReply) ...<Widget>[
                      const SizedBox(width: 12),
                      TextButton(
                        onPressed: () => onReply(comment),
                        child: const Text('回复'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CommentMediaStrip extends StatelessWidget {
  const _CommentMediaStrip({
    required this.media,
    required this.source,
    required this.onOpenImage,
    this.dimension = 92,
  });

  final List<MediaItem> media;
  final SourceId source;
  final ValueChanged<MediaItem> onOpenImage;
  final double dimension;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: dimension,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: media.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (BuildContext context, int index) {
        final item = media[index];
        return Semantics(
          button: true,
          label: '查看评论图片 ${index + 1}',
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Material(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: InkWell(
                onTap: () => onOpenImage(item),
                child: SizedBox.square(
                  dimension: dimension,
                  child: SourceNetworkImage(
                    url: item.previewImageUrl,
                    source: source,
                    fit: BoxFit.cover,
                    maxDimension: 512,
                    semanticLabel: '评论图片 ${index + 1}',
                    errorBuilder: (_, _, _) => const ColoredBox(
                      color: Colors.transparent,
                      child: Icon(Icons.broken_image_outlined),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _FloorRepliesScreen extends StatefulWidget {
  const _FloorRepliesScreen({
    required this.controller,
    required this.contentRef,
    required this.comment,
    required this.originalPosterId,
    required this.likes,
    required this.onCommentLikeStatusChanged,
    required this.drafts,
    required this.readingPreferences,
    this.scrollController,
  });

  final MixsocialController controller;
  final ContentRef contentRef;
  final FeedComment comment;
  final String originalPosterId;
  final CommentLikes likes;
  final ValueChanged<Object?> onCommentLikeStatusChanged;
  final CommentDraftStore drafts;
  final ReadingPreferences readingPreferences;
  final ScrollController? scrollController;

  @override
  State<_FloorRepliesScreen> createState() => _FloorRepliesScreenState();
}

class _FloorRepliesScreenState extends State<_FloorRepliesScreen> {
  late final ScrollController _scrollController =
      widget.scrollController ?? ScrollController();
  CommentLikes get _likes => widget.likes;
  late List<FeedComment> _replies = widget.controller.prepareComments(
    widget.comment.replies,
  );
  String _nextCursor = '';
  Object? _error;
  bool _errorOnLoadMore = false;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _working = false;
  int _requestGeneration = 0;

  void _relationshipsChanged() {
    if (mounted) setState(() {});
  }

  bool get _canReply =>
      widget.contentRef.source == SourceId.tieba ||
      widget.controller.supports(
        widget.contentRef.source,
        SourceCapability.reply,
      );

  bool get _canLikeComment => widget.controller.supports(
    widget.contentRef.source,
    SourceCapability.commentLike,
  );

  Future<void> _likeComment(FeedComment comment) async {
    final notifyParent = widget.onCommentLikeStatusChanged;
    try {
      await _likes.toggle(
        comment,
        send: (value) => widget.controller.commentLike(
          widget.contentRef,
          comment.ref,
          value,
        ),
        changed: () {
          notifyParent(null);
          if (mounted) setState(() {});
        },
      );
    } catch (error) {
      if (!mounted) {
        notifyParent(error);
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_relationshipsChanged);
    _scrollController.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_relationshipsChanged);
    _scrollController.removeListener(_onScroll);
    if (widget.scrollController == null) _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_error == null &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 420) {
      unawaited(_loadMore());
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_requestGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _errorOnLoadMore = false;
    });
    try {
      final page = await widget.controller.floorReplies(widget.comment.ref);
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _replies = _mergeReplies(page.comments);
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore && page.nextCursor.isNotEmpty;
      });
    } catch (error) {
      if (mounted && generation == _requestGeneration) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  List<FeedComment> _mergeReplies(Iterable<FeedComment> incoming) {
    final result = List<FeedComment>.of(_replies);
    final indices = <String, int>{
      for (var index = 0; index < result.length; index++)
        if (result[index].ref.id.isNotEmpty) result[index].ref.id: index,
    };
    for (final comment in widget.controller.prepareComments(incoming)) {
      final index = indices[comment.ref.id];
      if (index == null) {
        if (comment.ref.id.isNotEmpty) indices[comment.ref.id] = result.length;
        result.add(comment);
      } else {
        result[index] = comment;
      }
    }
    return result;
  }

  Future<void> _loadMore() async {
    if (!mounted ||
        _loading ||
        _loadingMore ||
        !_hasMore ||
        _nextCursor.isEmpty) {
      return;
    }
    final generation = _requestGeneration;
    final cursor = _nextCursor;
    setState(() {
      _loadingMore = true;
      _error = null;
    });
    try {
      final page = await widget.controller.floorReplies(
        widget.comment.ref,
        cursor: cursor,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _replies = _mergeReplies(page.comments);
        _nextCursor = page.nextCursor;
        _hasMore =
            page.hasMore &&
            page.nextCursor.isNotEmpty &&
            page.nextCursor != cursor;
      });
    } catch (error) {
      if (mounted && generation == _requestGeneration) {
        setState(() {
          _error = error;
          _errorOnLoadMore = true;
        });
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Future<void> _reply(FeedComment target) async {
    if (_working) return;
    setState(() => _working = true);
    final handoff = !widget.controller.supports(
      widget.contentRef.source,
      SourceCapability.reply,
    );
    try {
      final sent = await showCommentComposer(
        context,
        title: '回复 ${target.author.name}',
        hint: '输入回复内容',
        replyPreview:
            '${target.floor > 0 ? '${target.floor}楼 · ' : ''}${target.author.name}：${target.body}',
        draftKey: CommentDraftStore.draftKey(
          widget.contentRef,
          target: target.ref,
        ),
        drafts: widget.drafts,
        externalHandoff: handoff,
        onSend: (body) => handoff
            ? Clipboard.setData(ClipboardData(text: body))
            : widget.controller.reply(widget.contentRef, target.ref, body),
      );
      if (!mounted || !sent) return;
      if (handoff) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('正文已复制，草稿保留；请在官方网页核对回复对象后手动发送')),
        );
        await Navigator.push<void>(
          context,
          MaterialPageRoute<void>(
            builder: (_) => TiebaInteractionScreen(
              controller: widget.controller,
              item: FeedItem(
                ref: widget.contentRef,
                title: '贴吧回复',
                author: target.author,
                stats: const ItemStats(),
              ),
            ),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('回复已发送')));
      await _load();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(safeSourceMessage(error)),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Widget _tile(FeedComment comment) => _CommentTile(
    controller: widget.controller,
    comment: comment,
    originalPosterId: widget.originalPosterId,
    readingPreferences: widget.readingPreferences,
    canReply: _canReply && !_working,
    canLike: _canLikeComment,
    likeWorking: _likes.pending(comment.ref.id),
    onLike: () => _likeComment(comment),
    onReply: _reply,
  );

  @override
  Widget build(BuildContext context) {
    final parent = _likes.apply(widget.comment);
    final replies = widget.controller
        .prepareComments(_replies)
        .map(_likes.apply)
        .toList();
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(
          widget.comment.floor > 0 ? '${widget.comment.floor}楼的回复' : '楼中楼回复',
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          controller: _scrollController,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: <Widget>[
            if (_loading)
              const SliverToBoxAdapter(
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (!widget.controller.isAuthorBlocked(parent.author.ref))
              SliverToBoxAdapter(
                child: _tile(parent.copyWith(replies: const [])),
              ),
            const SliverToBoxAdapter(child: Divider(height: 1)),
            if (_error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text('读取回复失败：${safeSourceMessage(_error!)}'),
                      TextButton(
                        onPressed: _loading || _loadingMore
                            ? null
                            : _errorOnLoadMore
                            ? _loadMore
                            : _load,
                        child: const Text('重试加载回复'),
                      ),
                    ],
                  ),
                ),
              ),
            if (!_loading && replies.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('没有加载到楼中楼回复')),
                ),
              )
            else
              SliverList.builder(
                itemCount: replies.length,

                itemBuilder: (context, index) => _tile(replies[index]),
              ),
            if (_loadingMore)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                      SizedBox(width: 12),
                      Text('正在加载楼中楼回复…'),
                    ],
                  ),
                ),
              )
            else if (_hasMore)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: OutlinedButton(
                    onPressed: _loading ? null : _loadMore,
                    child: const Text('加载更多楼中楼回复'),
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 28)),
          ],
        ),
      ),
    );
  }
}

String _commentTime(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  if (now.year == local.year &&
      now.month == local.month &&
      now.day == local.day) {
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }
  return '${local.month}-${local.day}';
}

class DetailInlineLoadFailure extends StatelessWidget {
  const DetailInlineLoadFailure({
    super.key,
    required this.message,
    required this.onRetry,
  });

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        TextButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('重试'),
        ),
      ],
    ),
  );
}
