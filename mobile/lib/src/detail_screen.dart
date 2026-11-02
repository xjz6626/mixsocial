import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'app_controller.dart';
import 'comment_composer.dart';
import 'comment_drafts.dart';
import 'design_system.dart';
import 'detail_content_tools.dart';
import 'detail_media_screens.dart';
import 'feed_widgets.dart';
import 'forum_screen.dart';
import 'media_preview_screen.dart';
import 'models.dart';
import 'relationship_actions.dart';
import 'media_tools.dart';
import 'network_media.dart';
import 'profile_screen.dart';
import 'reading_preferences.dart';
import 'reading_state_store.dart';
import 'social_text.dart';
import 'source_diagnostics.dart';
import 'structured_body.dart';
import 'offline_store.dart';
import 'offline_screen.dart';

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
  List<FeedItem> _answers = [];
  String _answersCursor = '';
  bool _answersMore = false;
  bool _answersLoading = false;
  Object? _answersError;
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
  String _pageCursor = '';
  int _currentPage = 1;
  int _totalPages = 0;
  List<FeedComment> _comments = const <FeedComment>[];
  final Map<String, FeedComment> _commentLikeUpdates = <String, FeedComment>{};
  final Set<String> _pendingCommentLikes = <String>{};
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
  bool? _readLater;
  bool _readLaterWorking = true;
  late bool _following = widget.controller.isFollowing(
    _item.author.ref,
    fallback: _item.author.following,
  );

  ReadingState? _previousReading;
  final Map<String, List<FeedComment>> _inlineReplies = {};
  final Set<String> _expandedReplies = {};
  final Set<String> _loadingReplies = {};
  final Set<String> _longReplies = {};
  bool _offlineCancelled = false;
  bool _offlineSaving = false;
  bool _showBackToTop = false;

  Future<void> _downloadOffline() async {
    final detail = _detail;
    if (detail == null || _offlineSaving) return;
    final seen = <String>{};
    final images = [
      ...detail.item.media.where((media) => media.kind == 'image'),
      ...parseReadingBlocks(
        detail.contentHtml,
      ).where((block) => block.media != null).map((block) => block.media!),
    ].where((media) => seen.add(media.fullImageUrl)).toList();
    final selected = <int>{};
    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('下载离线正文与图片'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                const Text('正文始终保存，可额外选择最多 6 张图片。评论、视频不下载；已有副本仅在全部下载成功后替换。'),
                for (var index = 0; index < images.length; index++)
                  CheckboxListTile(
                    title: Text('图片 ${index + 1}'),
                    subtitle: Text(
                      '${images[index].width} × ${images[index].height}',
                    ),
                    value: selected.contains(index),
                    onChanged: (value) => update(() {
                      if (value! && selected.length < 6) {
                        selected.add(index);
                      } else {
                        selected.remove(index);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('下载'),
            ),
          ],
        ),
      ),
    );
    if (proceed != true || !mounted) return;
    setState(() {
      _offlineSaving = true;
      _offlineCancelled = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(minutes: 5),
        content: Text('正在下载正文和 ${selected.length} 张图片…'),
        action: SnackBarAction(
          label: '取消',
          onPressed: () => _offlineCancelled = true,
        ),
      ),
    );
    try {
      final downloaded = <String, Uint8List>{};
      for (final index in selected) {
        if (!mounted || _offlineCancelled) return;
        final media = images[index];
        Uint8List? bytes;
        for (final url
            in mediaImageCandidates(
                  media,
                  detail.item.ref.source,
                  MediaImageQuality.detail,
                )
                .where(
                  (url) => isSupportedDownloadUrl(url, detail.item.ref.source),
                )
                .take(3)) {
          try {
            bytes = await MixsocialCore.fetchImage(
              url,
              headers: mediaRequestHeaders(detail.item.ref.source),
              maxDimension: 2560,
            );
            break;
          } catch (_) {
            continue;
          }
        }
        if (bytes == null) {
          throw const FormatException('有图片下载失败，原有离线副本保留，请稍后重试');
        }
        downloaded[media.fullImageUrl] = bytes;
      }
      if (!mounted || _offlineCancelled) return;
      await OfflineStore().save(detail, downloaded);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: const Text('已保存离线副本'),
              action: SnackBarAction(
                label: '打开',
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        OfflineLibraryScreen(controller: widget.controller),
                  ),
                ),
              ),
            ),
          );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        _showMessage(safeLocalMessage(error), error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _offlineSaving = false);
        if (_offlineCancelled) {
          ScaffoldMessenger.of(context).hideCurrentSnackBar();
          _showMessage('已取消下载，原有副本保留');
        }
      }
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
    final generation = _requestGeneration;
    setState(() => _loadingReplies.add(id));
    try {
      final page = await widget.controller.floorReplies(comment.ref);
      if (!mounted || generation != _requestGeneration) return;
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
      if (mounted) {
        _showMessage(
          '楼中楼加载失败，可再次点按重试：${safeSourceMessage(error)}',
          error: true,
        );
      }
    } finally {
      _loadingReplies.remove(id);
      if (mounted) setState(() {});
    }
  }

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
      _showMessage('当前页未找到更高楼层，可继续加载或跳转页码');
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
  bool get _canLikeComment => widget.controller.supports(
    _item.ref.source,
    SourceCapability.commentLike,
  );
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
    unawaited(_loadReadLater());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncFollowing);
    if (!_restoringPosition && _detail != null) {
      unawaited(
        _readingStore
            .save(_item.key, _captureReadingPosition())
            .catchError((Object _) {}),
      );
    }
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
    ReadingState? previous;
    try {
      previous = await _readingStore.get(_item.key);
      _previousReading = previous;
      final preferences = await _preferencesStore.read();
      if (!mounted) return;
      setState(() {
        _readingPreferences = preferences;
        _completed = previous?.completed ?? false;
        _reverse = previous?.reverse ?? false;
        _onlyOriginalPoster = previous?.onlyOriginalPoster ?? false;
        if (_item.ref.source == SourceId.tieba && (previous?.page ?? 1) > 1) {
          _pageCursor = '${previous!.page}';
        }
      });
    } catch (_) {
      // Reading preferences must never prevent opening a remote thread.
    }
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    if (previous != null && _error == null) await _restorePosition(previous);
    if (!mounted) return;
    setState(() => _restoringPosition = false);
    _scheduleReadingSave();
  }

  Future<void> _restorePosition(ReadingState previous) async {
    if (previous.offset == 0 && previous.anchorId.isEmpty) return;
    final generation = _requestGeneration;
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
      _showMessage('原阅读回复暂未找到，已打开第 $_currentPage 页；可继续加载查找。');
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
        _showMessage('已恢复上次阅读位置');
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
    _showMessage('已打开上次阅读页；回复布局有变化，请继续定位。');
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

  void _scheduleReadingSave() {
    if (_restoringPosition || _loading || _detail == null) return;
    final now = DateTime.now();
    if (_lastReadingSave != null &&
        now.difference(_lastReadingSave!).inMilliseconds < 700) {
      return;
    }
    _lastReadingSave = now;
    unawaited(
      _readingStore
          .save(_item.key, _captureReadingPosition())
          .catchError((Object _) {}),
    );
  }

  Future<void> _toggleCompleted() async {
    try {
      await _readingStore.setCompleted(_item.key, !_completed);
      if (!mounted) return;
      setState(() => _completed = !_completed);
      _showMessage(_completed ? '已标记已读，稍后阅读列表保留记录' : '已标记未读');
    } catch (error) {
      if (mounted) {
        _showMessage('更新阅读状态失败：${safeLocalMessage(error)}', error: true);
      }
    }
  }

  Future<void> _showReadingPreferences() async {
    var draft = _readingPreferences;
    final result = await showModalBottomSheet<ReadingPreferences>(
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
    if (result == null || !mounted) return;
    try {
      await _preferencesStore.save(result);
      if (mounted) setState(() => _readingPreferences = result);
    } catch (error) {
      if (mounted) {
        _showMessage('保存阅读设置失败：${safeLocalMessage(error)}', error: true);
      }
    }
  }

  Future<void> _choosePage() async {
    var input = '$_currentPage';
    final maxPage = _totalPages > 0 ? _totalPages : 100000;
    String? error;
    final page = await showDialog<int>(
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
              labelText: _totalPages > 0
                  ? '第 1～$_totalPages 页'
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

  Future<void> _shareContent() async {
    final link = contentLink(_item.ref);
    if (link == null) return;
    try {
      await MediaTools.shareText(link, title: _item.title);
    } catch (error) {
      if (mounted) _showMessage('分享失败：${safeLocalMessage(error)}', error: true);
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_requestGeneration;
    final likeSnapshot = Map<String, FeedComment>.of(_commentLikeUpdates);
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _paginationError = null;
    });
    try {
      final detail = await widget.controller.detailPage(
        _item.ref,
        cursor: _pageCursor,
        reverse: _reverse,
        onlyOriginalPoster: _onlyOriginalPoster,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _inlineReplies.clear();
        _expandedReplies.clear();
        _longReplies.clear();
        _detail = detail;
        _answers = detail.answers;
        _answersCursor = detail.answersNextCursor;
        _answersMore = detail.answersHasMore;
        _answersLoading = false;
        _answersError = null;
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
        _reconcileCommentLikes(_comments, _commentLikeUpdates, likeSnapshot);
        _hasMore =
            detail.commentsPending ||
            (detail.hasMore && detail.nextCursor.isNotEmpty);
        _nextCursor = detail.commentsPending
            ? 'initial-comments'
            : detail.nextCursor;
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
        if (_detail?.commentsPending == true && _error == null) {
          unawaited(_loadMore());
        }
      }
    }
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
      _paginationError = null;
    });
    try {
      final page = await widget.controller.detailPage(
        _item.ref,
        cursor: cursor,
        reverse: _reverse,
        onlyOriginalPoster: _onlyOriginalPoster,
      );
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

  Future<void> _loadReadLater() async {
    if (!mounted) return;
    setState(() => _readLaterWorking = true);
    try {
      final value = await widget.controller.isReadLater(_item);
      if (mounted) setState(() => _readLater = value);
    } catch (error) {
      if (mounted) {
        _showMessage('读取稍后阅读状态失败：${safeLocalMessage(error)}', error: true);
      }
    } finally {
      if (mounted) setState(() => _readLaterWorking = false);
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

  Future<void> _loadAnswers() async {
    if (_answersLoading || !_answersMore) return;
    final generation = _requestGeneration;
    final cursor = _answersCursor;
    setState(() {
      _answersLoading = true;
      _answersError = null;
    });
    try {
      final page = await widget.controller.zhihu.answers(
        _item.ref,
        cursor: cursor,
      );
      if (!mounted || generation != _requestGeneration) return;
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
      if (mounted && generation == _requestGeneration) {
        setState(() => _answersError = error);
      }
    } finally {
      if (mounted && generation == _requestGeneration) {
        setState(() => _answersLoading = false);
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
    setState(() => _readLaterWorking = true);
    try {
      await widget.controller.setReadLater(_item, !current);
      if (!mounted) return;
      setState(() => _readLater = !current);
      _showMessage(current ? '已移出稍后阅读' : '已加入稍后阅读，可在“我的”中查看');
    } catch (error) {
      if (mounted) {
        _showMessage('更新稍后阅读失败：${safeLocalMessage(error)}', error: true);
      }
    } finally {
      if (mounted) setState(() => _readLaterWorking = false);
    }
  }

  Future<void> _copyContent({required bool link}) async {
    final value = link
        ? contentLink(_item.ref)
        : contentText(_item, body: _detail?.body);
    if (value == null || value.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) _showMessage(link ? '帖子链接已复制' : '正文已复制');
    } catch (error) {
      if (mounted) _showMessage('复制失败：${safeLocalMessage(error)}', error: true);
    }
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
      setState(() {
        _item = _item.copyWith(
          liked: value,
          stats: _item.stats.copyWith(
            likes: _changedCount(_item.stats.likes, _item.liked, value),
          ),
        );
      });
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
        setState(() {
          _item = _item.copyWith(
            favorited: platform ? value : _item.favorited,
            localSaved: widget.controller.isSaved(_item),
            stats: _item.stats.copyWith(
              favorites: platform
                  ? _changedCount(_item.stats.favorites, _item.favorited, value)
                  : _item.stats.favorites,
            ),
          );
        });
        _showMessage(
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
        _showMessage(warning ?? (value ? '已关注' : '已取消关注'));
      },
      success: '',
      showSuccess: false,
    );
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
    _showMessage(blocked ? '已解除屏蔽 $forum吧' : '已屏蔽 $forum吧');
    if (!blocked) Navigator.pop(context);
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
          ..._item.media.where((m) => m.kind == 'image'),
        ]
        .where((m) => m.fullImageUrl.isNotEmpty && seen.add(m.fullImageUrl))
        .toList();
  }

  void _openImage(SourceId source, MediaItem media, {List<MediaItem>? items}) {
    final gallery = items ?? _allBodyImages(_detail);
    unawaited(
      openMediaPreview(context, source: source, media: media, images: gallery),
    );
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
          contentRef: _item.ref,
          comment: comment,
          originalPosterId: _item.author.id,
          onCommentChanged: _rememberCommentLike,
          commentLikeUpdates: _commentLikeUpdates,
          pendingCommentLikes: _pendingCommentLikes,
          onCommentLikeStatusChanged: _commentLikeStatusChanged,
          drafts: _drafts,
          readingPreferences: _readingPreferences,
        ),
      ),
    );
  }

  void _rememberCommentLike(FeedComment comment) {
    if (!mounted) return;
    setState(() => _commentLikeUpdates[comment.ref.id] = comment);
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
    if (!_pendingCommentLikes.add(comment.ref.id)) return;
    final value = comment.liked != true;
    setState(() {});
    try {
      await widget.controller.commentLike(_item.ref, comment.ref, value);
      _rememberCommentLike(_confirmedCommentLike(comment, value));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
      }
    } finally {
      _pendingCommentLikes.remove(comment.ref.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _comment() async {
    await _composeAndSend();
  }

  Future<void> _reply(FeedComment comment) async {
    await _composeAndSend(target: comment);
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
        _showMessage('正文已复制，草稿保留；请在官方网页核对回复对象后手动发送');
        _openTiebaInteraction();
      } else {
        _showMessage(target == null ? '评论已发送' : '回复已发送');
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
      if (mounted && showSuccess) _showMessage(success);
    } catch (error) {
      if (mounted) {
        _showMessage(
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

  void _showMessage(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  int _changedCount(int current, bool oldValue, bool newValue) {
    if (oldValue == newValue) return current;
    return (current + (newValue ? 1 : -1)).clamp(0, 1 << 31);
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final comments = widget.controller.prepareComments(
      _comments
          .map(
            (comment) => _expandedReplies.contains(comment.ref.id)
                ? comment.copyWith(replies: _inlineReplies[comment.ref.id])
                : comment,
          )
          .map(
            (comment) => _withCommentLikeUpdates(comment, _commentLikeUpdates),
          )
          .toList(),
    );
    final answers = widget.controller.prepareItems(_answers);
    final tiebaThread = _item.ref.source == SourceId.tieba;
    return Scaffold(
      appBar: AppBar(
        title: Text(_item.ref.source.label),
        actions: <Widget>[
          PopupMenuButton<String>(
            tooltip: '更多操作',
            enabled: !_working,
            onSelected: (String action) {
              switch (action) {
                case 'offline':
                  unawaited(_downloadOffline());
                  break;
                case 'offlineLibrary':
                  Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          OfflineLibraryScreen(controller: widget.controller),
                    ),
                  );
                  break;
                case 'continueThread':
                  unawaited(_continueThread());
                  break;
                case 'localSave':
                  unawaited(
                    _runAction(() async {
                      await widget.controller.setLocalSaved(
                        _item,
                        !widget.controller.isSaved(_item),
                      );
                      if (mounted) setState(() => _item = _resolvedItem(_item));
                    }, success: '本地收藏已更新'),
                  );
                  break;
                case 'readLater':
                  unawaited(_toggleReadLater());
                  break;
                case 'copyLink':
                  unawaited(_copyContent(link: true));
                  break;
                case 'copyText':
                  unawaited(_copyContent(link: false));
                  break;
                case 'share':
                  unawaited(_shareContent());
                  break;
                case 'readingSettings':
                  unawaited(_showReadingPreferences());
                  break;
                case 'completed':
                  unawaited(_toggleCompleted());
                  break;
                case 'jumpPage':
                  unawaited(_choosePage());
                  break;
                case 'top':
                  if (_scrollController.hasClients) {
                    unawaited(
                      _scrollController.animateTo(
                        0,
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeOut,
                      ),
                    );
                  }
                  break;
                case 'reverse':
                  unawaited(_setThreadView(reverse: !_reverse));
                  break;
                case 'onlyOriginalPoster':
                  unawaited(
                    _setThreadView(onlyOriginalPoster: !_onlyOriginalPoster),
                  );
                  break;
                case 'blockForum':
                  unawaited(_blockForum());
                  break;
                case 'blockAuthor':
                  unawaited(_blockAuthor());
                  break;
                case 'openForum':
                  _openForum();
                  break;
              }
            },
            itemBuilder: (_) => <PopupMenuEntry<String>>[
              if (hasAuthorIdentity(_item.author))
                PopupMenuItem<String>(
                  value: 'blockAuthor',
                  child: Text(
                    widget.controller.isAuthorBlocked(_item.author.ref)
                        ? '解除屏蔽作者'
                        : '屏蔽作者',
                  ),
                ),
              PopupMenuItem(
                value: 'offline',
                enabled: _detail != null && !_offlineSaving,
                child: Text(_offlineSaving ? '正在下载…' : '下载离线正文与图片'),
              ),
              const PopupMenuItem(
                value: 'offlineLibrary',
                child: Text('管理离线下载'),
              ),
              if (tiebaThread &&
                  (_previousReading?.floor ?? 0) > 0 &&
                  !_reverse &&
                  !_onlyOriginalPoster)
                PopupMenuItem(
                  value: 'continueThread',
                  child: Text('继续追楼（上次 ${_previousReading!.floor} 楼）'),
                ),
              if (_item.ref.source == SourceId.xhs)
                CheckedPopupMenuItem<String>(
                  value: 'localSave',
                  checked: widget.controller.isSaved(_item),
                  child: const Text('保存到本机（独立于平台收藏）'),
                ),
              CheckedPopupMenuItem<String>(
                value: 'readLater',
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
                enabled: contentLink(_item.ref) != null,
                child: const Text('复制帖子链接'),
              ),
              PopupMenuItem<String>(
                value: 'copyText',
                enabled: contentText(_item, body: _detail?.body).isNotEmpty,
                child: const Text('复制正文'),
              ),
              PopupMenuItem<String>(
                value: 'share',
                enabled: contentLink(_item.ref) != null,
                child: const Text('分享帖子链接'),
              ),
              const PopupMenuItem<String>(
                value: 'readingSettings',
                child: Text('字号与行距'),
              ),
              CheckedPopupMenuItem<String>(
                value: 'completed',
                checked: _completed,
                child: Text(_completed ? '标记未读' : '标记已读'),
              ),
              const PopupMenuItem<String>(value: 'top', child: Text('返回顶部')),
              if (tiebaThread) ...<PopupMenuEntry<String>>[
                const PopupMenuDivider(),
                PopupMenuItem<String>(
                  value: 'jumpPage',
                  enabled: !_loading,
                  child: Text(
                    _totalPages > 0
                        ? '跳转页码（$_currentPage/$_totalPages）'
                        : '跳转页码（第 $_currentPage 页）',
                  ),
                ),
                CheckedPopupMenuItem<String>(
                  value: 'reverse',
                  enabled: !_loading,
                  checked: _reverse,
                  child: const Text('倒序浏览'),
                ),
                CheckedPopupMenuItem<String>(
                  value: 'onlyOriginalPoster',
                  enabled: !_loading,
                  checked: _onlyOriginalPoster,
                  child: const Text('只看楼主'),
                ),
                if (_item.forumName.isNotEmpty)
                  PopupMenuItem<String>(
                    value: 'openForum',
                    child: Text('进入 ${_item.forumName}吧'),
                  ),
                if (_item.forumName.isNotEmpty)
                  PopupMenuItem<String>(
                    value: 'blockForum',
                    child: Text(
                      widget.controller.isForumBlocked(_item.forumName)
                          ? '解除屏蔽 ${_item.forumName}吧'
                          : '屏蔽 ${_item.forumName}吧',
                    ),
                  ),
              ],
            ],
          ),
        ],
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
                  child: _InlineLoadFailure(
                    message: '刷新失败：${safeSourceMessage(_error!)}',
                    onRetry: _loading ? null : _load,
                  ),
                ),
              if (_item.media.isNotEmpty &&
                  (detail?.contentHtml.isEmpty ?? true))
                SliverToBoxAdapter(
                  child: _MediaCarousel(
                    item: _item,
                    onOpenImage: (MediaItem media) =>
                        _openImage(_item.ref.source, media),
                    onOpenVideo: (MediaItem media) => Navigator.push<void>(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => VideoScreen(
                          controller: widget.controller,
                          item: _item,
                          media: media,
                        ),
                      ),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: _DetailHeader(
                  item: _item,
                  body: detail?.body ?? _item.summary,
                  contentHtml: detail?.contentHtml ?? '',
                  showMedia: !widget.controller.hideMedia,
                  onImage: (media) => _openImage(_item.ref.source, media),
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
              if (_item.ref.source == SourceId.zhihu &&
                  _item.ref.contentKind == 'answer' &&
                  _item.ref.parentId.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.question_answer_outlined),
                      label: const Text('查看问题与其他回答'),
                      onPressed: () => _openAnswer(
                        FeedItem(
                          ref: ContentRef(
                            source: SourceId.zhihu,
                            id: _item.ref.parentId,
                            kind: 'question',
                            token: 'question',
                            url:
                                'https://www.zhihu.com/question/${_item.ref.parentId}',
                          ),
                          title: _item.title,
                          author: _item.author,
                          stats: const ItemStats(),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_item.ref.source == SourceId.zhihu &&
                  _item.ref.contentKind == 'question') ...[
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      '回答 · 默认排序',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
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
                      onTap: () => _openAnswer(answer),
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
                        if (answers.isEmpty && !_answersMore)
                          const Text('暂无可读取的回答'),
                      ],
                    ),
                  ),
                ),
              ],
              PinnedHeaderSliver(
                child: _CommentsHeader(
                  commentCount: comments.length,
                  tiebaThread: tiebaThread,
                  currentPage: _currentPage,
                  totalPages: _totalPages,
                  onlyOriginalPoster: _onlyOriginalPoster,
                  reverse: _reverse,
                  loading: _loading,
                  onChoosePage: _choosePage,
                  onToggleOnlyOriginalPoster: () => unawaited(
                    _setThreadView(onlyOriginalPoster: !_onlyOriginalPoster),
                  ),
                  onToggleReverse: () =>
                      unawaited(_setThreadView(reverse: !_reverse)),
                ),
              ),
              if (tiebaThread &&
                  _previousReading != null &&
                  (_previousReading!.floor > 0 ||
                      _item.stats.comments > _previousReading!.replyCount))
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                    child: Card(
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.bookmark_added_outlined,
                              size: 18,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _item.stats.comments >
                                            _previousReading!.replyCount &&
                                        _previousReading!.replyCount > 0
                                    ? '回复数比上次打开多 ${_item.stats.comments - _previousReading!.replyCount} 条${_previousReading!.floor > 0 ? '（上次读到 ${_previousReading!.floor} 楼）' : ''}'
                                    : '上次读到第 ${_previousReading!.floor} 楼',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSecondaryContainer,
                                    ),
                              ),
                            ),
                            if (_previousReading!.floor > 0 &&
                                !_reverse &&
                                !_onlyOriginalPoster)
                              TextButton(
                                key: const Key('continue-thread-banner-button'),
                                onPressed: _continueThread,
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: const Text('继续追楼'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (comments.isEmpty &&
                  !_loading &&
                  !_loadingMore &&
                  _paginationError == null)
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
                    return KeyedSubtree(
                      key: comment.ref.id.isEmpty
                          ? null
                          : _commentKeys.putIfAbsent(
                              comment.ref.id,
                              () => GlobalKey(),
                            ),
                      child: _CommentTile(
                        controller: widget.controller,
                        comment: comment,
                        originalPosterId: _item.author.id,
                        density: widget.controller.density,
                        canReply: _canReply && !_working,
                        canLike: _canLikeComment,
                        likeWorking: _pendingCommentLikes.contains(
                          comment.ref.id,
                        ),
                        onLike: () => _likeComment(comment),
                        onReply: _reply,
                        onOpenImage: (media, images) => _openImage(
                          comment.ref.source,
                          media,
                          items: images,
                        ),
                        readingPreferences: _readingPreferences,
                        onTopicTap: _item.ref.source == SourceId.xhs
                            ? _openTopic
                            : null,
                        repliesLabel: _loadingReplies.contains(comment.ref.id)
                            ? '正在加载…'
                            : _expandedReplies.contains(comment.ref.id)
                            ? '收起回复'
                            : tiebaThread &&
                                  comment.replyCount <= 5 &&
                                  !_longReplies.contains(comment.ref.id)
                            ? '就地展开 ${comment.replyCount} 条回复'
                            : null,
                        onOpenReplies:
                            widget.controller.supportsFloorReplies(
                                  _item.ref.source,
                                ) &&
                                comment.replyCount > 0
                            ? () =>
                                  tiebaThread &&
                                      comment.replyCount <= 5 &&
                                      !_longReplies.contains(comment.ref.id)
                                  ? unawaited(_toggleInlineReplies(comment))
                                  : _openFloorReplies(comment)
                            : null,
                      ),
                    );
                  },
                ),
              if (_loadingMore)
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
              else if (_paginationError != null)
                SliverToBoxAdapter(
                  child: _InlineLoadFailure(
                    message:
                        '${comments.isEmpty ? '评论加载失败' : '加载更多回复失败'}：${safeSourceMessage(_paginationError!)}',
                    onRetry: _loading ? null : _loadMore,
                  ),
                )
              else if (_hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
                    child: OutlinedButton(
                      onPressed: _loading ? null : _loadMore,
                      child: const Text('加载更多回复'),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 92)),
            ],
          ],
        ),
      ),
      floatingActionButton: _showBackToTop
          ? FloatingActionButton.small(
              key: const Key('detail-back-to-top-fab'),
              tooltip: '返回顶部',
              onPressed: () {
                if (_scrollController.hasClients) {
                  unawaited(
                    _scrollController.animateTo(
                      0,
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                    ),
                  );
                }
              },
              child: const Icon(Icons.vertical_align_top_rounded),
            )
          : null,
      bottomNavigationBar: _InteractionBar(
        item: _item,
        working: _working,
        canLike: _canLike,
        canFavorite: _canFavorite,
        canComment: _canComment,
        onLike: _like,
        onFavorite: _favorite,
        onComment: _comment,
        onOfficialInteraction: tiebaThread ? _openTiebaInteraction : null,
      ),
    );
  }
}

class _InlineLoadFailure extends StatelessWidget {
  const _InlineLoadFailure({required this.message, required this.onRetry});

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

class _MediaCarousel extends StatefulWidget {
  const _MediaCarousel({
    required this.item,
    required this.onOpenImage,
    required this.onOpenVideo,
  });

  final FeedItem item;
  final ValueChanged<MediaItem> onOpenImage;
  final ValueChanged<MediaItem> onOpenVideo;

  @override
  State<_MediaCarousel> createState() => _MediaCarouselState();
}

class _MediaCarouselState extends State<_MediaCarousel> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final media = widget.item.media;
    final first = media.firstOrNull;
    final current = _page < media.length ? media[_page] : first;
    final ratio = (first?.aspectRatio ?? 1.0).clamp(0.72, 1.45);
    return AspectRatio(
      aspectRatio: ratio,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          PageView.builder(
            itemCount: media.length,
            onPageChanged: (int value) {
              setState(() => _page = value);
              if (value + 1 < media.length &&
                  media[value + 1].kind != 'video') {
                unawaited(
                  MediaCacheInfo.prefetchMedia(
                    media[value + 1],
                    widget.item.ref.source,
                    quality: MediaImageQuality.detail,
                    maxDimension: 2560,
                  ),
                );
              }
            },
            itemBuilder: (BuildContext context, int index) {
              final item = media[index];
              final imageUrl = item.fullImageUrl;
              final isLong = item.isLongImage;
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
                        ProgressiveSourceNetworkImage(
                          media: item,
                          source: widget.item.ref.source,
                          quality: MediaImageQuality.detail,
                          fit: isLong ? BoxFit.cover : BoxFit.contain,
                          alignment: isLong
                              ? Alignment.topCenter
                              : Alignment.center,
                          maxDimension: 2560,
                          errorBuilder: (context, error, stackTrace) =>
                              const _MediaUnavailable(),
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
          if (current != null && (current.isLongImage || current.isGif))
            Positioned(
              right: 12,
              bottom: 12,
              child: IgnorePointer(
                child: MediaCornerBadge(
                  label: current.isGif ? 'GIF · 点按放大' : '长图 · 点按展开全文',
                ),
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

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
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
                          child: Text(
                            item.author.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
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

FeedComment _confirmedCommentLike(FeedComment comment, bool value) {
  // When the snapshot did not expose a state, its count cannot safely be
  // incremented: the source may have found it was already liked on the web.
  final delta = comment.liked == null || comment.liked == value
      ? 0
      : value
      ? 1
      : -1;
  return comment.copyWith(
    liked: value,
    likes: (comment.likes + delta).clamp(0, 1 << 31),
  );
}

FeedComment _withCommentLikeUpdates(
  FeedComment comment,
  Map<String, FeedComment> updates,
) {
  final update = updates[comment.ref.id];
  return comment.copyWith(
    liked: update?.liked,
    likes: update?.likes,
    replies: comment.replies
        .map((reply) => _withCommentLikeUpdates(reply, updates))
        .toList(),
  );
}

void _reconcileCommentLikes(
  Iterable<FeedComment> comments,
  Map<String, FeedComment> updates,
  Map<String, FeedComment> beforeRead,
) {
  for (final comment in comments) {
    // A new confirmed mutation must win over an older in-flight read. Later
    // refreshes with an explicit state may replace a pre-existing override.
    if (comment.liked != null &&
        identical(updates[comment.ref.id], beforeRead[comment.ref.id])) {
      updates.remove(comment.ref.id);
    }
    _reconcileCommentLikes(comment.replies, updates, beforeRead);
  }
}

class _CommentsHeader extends StatelessWidget {
  const _CommentsHeader({
    required this.commentCount,
    required this.tiebaThread,
    required this.currentPage,
    required this.totalPages,
    required this.onlyOriginalPoster,
    required this.reverse,
    required this.loading,
    required this.onChoosePage,
    required this.onToggleOnlyOriginalPoster,
    required this.onToggleReverse,
  });

  final int commentCount;
  final bool tiebaThread;
  final int currentPage;
  final int totalPages;
  final bool onlyOriginalPoster;
  final bool reverse;
  final bool loading;
  final VoidCallback onChoosePage;
  final VoidCallback onToggleOnlyOriginalPoster;
  final VoidCallback onToggleReverse;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                Text('评论', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 6),
                Text(
                  '$commentCount',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 16),
                if (tiebaThread) ...<Widget>[
                  FilterChip(
                    key: const Key('sticky-only-lz-chip'),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    selected: onlyOriginalPoster,
                    onSelected: loading
                        ? null
                        : (_) => onToggleOnlyOriginalPoster(),
                    label: const Text('只看楼主', style: TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 6),
                  FilterChip(
                    key: const Key('sticky-reverse-chip'),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    selected: reverse,
                    onSelected: loading ? null : (_) => onToggleReverse(),
                    label: Text(
                      reverse ? '倒序' : '正序',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    key: const Key('sticky-page-button'),
                    onPressed: loading ? null : onChoosePage,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: Text(
                      totalPages > 0
                          ? '$currentPage/$totalPages 页'
                          : '第 $currentPage 页',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CommentTile extends StatelessWidget {
  const _CommentTile({
    required this.controller,
    required this.comment,
    required this.originalPosterId,
    required this.density,
    required this.canReply,
    required this.onReply,
    required this.onOpenImage,
    this.onOpenReplies,
    this.repliesLabel,
    this.onTopicTap,
    this.canLike = false,
    this.likeWorking = false,
    this.onLike,
    this.readingPreferences = const ReadingPreferences(),
  });

  final FeedComment comment;
  final MixsocialController controller;
  final String originalPosterId;
  final FeedDensity density;
  final bool canReply;
  final ValueChanged<FeedComment> onReply;
  final void Function(MediaItem media, List<MediaItem> images) onOpenImage;
  final VoidCallback? onOpenReplies;
  final String? repliesLabel;
  final ValueChanged<String>? onTopicTap;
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
        MaterialPageRoute(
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
                    Flexible(
                      child: Text(
                        comment.author.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                    if (comment.author.id.isNotEmpty &&
                        comment.author.id == originalPosterId) ...<Widget>[
                      const SizedBox(width: 6),
                      const Badge(label: Text('楼主')),
                    ],
                    const Spacer(),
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
                    Text(
                      <String>[
                        if (comment.floor > 0) '${comment.floor}楼',
                        if (comment.publishedAt != null)
                          _commentTime(comment.publishedAt!),
                      ].join(' · '),
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.outline,
                      ),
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
                    onOpenImage: (media) => onOpenImage(media, comment.media),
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
                                      leading: <InlineSpan>[
                                        TextSpan(
                                          text: '${reply.author.name}：',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (reply.media.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 6),
                                      _CommentMediaStrip(
                                        media: reply.media,
                                        source: reply.ref.source,
                                        onOpenImage: (media) =>
                                            onOpenImage(media, reply.media),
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
    this.dimension = 96,
  });

  final List<MediaItem> media;
  final SourceId source;
  final ValueChanged<MediaItem> onOpenImage;
  final double dimension;

  @override
  Widget build(BuildContext context) {
    if (media.length == 1) {
      final item = media.first;
      final isLong = item.isLongImage;
      final ratio = item.aspectRatio.clamp(0.68, 1.8);
      final tag = item.isGif
          ? 'GIF'
          : isLong
          ? '长图'
          : '';
      return Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: dimension * 2.1,
            maxHeight: dimension * 2.1,
          ),
          child: Semantics(
            button: true,
            label: '查看评论图片 1',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: InkWell(
                  onTap: () => onOpenImage(item),
                  child: AspectRatio(
                    aspectRatio: ratio,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        SourceNetworkImage(
                          url: item.previewImageUrl,
                          fallbackUrls: mediaImageCandidates(
                            item,
                            source,
                            MediaImageQuality.thumbnail,
                          ),
                          source: source,
                          fit: BoxFit.cover,
                          alignment: isLong
                              ? Alignment.topCenter
                              : Alignment.center,
                          maxDimension: 720,
                          semanticLabel: '评论图片 1',
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: Colors.transparent,
                            child: Icon(Icons.broken_image_outlined),
                          ),
                        ),
                        if (tag.isNotEmpty)
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: MediaCornerBadge(label: tag),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SizedBox(
      height: dimension,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: media.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (BuildContext context, int index) {
          final item = media[index];
          final tag = item.isGif
              ? 'GIF'
              : item.isLongImage
              ? '长图'
              : '';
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
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        SourceNetworkImage(
                          url: item.previewImageUrl,
                          fallbackUrls: mediaImageCandidates(
                            item,
                            source,
                            MediaImageQuality.thumbnail,
                          ),
                          source: source,
                          fit: BoxFit.cover,
                          alignment: item.isLongImage
                              ? Alignment.topCenter
                              : Alignment.center,
                          maxDimension: 512,
                          semanticLabel: '评论图片 ${index + 1}',
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: Colors.transparent,
                            child: Icon(Icons.broken_image_outlined),
                          ),
                        ),
                        if (tag.isNotEmpty)
                          Positioned(
                            right: 5,
                            bottom: 5,
                            child: MediaCornerBadge(label: tag),
                          ),
                      ],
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
}

class _FloorRepliesScreen extends StatefulWidget {
  const _FloorRepliesScreen({
    required this.controller,
    required this.contentRef,
    required this.comment,
    required this.originalPosterId,
    required this.onCommentChanged,
    required this.commentLikeUpdates,
    required this.pendingCommentLikes,
    required this.onCommentLikeStatusChanged,
    required this.drafts,
    required this.readingPreferences,
    this.scrollController,
  });

  final MixsocialController controller;
  final ContentRef contentRef;
  final FeedComment comment;
  final String originalPosterId;
  final ValueChanged<FeedComment> onCommentChanged;
  final Map<String, FeedComment> commentLikeUpdates;
  final Set<String> pendingCommentLikes;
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
  Map<String, FeedComment> get _commentLikeUpdates => widget.commentLikeUpdates;
  Set<String> get _pendingCommentLikes => widget.pendingCommentLikes;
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
    if (!_pendingCommentLikes.add(comment.ref.id)) return;
    final value = comment.liked != true;
    Object? failure;
    widget.onCommentLikeStatusChanged(null);
    setState(() {});
    try {
      await widget.controller.commentLike(
        widget.contentRef,
        comment.ref,
        value,
      );
      final updated = _confirmedCommentLike(comment, value);
      // The parent route remains mounted; synchronize its root and previews
      // even if this route was closed while the server response was pending.
      widget.onCommentChanged(updated);
      if (mounted) {
        setState(() => _commentLikeUpdates[comment.ref.id] = updated);
      }
    } catch (error) {
      failure = error;
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
      }
    } finally {
      _pendingCommentLikes.remove(comment.ref.id);
      // A request outlives this route when the user goes back while waiting.
      // Rebuild the still-mounted parent after releasing the shared guard,
      // and deliver failures there if this route can no longer display them.
      widget.onCommentLikeStatusChanged(mounted ? null : failure);
      if (mounted) setState(() {});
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

  void _openImage(
    SourceId source,
    MediaItem media, {
    List<MediaItem> items = const <MediaItem>[],
  }) {
    unawaited(
      openMediaPreview(context, source: source, media: media, images: items),
    );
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

  @override
  Widget build(BuildContext context) {
    final parent = _withCommentLikeUpdates(widget.comment, _commentLikeUpdates);
    final replies = widget.controller
        .prepareComments(_replies)
        .map((comment) => _withCommentLikeUpdates(comment, _commentLikeUpdates))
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
                child: _CommentTile(
                  controller: widget.controller,
                  comment: parent.copyWith(replies: const <FeedComment>[]),
                  originalPosterId: widget.originalPosterId,
                  density: widget.controller.density,
                  readingPreferences: widget.readingPreferences,
                  canReply: _canReply && !_working,
                  canLike: _canLikeComment,
                  likeWorking: _pendingCommentLikes.contains(parent.ref.id),
                  onLike: () => _likeComment(parent),
                  onReply: _reply,
                  onOpenImage: (media, images) => _openImage(
                    widget.comment.ref.source,
                    media,
                    items: images,
                  ),
                  onTopicTap: widget.comment.ref.source == SourceId.xhs
                      ? (String topic) => widget.controller
                            .requestSearchNavigation(SourceId.xhs, topic)
                      : null,
                ),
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
                itemBuilder: (BuildContext context, int index) => _CommentTile(
                  controller: widget.controller,
                  comment: replies[index],
                  originalPosterId: widget.originalPosterId,
                  density: widget.controller.density,
                  readingPreferences: widget.readingPreferences,
                  canReply: _canReply && !_working,
                  canLike: _canLikeComment,
                  likeWorking: _pendingCommentLikes.contains(
                    replies[index].ref.id,
                  ),
                  onLike: () => _likeComment(replies[index]),
                  onReply: _reply,
                  onOpenImage: (media, images) => _openImage(
                    replies[index].ref.source,
                    media,
                    items: images,
                  ),
                  onTopicTap: replies[index].ref.source == SourceId.xhs
                      ? (String topic) => widget.controller
                            .requestSearchNavigation(SourceId.xhs, topic)
                      : null,
                ),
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

class _InteractionBar extends StatelessWidget {
  const _InteractionBar({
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
