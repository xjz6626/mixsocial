import 'dart:async';

import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'content_filters.dart';
import 'design_system.dart';
import 'feed_widgets.dart';
import 'forum_preferences.dart';
import 'forum_screen.dart';
import 'models.dart';
import 'network_media.dart';
import 'profile_screen.dart';
import 'relationship_actions.dart';
import 'source_diagnostics.dart';

class FollowingHubScreen extends StatefulWidget {
  const FollowingHubScreen({
    super.key,
    required this.controller,
    this.initialTab = 0,
    this.forumPreferences,
  });

  final MixsocialController controller;
  final int initialTab;
  final ForumPreferencesStore? forumPreferences;

  @override
  State<FollowingHubScreen> createState() => _FollowingHubScreenState();
}

class _FollowingHubScreenState extends State<FollowingHubScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(
    length: 2,
    vsync: this,
    initialIndex: widget.initialTab.clamp(0, 1),
  );

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的关注'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const <Widget>[
            Tab(key: Key('following-tab-authors'), text: '关注的作者'),
            Tab(key: Key('following-tab-forums'), text: '关注的贴吧'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: <Widget>[
          _FollowingAuthorsTab(controller: widget.controller),
          FollowedForumsView(
            controller: widget.controller,
            preferences: widget.forumPreferences,
            embedded: true,
          ),
        ],
      ),
    );
  }
}

class _FollowingAuthorsTab extends StatefulWidget {
  const _FollowingAuthorsTab({required this.controller});

  final MixsocialController controller;

  @override
  State<_FollowingAuthorsTab> createState() => _FollowingAuthorsTabState();
}

class _FollowingAuthorsTabState extends State<_FollowingAuthorsTab> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _filterController = TextEditingController();
  SourceId _selectedSource = SourceId.all;
  String _filter = '';
  List<Author> _authors = const <Author>[];
  final Map<SourceId, String> _nextCursors = <SourceId, String>{};
  final Set<SourceId> _moreSources = <SourceId>{};
  final Map<SourceId, String> _sourceNotices = <SourceId, String>{};
  final Set<String> _workingKeys = <String>{};
  bool _loading = true;
  bool _loadingMore = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
    _scrollController.addListener(_onScroll);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_controllerChanged);
    _scrollController.dispose();
    _filterController.dispose();
    super.dispose();
  }

  void _controllerChanged() {
    if (!mounted) return;
    setState(() {
      _authors = _authors
          .where(
            (author) =>
                !widget.controller.isAuthorBlocked(author.ref) &&
                widget.controller.isFollowing(author.ref, fallback: true),
          )
          .toList();
    });
  }

  void _onScroll() {
    if (!_loading &&
        !_loadingMore &&
        _moreSources.isNotEmpty &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 420) {
      unawaited(_loadMore());
    }
  }

  List<SourceId> _remoteSourcesFor(SourceId filter) {
    return switch (filter) {
      SourceId.tieba => <SourceId>[SourceId.tieba],
      SourceId.zhihu =>
        widget.controller.zhihu.enabled
            ? <SourceId>[SourceId.zhihu]
            : const <SourceId>[],
      SourceId.xhs => const <SourceId>[],
      SourceId.all => <SourceId>[
        SourceId.tieba,
        if (widget.controller.zhihu.enabled) SourceId.zhihu,
      ],
    };
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _nextCursors.clear();
      _moreSources.clear();
      _sourceNotices.clear();
    });

    final local = await widget.controller.localFollowedAuthors(
      sourceFilter: _selectedSource,
    );
    if (!mounted || generation != _generation) return;

    final byKey = <String, Author>{
      for (final author in local) author.ref.key: author,
    };
    setState(() => _authors = byKey.values.toList());

    final remoteSources = _remoteSourcesFor(_selectedSource);
    await Future.wait<void>(
      remoteSources.map((source) async {
        try {
          final page = await widget.controller.followingAuthors(source);
          if (!mounted || generation != _generation) return;
          for (final author in page.authors) {
            if (!widget.controller.isAuthorBlocked(author.ref) &&
                widget.controller.isFollowing(author.ref, fallback: true)) {
              byKey[author.ref.key] = author;
            }
          }
          if (page.hasMore && page.nextCursor.isNotEmpty) {
            _moreSources.add(source);
            _nextCursors[source] = page.nextCursor;
          }
        } catch (error) {
          if (!mounted || generation != _generation) return;
          _sourceNotices[source] = safeSourceMessage(error);
        }
      }),
    );

    if (!mounted || generation != _generation) return;
    final merged = byKey.values
        .where(
          (author) =>
              _selectedSource == SourceId.all ||
              author.ref.source == _selectedSource,
        )
        .toList();
    setState(() {
      _authors = merged;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || _moreSources.isEmpty) return;
    final generation = _generation;
    final targets = List<SourceId>.of(_moreSources);
    setState(() => _loadingMore = true);
    final byKey = <String, Author>{
      for (final author in _authors) author.ref.key: author,
    };
    await Future.wait<void>(
      targets.map((source) async {
        final cursor = _nextCursors[source] ?? '';
        if (cursor.isEmpty) {
          _moreSources.remove(source);
          return;
        }
        try {
          final page = await widget.controller.followingAuthors(
            source,
            cursor: cursor,
          );
          if (!mounted || generation != _generation) return;
          for (final author in page.authors) {
            if (!widget.controller.isAuthorBlocked(author.ref) &&
                widget.controller.isFollowing(author.ref, fallback: true)) {
              byKey[author.ref.key] = author;
            }
          }
          if (page.hasMore &&
              page.nextCursor.isNotEmpty &&
              page.nextCursor != cursor) {
            _nextCursors[source] = page.nextCursor;
          } else {
            _moreSources.remove(source);
            _nextCursors.remove(source);
          }
        } catch (error) {
          if (!mounted || generation != _generation) return;
          _sourceNotices[source] = safeSourceMessage(error);
          _moreSources.remove(source);
        }
      }),
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _authors = byKey.values.toList();
      _loadingMore = false;
    });
  }

  void _selectSource(SourceId source) {
    if (_selectedSource == source) return;
    setState(() => _selectedSource = source);
    unawaited(_load());
  }

  Future<void> _openProfile(Author author) async {
    if (!widget.controller.supportsProfile(author.ref.source) ||
        !author.ref.isIdentifiable) {
      await showAuthorActions(context, widget.controller, author);
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ProfileScreen(controller: widget.controller, author: author),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _toggleFollow(Author author) async {
    final key = author.ref.key;
    if (_workingKeys.contains(key)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('取消关注 ${author.name}？'),
        content: Text('将同步取消对${author.ref.source.label}作者 ${author.name} 的关注。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('保留'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('取消关注'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _workingKeys.add(key));
    try {
      final warning = await widget.controller.follow(
        author.ref,
        false,
        author: author,
      );
      if (!mounted) return;
      setState(() {
        _authors = _authors.where((item) => item.ref.key != key).toList();
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(warning ?? '已取消关注 ${author.name}')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
      }
    } finally {
      if (mounted) setState(() => _workingKeys.remove(key));
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _filter.toLowerCase();
    final visible = _authors.where((author) {
      if (_selectedSource != SourceId.all &&
          author.ref.source != _selectedSource) {
        return false;
      }
      if (query.isEmpty) return true;
      return author.name.toLowerCase().contains(query) ||
          author.description.toLowerCase().contains(query) ||
          author.id.toLowerCase().contains(query);
    }).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SegmentedButton<SourceId>(
                    key: const Key('following-authors-source-selector'),
                    segments: SourceId.values
                        .map(
                          (source) => ButtonSegment<SourceId>(
                            value: source,
                            label: Text(source.label),
                          ),
                        )
                        .toList(),
                    selected: <SourceId>{_selectedSource},
                    showSelectedIcon: false,
                    onSelectionChanged: (values) => _selectSource(values.single),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('following-authors-filter'),
                    controller: _filterController,
                    onChanged: (value) => setState(() => _filter = value.trim()),
                    decoration: InputDecoration(
                      hintText: '搜索已关注作者昵称或简介',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _filter.isNotEmpty
                          ? IconButton(
                              tooltip: '清空筛选',
                              onPressed: () {
                                _filterController.clear();
                                setState(() => _filter = '');
                              },
                              icon: const Icon(Icons.close),
                            )
                          : null,
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (_loading) ...<Widget>[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(minHeight: 2),
                  ],
                  if (_selectedSource == SourceId.xhs ||
                      _selectedSource == SourceId.all) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      '贴吧与知乎自动同步账号关注列表；小红书记录你在本机关注或访问确认已关注的作者。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (_sourceNotices.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _sourceNotices.entries
                              .map((e) => '${e.key.label}：${e.value}')
                              .join('\n'),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!_loading && visible.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: Icons.people_outline,
                title: _filter.isEmpty ? '还没有已关注的作者' : '没有匹配的关注作者',
                message: _filter.isEmpty
                    ? '登录贴吧或知乎后下拉同步，或在阅读帖子时关注感兴趣的作者。'
                    : '试试更换关键词或切换平台筛选。',
                actionLabel: _filter.isEmpty ? '刷新同步' : null,
                onAction: _filter.isEmpty ? _load : null,
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              sliver: SliverList.separated(
                itemCount: visible.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final author = visible[index];
                  final working = _workingKeys.contains(author.ref.key);
                  return Card(
                    key: Key('followed-author-${author.ref.key}'),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      leading: AuthorAvatar(author: author, radius: 22),
                      title: Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              author.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          const SizedBox(width: 8),
                          SourceBadge(source: author.ref.source),
                        ],
                      ),
                      subtitle: author.description.isNotEmpty
                          ? Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                author.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            )
                          : null,
                      trailing: OutlinedButton(
                        onPressed: working ? null : () => _toggleFollow(author),
                        child: Text(working ? '处理中…' : '已关注'),
                      ),
                      onTap: () => _openProfile(author),
                      onLongPress: () =>
                          showAuthorActions(context, widget.controller, author),
                    ),
                  );
                },
              ),
            ),
          if (_loadingMore)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(bottom: 24),
                child: Center(
                  child: SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class FollowedForumsView extends StatefulWidget {
  const FollowedForumsView({
    super.key,
    required this.controller,
    this.preferences,
    this.embedded = false,
  });

  final MixsocialController controller;
  final ForumPreferencesStore? preferences;
  final bool embedded;

  @override
  State<FollowedForumsView> createState() => _FollowedForumsViewState();
}

class _FollowedForumsViewState extends State<FollowedForumsView> {
  final TextEditingController _forumController = TextEditingController();
  late final ForumPreferencesStore _preferences =
      widget.preferences ?? ForumPreferencesStore();
  List<FollowedForum> _following = const <FollowedForum>[];
  List<String> _recent = const <String>[];
  List<String> _pinned = const <String>[];
  String _filter = '';
  int _generation = 0;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _forumController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    List<String> recent = _recent;
    List<String> pinned = _pinned;
    List<FollowedForum> following = const <FollowedForum>[];
    Object? error;
    try {
      recent = await widget.controller.recentForums();
      pinned = await _preferences.pinnedForums();
      following = await widget.controller.followingForumDetails();
    } catch (failure) {
      error = failure;
    }
    if (!mounted || generation != _generation) return;
    setState(() {
      _recent = recent;
      _pinned = pinned;
      if (error == null) _following = following;
      _error = error;
      _loading = false;
    });
  }

  Future<void> _pin(String forum) async {
    try {
      await _preferences.setPinned(forum, !_pinned.contains(forum));
      final pins = await _preferences.pinnedForums();
      if (mounted) setState(() => _pinned = pins);
    } catch (error) {
      _message('更新本地置顶失败：${safeLocalMessage(error)}');
    }
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _removeRecent(String forum) async {
    try {
      await widget.controller.settings.removeRecentForum(forum);
      if (mounted) {
        setState(() => _recent = _recent.where((v) => v != forum).toList());
      }
    } catch (error) {
      _message('移除最近访问失败：${safeLocalMessage(error)}');
    }
  }

  Future<void> _openForum(String value) async {
    final forum = value.trim().replaceFirst(RegExp(r'吧$'), '');
    if (forum.isEmpty) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ForumScreen(
          controller: widget.controller,
          forum: forum,
          preferences: _preferences,
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final detailsByName = <String, FollowedForum>{
      for (final item in _following) normalizeForumName(item.name): item,
    };
    final orderedNames = <String>{
      ..._pinned.map(normalizeForumName),
      ..._following.map((item) => normalizeForumName(item.name)),
    }
        .where((name) => name.isNotEmpty)
        .where((name) => !widget.controller.isForumBlocked(name))
        .where((name) => name.toLowerCase().contains(_filter.toLowerCase()))
        .toList();

    final body = RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextField(
                    key: const Key('forum-name-input'),
                    controller: _forumController,
                    textInputAction: TextInputAction.go,
                    onSubmitted: _openForum,
                    decoration: InputDecoration(
                      hintText: '输入吧名直达，例如：golang',
                      prefixIcon: const Icon(Icons.forum_outlined),
                      suffixIcon: IconButton(
                        tooltip: '进入贴吧',
                        onPressed: () => _openForum(_forumController.text),
                        icon: const Icon(Icons.arrow_forward),
                      ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (_loading) ...<Widget>[
                    const SizedBox(height: 14),
                    const LinearProgressIndicator(minHeight: 2),
                  ],
                  if (_recent.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 20),
                    Text(
                      '最近访问',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _recent
                          .where(
                            (name) => !widget.controller.isForumBlocked(name),
                          )
                          .map(
                            (String forum) => InputChip(
                              avatar: const Icon(Icons.history, size: 17),
                              label: Text('$forum吧'),
                              onPressed: () => _openForum(forum),
                              onDeleted: () => _removeRecent(forum),
                              deleteButtonTooltipMessage: '移除最近访问',
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '常看与关注的吧',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      Text(
                        '${orderedNames.length}',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('forum-list-filter'),
                    onChanged: (value) =>
                        setState(() => _filter = value.trim()),
                    decoration: const InputDecoration(
                      hintText: '筛选已关注和置顶的吧',
                      prefixIcon: Icon(Icons.filter_list),
                      isDense: true,
                    ),
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 10),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          '登录贴吧后可读取关注吧列表与等级经验。\n${safeSourceMessage(_error!)}',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    ),
                  ] else if (!_loading && orderedNames.isEmpty) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(_filter.isEmpty ? '暂无已关注或置顶贴吧' : '没有匹配的贴吧'),
                  ],
                  const SizedBox(height: 10),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.separated(
              itemCount: orderedNames.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (BuildContext context, int index) {
                final name = orderedNames[index];
                final detail =
                    detailsByName[name] ?? FollowedForum(name: name);
                final isPinned = _pinned.any(
                  (item) => normalizeForumName(item) == name,
                );
                return _TiebaForumCard(
                  forum: detail,
                  pinned: isPinned,
                  onTap: () => _openForum(detail.name),
                  onPin: () => _pin(detail.name),
                );
              },
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 28)),
        ],
      ),
    );

    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: const Text('贴吧目录')),
      body: body,
    );
  }
}

class _TiebaForumCard extends StatelessWidget {
  const _TiebaForumCard({
    required this.forum,
    required this.pinned,
    required this.onTap,
    required this.onPin,
  });

  final FollowedForum forum;
  final bool pinned;
  final VoidCallback onTap;
  final VoidCallback onPin;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final progress = forum.nextScore > 0 && forum.score > 0
        ? (forum.score / forum.nextScore).clamp(0.0, 1.0)
        : 0.0;
    final levelColor = forum.level >= 12
        ? const Color(0xffe06a2b)
        : forum.level >= 7
        ? const Color(0xff1769e0)
        : colors.primary;

    return Card(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: <Widget>[
              _ForumAvatar(name: forum.name, avatarUrl: forum.avatar),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            '${forum.name}吧',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        if (forum.level > 0) ...<Widget>[
                          const SizedBox(width: 8),
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: levelColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              child: Text(
                                forum.levelName.isNotEmpty
                                    ? 'Lv.${forum.level} ${forum.levelName}'
                                    : 'Lv.${forum.level}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: levelColor,
                                ),
                              ),
                            ),
                          ),
                        ],
                        if (forum.signed) ...<Widget>[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.verified_rounded,
                            size: 15,
                            color: colors.primary,
                          ),
                        ],
                      ],
                    ),
                    if (forum.score > 0) ...<Widget>[
                      const SizedBox(height: 5),
                      Row(
                        children: <Widget>[
                          if (forum.nextScore > 0) ...<Widget>[
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(3),
                                child: LinearProgressIndicator(
                                  value: progress,
                                  minHeight: 4,
                                  color: levelColor,
                                  backgroundColor:
                                      colors.surfaceContainerHighest,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            forum.nextScore > 0
                                ? '经验 ${forum.score}/${forum.nextScore}'
                                : '经验 ${forum.score}',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: colors.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: pinned ? '取消本地置顶' : '本地置顶',
                onPressed: onPin,
                icon: Icon(
                  pinned ? Icons.push_pin : Icons.push_pin_outlined,
                  size: 20,
                  color: pinned ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ForumAvatar extends StatelessWidget {
  const _ForumAvatar({required this.name, required this.avatarUrl});

  final String name;
  final String avatarUrl;

  @override
  Widget build(BuildContext context) {
    final fallback = CircleAvatar(
      radius: 21,
      child: Text(name.isEmpty ? '吧' : name.characters.first.toUpperCase()),
    );
    if (avatarUrl.trim().isEmpty) return fallback;
    return CircleAvatar(
      radius: 21,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: ClipOval(
        child: SizedBox.square(
          dimension: 42,
          child: SourceNetworkImage(
            url: avatarUrl,
            source: SourceId.tieba,
            fit: BoxFit.cover,
            maxDimension: 160,
            semanticLabel: '$name吧头像',
            errorBuilder: (_, _, _) => Center(
              child: Text(
                name.isEmpty ? '吧' : name.characters.first.toUpperCase(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
