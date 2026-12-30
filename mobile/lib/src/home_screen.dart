import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';

import 'app_controller.dart';
import 'content_link_dialog.dart';
import 'content_links.dart';
import 'design_system.dart';
import 'detail_screen.dart';
import 'forum_screen.dart';
import 'home_chrome.dart';
import 'home_feed_cards.dart';
import 'home_search_view.dart';
import 'login_screen.dart';
import 'models.dart';
import 'profile_screen.dart';
import 'relationship_actions.dart';
import 'search_history.dart';
import 'seen_store.dart';
import 'source_diagnostics.dart';

export 'home_chrome.dart' show FeedSourceStatusBar;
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
  bool _accountVisited = false;
  final ScrollController _searchScrollController = ScrollController();
  final Map<String, double> _sessionOffsets = {};

  void _rememberVisibleOffset() {
    final scroll = _destination == 1
        ? _searchScrollController
        : _scrollControllers[widget.controller.source];
    if (scroll?.hasClients ?? false) {
      _sessionOffsets[widget.controller.sessionKey] = scroll!.offset;
    }
  }

  void _restoreVisibleOffset() {
    if (!mounted) return;
    final key = widget.controller.sessionKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || key != widget.controller.sessionKey) return;
      final scroll = _destination == 1
          ? _searchScrollController
          : _scrollControllers[widget.controller.source];
      if (scroll?.hasClients ?? false) {
        scroll!.jumpTo(
          (_sessionOffsets[key] ?? scroll.initialScrollOffset).clamp(
            0,
            scroll.position.maxScrollExtent,
          ),
        );
      }
    });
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
    _searchScrollController.addListener(
      () => _loadMoreNearEnd(_searchScrollController),
    );
    unawaited(_prepareScrollController(widget.controller.source));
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
    final offset = await widget.controller.settings.scrollOffsetFor(source);
    _pendingOffsets.remove(source);
    if (!mounted) return;
    final scroll = ScrollController(initialScrollOffset: offset);
    scroll.addListener(() {
      _scheduleScrollExposures();
      _scheduleScrollSave(source, scroll);
      _loadMoreNearEnd(scroll);
    });
    setState(() => _scrollControllers[source] = scroll);
  }

  void _controllerChanged() {
    if (!mounted) return;
    final source = widget.controller.source;
    if (source != _historySource) {
      _historySource = source;
      unawaited(_prepareScrollController(source));
      unawaited(_loadSearchHistory(source));
    }
    setState(() {});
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
    if (scrollController.hasClients &&
        widget.controller.items.isNotEmpty &&
        scrollController.position.extentAfter < 640) {
      unawaited(widget.controller.loadMore(automatic: true));
    }
  }

  void _scheduleScrollSave(SourceId source, ScrollController scrollController) {
    if (_scrollSaveTimer?.isActive ?? false) return;
    _scrollSaveTimer = Timer(const Duration(milliseconds: 450), () {
      _scrollSaveTimer = null;
      if (scrollController.hasClients) {
        unawaited(
          widget.controller.settings.setScrollOffset(
            source,
            scrollController.offset,
          ),
        );
      }
    });
  }

  Future<void> _selectSource(
    SourceId source, {
    bool preserveSearch = false,
  }) async {
    _rememberVisibleOffset();
    final previous = widget.controller.source;
    final previousScroll = preserveSearch ? null : _scrollControllers[previous];
    if (previousScroll?.hasClients ?? false) {
      await widget.controller.settings.setScrollOffset(
        previous,
        previousScroll!.offset,
      );
      if (!mounted) return;
    }
    await widget.controller.selectSource(
      source,
      preserveSearch: preserveSearch,
    );
    _restoreVisibleOffset();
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
    _rememberVisibleOffset();
    await widget.controller.selectChannel(channel);
    _restoreVisibleOffset();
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
    _restoreVisibleOffset();
  }

  Future<void> _selectDestination(int value) async {
    if (_destination == value) {
      if (value == 0) {
        final scrollController = _scrollControllers[widget.controller.source];
        if (scrollController?.hasClients ?? false) {
          await scrollController!.animateTo(
            0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
          );
        }
      }
      return;
    }
    final leavingSearch = _destination == 1 && value != 1;
    _rememberVisibleOffset();
    if (value == 1) widget.controller.enterSearch();
    _searchNavigationVersion++;
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      _destination = value;
      if (value == 2) _accountVisited = true;
    });
    if (leavingSearch) await widget.controller.restoreFeed();
    if (mounted) {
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
    unawaited(widget.controller.recordHistory(item));
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            DetailScreen(controller: widget.controller, initialItem: item),
      ),
    );
  }

  void _openForum(String forum) {
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ForumScreen(controller: widget.controller, forum: forum),
      ),
    );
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
    _restorableDestination.dispose();
    _searchScrollController.dispose();
    _searchTextController.dispose();
    for (final entry in _scrollControllers.entries) {
      if (entry.value.hasClients) {
        unawaited(
          widget.controller.settings.setScrollOffset(
            entry.key,
            entry.value.offset,
          ),
        );
      }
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

    Widget cards({Key? key}) => HomeFeedCards(
      key: key,
      controller: controller,
      onOpen: _openItem,
      onAuthorTap: _openProfile,
      onForumTap: _openForum,
      onAuthorActions: _openAuthorActions,
    );
    final destinations = <Widget>[
      Column(
        children: <Widget>[
          HomeSourceSelector(
            selected: controller.source,
            onSelected: _selectSource,
          ),
          HomeChannelSelector(
            selected: controller.channel,
            controller: controller,
            onSelected: _selectChannel,
          ),
          if (controller.loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: !feedReady
                ? const AppLoadingView(message: '正在恢复你的阅读位置')
                : Listener(
                    // One-time ad reveals change only the card's local state.
                    onPointerUp: (_) => _scheduleExposures(),
                    child: HomeFeedBody(
                      controller: controller,
                      scrollController: _scrollControllers[controller.source]!,
                      cards: cards(key: _homeCards),
                    ),
                  ),
          ),
        ],
      ),
      HomeSearchView(
        controller: controller,
        textController: _searchTextController,
        results: HomeFeedBody(
          controller: controller,
          scrollController: _searchScrollController,
          storageKey: 'search-results',
          cards: cards(),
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

    return HomeScaffold(
      controller: controller,
      destination: _destination,
      onSelect: _selectDestination,
      onOpenLink: _openContentLink,
      content: IndexedStack(index: _destination, children: destinations),
    );
  }
}
