import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'detail_content_tools.dart';
import 'detail_offline.dart';
import 'feed_widgets.dart';
import 'models.dart';
import 'relationship_actions.dart';
import 'media_tools.dart';
import 'reading_preferences.dart';
import 'social_text.dart';
import 'source_diagnostics.dart';
import 'structured_body.dart';

class DetailActionMenu extends StatefulWidget {
  const DetailActionMenu({
    super.key,
    required this.controller,
    required this.item,
    required this.detail,
    this.initialItem,
    this.comments,
    this.onAdMarked,
    required this.working,
    required this.completed,
    required this.continueFloor,
    required this.onContinue,
    required this.onLocalSave,
    required this.onReadingSettings,
    required this.onCompleted,
    required this.onTop,
    required this.onForumTap,
    required this.threadActions,
  });

  final MixsocialController controller;
  final FeedItem item;
  final FeedDetail? detail;
  final FeedItem? initialItem;
  final List<FeedComment>? comments;
  final VoidCallback? onAdMarked;
  final bool working;
  final bool completed;
  final int continueFloor;
  final VoidCallback onContinue;
  final VoidCallback onLocalSave;
  final VoidCallback onReadingSettings;
  final VoidCallback onCompleted;
  final VoidCallback onTop;
  final VoidCallback onForumTap;
  final List<PopupMenuEntry<String>> threadActions;

  @override
  State<DetailActionMenu> createState() => _DetailActionMenuState();
}

class _DetailActionMenuState extends State<DetailActionMenu> {
  final _offline = DetailOfflineActions();
  FeedItem get _item => widget.item;
  bool? _readLater;
  bool _readLaterWorking = true;
  int _readLaterGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadReadLater());
  }

  @override
  void didUpdateWidget(covariant DetailActionMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.key != oldWidget.item.key) {
      _readLater = null;
      _readLaterWorking = true;
      unawaited(_loadReadLater());
    }
  }

  @override
  void dispose() {
    _offline.dispose();
    super.dispose();
  }

  Future<void> _loadReadLater() async {
    if (!mounted) return;
    final generation = ++_readLaterGeneration;
    if (!_readLaterWorking) {
      setState(() => _readLaterWorking = true);
    }
    try {
      final value = await widget.controller.isReadLater(_item);
      if (mounted && generation == _readLaterGeneration) {
        setState(() => _readLater = value);
      }
    } catch (error) {
      if (mounted && generation == _readLaterGeneration) {
        showDetailMessage(
          context,
          '读取稍后阅读状态失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    } finally {
      if (mounted && generation == _readLaterGeneration) {
        setState(() => _readLaterWorking = false);
      }
    }
  }

  Future<void> _toggleReadLater() async {
    if (!mounted || _readLaterWorking) return;
    final current = _readLater;
    if (current == null) {
      await _loadReadLater();
      return;
    }
    final generation = ++_readLaterGeneration;
    setState(() => _readLaterWorking = true);
    try {
      await widget.controller.setReadLater(_item, !current);
      if (!mounted || generation != _readLaterGeneration) return;
      setState(() => _readLater = !current);
      showDetailMessage(context, current ? '已移出稍后阅读' : '已加入稍后阅读，可在“我的”中查看');
    } catch (error) {
      if (mounted && generation == _readLaterGeneration) {
        showDetailMessage(
          context,
          '更新稍后阅读失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    } finally {
      if (mounted && generation == _readLaterGeneration) {
        setState(() => _readLaterWorking = false);
      }
    }
  }

  Future<void> _copyContent({required bool link}) async {
    final value = link
        ? contentLink(_item.ref)
        : contentText(_item, body: widget.detail?.body);
    if (value == null || value.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) showDetailMessage(context, link ? '帖子链接已复制' : '正文已复制');
    } catch (error) {
      if (mounted) {
        showDetailMessage(
          context,
          '复制失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    }
  }

  Future<void> _shareContent() async {
    final link = contentLink(_item.ref);
    if (link == null) return;
    try {
      await MediaTools.shareText(link, title: _item.title);
    } catch (error) {
      if (mounted) {
        showDetailMessage(
          context,
          '分享失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    }
  }

  Future<void> _blockAuthor() async {
    final changed = await toggleAuthorBlock(
      context,
      widget.controller,
      _item.author,
    );
    if (!mounted || !changed) return;
    if (widget.controller.isAuthorBlocked(_item.author.ref)) {
      Navigator.pop(context);
    }
  }

  Future<void> _blockForum() async {
    final forum = _item.forumName;
    if (forum.isEmpty) return;
    final blocked = widget.controller.isForumBlocked(forum);
    if (!blocked) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => AlertDialog(
          title: Text('屏蔽 $forum吧？'),
          content: const Text('屏蔽后，这个吧的主题不会再出现在首页、搜索、历史和收藏列表中。'),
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
      if (confirmed != true || !mounted) return;
    }
    await widget.controller.setForumBlocked(forum, !blocked);
    if (!mounted) return;
    showDetailMessage(context, blocked ? '已解除屏蔽 $forum吧' : '已屏蔽 $forum吧');
    if (!blocked) Navigator.pop(context);
  }

  Future<void> _toggleAdMark() async {
    final feedback = widget.controller.settings.adFeedback;
    final card = widget.initialItem ?? _item;
    final wasConfirmed = feedback.isConfirmed(card.key);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      if (wasConfirmed) {
        await feedback.undo(card);
      } else {
        await feedback.mark(
          card,
          detail: widget.detail,
          comments: widget.comments,
        );
        widget.onAdMarked?.call();
      }
    } catch (error) {
      sourceDiagnostics.record(card.ref.source, '更新软广标记', error);
      if (mounted) {
        showDetailMessage(
          context,
          '更新软广标记失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
      return;
    }
    if (messenger == null || !messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(wasConfirmed ? '已撤销软广标记' : '已标记为软广'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              final future = wasConfirmed
                  ? feedback.mark(
                      card,
                      detail: widget.detail,
                      comments: widget.comments,
                    )
                  : feedback.undo(card);
              unawaited(
                future.then(
                  (_) {
                    if (wasConfirmed) widget.onAdMarked?.call();
                  },
                  onError: (Object error) {
                    sourceDiagnostics.record(card.ref.source, '更新软广标记', error);
                    if (messenger.mounted) {
                      messenger
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            content: Text(
                              '撤销软广操作失败：${safeLocalMessage(error)}',
                            ),
                          ),
                        );
                    }
                  },
                ),
              );
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: '更多操作',
    enabled: !widget.working,
    itemBuilder: (_) => <PopupMenuEntry<String>>[
      if (hasAuthorIdentity(_item.author))
        PopupMenuItem<String>(
          value: 'blockAuthor',
          onTap: _blockAuthor,
          child: Text(
            widget.controller.isAuthorBlocked(_item.author.ref)
                ? '解除屏蔽作者'
                : '屏蔽作者',
          ),
        ),
      PopupMenuItem<String>(
        value: 'markAd',
        onTap: () => unawaited(_toggleAdMark()),
        child: Text(
          widget.controller.settings.adFeedback.isConfirmed(
                (widget.initialItem ?? _item).key,
              )
              ? '撤销软广标记'
              : '标记为软广',
        ),
      ),
      ..._offline.entries(context, widget.controller, widget.detail),
      if (widget.continueFloor > 0)
        PopupMenuItem(
          value: 'continueThread',
          onTap: widget.onContinue,
          child: Text('继续追楼（上次 ${widget.continueFloor} 楼）'),
        ),
      if (_item.ref.source == SourceId.xhs)
        CheckedPopupMenuItem<String>(
          value: 'localSave',
          onTap: widget.onLocalSave,
          checked: widget.controller.isSaved(_item),
          child: const Text('保存到本机（独立于平台收藏）'),
        ),
      CheckedPopupMenuItem<String>(
        value: 'readLater',
        onTap: _toggleReadLater,
        enabled: !_readLaterWorking && _item.ref.id.isNotEmpty,
        checked: _readLater ?? false,
        child: Text(
          _readLaterWorking
              ? _readLater == null
                    ? '正在读取稍后阅读…'
                    : '正在更新稍后阅读…'
              : _readLater == null
              ? '重试读取稍后阅读状态'
              : _readLater!
              ? '移出稍后阅读'
              : '加入稍后阅读',
        ),
      ),
      PopupMenuItem<String>(
        value: 'copyLink',
        onTap: () => _copyContent(link: true),
        enabled: contentLink(_item.ref) != null,
        child: const Text('复制帖子链接'),
      ),
      PopupMenuItem<String>(
        value: 'copyText',
        onTap: () => _copyContent(link: false),
        enabled: contentText(_item, body: widget.detail?.body).isNotEmpty,
        child: const Text('复制正文'),
      ),
      PopupMenuItem<String>(
        value: 'share',
        onTap: _shareContent,
        enabled: contentLink(_item.ref) != null,
        child: const Text('分享帖子链接'),
      ),
      PopupMenuItem<String>(
        value: 'readingSettings',
        onTap: widget.onReadingSettings,
        child: Text('字号与行距'),
      ),
      CheckedPopupMenuItem<String>(
        value: 'completed',
        onTap: widget.onCompleted,
        checked: widget.completed,
        child: Text(widget.completed ? '标记未读' : '标记已读'),
      ),
      PopupMenuItem<String>(
        value: 'top',
        onTap: widget.onTop,
        child: Text('返回顶部'),
      ),
      if (_item.ref.source == SourceId.tieba) ...<PopupMenuEntry<String>>[
        const PopupMenuDivider(),
        ...widget.threadActions,
        if (_item.forumName.isNotEmpty)
          PopupMenuItem<String>(
            value: 'openForum',
            onTap: widget.onForumTap,
            child: Text('进入 ${_item.forumName}吧'),
          ),
        if (_item.forumName.isNotEmpty)
          PopupMenuItem<String>(
            value: 'blockForum',
            onTap: _blockForum,
            child: Text(
              widget.controller.isForumBlocked(_item.forumName)
                  ? '解除屏蔽 ${_item.forumName}吧'
                  : '屏蔽 ${_item.forumName}吧',
            ),
          ),
      ],
    ],
  );
}

Future<ReadingPreferences?> showDetailReadingPreferences(
  BuildContext context,
  ReadingPreferences initial,
) {
  var draft = initial;
  return showModalBottomSheet<ReadingPreferences>(
    context: context,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('阅读设置', style: Theme.of(context).textTheme.titleLarge),
              Text('字号 ${draft.fontSize.round()}'),
              Slider(
                key: const Key('reading-font-size'),
                value: draft.fontSize,
                min: 12,
                max: 26,
                divisions: 14,
                onChanged: (value) =>
                    update(() => draft = draft.copyWith(fontSize: value)),
              ),
              Text('行距 ${draft.lineHeight.toStringAsFixed(1)}'),
              Slider(
                key: const Key('reading-line-height'),
                value: draft.lineHeight,
                min: 1.2,
                max: 2.2,
                divisions: 10,
                onChanged: (value) =>
                    update(() => draft = draft.copyWith(lineHeight: value)),
              ),
              Text(
                '这是正文和评论的阅读预览。\n设置对贴吧、小红书和知乎共用。',
                style: TextStyle(
                  fontSize: draft.fontSize,
                  height: draft.lineHeight,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  TextButton(
                    onPressed: () =>
                        update(() => draft = const ReadingPreferences()),
                    child: const Text('恢复默认'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, draft),
                    child: const Text('应用'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Text? detailLocation(BuildContext context, String location, Author author) {
  final authorLocation = author.location;
  if (location.isEmpty && authorLocation.isEmpty) return null;
  final theme = Theme.of(context);
  return Text(
    location.isNotEmpty ? 'IP 属地：$location' : '作者 IP 属地：$authorLocation',
    style: theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    ),
  );
}

class DetailHeader extends StatelessWidget {
  const DetailHeader({
    super.key,
    required this.item,
    required this.body,
    this.contentHtml = '',
    this.showMedia = true,
    required this.onImage,
    required this.following,
    required this.canFollow,
    required this.working,
    required this.onFollow,
    required this.onForumTap,
    required this.onAuthorTap,
    required this.onTopicTap,
    required this.readingPreferences,
    required this.canOpenProfile,
  });

  final FeedItem item;
  final String body;
  final String contentHtml;
  final bool showMedia;
  final ValueChanged<MediaItem> onImage;
  final bool following;
  final bool canFollow;
  final bool working;
  final VoidCallback onFollow;
  final VoidCallback onForumTap;
  final VoidCallback onAuthorTap;
  final ValueChanged<String> onTopicTap;
  final ReadingPreferences readingPreferences;
  final bool canOpenProfile;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: InkWell(
                  onTap: canOpenProfile ? onAuthorTap : null,
                  borderRadius: BorderRadius.circular(28),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: <Widget>[
                        AuthorAvatar(author: item.author, radius: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.author.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              ?detailLocation(
                                context,
                                item.location,
                                item.author,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (canFollow)
                following
                    ? OutlinedButton(
                        onPressed: working ? null : onFollow,
                        child: const Text('已关注'),
                      )
                    : FilledButton(
                        onPressed: working ? null : onFollow,
                        child: const Text('关注'),
                      ),
            ],
          ),
          const SizedBox(height: 18),
          if (item.title.isNotEmpty) ...<Widget>[
            Text(
              item.title,
              style: Theme.of(
                context,
              ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
          ],
          if (contentHtml.isNotEmpty && contentHtml.length <= 2 * 1024 * 1024)
            StructuredBody(
              content: contentHtml,
              showImages: showMedia,
              source: item.ref.source,
              preferences: readingPreferences,
              onImage: onImage,
            )
          else if (body.isNotEmpty)
            SocialRichText(
              text: body,
              source: item.ref.source,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontSize: readingPreferences.fontSize,
                height: readingPreferences.lineHeight,
              ),
              onTopicTap: item.ref.source == SourceId.xhs ? onTopicTap : null,
            ),
          if (item.tags.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: item.tags
                  .map(
                    (String tag) => ActionChip(
                      label: Text('#$tag'),
                      onPressed: item.ref.source == SourceId.xhs
                          ? () => onTopicTap(tag)
                          : item.forumName.isEmpty
                          ? null
                          : onForumTap,
                    ),
                  )
                  .toList(),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            children: <Widget>[
              CompactStat(icon: Icons.favorite_border, value: item.stats.likes),
              CompactStat(
                icon: Icons.chat_bubble_outline,
                value: item.stats.comments,
              ),
              CompactStat(
                icon: Icons.bookmark_border,
                value: item.stats.favorites,
              ),
              if (item.stats.views > 0)
                CompactStat(
                  icon: Icons.visibility_outlined,
                  value: item.stats.views,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class DetailActionBar extends StatelessWidget {
  const DetailActionBar({
    super.key,
    required this.item,
    required this.working,
    required this.canLike,
    required this.canFavorite,
    required this.canComment,
    required this.onLike,
    required this.onFavorite,
    required this.onComment,
    this.onOfficialInteraction,
  });

  final FeedItem item;
  final bool working;
  final bool canLike;
  final bool canFavorite;
  final bool canComment;
  final VoidCallback onLike;
  final VoidCallback onFavorite;
  final VoidCallback onComment;
  final VoidCallback? onOfficialInteraction;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 10,
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: _ActionButton(
                  icon: item.liked ? Icons.favorite : Icons.favorite_border,
                  label: !canLike && onOfficialInteraction != null
                      ? '网页点赞'
                      : compactCount(item.stats.likes),
                  selected: item.liked,
                  tooltip: !canLike && onOfficialInteraction != null
                      ? '在贴吧官方页面点赞'
                      : '点赞',
                  onPressed: !working
                      ? canLike
                            ? onLike
                            : onOfficialInteraction
                      : null,
                ),
              ),
              Expanded(
                child: _ActionButton(
                  icon:
                      (item.ref.source == SourceId.xhs
                          ? item.favorited
                          : item.localSaved)
                      ? Icons.bookmark
                      : Icons.bookmark_border,
                  label: item.ref.source == SourceId.xhs ? '平台收藏' : '本地收藏',
                  tooltip: item.ref.source == SourceId.xhs
                      ? '收藏到小红书'
                      : '保存到本机，不改变平台收藏',
                  selected: item.ref.source == SourceId.xhs
                      ? item.favorited
                      : item.localSaved,
                  onPressed: canFavorite && !working ? onFavorite : null,
                ),
              ),
              Expanded(
                child: _ActionButton(
                  icon: Icons.chat_bubble_outline,
                  label: !canComment && onOfficialInteraction != null
                      ? '网页评论'
                      : '评论',
                  tooltip: !canComment && onOfficialInteraction != null
                      ? '在贴吧官方页面发表评论或回复'
                      : '评论',
                  onPressed: !working
                      ? canComment
                            ? onComment
                            : onOfficialInteraction
                      : null,
                ),
              ),
              if (working)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool selected;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final color = selected ? Theme.of(context).colorScheme.primary : null;
    return Tooltip(
      message: tooltip ?? '',
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, color: color),
        label: Text(label, maxLines: 1, style: TextStyle(color: color)),
      ),
    );
  }
}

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

class DetailAnswers extends StatefulWidget {
  const DetailAnswers({
    super.key,
    required this.controller,
    required this.item,
    required this.detail,
    required this.onOpen,
  });

  final MixsocialController controller;
  final FeedItem item;
  final FeedDetail? detail;
  final ValueChanged<FeedItem> onOpen;

  @override
  State<DetailAnswers> createState() => _DetailAnswersState();
}

class _DetailAnswersState extends State<DetailAnswers> {
  late final _answers = List<FeedItem>.of(widget.detail?.answers ?? const []);
  late String _answersCursor = widget.detail?.answersNextCursor ?? '';
  late bool _answersMore = widget.detail?.answersHasMore ?? false;
  bool _answersLoading = false;
  Object? _answersError;
  int _generation = 0;

  @override
  void didUpdateWidget(covariant DetailAnswers oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.detail != oldWidget.detail) {
      _generation++;
      _answers
        ..clear()
        ..addAll(widget.detail?.answers ?? const []);
      _answersCursor = widget.detail?.answersNextCursor ?? '';
      _answersMore = widget.detail?.answersHasMore ?? false;
      _answersLoading = false;
      _answersError = null;
    }
  }

  Future<void> _loadAnswers() async {
    if (_answersLoading || !_answersMore) return;
    final generation = _generation;
    final cursor = _answersCursor;
    setState(() {
      _answersLoading = true;
      _answersError = null;
    });
    try {
      final page = await widget.controller.answers(
        widget.item.ref,
        cursor: cursor,
      );
      if (!mounted || generation != _generation) return;
      final seen = _answers.map((item) => item.key).toSet();
      setState(() {
        _answers.addAll(page.items.where((item) => seen.add(item.key)));
        _answersMore = page.hasMore;
        if (page.hasMore &&
            (page.nextCursor.isEmpty || page.nextCursor == cursor)) {
          _answersError = StateError('回答分页暂未前进，请重试');
        } else {
          _answersCursor = page.nextCursor;
        }
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _answersError = error);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _answersLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final answers = widget.controller.prepareItems(_answers);
    return SliverMainAxisGroup(
      slivers: [
        if (item.ref.source == SourceId.zhihu &&
            item.ref.contentKind == 'answer' &&
            item.ref.parentId.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.question_answer_outlined),
                label: const Text('查看问题与其他回答'),
                onPressed: () => widget.onOpen(
                  FeedItem(
                    ref: ContentRef(
                      source: SourceId.zhihu,
                      id: item.ref.parentId,
                      kind: 'question',
                      token: 'question',
                      url:
                          'https://www.zhihu.com/question/${item.ref.parentId}',
                    ),
                    title: item.title,
                    author: item.author,
                    stats: const ItemStats(),
                  ),
                ),
              ),
            ),
          ),
        if (item.ref.source == SourceId.zhihu &&
            item.ref.contentKind == 'question') ...[
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                '回答 · 默认排序',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: answers.length,
            itemBuilder: (context, index) {
              final answer = answers[index];
              return ListTile(
                key: ValueKey('answer-${answer.key}'),
                leading: AuthorAvatar(author: answer.author, radius: 18),
                title: Text(answer.author.name),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ?detailLocation(context, answer.location, answer.author),
                    Text(
                      answer.summary,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '${answer.stats.likes} 赞同 · ${answer.stats.comments} 评论',
                    ),
                  ],
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => widget.onOpen(answer),
              );
            },
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  if (_answersError != null)
                    Text(safeSourceMessage(_answersError!)),
                  if (_answersMore)
                    OutlinedButton(
                      onPressed: _answersLoading ? null : _loadAnswers,
                      child: Text(
                        _answersLoading
                            ? '正在加载回答…'
                            : _answersError == null
                            ? '继续阅读更多回答'
                            : '重试加载回答',
                      ),
                    ),
                  if (answers.isEmpty && !_answersMore) const Text('暂无可读取的回答'),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

void showDetailMessage(
  BuildContext context,
  String message, {
  bool error = false,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: error ? Theme.of(context).colorScheme.error : null,
    ),
  );
}
