import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';

import 'app_controller.dart';
import 'content_link_dialog.dart';
import 'content_links.dart';
import 'deliberate_refresh_indicator.dart';
import 'design_system.dart';
import 'detail_screen.dart';
import 'following_screen.dart';
import 'forum_preferences.dart';
import 'forum_screen.dart';
import 'home_chrome.dart' hide FeedSourceStatusBar;
import 'home_feed_cards.dart';
import 'home_search_view.dart';
import 'login_screen.dart';
import 'models.dart';
import 'profile_screen.dart';
import 'relationship_actions.dart';
import 'search_history.dart';
import 'seen_store.dart';
import 'source_diagnostics.dart';

export 'home_feed_cards.dart' show ListFeedCard, MasonryFeedCard;
export 'home_search_view.dart' show SearchHistoryView;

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

class _HomeScreenState extends State<HomeScreen>
    with RestorationMixin, WidgetsBindingObserver {
  final _homeCards = GlobalKey();
  final _exposureDeadlines = <String, Duration>{};
  Timer? _exposureTimer;
  Timer? _scrollExposureTimer;
  final _reported = <String>{};
  int _generation = -1;
  bool _framePending = false;
  bool _current = false;
  bool _resumed =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) {
      _cancelExposures();
      unawaited(widget.controller.flushImpressions());
    } else {
      _scheduleExposures();
    }
  }

  void _cancelExposures() {
    _scrollExposureTimer?.cancel();
    _exposureTimer?.cancel();
    _exposureDeadlines.clear();
  }

  void _scheduleExposures() {
    if (_framePending) return;
    _framePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (mounted) {
        _checkExposures(WidgetsBinding.instance.currentSystemFrameTimeStamp);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scheduleScrollExposures() {
    if (_scrollExposureTimer?.isActive ?? false) return;
    _scrollExposureTimer = Timer(
      const Duration(milliseconds: 120),
      _scheduleExposures,
    );
  }

  Map<String, FeedItem> _visibleCards() {
    final visible = <String, FeedItem>{};
    if (!_current ||
        !_resumed ||
        _destination != 0 ||
        widget.controller.searchQuery.isNotEmpty) {
      return visible;
    }
    // Sliver builders also mount cards in the cache extent, outside the viewport.
    void visit(Element element) {
      final item = switch (element.widget) {
        ListFeedCard(:final item) => item,
        MasonryFeedCard(:final item) => item,
        _ => null,
      };
      if (item == null) {
        element.visitChildren(visit);
        return;
      }
      final box = element.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) return;
      final bounds = MatrixUtils.transformRect(
        box.getTransformTo(viewport),
        Offset.zero & box.size,
      );
      final hit = viewport.paintBounds.intersect(bounds);
      if (!hit.isEmpty && hit.height >= math.min(bounds.height * 0.5, 48.0)) {
        visible[ContentIdentity.canonicalKey(item)] = item;
      }
    }

    _homeCards.currentContext?.visitChildElements(visit);
    return visible;
  }

  void _checkExposures(Duration now) {
    final generation = widget.controller.feedGeneration;
    if (generation != _generation) {
      _cancelExposures();
      _reported.clear();
      _generation = generation;
    }
    final visible = _visibleCards();
    _exposureDeadlines.removeWhere((key, _) => !visible.containsKey(key));
    for (final entry in visible.entries) {
      final key = entry.key;
      if (_reported.contains(key)) continue;
      final deadline = _exposureDeadlines.putIfAbsent(
        key,
        () => now + const Duration(milliseconds: 800),
      );
      if (now >= deadline) {
        _exposureDeadlines.remove(key);
        _reported.add(key);
        widget.controller.recordExposure(entry.value);
      }
    }
    // Equal dwell times keep insertion order identical to deadline order.
    _exposureTimer?.cancel();
    if (_exposureDeadlines.isNotEmpty) {
      _exposureTimer = Timer(
        _exposureDeadlines.values.first - now,
        _scheduleExposures,
      );
    }
  }

  final Map<SourceId, ScrollController> _scrollControllers =
      <SourceId, ScrollController>{};
  final _pendingOffsets = <SourceId>{};
  bool _sessionOffsetsLoaded = false;
  bool _accountVisited = false;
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
  late String _lastOffsetKey = _offsetKey;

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
    if (!mounted) return;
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
    if (_destination == 2) _accountVisited = true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_controllerChanged);
    widget.controller.settings.adFilterVersion.addListener(_scheduleExposures);
    widget.controller.searchNavigationNotifier.addListener(
      _searchNavigationChanged,
    );
    _searchTextController.addListener(_searchInputChanged);
    _searchScrollController.addListener(() {
      if (_destination != 1) return;
      _scheduleScrollSave(widget.controller.source, _searchScrollController);
      _loadMoreNearEnd(_searchScrollController);
    });
    unawaited(_prepareScrollController(widget.controller.source));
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

  Future<void> _prepareScrollController(SourceId source) async {
    if (_scrollControllers.containsKey(source) ||
        !_pendingOffsets.add(source)) {
      return;
    }
    Map<String, double>? savedSessions;
    if (!_sessionOffsetsLoaded) {
      _sessionOffsetsLoaded = true;
      savedSessions = await widget.controller.settings.feedSessionOffsets();
    }
    final offset = await widget.controller.settings.scrollOffsetFor(source);
    _pendingOffsets.remove(source);
    if (!mounted) return;
    if (savedSessions != null) {
      for (final entry in savedSessions.entries) {
        _sessionOffsets.putIfAbsent(entry.key, () => entry.value);
      }
    }
    if (source == widget.controller.source && _destination == 0) {
      _sessionOffsets.putIfAbsent(_offsetKey, () => offset);
    }
    final initialOffset = source == widget.controller.source && _destination == 0
        ? (_sessionOffsets[_offsetKey] ?? offset)
        : offset;
    final scroll = ScrollController(initialScrollOffset: initialOffset);
    scroll.addListener(() {
      if (_destination != 0 || source != widget.controller.source) return;
      _scheduleScrollExposures();
      _scheduleScrollSave(source, scroll);
      _updateBackToTop(scroll);
      _loadMoreNearEnd(scroll);
    });
    _restoringOffset = true;
    setState(() => _scrollControllers[source] = scroll);
    _restoreVisibleOffset();
  }

  void _controllerChanged() {
    if (!mounted) return;
    final source = widget.controller.source;
    if (source != _historySource) {
      _historySource = source;
      unawaited(_prepareScrollController(source));
      unawaited(_loadSearchHistory(source));
    }
    final currentKey = _offsetKey;
    if (currentKey != _lastOffsetKey) {
      if (!_restoringOffset) {
        final scroll = _destination == 1
            ? _searchScrollController
            : _scrollControllers[widget.controller.source];
        if (scroll?.hasClients ?? false) {
          _saveOffset(_lastOffsetKey, scroll!.offset);
        }
        _restoringOffset = true;
        _navigationVersion++;
      }
      _lastOffsetKey = currentKey;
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
    } catch (error) {
      // Keep local storage failures independent of the online search.
      debugPrint('搜索历史：${safeLocalMessage(error)}');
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
        widget.controller.items.isNotEmpty &&
        scrollController.position.extentAfter < 640) {
      unawaited(widget.controller.loadMore(automatic: true));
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
    final previous = widget.controller.source;
    final previousScroll = preserveSearch ? null : _scrollControllers[previous];
    if (previousScroll?.hasClients ?? false) {
      unawaited(
        widget.controller.settings
            .setScrollOffset(previous, previousScroll!.offset)
            .catchError((Object _) {}),
      );
    }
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
    setState(() {
      _destination = value;
      if (value == 2) _accountVisited = true;
    });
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

  void _openAuthorActions(Author author) {
    unawaited(showAuthorActions(context, widget.controller, author));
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

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelExposures();
    unawaited(widget.controller.flushImpressions());
    unawaited(_linkSubscription?.cancel());
    _incomingLinks.dispose();
    widget.controller.removeListener(_controllerChanged);
    widget.controller.settings.adFilterVersion.removeListener(
      _scheduleExposures,
    );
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
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _scheduleExposures();
    final feedReady = _scrollControllers.containsKey(controller.source);

    final width = MediaQuery.sizeOf(context).width;
    final navigationLayout = navigationLayoutForWidth(width);
    final useNavigationRail = navigationLayout != AppNavigationLayout.bottomBar;
    final extendNavigationRail =
        navigationLayout == AppNavigationLayout.extendedRail;

    Widget cards({Key? key}) => HomeFeedCards(
      key: key,
      controller: controller,
      onOpen: _openItem,
      onAuthorTap: _openProfile,
      onForumTap: _openForum,
      onAuthorActions: _openAuthorActions,
    );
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
                    : Listener(
                        // One-time ad reveals change only the card's local state.
                        onPointerUp: (_) => _scheduleExposures(),
                        child: _HomeFeedBody(
                          controller: controller,
                          scrollController:
                              _scrollControllers[controller.source]!,
                          storageKey: _offsetKey,
                          showSeenControls: true,
                          cards: cards(key: _homeCards),
                          onOpenLogin: _openSourceLogin,
                          leadingSlivers: <Widget>[
                            SliverAppBar(
                              primary: false,
                              floating: true,
                              snap: true,
                              title: InkWell(
                                onTap: _returnToTop,
                                child: const Text('Mixsocial'),
                              ),
                              actions: <Widget>[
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
                                  tooltip:
                                      controller.layout == FeedLayout.masonry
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
                                color: Theme.of(
                                  context,
                                ).scaffoldBackgroundColor,
                                child: Column(
                                  children: <Widget>[
                                    HomeSourceSelector(
                                      selected: controller.source,
                                      onSelected: _selectSource,
                                    ),
                                    HomeChannelSelector(
                                      controller: controller,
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
                        ),
                      ),
              ),
            ),
      _destination != 1
          ? const SizedBox.shrink()
          : HomeSearchView(
              controller: controller,
              textController: _searchTextController,
              results: _HomeFeedBody(
                controller: controller,
                scrollController: _searchScrollController,
                storageKey: 'search-results',
                showSeenControls: false,
                cards: cards(),
                onOpenLogin: _openSourceLogin,
              ),
              onSearch: _submitSearch,
              onSourceSelected: _selectSearchSource,
              history: _searchHistory[controller.source] ?? const <String>[],
              onRemoveHistory: _removeSearchHistory,
              onClearHistory: _clearSearchHistory,
            ),
      if (_accountVisited)
        AccountScreen(controller: controller)
      else
        const SizedBox.shrink(),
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
        children: <Widget>[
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
    this.onOpenLogin,
  });

  final MixsocialController controller;
  final ValueChanged<SourceId>? onOpenLogin;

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
                  onTap:
                      !controller.loading &&
                          controller.sourceErrors.containsKey(id)
                      ? controller.sourceErrors[id]!.contains('登录') &&
                                onOpenLogin != null
                            ? () => onOpenLogin!(id)
                            : () => controller.retrySource(id)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      '${id.label} ${controller.sourceErrors.containsKey(id)
                          ? controller.sourceErrors[id]!.contains('登录') && onOpenLogin != null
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

class _HomeFeedBody extends StatelessWidget {
  const _HomeFeedBody({
    required this.controller,
    required this.scrollController,
    required this.cards,
    required this.onOpenLogin,
    required this.showSeenControls,
    this.storageKey,
    this.leadingSlivers = const <Widget>[],
  });

  final MixsocialController controller;
  final ScrollController scrollController;
  final Widget cards;
  final ValueChanged<SourceId> onOpenLogin;
  final bool showSeenControls;
  final String? storageKey;
  final List<Widget> leadingSlivers;

  @override
  Widget build(BuildContext context) {
    final failedEntry = controller.sourceErrors.entries.firstOrNull;
    final singleSourceFailure = controller.source != SourceId.all
        ? controller.source
        : failedEntry?.key;
    final needsLogin =
        (failedEntry?.value ?? controller.error ?? '').contains('登录') &&
        singleSourceFailure != null;
    final emptyError = controller.error ?? controller.paginationError;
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
          if (showSeenControls && controller.hiddenSeenItems.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '已隐藏 ${controller.hiddenSeenItems.length} 条看过的内容',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: controller.showSeenTemporarily,
                      child: const Text('暂时显示'),
                    ),
                  ],
                ),
              ),
            ),
          if (controller.notices.isNotEmpty)
            SliverToBoxAdapter(child: _Notices(messages: controller.notices)),
          if (controller.items.isEmpty && controller.loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: AppLoadingView(),
            )
          else if (controller.items.isEmpty && emptyError != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: AppStateView(
                icon: Icons.cloud_off_outlined,
                iconColor: Theme.of(context).colorScheme.error,
                title: '内容加载失败',
                message: emptyError,
                actionLabel: controller.error != null && needsLogin
                    ? '打开${singleSourceFailure.label}登录'
                    : '重新加载',
                actionIcon: controller.error != null && needsLogin
                    ? Icons.login_rounded
                    : Icons.refresh_rounded,
                onAction: controller.error != null
                    ? (needsLogin
                          ? () => onOpenLogin(singleSourceFailure)
                          : controller.refresh)
                    : controller.loadMore,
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
          else if (showSeenControls &&
              controller.items.isEmpty &&
              controller.hiddenSeenItems.isNotEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '已经刷完最新内容',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      children: <Widget>[
                        FilledButton(
                          onPressed: controller.showSeenTemporarily,
                          child: const Text('显示已看内容'),
                        ),
                        OutlinedButton(
                          onPressed: controller.loadingMore
                              ? null
                              : controller.hasMore
                              ? controller.loadMore
                              : controller.manualRefresh,
                          child: const Text('继续加载'),
                        ),
                      ],
                    ),
                  ],
                ),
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
                actionLabel: controller.hasMore ? '继续加载' : '重新加载',
                onAction: controller.hasMore
                    ? controller.loadMore
                    : controller.refresh,
              ),
            )
          else
            cards,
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
          else if (controller.items.isNotEmpty &&
              controller.paginationError != null)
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
                  children: <Widget>[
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
