import 'dart:async';

import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'detail_screen.dart';
import 'feed_widgets.dart';
import 'following_screen.dart';
import 'forum_preferences.dart';
import 'models.dart';
import 'source_diagnostics.dart';

class ForumHubScreen extends StatelessWidget {
  const ForumHubScreen({super.key, required this.controller, this.preferences});

  final MixsocialController controller;
  final ForumPreferencesStore? preferences;

  @override
  Widget build(BuildContext context) {
    return FollowedForumsView(
      controller: controller,
      preferences: preferences,
      embedded: false,
    );
  }
}

class ForumScreen extends StatefulWidget {
  const ForumScreen({
    super.key,
    required this.controller,
    required this.forum,
    this.preferences,
  });

  final MixsocialController controller;
  final String forum;
  final ForumPreferencesStore? preferences;

  @override
  State<ForumScreen> createState() => _ForumScreenState();
}

class _ForumScreenState extends State<ForumScreen> {
  late final ForumPreferencesStore _preferences =
      widget.preferences ?? ForumPreferencesStore();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  List<FeedItem> _items = const <FeedItem>[];
  Object? _error;
  Object? _paginationError;
  int _generation = 0;
  bool _pinned = false;
  String _query = '';
  String _nextCursor = '';
  int _sortType = 0;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _searching = false;
  bool _topThreadsExpanded = false;
  bool? _following;
  bool _checkingFollow = false;
  bool _followWorking = false;
  int _followingGeneration = 0;

  void _relationshipsChanged() {
    if (mounted) {
      setState(() {
        final confirmed = widget.controller.confirmedForumFollowing(
          widget.forum,
        );
        if (confirmed != null) {
          _following = confirmed;
          _checkingFollow = false;
          ++_followingGeneration;
        }
      });
    }
  }

  Future<void> _loadFollowing() async {
    final generation = ++_followingGeneration;
    setState(() => _checkingFollow = true);
    try {
      final value = await widget.controller.forumFollowing(widget.forum);
      if (mounted && generation == _followingGeneration) {
        setState(() => _following = value);
      }
    } catch (_) {
      if (mounted && generation == _followingGeneration) {
        setState(() => _following = null);
      }
    } finally {
      if (mounted && generation == _followingGeneration) {
        setState(() => _checkingFollow = false);
      }
    }
  }

  Future<void> _manageFollow() async {
    if (_followWorking || _checkingFollow) return;
    if (_following == null) {
      await _loadFollowing();
      return;
    }
    final value = !_following!;
    ++_followingGeneration;
    setState(() => _followWorking = true);
    try {
      await widget.controller.followForum(widget.forum, value);
      if (!mounted) return;
      setState(() => _following = value);
      _message(value ? '已关注 ${widget.forum}吧' : '已取消关注 ${widget.forum}吧');
    } catch (error) {
      if (mounted) _message(safeSourceMessage(error));
    } finally {
      if (mounted) setState(() => _followWorking = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(() {
      if (_paginationError == null &&
          _error == null &&
          _scrollController.position.extentAfter < 520) {
        unawaited(_loadMore());
      }
    });
    unawaited(_initialize());
    widget.controller.addListener(_relationshipsChanged);
    unawaited(_loadFollowing());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    widget.controller.removeListener(_relationshipsChanged);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      await widget.controller.recordForumVisit(widget.forum);
      final sort = await _preferences.sortFor(widget.forum);
      final pins = await _preferences.pinnedForums();
      if (!mounted) return;
      setState(() {
        _sortType = sort;
        _pinned = pins.contains(widget.forum);
      });
    } catch (error) {
      _message('读取本地贴吧设置失败：${safeLocalMessage(error)}');
    }
    if (mounted) await _load();
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _pin() async {
    final value = !_pinned;
    try {
      await _preferences.setPinned(widget.forum, value);
      if (mounted) setState(() => _pinned = value);
    } catch (error) {
      _message('更新本地置顶失败：${safeLocalMessage(error)}');
    }
  }

  Future<void> _setSort(int value) async {
    if (_sortType == value) return;
    setState(() => _sortType = value);
    final loading = _load();
    try {
      await _preferences.setSort(widget.forum, value);
    } catch (error) {
      _message('排序已切换，但偏好保存失败：${safeLocalMessage(error)}');
    }
    await loading;
  }

  Future<void> _load() async {
    if (!mounted) return;
    final generation = ++_generation;
    final query = _query;
    final sort = _sortType;
    setState(() {
      _loading = true;
      _error = null;
      _paginationError = null;
      _loadingMore = false;
      _items = const <FeedItem>[];
      _nextCursor = '';
      _hasMore = false;
    });
    try {
      final page = await widget.controller.forum(
        widget.forum,
        sortType: sort,
        query: query,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = page.items;
        _nextCursor = page.nextCursor;
        _hasMore = page.hasMore && page.nextCursor.isNotEmpty;
      });
    } catch (failure) {
      if (mounted && generation == _generation) {
        setState(() => _error = failure);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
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
    final generation = _generation;
    final cursor = _nextCursor;
    final query = _query;
    final sort = _sortType;
    setState(() {
      _loadingMore = true;
      _paginationError = null;
    });
    try {
      final page = await widget.controller.forum(
        widget.forum,
        cursor: cursor,
        sortType: sort,
        query: query,
      );
      if (!mounted || generation != _generation) return;
      final seen = _items.map((FeedItem item) => item.key).toSet();
      setState(() {
        _items = <FeedItem>[
          ..._items,
          ...page.items.where((FeedItem item) => seen.add(item.key)),
        ];
        _nextCursor = page.nextCursor;
        _hasMore =
            page.hasMore &&
            page.nextCursor.isNotEmpty &&
            page.nextCursor != cursor;
      });
    } catch (failure) {
      if (mounted && generation == _generation) {
        setState(() => _paginationError = failure);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loadingMore = false);
      }
    }
  }

  Future<void> _submitSearch(String value) async {
    _query = value.trim();
    await _load();
  }

  Future<void> _blockForum() async {
    final blocked = widget.controller.isForumBlocked(widget.forum);
    await widget.controller.setForumBlocked(widget.forum, !blocked);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(blocked ? '已解除屏蔽' : '已屏蔽 ${widget.forum}吧')),
    );
    if (!blocked) Navigator.pop(context);
  }

  Future<void> _open(FeedItem item) async {
    unawaited(widget.controller.recordHistory(item).catchError((Object _) {}));
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            DetailScreen(controller: widget.controller, initialItem: item),
      ),
    );
  }

  void _openItemMedia(FeedItem item, MediaItem selected, int index) {
    unawaited(widget.controller.recordHistory(item).catchError((Object _) {}));
    final images = item.media.where((m) => m.kind != 'video').toList();
    if (images.isEmpty) {
      unawaited(_open(item));
      return;
    }
    unawaited(
      openMediaPreview(
        context,
        source: item.ref.source,
        media: selected,
        images: images,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visibleItems = widget.controller.prepareItems(_items);
    final topItems = _query.isEmpty && _sortType != 2
        ? visibleItems.where((item) => item.isTop).toList()
        : const <FeedItem>[];
    final regularItems = topItems.isEmpty
        ? visibleItems
        : visibleItems.where((item) => !item.isTop).toList();
    final hasTopBanner = topItems.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.forum}吧'),
        actions: <Widget>[
          TextButton(
            onPressed: _checkingFollow || _followWorking ? null : _manageFollow,
            child: Text(
              _followWorking
                  ? '正在提交…'
                  : _checkingFollow
                  ? '读取关注…'
                  : _following == null
                  ? '重试关注状态'
                  : _following!
                  ? '已关注'
                  : '关注',
            ),
          ),
          IconButton(
            tooltip: '吧内搜索',
            onPressed: () => setState(() => _searching = !_searching),
            icon: const Icon(Icons.search),
          ),
          PopupMenuButton<String>(
            onSelected: (String value) {
              if (value == 'block') unawaited(_blockForum());
              if (value == 'pin') unawaited(_pin());
            },
            itemBuilder: (_) => <PopupMenuEntry<String>>[
              PopupMenuItem<String>(
                value: 'pin',
                child: Text(_pinned ? '取消本地置顶' : '本地置顶此吧'),
              ),
              PopupMenuItem<String>(
                value: 'block',
                child: Text(
                  widget.controller.isForumBlocked(widget.forum)
                      ? '解除屏蔽此吧'
                      : '屏蔽此吧',
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              child: SearchBar(
                key: const Key('forum-search-field'),
                controller: _searchController,
                hintText: '在 ${widget.forum}吧 内搜索',
                leading: const Icon(Icons.search),
                trailing: <Widget>[
                  if (_query.isNotEmpty)
                    IconButton(
                      onPressed: () {
                        _searchController.clear();
                        unawaited(_submitSearch(''));
                      },
                      icon: const Icon(Icons.close),
                    ),
                ],
                textInputAction: TextInputAction.search,
                onSubmitted: _submitSearch,
              ),
            ),
          if (_query.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: SegmentedButton<int>(
                key: const Key('forum-sort-selector'),
                segments: const <ButtonSegment<int>>[
                  ButtonSegment<int>(value: 0, label: Text('最新回复')),
                  ButtonSegment<int>(value: 1, label: Text('最新发布')),
                  ButtonSegment<int>(value: 2, label: Text('精华')),
                ],
                selected: <int>{_sortType},
                showSelectedIcon: false,
                onSelectionChanged: (Set<int> values) {
                  unawaited(_setSort(values.single));
                },
              ),
            ),
          if (_loading && visibleItems.isNotEmpty)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                await Future.wait([
                  _load(),
                  if (!_followWorking) _loadFollowing(),
                ]);
              },
              child: _loading && visibleItems.isEmpty
                  ? const CustomScrollView(
                      physics: AlwaysScrollableScrollPhysics(),
                      slivers: <Widget>[
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: AppLoadingView(
                            title: '正在加载贴吧主题',
                            message: '正在读取最新帖子',
                          ),
                        ),
                      ],
                    )
                  : _error != null && visibleItems.isEmpty
                  ? CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: <Widget>[
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: AppStateView(
                            icon: Icons.cloud_off_outlined,
                            iconColor: Theme.of(context).colorScheme.error,
                            title: '贴吧内容加载失败',
                            message: safeSourceMessage(_error!),
                            actionLabel: '重新加载',
                            onAction: _load,
                          ),
                        ),
                      ],
                    )
                  : visibleItems.isEmpty
                  ? CustomScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: <Widget>[
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: AppStateView(
                            icon: _query.isEmpty
                                ? Icons.forum_outlined
                                : Icons.search_off_rounded,
                            title: _query.isEmpty ? '这个吧暂时没有主题' : '没有找到相关主题',
                            message: _query.isEmpty
                                ? '稍后下拉刷新，或者切换排序方式再看看。'
                                : '尝试缩短关键词或清空吧内搜索。',
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      controller: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 28),
                      itemCount: regularItems.length + (hasTopBanner ? 2 : 1),
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (BuildContext context, int index) {
                        if (hasTopBanner && index == 0) {
                          return Align(
                            alignment: Alignment.topCenter,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 920),
                              child: _TopThreadsBanner(
                                items: topItems,
                                expanded: _topThreadsExpanded,
                                onToggle: () => setState(
                                  () => _topThreadsExpanded =
                                      !_topThreadsExpanded,
                                ),
                                onOpen: _open,
                              ),
                            ),
                          );
                        }
                        final itemIndex = hasTopBanner ? index - 1 : index;
                        if (itemIndex == regularItems.length) {
                          if (_loadingMore) {
                            return const Padding(
                              padding: EdgeInsets.all(18),
                              child: Center(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            );
                          }
                          if (_paginationError != null) {
                            return Align(
                              alignment: Alignment.topCenter,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 920,
                                ),
                                child: Card(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.errorContainer,
                                  child: ListTile(
                                    leading: const Icon(Icons.error_outline),
                                    title: const Text('加载更多失败'),
                                    subtitle: Text(
                                      safeSourceMessage(_paginationError!),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: IconButton(
                                      tooltip: '重试',
                                      onPressed: _loadMore,
                                      icon: const Icon(Icons.refresh),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
                          if (_hasMore) {
                            return TextButton(
                              onPressed: _loadMore,
                              child: const Text('加载更多主题'),
                            );
                          }
                          return Padding(
                            padding: const EdgeInsets.all(18),
                            child: const Center(child: Text('已经到底了')),
                          );
                        }
                        return Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 920),
                            child: _ForumFeedCard(
                              item: regularItems[itemIndex],
                              isRead: widget.controller.isRead(
                                regularItems[itemIndex],
                              ),
                              density: widget.controller.density,
                              onTap: () => _open(regularItems[itemIndex]),
                              onOpenMedia: (media, idx) => _openItemMedia(
                                regularItems[itemIndex],
                                media,
                                idx,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopThreadsBanner extends StatelessWidget {
  const _TopThreadsBanner({
    required this.items,
    required this.expanded,
    required this.onToggle,
    required this.onOpen,
  });

  final List<FeedItem> items;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<FeedItem> onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final preview = expanded ? items : items.take(2).toList();
    return Card(
      key: const Key('forum-top-threads-banner'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          children: <Widget>[
            for (final item in preview)
              InkWell(
                onTap: () => onOpen(item),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: <Widget>[
                      const _ThreadFlagChip(
                        label: '置顶',
                        color: Color(0xff1769e0),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.title.isEmpty ? item.summary : item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (items.length > 2)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const Key('toggle-top-threads'),
                  onPressed: onToggle,
                  icon: Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                  label: Text(
                    expanded ? '收起置顶' : '展开全部 ${items.length} 条置顶',
                    style: TextStyle(fontSize: 12, color: colors.primary),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ThreadFlagChip extends StatelessWidget {
  const _ThreadFlagChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _ForumFeedCard extends StatelessWidget {
  const _ForumFeedCard({
    required this.item,
    required this.density,
    required this.onTap,
    this.isRead = false,
    this.onOpenMedia,
  });

  final FeedItem item;
  final FeedDensity density;
  final VoidCallback onTap;
  final bool isRead;
  final void Function(MediaItem selected, int index)? onOpenMedia;

  @override
  Widget build(BuildContext context) {
    final imageItems = item.media.where((m) => m.kind != 'video').toList();
    final showMultiImageGrid = imageItems.length >= 2;
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.all(switch (density) {
            FeedDensity.compact => 9,
            FeedDensity.standard => 13,
            FeedDensity.comfortable => 17,
          }),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            if (item.isTop) ...<Widget>[
                              const Padding(
                                padding: EdgeInsets.only(top: 2, right: 6),
                                child: _ThreadFlagChip(
                                  label: '置顶',
                                  color: Color(0xff1769e0),
                                ),
                              ),
                            ],
                            if (item.isGood) ...<Widget>[
                              const Padding(
                                padding: EdgeInsets.only(top: 2, right: 6),
                                child: _ThreadFlagChip(
                                  label: '精',
                                  color: Color(0xffe06a2b),
                                ),
                              ),
                            ],
                            Expanded(
                              child: Text(
                                item.title.isEmpty ? item.summary : item.title,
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
                            ),
                          ],
                        ),
                        if (item.summary.isNotEmpty &&
                            item.summary != item.title) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            item.summary,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (item.media.isNotEmpty && !showMultiImageGrid) ...<Widget>[
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 98,
                      height: 86,
                      child: FeedMediaPreview(
                        item: item,
                        borderRadius: BorderRadius.circular(9),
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
                  height: density == FeedDensity.compact ? 92 : 108,
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  AuthorAvatar(author: item.author, radius: 10),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      item.author.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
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
