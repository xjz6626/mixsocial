import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import 'app_controller.dart';
import 'content_link_dialog.dart';
import 'content_links.dart';
import 'deliberate_refresh_indicator.dart';
import 'design_system.dart';
import 'detail_screen.dart';
import 'feed_widgets.dart';
import 'following_screen.dart';
import 'forum_preferences.dart';
import 'forum_screen.dart';
import 'login_screen.dart';
import 'models.dart';
import 'relationship_actions.dart';
import 'profile_screen.dart';
import 'search_history.dart';
import 'xhs_web_source.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    this.searchHistoryStore,
  });

  final MixsocialController controller;
  final SearchHistoryStore? searchHistoryStore;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with RestorationMixin {
  final Map<SourceId, ScrollController> _scrollControllers =
      <SourceId, ScrollController>{};
  final ScrollController _searchScrollController = ScrollController();
  final Map<String, double> _sessionOffsets = {};
  final ForumPreferencesStore _forumPreferences = ForumPreferencesStore();
  List<String> _pinnedForums = [];
  List<String> _recentForums = [];
  bool _restoringOffset = false;
  bool _showBackToTop = false;
  int _navigationVersion = 0;
  double _channelDragDistance = 0;
  String get _offsetKey =>
      '${_destination == 1 ? 'search' : 'home'}:${widget.controller.sessionKey}';

  void _saveOffset(String key, double offset) {
    _sessionOffsets.remove(key);
    _sessionOffsets[key] = offset.clamp(0, 1e7);
    while (_sessionOffsets.length > 40) {
      _sessionOffsets.remove(_sessionOffsets.keys.first);
    }
  }

  void _persistOffsets() {
    unawaited(
      widget.controller.settings
          .setFeedSessionOffsets(Map.of(_sessionOffsets))
          .catchError((Object _) {}),
    );
  }

  void _rememberVisibleOffset() {
    final scroll = _destination == 1
        ? _searchScrollController
        : _scrollControllers[widget.controller.source];
    if (scroll?.hasClients ?? false) {
      _saveOffset(_offsetKey, scroll!.offset);
    }
    _restoringOffset = true;
  }

  void _restoreVisibleOffset() {
    final key = _offsetKey;
    final version = _navigationVersion;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || key != _offsetKey || version != _navigationVersion) {
        return;
      }
      if (widget.controller.loading && widget.controller.items.isEmpty) return;
      final scroll = _destination == 1
          ? _searchScrollController
          : _scrollControllers[widget.controller.source];
      if (scroll?.hasClients ?? false) {
        scroll!.jumpTo(
          (_sessionOffsets[key] ?? 0).clamp(0, scroll.position.maxScrollExtent),
        );
      }
      _restoringOffset = false;
      _updateBackToTop(scroll);
    });
  }

  void _updateBackToTop(ScrollController? scroll) {
    final show =
        _destination == 0 &&
        (scroll?.hasClients ?? false) &&
        scroll!.offset > 700;
    if (mounted && show != _showBackToTop) {
      setState(() => _showBackToTop = show);
    }
  }

  Future<void> _loadForumShortcuts() async {
    try {
      final lists = await Future.wait([
        _forumPreferences.pinnedForums(),
        widget.controller.recentForums(),
      ]);
      if (!mounted) return;
      setState(() {
        _pinnedForums = lists[0];
        _recentForums = lists[1];
      });
    } catch (_) {
      // Keep the current shortcuts if local storage is temporarily unavailable.
    }
  }

  Future<void> _returnToTop() async {
    final scroll = _scrollControllers[widget.controller.source];
    if (scroll == null || !scroll.hasClients) return;
    if (scroll.offset > 8) {
      await scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    } else if (!widget.controller.loading) {
      await widget.controller.manualRefresh();
    }
  }

  void _finishChannelDrag(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_channelDragDistance.abs() < 64 &&
        !(velocity.abs() > 450 && _channelDragDistance.abs() > 16)) {
      return;
    }
    final direction = _channelDragDistance < 0 ? 1 : -1;
    final index = widget.controller.channel.index + direction;
    if (index >= 0 && index < FeedChannel.values.length) {
      unawaited(_selectChannel(FeedChannel.values[index]));
    }
  }

  final TextEditingController _searchTextController = TextEditingController();
  late final SearchHistoryStore _searchHistoryStore =
      widget.searchHistoryStore ?? SearchHistoryStore();
  final Map<SourceId, List<String>> _searchHistory = <SourceId, List<String>>{};
  final Map<SourceId, int> _historyVersions = <SourceId, int>{};
  late SourceId _historySource = widget.controller.source;
  Timer? _scrollSaveTimer;
  final RestorableInt _restorableDestination = RestorableInt(0);
  int get _destination => _restorableDestination.value;
  set _destination(int value) => _restorableDestination.value = value;
  int _lastSearchNavigationId = 0;
  int _searchNavigationVersion = 0;
  final IncomingLinkReceiver _incomingLinks = IncomingLinkReceiver();
  StreamSubscription<IncomingContentLink>? _linkSubscription;
  final List<String> _pendingLinks = [];
  bool _linkDialogOpen = false;
  bool _drainingLinks = false;

  @override
  String get restorationId => 'home';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_restorableDestination, 'destination');
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_controllerChanged);
    widget.controller.searchNavigationNotifier.addListener(
      _searchNavigationChanged,
    );
    _searchTextController.addListener(_searchInputChanged);
    _searchScrollController.addListener(() {
      if (_destination != 1) return;
      _scheduleScrollSave(widget.controller.source, _searchScrollController);
      _loadMoreNearEnd(_searchScrollController);
    });
    unawaited(_prepareScrollControllers());
    unawaited(_loadForumShortcuts());
    unawaited(_loadSearchHistory(_historySource));
    _linkSubscription = _incomingLinks.events.listen((event) {
      if (_pendingLinks.length >= 8) _pendingLinks.removeAt(0);
      _pendingLinks.add(event.text);
      unawaited(_drainIncomingLinks());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_incomingLinks.start());
    });
  }

  Future<void> _drainIncomingLinks() async {
    if (_drainingLinks || _linkDialogOpen || !mounted) return;
    _drainingLinks = true;
    try {
      while (_pendingLinks.isNotEmpty && mounted) {
        await _openContentLink(_pendingLinks.removeAt(0));
      }
    } finally {
      _drainingLinks = false;
    }
  }

  Future<void> _openContentLink([String text = '']) async {
    if (_linkDialogOpen || !mounted) return;
    _linkDialogOpen = true;
    try {
      final ref = await showDialog<ContentRef>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ContentLinkDialog(initialText: text),
      );
      if (ref == null || !mounted) return;
      await _openItemAsync(
        FeedItem(
          ref: ref,
          title: switch (ref.source) {
            SourceId.tieba => '贴吧帖子',
            SourceId.xhs => '小红书笔记',
            SourceId.zhihu => '知乎内容',
            SourceId.all => '正在加载',
          },
          author: Author(
            ref: ProfileRef(source: ref.source, id: ''),
            id: '',
            name: '正在加载',
          ),
          stats: const ItemStats(),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能打开帖子，请重试')));
      }
    } finally {
      _linkDialogOpen = false;
      if (mounted && !_drainingLinks && _pendingLinks.isNotEmpty) {
        unawaited(_drainIncomingLinks());
      }
    }
  }

  Future<void> _prepareScrollControllers() async {
    final savedSessions = await widget.controller.settings.feedSessionOffsets();
    final offsets = await Future.wait<double>(
      SourceId.values.map(widget.controller.settings.scrollOffsetFor),
    );
    if (!mounted) return;
    _sessionOffsets.addAll(savedSessions);
    _restoringOffset = true;
    _sessionOffsets.putIfAbsent(
      _offsetKey,
      () => offsets[widget.controller.source.index],
    );
    for (var index = 0; index < SourceId.values.length; index++) {
      final source = SourceId.values[index];
      final scrollController = ScrollController(
        initialScrollOffset: offsets[index],
      );
      scrollController.addListener(() {
        if (_destination != 0 || source != widget.controller.source) return;
        _scheduleScrollSave(source, scrollController);
        _updateBackToTop(scrollController);
        _loadMoreNearEnd(scrollController);
      });
      _scrollControllers[source] = scrollController;
    }
    setState(() {});
    _restoreVisibleOffset();
  }

  void _controllerChanged() {
    if (!mounted) return;
    final source = widget.controller.source;
    if (source != _historySource) {
      _historySource = source;
      unawaited(_loadSearchHistory(source));
    }
    setState(() {});
    if (_restoringOffset && !widget.controller.loading) _restoreVisibleOffset();
  }

  Future<void> _loadSearchHistory(SourceId source) =>
      _updateSearchHistory(source, () => _searchHistoryStore.read(source));

  Future<void> _updateSearchHistory(
    SourceId source,
    Future<List<String>> Function() action, {
    String? failureMessage,
  }) async {
    final version = (_historyVersions[source] ?? 0) + 1;
    _historyVersions[source] = version;
    try {
      final history = await action();
      if (!mounted || _historyVersions[source] != version) return;
      setState(() => _searchHistory[source] = history);
    } catch (_) {
      // Local storage must never hold up an online search.
      if (mounted &&
          _destination == 1 &&
          widget.controller.source == source &&
          _historyVersions[source] == version &&
          failureMessage != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(failureMessage)));
      }
    }
  }

  void _removeSearchHistory(String query) {
    final source = widget.controller.source;
    unawaited(
      _updateSearchHistory(
        source,
        () => _searchHistoryStore.remove(source, query),
        failureMessage: '未能删除这条搜索历史，请重试',
      ),
    );
  }

  void _clearSearchHistory() {
    final source = widget.controller.source;
    unawaited(
      _updateSearchHistory(
        source,
        () => _searchHistoryStore.clear(source),
        failureMessage: '未能清空搜索历史，请重试',
      ),
    );
  }

  void _searchNavigationChanged() {
    final request = widget.controller.searchNavigationNotifier.value;
    if (request == null || request.id == _lastSearchNavigationId) return;
    _lastSearchNavigationId = request.id;
    unawaited(_navigateToSearch(request));
  }

  Future<void> _navigateToSearch(SearchNavigationRequest request) async {
    if (!mounted) return;
    Navigator.of(context).popUntil((Route<dynamic> route) => route.isFirst);
    if (_destination != 1) {
      _rememberVisibleOffset();
      widget.controller.enterSearch();
    }
    setState(() => _destination = 1);
    _searchTextController.text = request.query;
    final version = ++_searchNavigationVersion;
    if (widget.controller.searchQuery.isNotEmpty) {
      await widget.controller.search('');
    }
    if (!mounted || version != _searchNavigationVersion) return;
    await _selectSource(request.source, preserveSearch: true);
    if (mounted &&
        version == _searchNavigationVersion &&
        widget.controller.source == request.source) {
      await _submitSearch(request.query);
    }
  }

  void _searchInputChanged() {
    _searchNavigationVersion++;
    if (mounted && _destination == 1) setState(() {});
  }

  void _loadMoreNearEnd(ScrollController scrollController) {
    if (!_restoringOffset &&
        scrollController.hasClients &&
        widget.controller.paginationError == null &&
        scrollController.position.extentAfter < 640) {
      unawaited(widget.controller.loadMore());
    }
  }

  void _scheduleScrollSave(SourceId source, ScrollController scrollController) {
    if (_restoringOffset || !scrollController.hasClients) return;
    _saveOffset(_offsetKey, scrollController.offset);
    if (_scrollSaveTimer?.isActive ?? false) return;
    _scrollSaveTimer = Timer(const Duration(milliseconds: 450), () {
      _scrollSaveTimer = null;
      _persistOffsets();
    });
  }

  Future<void> _selectSource(
    SourceId source, {
    bool preserveSearch = false,
  }) async {
    if (source == widget.controller.source) return;
    _rememberVisibleOffset();
    final version = ++_navigationVersion;
    await widget.controller.selectSource(
      source,
      preserveSearch: preserveSearch,
    );
    if (mounted && version == _navigationVersion) _restoreVisibleOffset();
  }

  Future<void> _selectSearchSource(SourceId source) async {
    final version = ++_searchNavigationVersion;
    final query = _searchTextController.text.trim();
    if (query.isEmpty && widget.controller.searchQuery.isNotEmpty) {
      await widget.controller.search('');
      if (!mounted || version != _searchNavigationVersion) return;
    }
    final selection = _selectSource(source, preserveSearch: true);
    final submittedQuery = widget.controller.searchQuery;
    if (submittedQuery.isNotEmpty) {
      unawaited(
        _updateSearchHistory(
          source,
          () => _searchHistoryStore.add(source, submittedQuery),
        ),
      );
    }
    await selection;
  }

  Future<void> _selectChannel(FeedChannel channel) async {
    if (channel == widget.controller.channel) return;
    _rememberVisibleOffset();
    final version = ++_navigationVersion;
    await widget.controller.selectChannel(channel);
    if (mounted && version == _navigationVersion) _restoreVisibleOffset();
  }

  Future<void> _selectFollowingMode(TiebaFollowingMode mode) async {
    if (mode == widget.controller.tiebaFollowingMode) return;
    _rememberVisibleOffset();
    final version = ++_navigationVersion;
    await widget.controller.selectTiebaFollowingMode(mode);
    if (mounted && version == _navigationVersion) _restoreVisibleOffset();
  }

  Future<void> _submitSearch(String value) async {
    if (!mounted) return;
    _searchNavigationVersion++;
    final query = value.trim();
    _searchTextController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    FocusManager.instance.primaryFocus?.unfocus();
    _rememberVisibleOffset();
    final navigationVersion = ++_navigationVersion;
    if (query.isNotEmpty) {
      final source = widget.controller.source;
      unawaited(
        _updateSearchHistory(
          source,
          () => _searchHistoryStore.add(source, query),
        ),
      );
    }
    await widget.controller.search(query);
    if (mounted && navigationVersion == _navigationVersion) {
      _restoreVisibleOffset();
    }
  }

  Future<void> _selectDestination(int value) async {
    if (_destination == value) {
      if (value == 0) {
        await _returnToTop();
      }
      return;
    }
    final leavingSearch = _destination == 1 && value != 1;
    final version = ++_navigationVersion;
    _rememberVisibleOffset();
    if (value == 1) widget.controller.enterSearch();
    _searchNavigationVersion++;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _destination = value);
    if (leavingSearch) await widget.controller.restoreFeed();
    if (mounted && version == _navigationVersion) {
      if (value == 1) {
        _searchTextController.text = widget.controller.searchQuery;
      }
      _restoreVisibleOffset();
    }
  }

  void _openItem(FeedItem item) {
    unawaited(_openItemAsync(item));
  }

  void _openItemMedia(FeedItem item, MediaItem selected, int index) {
    unawaited(widget.controller.recordHistory(item).catchError((Object _) {}));
    final images = item.media.where((m) => m.kind != 'video').toList();
    if (images.isEmpty) {
      _openItem(item);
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

  Future<void> _openItemAsync(FeedItem item) async {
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

  Future<void> _openForum(String forum) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ForumScreen(controller: widget.controller, forum: forum),
      ),
    );
    if (mounted) await _loadForumShortcuts();
  }

  Future<void> _openForumHub() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ForumHubScreen(controller: widget.controller),
      ),
    );
    if (mounted) await _loadForumShortcuts();
  }

  Future<void> _openFollowingHub() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => FollowingHubScreen(controller: widget.controller),
      ),
    );
    if (mounted) await _loadForumShortcuts();
  }

  void _openProfile(Author author) {
    if (!widget.controller.supportsProfile(author.ref.source) ||
        author.ref.id.isEmpty) {
      return;
    }
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ProfileScreen(controller: widget.controller, author: author),
      ),
    );
  }

  Future<void> _openXhsFilters() async {
    final filters = await showModalBottomSheet<XhsSearchFilters>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          _XhsSearchFilterSheet(initial: widget.controller.xhsSearchFilters),
    );
    if (mounted &&
        filters != null &&
        filters.key != widget.controller.xhsSearchFilters.key) {
      _rememberVisibleOffset();
      final version = ++_navigationVersion;
      await widget.controller.setXhsSearchFilters(filters);
      if (mounted && version == _navigationVersion) _restoreVisibleOffset();
    }
  }

  Future<void> _openSourceLogin(SourceId id) async {
    final loggedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => switch (id) {
          SourceId.xhs => XhsLoginScreen(controller: widget.controller),
          SourceId.tieba => TiebaLoginScreen(controller: widget.controller),
          SourceId.zhihu => ZhihuLoginScreen(controller: widget.controller),
          SourceId.all => XhsLoginScreen(controller: widget.controller),
        },
      ),
    );
    if (!mounted || loggedIn != true) return;
    if (widget.controller.sourceErrors.containsKey(id)) {
      await widget.controller.retrySource(id);
    } else if (widget.controller.items.isEmpty) {
      await widget.controller.refresh();
    }
  }

  Future<void> _authorActions(FeedItem item) async {
    await showAuthorActions(context, widget.controller, item.author);
  }

  Future<void> _blockForum(FeedItem item) async {
    final forum = item.forumName;
    if (forum.isEmpty) return;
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
    if (confirmed == true) await widget.controller.setForumBlocked(forum, true);
  }

  @override
  void dispose() {
    unawaited(_linkSubscription?.cancel());
    _incomingLinks.dispose();
    widget.controller.removeListener(_controllerChanged);
    widget.controller.searchNavigationNotifier.removeListener(
      _searchNavigationChanged,
    );
    _scrollSaveTimer?.cancel();
    _rememberVisibleOffset();
    _persistOffsets();
    _restorableDestination.dispose();
    _searchScrollController.dispose();
    _searchTextController.dispose();
    for (final entry in _scrollControllers.entries) {
      entry.value.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final feedReady = _scrollControllers.isNotEmpty;
    final width = MediaQuery.sizeOf(context).width;
    final navigationLayout = navigationLayoutForWidth(width);
    final useNavigationRail = navigationLayout != AppNavigationLayout.bottomBar;
    final extendNavigationRail =
        navigationLayout == AppNavigationLayout.extendedRail;
    final destinations = <Widget>[
      _destination != 0
          ? const SizedBox.shrink()
          : SafeArea(
              bottom: false,
              child: GestureDetector(
                key: const Key('home-channel-swipe'),
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => _channelDragDistance = 0,
                onHorizontalDragUpdate: (details) =>
                    _channelDragDistance += details.delta.dx,
                onHorizontalDragEnd: _finishChannelDrag,
                child: !feedReady
                    ? const AppLoadingView(message: '正在恢复你的阅读位置')
                    : _FeedBody(
                        controller: controller,
                        scrollController:
                            _scrollControllers[controller.source]!,
                        storageKey: _offsetKey,
                        leadingSlivers: [
                          SliverAppBar(
                            primary: false,
                            floating: true,
                            snap: true,
                            title: InkWell(
                              onTap: _returnToTop,
                              child: const Text('Mixsocial'),
                            ),
                            actions: [
                              IconButton(
                                tooltip: '打开帖子链接',
                                onPressed: () => _openContentLink(),
                                icon: const Icon(Icons.add_link),
                              ),
                              IconButton(
                                tooltip: '我的关注',
                                onPressed: _openFollowingHub,
                                icon: const Icon(Icons.people_alt_outlined),
                              ),
                              IconButton(
                                tooltip: '贴吧目录',
                                onPressed: _openForumHub,
                                icon: const Icon(Icons.forum_outlined),
                              ),
                              IconButton(
                                tooltip: controller.layout == FeedLayout.masonry
                                    ? '切换为列表'
                                    : '切换为双列',
                                onPressed: controller.toggleLayout,
                                icon: Icon(
                                  controller.layout == FeedLayout.masonry
                                      ? Icons.view_agenda_outlined
                                      : Icons.grid_view_outlined,
                                ),
                              ),
                            ],
                          ),
                          PinnedHeaderSliver(
                            child: Material(
                              color: Theme.of(context).scaffoldBackgroundColor,
                              child: Column(
                                children: [
                                  _SourceSelector(
                                    selected: controller.source,
                                    onSelected: _selectSource,
                                  ),
                                  _ChannelSelector(
                                    selected: controller.channel,
                                    onSelected: _selectChannel,
                                  ),
                                  if (controller.channel ==
                                      FeedChannel.following)
                                    _FollowingModeBar(
                                      controller: controller,
                                      onSelected: _selectFollowingMode,
                                    ),
                                  SizedBox(
                                    height: 2,
                                    child: controller.loading
                                        ? const LinearProgressIndicator(
                                            minHeight: 2,
                                          )
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (controller.source == SourceId.all ||
                              controller.source == SourceId.tieba)
                            SliverToBoxAdapter(
                              child: _ForumShortcuts(
                                pinned: _pinnedForums,
                                recent: _recentForums,
                                blocked: controller.blockedForums,
                                onOpen: _openForum,
                                onManage: _openForumHub,
                              ),
                            ),
                        ],
                        onOpen: _openItem,
                        onOpenMedia: _openItemMedia,
                        onAuthorTap: _openProfile,
                        onForumTap: _openForum,
                        onBlockForum: _blockForum,
                        onAuthorActions: _authorActions,
                        onOpenLogin: _openSourceLogin,
                      ),
              ),
            ),
      _destination != 1
          ? const SizedBox.shrink()
          : _SearchPage(
              controller: controller,
              textController: _searchTextController,
              scrollController: _searchScrollController,
              onSearch: _submitSearch,
              onSourceSelected: _selectSearchSource,
              history: _searchHistory[controller.source] ?? const <String>[],
              onRemoveHistory: _removeSearchHistory,
              onClearHistory: _clearSearchHistory,
              onOpen: _openItem,
              onOpenMedia: _openItemMedia,
              onAuthorTap: _openProfile,
              onForumTap: _openForum,
              onBlockForum: _blockForum,
              onAuthorActions: _authorActions,
              onXhsFilters: _openXhsFilters,
              onOpenLogin: _openSourceLogin,
            ),
      AccountScreen(controller: controller),
    ];
    final content = IndexedStack(index: _destination, children: destinations);
    return PopScope(
      canPop: _destination == 0,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop && _destination != 0) {
          unawaited(_selectDestination(0));
        }
      },
      child: Scaffold(
        appBar: _destination == 1 ? AppBar(title: const Text('搜索')) : null,
        floatingActionButton: _destination == 0 && _showBackToTop
            ? FloatingActionButton.small(
                tooltip: '回到顶部',
                onPressed: _returnToTop,
                child: const Icon(Icons.vertical_align_top),
              )
            : null,
        body: useNavigationRail
            ? Row(
                children: <Widget>[
                  SafeArea(
                    top: _destination != 1,
                    child: NavigationRail(
                      extended: extendNavigationRail,
                      labelType: extendNavigationRail
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      groupAlignment: -.82,
                      selectedIndex: _destination,
                      onDestinationSelected: (int value) =>
                          unawaited(_selectDestination(value)),
                      destinations: const <NavigationRailDestination>[
                        NavigationRailDestination(
                          icon: Icon(Icons.dynamic_feed_outlined),
                          selectedIcon: Icon(Icons.dynamic_feed),
                          label: Text('首页'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.search_outlined),
                          selectedIcon: Icon(Icons.search),
                          label: Text('搜索'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.person_outline),
                          selectedIcon: Icon(Icons.person),
                          label: Text('我的'),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(),
                  Expanded(child: content),
                ],
              )
            : content,
        bottomNavigationBar: useNavigationRail
            ? null
            : NavigationBar(
                selectedIndex: _destination,
                onDestinationSelected: (int value) =>
                    unawaited(_selectDestination(value)),
                destinations: const <NavigationDestination>[
                  NavigationDestination(
                    icon: Icon(Icons.dynamic_feed_outlined),
                    selectedIcon: Icon(Icons.dynamic_feed),
                    label: '首页',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search),
                    label: '搜索',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.person_outline),
                    selectedIcon: Icon(Icons.person),
                    label: '我的',
                  ),
                ],
              ),
      ),
    );
  }
}

class _SearchPage extends StatelessWidget {
  const _SearchPage({
    required this.controller,
    required this.textController,
    required this.scrollController,
    required this.onSearch,
    required this.onSourceSelected,
    required this.history,
    required this.onRemoveHistory,
    required this.onClearHistory,
    required this.onOpen,
    this.onOpenMedia,
    required this.onAuthorTap,
    required this.onForumTap,
    required this.onBlockForum,
    required this.onAuthorActions,
    required this.onXhsFilters,
    required this.onOpenLogin,
  });

  final MixsocialController controller;
  final TextEditingController textController;
  final ScrollController scrollController;
  final ValueChanged<String> onSearch;
  final ValueChanged<SourceId> onSourceSelected;
  final List<String> history;
  final ValueChanged<String> onRemoveHistory;
  final VoidCallback onClearHistory;
  final ValueChanged<FeedItem> onOpen;
  final void Function(FeedItem item, MediaItem media, int index)? onOpenMedia;
  final ValueChanged<Author> onAuthorTap;
  final ValueChanged<String> onForumTap;
  final ValueChanged<FeedItem> onBlockForum;
  final ValueChanged<FeedItem> onAuthorActions;
  final VoidCallback onXhsFilters;
  final ValueChanged<SourceId> onOpenLogin;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SearchBar(
            key: const Key('feed-search-field'),
            controller: textController,
            hintText: '搜索帖子、笔记、回答或关键词',
            leading: IconButton(
              tooltip: '搜索',
              onPressed: textController.text.trim().isEmpty
                  ? null
                  : () => onSearch(textController.text),
              icon: const Icon(Icons.search),
            ),
            trailing: <Widget>[
              if (controller.source == SourceId.xhs ||
                  controller.source == SourceId.all)
                IconButton(
                  tooltip: controller.xhsSearchFilters.isDefault
                      ? '小红书搜索筛选'
                      : '小红书搜索筛选（已启用）',
                  onPressed: onXhsFilters,
                  icon: Badge(
                    isLabelVisible: !controller.xhsSearchFilters.isDefault,
                    child: const Icon(Icons.tune),
                  ),
                ),
              if (textController.text.isNotEmpty)
                IconButton(
                  tooltip: '清空',
                  onPressed: () {
                    textController.clear();
                    onSearch('');
                  },
                  icon: const Icon(Icons.close),
                ),
            ],
            textInputAction: TextInputAction.search,
            onSubmitted: onSearch,
          ),
        ),
        _SourceSelector(
          selected: controller.source,
          onSelected: onSourceSelected,
          compact: true,
        ),
        if (controller.loading && controller.searchQuery.isNotEmpty)
          const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child:
              controller.searchQuery.isEmpty ||
                  textController.text.trim().isEmpty
              ? SearchHistoryView(
                  source: controller.source,
                  queries: history,
                  onSearch: onSearch,
                  onRemove: onRemoveHistory,
                  onClear: onClearHistory,
                )
              : _FeedBody(
                  controller: controller,
                  scrollController: scrollController,
                  storageKey: 'search-results',
                  onOpen: onOpen,
                  onOpenMedia: onOpenMedia,
                  onAuthorTap: onAuthorTap,
                  onForumTap: onForumTap,
                  onBlockForum: onBlockForum,
                  onAuthorActions: onAuthorActions,
                  onOpenLogin: onOpenLogin,
                ),
        ),
      ],
    );
  }
}

class _XhsSearchFilterSheet extends StatefulWidget {
  const _XhsSearchFilterSheet({required this.initial});

  final XhsSearchFilters initial;

  @override
  State<_XhsSearchFilterSheet> createState() => _XhsSearchFilterSheetState();
}

class _XhsSearchFilterSheetState extends State<_XhsSearchFilterSheet> {
  late XhsSearchFilters _value = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('小红书搜索筛选', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(
                '筛选由 PC 网页端执行，会保留当前 WebView 登录态。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              _FilterDropdown(
                label: '排序依据',
                value: _value.sortBy,
                options: const <String>['综合', '最新', '最多点赞', '最多评论', '最多收藏'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(sortBy: value)),
              ),
              _FilterDropdown(
                label: '笔记类型',
                value: _value.noteType,
                options: const <String>['不限', '视频', '图文'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(noteType: value)),
              ),
              _FilterDropdown(
                label: '发布时间',
                value: _value.publishTime,
                options: const <String>['不限', '一天内', '一周内', '半年内'],
                onChanged: (String value) => setState(
                  () => _value = _value.copyWith(publishTime: value),
                ),
              ),
              _FilterDropdown(
                label: '搜索范围',
                value: _value.searchScope,
                options: const <String>['不限', '已看过', '未看过', '已关注'],
                onChanged: (String value) => setState(
                  () => _value = _value.copyWith(searchScope: value),
                ),
              ),
              _FilterDropdown(
                label: '位置距离',
                value: _value.location,
                options: const <String>['不限', '同城', '附近'],
                onChanged: (String value) =>
                    setState(() => _value = _value.copyWith(location: value)),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () =>
                          setState(() => _value = const XhsSearchFilters()),
                      child: const Text('重置'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, _value),
                      child: const Text('应用'),
                    ),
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

class _FilterDropdown extends StatelessWidget {
  const _FilterDropdown({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
        ),
        items: options
            .map(
              (String option) =>
                  DropdownMenuItem<String>(value: option, child: Text(option)),
            )
            .toList(),
        onChanged: (String? value) {
          if (value != null) onChanged(value);
        },
      ),
    );
  }
}

class SearchHistoryView extends StatelessWidget {
  const SearchHistoryView({
    super.key,
    required this.source,
    required this.queries,
    required this.onSearch,
    required this.onRemove,
    required this.onClear,
  });

  final SourceId source;
  final List<String> queries;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (queries.isEmpty) {
      return const AppStateView(
        icon: Icons.manage_search_rounded,
        title: '搜索你真正想看的内容',
        message: '贴吧会搜索全站主题，小红书会搜索公开笔记。可先选择平台，再输入关键词。',
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '${source.label}搜索历史',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            TextButton.icon(
              key: const Key('clear-search-history'),
              onPressed: onClear,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('清空记录'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: queries
              .map(
                (query) => InputChip(
                  key: ValueKey<String>('search-history-$query'),
                  label: Text(
                    query,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  tooltip: query,
                  onPressed: () => onSearch(query),
                  onDeleted: () => onRemove(query),
                  deleteButtonTooltipMessage: '删除搜索记录：$query',
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 20),
        Text(
          '最近 ${SearchHistoryStore.limit} 条搜索，仅保存在本机',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _SourceSelector extends StatelessWidget {
  const _SourceSelector({
    required this.selected,
    required this.onSelected,
    this.compact = false,
  });

  final SourceId selected;
  final ValueChanged<SourceId> onSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(12, compact ? 4 : 6, 12, compact ? 6 : 8),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<SourceId>(
          key: const Key('source-selector'),
          segments: SourceId.values
              .map(
                (SourceId source) => ButtonSegment<SourceId>(
                  value: source,
                  label: Text(source.label),
                ),
              )
              .toList(),
          selected: <SourceId>{selected},
          showSelectedIcon: false,
          onSelectionChanged: (Set<SourceId> values) =>
              onSelected(values.single),
        ),
      ),
    );
  }
}

class _ChannelSelector extends StatelessWidget {
  const _ChannelSelector({required this.selected, required this.onSelected});

  final FeedChannel selected;
  final ValueChanged<FeedChannel> onSelected;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Row(
        children: FeedChannel.values
            .map(
              (FeedChannel channel) => Expanded(
                child: InkWell(
                  key: Key('channel-${channel.id}'),
                  onTap: () => onSelected(channel),
                  child: SizedBox(
                    height: 44,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        Text(
                          channel.label,
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: selected == channel
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                fontWeight: selected == channel
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                        ),
                        const SizedBox(height: 9),
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          width: selected == channel ? 26 : 0,
                          height: 3,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
            .toList(),
      ),
    );
  }
}

class _FollowingModeBar extends StatelessWidget {
  const _FollowingModeBar({required this.controller, required this.onSelected});

  final MixsocialController controller;
  final ValueChanged<TiebaFollowingMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final showTiebaToggle =
        controller.source == SourceId.tieba ||
        controller.source == SourceId.all;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            if (showTiebaToggle) ...<Widget>[
              ChoiceChip(
                key: const Key('tieba-following-mode-forums'),
                label: const Text('关注的吧'),
                selected:
                    controller.tiebaFollowingMode == TiebaFollowingMode.forums,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onSelected(TiebaFollowingMode.forums),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                key: const Key('tieba-following-mode-authors'),
                label: const Text('关注的吧友'),
                selected:
                    controller.tiebaFollowingMode == TiebaFollowingMode.authors,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onSelected(TiebaFollowingMode.authors),
              ),
            ] else
              Text(
                '当前显示${controller.source.label}已关注动态',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(width: 12),
            TextButton.icon(
              key: const Key('open-following-hub-inline'),
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => FollowingHubScreen(
                    controller: controller,
                    initialTab:
                        showTiebaToggle &&
                            controller.tiebaFollowingMode ==
                                TiebaFollowingMode.forums &&
                            controller.source == SourceId.tieba
                        ? 1
                        : 0,
                  ),
                ),
              ),
              icon: const Icon(Icons.people_alt_outlined, size: 17),
              label: const Text('管理关注'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ForumShortcuts extends StatelessWidget {
  const _ForumShortcuts({
    required this.pinned,
    required this.recent,
    required this.blocked,
    required this.onOpen,
    required this.onManage,
  });
  final List<String> pinned;
  final List<String> recent;
  final Set<String> blocked;
  final ValueChanged<String> onOpen;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final names = {
      ...pinned,
      ...recent,
    }.where((name) => !blocked.contains(name)).take(12).toList();
    if (names.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
      key: const Key('forum-shortcuts'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Text('常逛', style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(width: 8),
          for (final name in names)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                key: ValueKey('forum-shortcut-$name'),
                avatar: Icon(
                  pinned.contains(name)
                      ? Icons.push_pin_outlined
                      : Icons.forum_outlined,
                  size: 16,
                ),
                label: Text('$name吧'),
                onPressed: () => onOpen(name),
              ),
            ),
          TextButton(onPressed: onManage, child: const Text('全部贴吧')),
        ],
      ),
    );
  }
}

class FeedSourceStatusBar extends StatelessWidget {
  const FeedSourceStatusBar({
    super.key,
    required this.controller,
    required this.onOpenLogin,
  });
  final MixsocialController controller;
  final ValueChanged<SourceId> onOpenLogin;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    child: Row(
      children: [
        for (final id in [
          SourceId.tieba,
          SourceId.xhs,
          if (controller.zhihu.enabled) SourceId.zhihu,
        ])
          if (controller.source == SourceId.all || controller.source == id)
            Expanded(
              child: Tooltip(
                message: controller.sourceErrors[id] ?? id.label,
                child: InkWell(
                  onTap: !controller.loading
                      ? controller.sourceErrors.containsKey(id)
                          ? controller.sourceErrors[id]!.contains('登录')
                              ? () => onOpenLogin(id)
                              : () => controller.retrySource(id)
                          : null
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      '${id.label} ${controller.sourceErrors.containsKey(id)
                          ? controller.sourceErrors[id]!.contains('登录')
                              ? '登录 ↗'
                              : '重试 ↻'
                          : controller.sourceLoading.contains(id)
                          ? '加载中'
                          : controller.loading
                          ? '就绪'
                          : '${controller.items.where((item) => item.ref.source == id).length} 条'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: controller.sourceErrors.containsKey(id)
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ),
      ],
    ),
  );
}

class _FeedBody extends StatelessWidget {
  const _FeedBody({
    required this.controller,
    required this.scrollController,
    required this.onOpen,
    this.onOpenMedia,
    required this.onAuthorTap,
    required this.onForumTap,
    required this.onBlockForum,
    required this.onAuthorActions,
    required this.onOpenLogin,
    this.storageKey,
    this.leadingSlivers = const [],
  });

  final MixsocialController controller;
  final ScrollController scrollController;
  final ValueChanged<FeedItem> onOpen;
  final void Function(FeedItem item, MediaItem media, int index)? onOpenMedia;
  final ValueChanged<Author> onAuthorTap;
  final ValueChanged<String> onForumTap;
  final ValueChanged<FeedItem> onBlockForum;
  final ValueChanged<FeedItem> onAuthorActions;
  final ValueChanged<SourceId> onOpenLogin;
  final String? storageKey;
  final List<Widget> leadingSlivers;

  @override
  Widget build(BuildContext context) {
    final failedEntry = controller.sourceErrors.entries.firstOrNull;
    final singleSourceFailure =
        controller.source != SourceId.all ? controller.source : failedEntry?.key;
    final needsLogin =
        (failedEntry?.value ?? controller.error ?? '').contains('登录') &&
        singleSourceFailure != null;
    return DeliberateRefreshIndicator(
      controller: scrollController,
      enabled: !controller.loading,
      onRefresh: controller.manualRefresh,
      child: CustomScrollView(
        key: PageStorageKey<String>(
          storageKey ?? 'feed-${controller.source.id}-${controller.channel.id}',
        ),
        controller: scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        scrollCacheExtent: const ScrollCacheExtent.pixels(480),
        slivers: <Widget>[
          ...leadingSlivers,
          if (controller.error != null && controller.items.isNotEmpty)
            SliverToBoxAdapter(
              child: _ErrorNotice(
                message: controller.error!,
                onRetry: controller.refresh,
              ),
            ),
          if (controller.source == SourceId.all ||
              controller.sourceErrors.isNotEmpty)
            SliverToBoxAdapter(
              child: FeedSourceStatusBar(
                controller: controller,
                onOpenLogin: onOpenLogin,
              ),
            ),
          if (controller.notices.isNotEmpty)
            SliverToBoxAdapter(child: _Notices(messages: controller.notices)),
          if (controller.items.isEmpty && controller.loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: AppLoadingView(),
            )
          else if (controller.items.isEmpty && controller.error != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: Icons.cloud_off_outlined,
                iconColor: Theme.of(context).colorScheme.error,
                title: '内容加载失败',
                message: controller.error!,
                actionLabel: needsLogin
                    ? '打开${singleSourceFailure.label}登录'
                    : '重新加载',
                actionIcon: needsLogin
                    ? Icons.login_rounded
                    : Icons.refresh_rounded,
                onAction: needsLogin
                    ? () => onOpenLogin(singleSourceFailure)
                    : controller.refresh,
              ),
            )
          else if (controller.items.isEmpty && failedEntry != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: Icons.cloud_off_outlined,
                iconColor: Theme.of(context).colorScheme.error,
                title: '内容尚未完整加载',
                message: controller.sourceErrors.entries
                    .map((entry) => '${entry.key.label}：${entry.value}')
                    .join('\n'),
                actionLabel: needsLogin
                    ? '处理${failedEntry.key.label}加载问题'
                    : '重试${failedEntry.key.label}',
                actionIcon: needsLogin
                    ? Icons.login_rounded
                    : Icons.refresh_rounded,
                onAction: needsLogin
                    ? () => onOpenLogin(failedEntry.key)
                    : () => controller.retrySource(failedEntry.key),
              ),
            )
          else if (controller.items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: controller.searchQuery.isEmpty
                    ? Icons.inbox_outlined
                    : Icons.search_off_rounded,
                title: controller.searchQuery.isEmpty ? '这里暂时没有内容' : '没有找到相关内容',
                message: controller.searchQuery.isEmpty
                    ? '换个内容源或频道看看，也可以下拉重新加载。'
                    : '试试更短的关键词，或者切换内容源后再次搜索。',
                actionLabel: '重新加载',
                onAction: controller.refresh,
              ),
            )
          else if (controller.layout == FeedLayout.masonry)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 24),
              sliver: SliverLayoutBuilder(
                builder: (BuildContext context, SliverConstraints constraints) {
                  return SliverMasonryGrid.count(
                    crossAxisCount: feedColumnCountForWidth(
                      constraints.crossAxisExtent,
                    ),
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childCount: controller.items.length,
                    itemBuilder: (BuildContext context, int index) {
                      final item = controller.items[index];
                      return MasonryFeedCard(
                        key: ValueKey(item.key),
                        item: item,
                        isRead: controller.isRead(item),
                        onTap: () => onOpen(item),
                        onOpenMedia: onOpenMedia == null
                            ? null
                            : (media, mediaIndex) =>
                                  onOpenMedia!(item, media, mediaIndex),
                        density: controller.density,
                        onAuthorTap:
                            controller.supportsProfile(item.ref.source) &&
                                item.author.ref.id.isNotEmpty
                            ? () => onAuthorTap(item.author)
                            : null,
                        onForumTap: onForumTap,
                        onBlockForum: () => onBlockForum(item),
                        onAuthorActions: () => onAuthorActions(item),
                      );
                    },
                  );
                },
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 24),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate((
                  BuildContext context,
                  int index,
                ) {
                  final item = controller.items[index];
                  return Align(
                    key: ValueKey(item.key),
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: ListFeedCard(
                          item: item,
                          isRead: controller.isRead(item),
                          onTap: () => onOpen(item),
                          onOpenMedia: onOpenMedia == null
                              ? null
                              : (media, mediaIdx) =>
                                    onOpenMedia!(item, media, mediaIdx),
                          density: controller.density,
                          onAuthorTap:
                              controller.supportsProfile(item.ref.source) &&
                                  item.author.ref.id.isNotEmpty
                              ? () => onAuthorTap(item.author)
                              : null,
                          onForumTap: onForumTap,
                          onBlockForum: () => onBlockForum(item),
                          onAuthorActions: () => onAuthorActions(item),
                        ),
                      ),
                    ),
                  );
                }, childCount: controller.items.length),
              ),
            ),
          if (controller.loadingMore)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 2, 16, 24),
                child: Center(
                  child: SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              ),
            )
          else if (controller.paginationError != null)
            SliverToBoxAdapter(
              child: _ErrorNotice(
                message: controller.paginationError!,
                onRetry: controller.loadMore,
              ),
            )
          else if (controller.readingRestoredFeed)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                child: Column(
                  children: [
                    const Text('已读完上次保留的内容'),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () async {
                        scrollController.jumpTo(0);
                        await controller.manualRefresh();
                      },
                      icon: const Icon(Icons.refresh),
                      label: const Text('刷新获取新内容'),
                    ),
                  ],
                ),
              ),
            )
          else if (controller.items.isNotEmpty && !controller.hasMore)
            const SliverToBoxAdapter(child: _EndOfFeed()),
        ],
      ),
    );
  }
}

class _EndOfFeed extends StatelessWidget {
  const _EndOfFeed();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
      child: Row(
        children: <Widget>[
          const Expanded(child: Divider()),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              '已经到底了',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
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
                  Text(
                    title.isEmpty ? '无标题' : title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: isRead
                          ? colors.onSurfaceVariant
                          : colors.onSurface,
                    ),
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

class _Notices extends StatelessWidget {
  const _Notices({required this.messages});

  final List<String> messages;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Material(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(Icons.info_outline, size: 19),
              const SizedBox(width: 8),
              Expanded(child: Text(messages.join('\n'))),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorNotice extends StatelessWidget {
  const _ErrorNotice({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Material(
        color: Theme.of(context).colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
              const SizedBox(width: 9),
              Expanded(child: Text(message)),
              IconButton(
                tooltip: '重试',
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
