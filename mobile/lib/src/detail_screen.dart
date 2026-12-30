import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'comment_composer.dart';
import 'comment_drafts.dart';
import 'design_system.dart';
import 'detail_action_bar.dart';
import 'detail_comments.dart';
import 'detail_media_gallery.dart';
import 'detail_mutations.dart';
import 'forum_screen.dart';
import 'models.dart';
import 'profile_screen.dart';
import 'reading_preferences.dart';
import 'reading_state_store.dart';
import 'relationship_actions.dart';
import 'source_diagnostics.dart';
import 'structured_body.dart';

export 'media_preview_screen.dart';

class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.controller,
    required this.initialItem,
    this.readingStore,
    this.preferencesStore,
    this.draftStore,
  });

  final MixsocialController controller;
  final FeedItem initialItem;
  final ReadingStateStore? readingStore;
  final ReadingPreferencesStore? preferencesStore;
  final CommentDraftStore? draftStore;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  late FeedItem _item = widget.initialItem.copyWith(
    localSaved: widget.controller.isSaved(widget.initialItem),
  );
  FeedDetail? _detail;
  final ScrollController _scrollController = ScrollController();
  late final ReadingStateStore _readingStore =
      widget.readingStore ?? ReadingStateStore();
  late final ReadingPreferencesStore _preferencesStore =
      widget.preferencesStore ?? ReadingPreferencesStore();
  late final CommentDraftStore _drafts =
      widget.draftStore ?? CommentDraftStore();
  ReadingPreferences _readingPreferences = const ReadingPreferences();
  final Map<String, GlobalKey> _commentKeys = <String, GlobalKey>{};
  final Map<String, int> _commentPages = <String, int>{};
  DateTime? _lastReadingSave;
  bool _restoringPosition = true;
  bool _completed = false;
  bool _adDismissed = false;
  bool _showBackToTop = false;
  String _pageCursor = '';
  int _currentPage = 1;
  int _totalPages = 0;
  List<FeedComment> _comments = const <FeedComment>[];
  final _likes = CommentLikes();
  Object? _error;
  Object? _paginationError;
  bool _loading = true;
  bool _loadingMore = false;
  bool _working = false;
  bool _reverse = false;
  bool _onlyOriginalPoster = false;
  bool _hasMore = false;
  String _nextCursor = '';
  int _requestGeneration = 0;
  Future<FeedDetail>? _bodyRequest;
  Future<FeedDetail>? _commentsRequest;
  Future<void>? _initialComments;

  void _cancelRequests() {
    widget.controller.cancelDetail(_bodyRequest);
    widget.controller.cancelDetail(_commentsRequest);
    _bodyRequest = null;
    _commentsRequest = null;
    _initialComments = null;
  }

  late bool _following = widget.controller.isFollowing(
    _item.author.ref,
    fallback: _item.author.following,
  );

  ReadingState? _previousReading;

  Future<void> _continueThread() async {
    final previous = _previousReading;
    if (previous == null) return;
    var next = _comments
        .where((comment) => comment.floor > previous.floor)
        .firstOrNull;
    if (next == null && _hasMore) {
      await _loadMore();
      next = _comments
          .where((comment) => comment.floor > previous.floor)
          .firstOrNull;
    }
    if (!mounted) return;
    if (next == null) {
      showDetailMessage(context, '当前页未找到更高楼层，可继续加载或跳转页码');
      return;
    }
    await _restorePosition(
      ReadingState(
        anchorId: next.ref.id,
        floor: next.floor,
        updatedAt: DateTime.now(),
      ),
    );
  }

  bool get _canLike =>
      widget.controller.supports(_item.ref.source, SourceCapability.like) &&
      !(_item.ref.source == SourceId.zhihu &&
          _item.ref.contentKind == 'question');
  bool get _canFavorite => true;
  bool get _canComment =>
      _item.ref.source == SourceId.tieba ||
      widget.controller.supports(_item.ref.source, SourceCapability.comment);
  bool get _canReply =>
      _item.ref.source == SourceId.tieba ||
      widget.controller.supports(_item.ref.source, SourceCapability.reply);
  bool get _canFollow =>
      hasAuthorIdentity(_item.author) &&
      widget.controller.supports(_item.ref.source, SourceCapability.follow);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncFollowing);
    _scrollController.addListener(_loadMoreNearEnd);
    _scrollController.addListener(_scheduleReadingSave);
    unawaited(_restoreReadingAndLoad());
  }

  @override
  void dispose() {
    _cancelRequests();
    widget.controller.removeListener(_syncFollowing);
    _scrollController.dispose();
    super.dispose();
  }

  void _syncFollowing() {
    final value = widget.controller.isFollowing(
      _item.author.ref,
      fallback: _item.author.following,
    );
    if (mounted) {
      setState(() => _following = value);
    }
  }

  void _loadMoreNearEnd() {
    if (_scrollController.hasClients) {
      final shouldShowTop = _scrollController.offset > 680;
      if (shouldShowTop != _showBackToTop && mounted) {
        setState(() => _showBackToTop = shouldShowTop);
      }
    }
    if (!_restoringPosition &&
        _paginationError == null &&
        _error == null &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 520) {
      unawaited(_loadMore());
    }
  }

  Future<void> _restoreReadingAndLoad() async {
    final ref = _item.ref;
    final loading = ref.source == SourceId.tieba ? null : _load();
    try {
      await Future.wait<void>([
        _readingStore.get(ref.key).then((previous) {
          if (!mounted) return;
          setState(() {
            _previousReading = previous;
            _completed = previous?.completed ?? false;
            if (ref.source == SourceId.tieba) {
              _reverse = previous?.reverse ?? false;
              _onlyOriginalPoster = previous?.onlyOriginalPoster ?? false;
              if ((previous?.page ?? 1) > 1) _pageCursor = '${previous!.page}';
            }
          });
        }),
        _preferencesStore.read().then((preferences) {
          if (mounted) setState(() => _readingPreferences = preferences);
        }),
      ]);
    } catch (error) {
      sourceDiagnostics.record(ref.source, '读取阅读设置', error);
    }
    if (!mounted) return;
    await (loading ?? _load());
    if (!mounted) return;
    final previous = _previousReading;
    if (previous != null && _error == null) await _restorePosition(previous);
    if (!mounted) return;
    setState(() => _restoringPosition = false);
    _scheduleReadingSave();
  }

  Future<void> _restorePosition(ReadingState previous) async {
    if (previous.offset == 0 && previous.anchorId.isEmpty) return;
    final generation = _requestGeneration;
    if (previous.anchorId.isNotEmpty && _initialComments != null) {
      await _initialComments;
      if (!mounted || generation != _requestGeneration) return;
    }
    // Web cursors are session-dependent. Re-read a bounded number of pages to
    // locate the real comment instead of reusing a stale cursor or percentage.
    for (
      var attempt = 0;
      previous.anchorId.isNotEmpty &&
          !_comments.any((comment) => comment.ref.id == previous.anchorId) &&
          _item.ref.source == SourceId.xhs &&
          _hasMore &&
          attempt < 4;
      attempt++
    ) {
      await _loadMore();
      if (!mounted ||
          generation != _requestGeneration ||
          _paginationError != null) {
        return;
      }
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        generation != _requestGeneration ||
        !_scrollController.hasClients) {
      return;
    }
    if (previous.anchorId.isEmpty) {
      _scrollController.jumpTo(
        previous.offset.clamp(0, _scrollController.position.maxScrollExtent),
      );
      return;
    }
    if (!_comments.any((comment) => comment.ref.id == previous.anchorId)) {
      showDetailMessage(context, '原阅读回复暂未找到，已打开第 $_currentPage 页；可继续加载查找。');
      return;
    }
    // Sliver children are lazy. Walk viewport-sized chunks until the saved
    // concrete anchor is laid out, then restore its measured local offset.
    for (var attempt = 0; attempt < 60; attempt++) {
      final target = _commentKeys[previous.anchorId]?.currentContext
          ?.findRenderObject();
      if (target is RenderBox && target.hasSize) {
        final base = RenderAbstractViewport.of(
          target,
        ).getOffsetToReveal(target, 0).offset;
        _scrollController.jumpTo(
          (base + previous.offset).clamp(
            0,
            _scrollController.position.maxScrollExtent,
          ),
        );
        showDetailMessage(context, '已恢复上次阅读位置');
        return;
      }
      final position = _scrollController.position;
      final next = (position.pixels + position.viewportDimension * .75).clamp(
        0,
        position.maxScrollExtent,
      );
      if (next == position.pixels) break;
      _scrollController.jumpTo(next.toDouble());
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          generation != _requestGeneration ||
          !_scrollController.hasClients) {
        return;
      }
    }
    showDetailMessage(context, '已打开上次阅读页；回复布局有变化，请继续定位。');
  }

  ReadingState _captureReadingPosition() {
    final offset = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    FeedComment? anchor;
    var anchorOffset = 0.0;
    for (final comment in _comments) {
      final render = _commentKeys[comment.ref.id]?.currentContext
          ?.findRenderObject();
      if (render is! RenderBox || !render.hasSize) continue;
      final start = RenderAbstractViewport.of(
        render,
      ).getOffsetToReveal(render, 0).offset;
      if (start <= offset + 80 && start + render.size.height > offset) {
        anchor = comment;
        anchorOffset = start;
        break;
      }
    }
    return ReadingState(
      page: anchor == null
          ? _currentPage
          : _commentPages[anchor.ref.id] ?? _currentPage,
      offset: offset - anchorOffset,
      anchorId: anchor?.ref.id ?? '',
      floor: anchor?.floor ?? 0,
      replyCount: _item.stats.comments,
      reverse: _reverse,
      onlyOriginalPoster: _onlyOriginalPoster,
      completed: _completed,
      updatedAt: DateTime.now(),
    );
  }

  bool _onScrollEnd(ScrollEndNotification notification) {
    if (notification.depth == 0) _scheduleReadingSave(force: true);
    return false;
  }

  void _scheduleReadingSave({bool force = false}) {
    if (_restoringPosition || _loading || _detail == null) return;
    final now = DateTime.now();
    if (!force &&
        _lastReadingSave != null &&
        now.difference(_lastReadingSave!).inMilliseconds < 700) {
      return;
    }
    _lastReadingSave = now;
    _savePosition();
  }

  void _savePosition() {
    final source = _item.ref.source;
    unawaited(
      _readingStore
          .save(_item.key, _captureReadingPosition())
          .catchError(
            (Object error) => sourceDiagnostics.record(source, '保存阅读位置', error),
          ),
    );
  }

  Future<void> _toggleCompleted() async {
    final next = !_completed;
    try {
      await widget.controller.setCompleted(_item, next);
      if (!mounted) return;
      setState(() => _completed = next);
      showDetailMessage(context, _completed ? '已标记已读，稍后阅读列表保留记录' : '已标记未读');
    } catch (error) {
      if (mounted) {
        showDetailMessage(
          context,
          '更新阅读状态失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    }
  }

  Future<void> _showReadingPreferences() async {
    final result = await showDetailReadingPreferences(
      context,
      _readingPreferences,
    );
    if (result == null || !mounted) return;
    try {
      await _preferencesStore.save(result);
      if (mounted) setState(() => _readingPreferences = result);
    } catch (error) {
      if (mounted) {
        showDetailMessage(
          context,
          '保存阅读设置失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    }
  }

  Future<void> _choosePage() async {
    final page = await showThreadPageDialog(context, _currentPage, _totalPages);
    if (page == null || !mounted) return;
    final previousCursor = _pageCursor;
    _pageCursor = page == 1 ? '' : '$page';
    await _load();
    if (!mounted) return;
    if (_error != null) {
      _pageCursor = previousCursor;
      return;
    }
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _scheduleReadingSave();
  }

  bool _canPrefetchComments(ContentRef ref) {
    if (ref.source != SourceId.zhihu || ref.id.isEmpty) return false;
    return switch (ref.contentKind) {
      'article' || 'pin' => true,
      // contentKind also defaults untyped legacy refs to answer.
      'answer' =>
        ref.kind == 'answer' ||
            ref.token == 'answer' ||
            ref.url.contains('/answer/'),
      _ => false,
    };
  }

  Future<void> _load() async {
    if (!mounted) return;
    _cancelRequests();
    final generation = ++_requestGeneration;
    final likeSnapshot = _likes.snapshot();
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _paginationError = null;
    });
    final ref = _item.ref;
    final parallel = _canPrefetchComments(ref);
    Future<AsyncSnapshot<FeedDetail>>? initialComments;
    try {
      _bodyRequest = parallel
          ? widget.controller.detail(ref)
          : widget.controller.detailPage(
              ref,
              cursor: _pageCursor,
              reverse: _reverse,
              onlyOriginalPoster: _onlyOriginalPoster,
            );
      if (parallel) {
        // Capture early failures immediately, even while the body is pending.
        initialComments = _prefetchComments(ref);
      }
      final detail = await _bodyRequest!;
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _detail = detail;
        _item = _resolvedItem(detail.item);
        _comments = widget.controller.prepareComments(detail.comments);
        _currentPage = detail.currentPage > 1
            ? detail.currentPage
            : int.tryParse(_pageCursor) ?? 1;
        _totalPages = detail.totalPages;
        _commentPages.clear();
        for (final comment in _comments) {
          _commentPages[comment.ref.id] = _currentPage;
        }
        _likes.reconcile(_comments, likeSnapshot);
        final pending = parallel || detail.commentsPending;
        _hasMore = pending || (detail.hasMore && detail.nextCursor.isNotEmpty);
        _nextCursor = pending ? 'initial-comments' : detail.nextCursor;
        if (detail.commentsError.isNotEmpty) {
          _paginationError = StateError(detail.commentsError);
        }
        _following = widget.controller.isFollowing(
          _item.author.ref,
          fallback: _item.author.following,
        );
      });
      unawaited(_refreshFollowing());
    } catch (error) {
      if (mounted && generation == _requestGeneration) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loading = false);
        if (_error != null) {
          _cancelRequests();
        } else if (parallel || _detail!.commentsPending) {
          _initialComments = _loadMore(
            initialComments: initialComments,
            likeSnapshot: likeSnapshot,
          );
        }
      }
    }
  }

  Future<AsyncSnapshot<FeedDetail>> _prefetchComments(ContentRef ref) async {
    try {
      _commentsRequest = widget.controller.detailPage(
        ref,
        cursor: 'initial-comments',
      );
      return AsyncSnapshot.withData(
        ConnectionState.done,
        await _commentsRequest!,
      );
    } catch (error, stack) {
      return AsyncSnapshot.withError(ConnectionState.done, error, stack);
    }
  }

  Future<void> _loadMore({
    Future<AsyncSnapshot<FeedDetail>>? initialComments,
    Map<String, FeedComment>? likeSnapshot,
  }) async {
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
      _paginationError = null;
    });
    try {
      final FeedDetail page;
      if (initialComments != null) {
        page = (await initialComments).requireData;
      } else {
        _commentsRequest = widget.controller.detailPage(
          _item.ref,
          cursor: cursor,
          reverse: _reverse,
          onlyOriginalPoster: _onlyOriginalPoster,
        );
        page = await _commentsRequest!;
      }
      if (page.commentsError.isNotEmpty) throw StateError(page.commentsError);
      if (!mounted || generation != _requestGeneration) return;
      final seen = _comments.map((FeedComment item) => item.ref.id).toSet();
      setState(() {
        for (final comment in page.comments) {
          _commentPages.putIfAbsent(
            comment.ref.id,
            () => page.currentPage > 1
                ? page.currentPage
                : int.tryParse(cursor) ?? 1,
          );
        }
        if (page.totalPages > 0) _totalPages = page.totalPages;
        _comments = <FeedComment>[
          ..._comments,
          ...widget.controller
              .prepareComments(page.comments)
              .where(
                (FeedComment item) =>
                    item.ref.id.isEmpty || seen.add(item.ref.id),
              ),
        ];
        if (likeSnapshot != null) {
          _likes.reconcile(_comments, likeSnapshot);
        }
        _hasMore = page.hasMore;
        if (page.hasMore &&
            (page.nextCursor.isEmpty || page.nextCursor == cursor)) {
          _paginationError = StateError('回复分页暂未前进，请重试');
        } else {
          _nextCursor = page.nextCursor;
        }
      });
    } catch (error) {
      if (mounted && generation == _requestGeneration) {
        setState(() => _paginationError = error);
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _openAnswer(FeedItem item) {
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            DetailScreen(controller: widget.controller, initialItem: item),
      ),
    );
  }

  FeedItem _resolvedItem(FeedItem loaded) {
    var value = loaded.ref.id.isEmpty ? _item : loaded;
    if (widget.controller.hideMedia && value.media.isNotEmpty) {
      value = value.copyWith(media: const <MediaItem>[]);
    }
    return value.copyWith(localSaved: widget.controller.isSaved(value));
  }

  Future<void> _setThreadView({bool? reverse, bool? onlyOriginalPoster}) async {
    setState(() {
      _reverse = reverse ?? _reverse;
      _onlyOriginalPoster = onlyOriginalPoster ?? _onlyOriginalPoster;
      _comments = const <FeedComment>[];
      _detail = null;
      _hasMore = false;
      _nextCursor = '';
      _pageCursor = '';
      _currentPage = 1;
    });
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    await _load();
  }

  Future<void> _like() async {
    final value = !_item.liked;
    await _runAction(() async {
      await widget.controller.like(_item.ref, value);
      if (!mounted) return;
      setState(() => _item = _item.withLike(value));
    }, success: value ? '已点赞' : '已取消点赞');
  }

  Future<void> _favorite() async {
    final platform = _item.ref.source == SourceId.xhs;
    final value = !(platform
        ? _item.favorited
        : widget.controller.isSaved(_item));
    await _runAction(
      () async {
        final warning = await widget.controller.favorite(_item, value);
        if (!mounted) return;
        setState(
          () => _item = _item.withFavorite(
            platform: platform ? value : null,
            saved: widget.controller.isSaved(_item),
          ),
        );
        showDetailMessage(
          context,
          warning ??
              (platform
                  ? (value ? '已收藏到小红书' : '已取消小红书收藏')
                  : (value ? '已保存到本机' : '已移出本地收藏')),
        );
      },
      success: '',
      showSuccess: false,
    );
  }

  Future<void> _refreshFollowing() async {
    final profile = _item.author.ref;
    if (profile.source == SourceId.xhs || !profile.isIdentifiable) return;
    try {
      await widget.controller.readFollowing(profile);
    } catch (error) {
      sourceDiagnostics.record(profile.source, '关注状态', error);
    }
  }

  Future<void> _follow() async {
    final value = !_following;
    await _runAction(
      () async {
        final warning = await widget.controller.follow(
          _item.author.ref,
          value,
          author: _item.author,
        );
        if (!mounted) return;
        setState(() => _following = value);
        showDetailMessage(context, warning ?? (value ? '已关注' : '已取消关注'));
      },
      success: '',
      showSuccess: false,
    );
  }

  void _openForum() {
    if (_item.forumName.isEmpty) return;
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ForumScreen(controller: widget.controller, forum: _item.forumName),
      ),
    );
  }

  void _openTiebaInteraction() {
    if (_item.ref.source != SourceId.tieba) return;
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            TiebaInteractionScreen(controller: widget.controller, item: _item),
      ),
    );
  }

  void _openProfile() {
    if (!widget.controller.supportsProfile(_item.author.ref.source) ||
        _item.author.ref.id.isEmpty) {
      return;
    }
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ProfileScreen(controller: widget.controller, author: _item.author),
      ),
    );
  }

  void _openTopic(String topic) {
    widget.controller.requestSearchNavigation(SourceId.xhs, topic);
  }

  List<MediaItem> _allBodyImages(FeedDetail? detail) {
    final seen = <String>{};
    final htmlImages = detail == null || detail.contentHtml.isEmpty
        ? const <MediaItem>[]
        : parseReadingBlocks(detail.contentHtml)
              .where((block) => block.kind == 'image' && block.media != null)
              .map((block) => block.media!)
              .toList();
    return <MediaItem>[
          ...htmlImages,
          ..._item.media.where((m) => m.kind != 'video'),
        ]
        .where((m) => m.fullImageUrl.isNotEmpty && seen.add(m.fullImageUrl))
        .toList();
  }

  void _openImage(MediaItem media) => openDetailImage(
    context,
    _item.ref.source,
    media,
    _allBodyImages(_detail),
  );

  Future<void> _toggleLocalSave() => _runAction(() async {
    await widget.controller.setLocalSaved(
      _item,
      !widget.controller.isSaved(_item),
    );
    if (mounted) setState(() => _item = _resolvedItem(_item));
  }, success: '本地收藏已更新');

  void _scrollToTop() {
    if (!_scrollController.hasClients) return;
    unawaited(
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  Future<void> _composeAndSend({FeedComment? target}) async {
    if (_working) return;
    final capability = target == null
        ? SourceCapability.comment
        : SourceCapability.reply;
    final handoff = !widget.controller.supports(_item.ref.source, capability);
    setState(() => _working = true);
    try {
      final sent = await showCommentComposer(
        context,
        title: target == null ? '发表评论' : '回复 ${target.author.name}',
        hint: '友善交流，理性表达',
        replyPreview: target == null
            ? ''
            : '${target.floor > 0 ? '${target.floor}楼 · ' : ''}${target.author.name}：${target.body}',
        draftKey: CommentDraftStore.draftKey(_item.ref, target: target?.ref),
        drafts: _drafts,
        externalHandoff: handoff,
        onSend: (body) => handoff
            ? Clipboard.setData(ClipboardData(text: body))
            : target == null
            ? widget.controller.comment(_item.ref, body)
            : widget.controller.reply(_item.ref, target.ref, body),
      );
      if (!mounted || !sent) return;
      if (handoff) {
        showDetailMessage(context, '正文已复制，草稿保留；请在官方网页核对回复对象后手动发送');
        _openTiebaInteraction();
      } else {
        showDetailMessage(context, target == null ? '评论已发送' : '回复已发送');
        await _load();
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    required String success,
    bool showSuccess = true,
  }) async {
    if (!mounted || _working) return;
    setState(() => _working = true);
    try {
      await action();
      if (mounted && showSuccess) showDetailMessage(context, success);
    } catch (error) {
      if (mounted) {
        showDetailMessage(
          context,
          error is FormatException
              ? safeLocalMessage(error)
              : safeSourceMessage(error),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _allowAd() async {
    try {
      await widget.controller.settings.adFeedback.allow(widget.initialItem);
    } catch (error) {
      sourceDiagnostics.record(widget.initialItem.ref.source, '更新软广状态', error);
      if (mounted) {
        showDetailMessage(
          context,
          '更新软广状态失败：${safeLocalMessage(error)}',
          error: true,
        );
      }
    }
  }

  Widget _adBanner(FeedDetail detail) {
    final settings = widget.controller.settings;
    return ValueListenableBuilder<int>(
      valueListenable: settings.adFilterVersion,
      builder: (context, _, _) {
        final verdict = settings.classifyAd(
          widget.initialItem,
          detail: detail,
          comments: _comments,
        );
        if (!verdict.collapsed) return const SizedBox.shrink();
        return Card(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '疑似软广（命中：${verdict.reasons.join('、')}）',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [
                    TextButton(
                      onPressed: () => unawaited(_allowAd()),
                      child: const Text('不是广告'),
                    ),
                    IconButton(
                      tooltip: '关闭提示',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => setState(() => _adDismissed = true),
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

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final tiebaThread = _item.ref.source == SourceId.tieba;
    return Scaffold(
      appBar: AppBar(
        title: Text(_item.ref.source.label),
        actions: <Widget>[
          DetailActionMenu(
            controller: widget.controller,
            item: _item,
            detail: detail,
            initialItem: widget.initialItem,
            comments: _comments,
            onAdMarked: () {
              if (mounted && _adDismissed) setState(() => _adDismissed = false);
            },
            working: _working,
            completed: _completed,
            continueFloor: tiebaThread && !_reverse && !_onlyOriginalPoster
                ? _previousReading?.floor ?? 0
                : 0,
            onContinue: _continueThread,
            onLocalSave: _toggleLocalSave,
            onReadingSettings: _showReadingPreferences,
            onCompleted: _toggleCompleted,
            onTop: _scrollToTop,
            onForumTap: _openForum,
            threadActions: tiebaThread
                ? threadMenuEntries(
                    currentPage: _currentPage,
                    totalPages: _totalPages,
                    loading: _loading,
                    reverse: _reverse,
                    onlyOriginalPoster: _onlyOriginalPoster,
                    onChoosePage: _choosePage,
                    onReverse: (value) => _setThreadView(reverse: value),
                    onOnlyOriginalPoster: (value) =>
                        _setThreadView(onlyOriginalPoster: value),
                  )
                : const [],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: NotificationListener<ScrollEndNotification>(
          onNotification: _onScrollEnd,
          child: CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: <Widget>[
              if (_loading)
                const SliverToBoxAdapter(
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (_error != null && detail == null)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _DetailFailure(
                    error: safeSourceMessage(_error!),
                    onRetry: _load,
                  ),
                )
              else ...<Widget>[
                if (_error != null)
                  SliverToBoxAdapter(
                    child: DetailInlineLoadFailure(
                      message: '刷新失败：${safeSourceMessage(_error!)}',
                      onRetry: _loading ? null : _load,
                    ),
                  ),
                if (_item.media.isNotEmpty &&
                    (detail?.contentHtml.isEmpty ?? true))
                  SliverToBoxAdapter(
                    child: DetailMediaGallery(
                      item: _item,
                      onOpenImage: _openImage,
                      onOpenVideo: (MediaItem media) => Navigator.push<void>(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => DetailVideoScreen(
                            controller: widget.controller,
                            item: _item,
                            media: media,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (detail != null && !_adDismissed)
                  SliverToBoxAdapter(child: _adBanner(detail)),
                SliverToBoxAdapter(
                  child: DetailHeader(
                    item: _item,
                    body: detail?.body ?? _item.summary,
                    contentHtml: detail?.contentHtml ?? '',
                    showMedia: !widget.controller.hideMedia,
                    onImage: _openImage,
                    following: _following,
                    canFollow: _canFollow,
                    working: _working,
                    onFollow: _follow,
                    onForumTap: _openForum,
                    onAuthorTap: _openProfile,
                    canOpenProfile:
                        widget.controller.supportsProfile(
                          _item.author.ref.source,
                        ) &&
                        _item.author.ref.id.isNotEmpty,
                    onTopicTap: _openTopic,
                    readingPreferences: _readingPreferences,
                  ),
                ),
                if (_item.ref.source == SourceId.zhihu)
                  DetailAnswers(
                    key: ObjectKey(detail),
                    controller: widget.controller,
                    item: _item,
                    detail: detail,
                    onOpen: _openAnswer,
                  ),
                DetailComments(
                  controller: widget.controller,
                  item: _item,
                  comments: _comments,
                  likes: _likes,
                  drafts: _drafts,
                  generation: _requestGeneration,
                  anchorKey: (id) =>
                      _commentKeys.putIfAbsent(id, () => GlobalKey()),
                  loading: _loading,
                  loadingMore: _loadingMore,
                  hasMore: _hasMore,
                  paginationError: _paginationError,
                  currentPage: _currentPage,
                  totalPages: _totalPages,
                  previousCount: _previousReading?.replyCount ?? 0,
                  onlyOriginalPoster: _onlyOriginalPoster,
                  reverse: _reverse,
                  readingPreferences: _readingPreferences,
                  onChoosePage: _choosePage,
                  onLoadMore: _loadMore,
                  onReply: _canReply && !_working
                      ? (comment) => _composeAndSend(target: comment)
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              key: const Key('detail-back-to-top-fab'),
              tooltip: '返回顶部',
              onPressed: _scrollToTop,
              child: const Icon(Icons.vertical_align_top_rounded),
            )
          : null,
      bottomNavigationBar: DetailActionBar(
        item: _item,
        working: _working,
        canLike: _canLike,
        canFavorite: _canFavorite,
        canComment: _canComment,
        onLike: _like,
        onFavorite: _favorite,
        onComment: _composeAndSend,
        onOfficialInteraction: tiebaThread ? _openTiebaInteraction : null,
      ),
    );
  }
}

class _DetailFailure extends StatelessWidget {
  const _DetailFailure({required this.error, required this.onRetry});

  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return AppStateView(
      icon: Icons.error_outline_rounded,
      iconColor: Theme.of(context).colorScheme.error,
      title: '帖子加载失败',
      message: error,
      actionLabel: '重新加载',
      onAction: onRetry,
    );
  }
}
