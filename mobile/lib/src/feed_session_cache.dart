import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'feed_admission.dart';
import 'feed_coordinator.dart';
import 'seen_store.dart';
import 'filter_preferences.dart';
import 'local_settings.dart';
import 'models.dart';
import 'source.dart';
import 'source_diagnostics.dart';
import 'xhs_web_source.dart';

class FeedSessionCache {
  final _sessions = <String, FeedSnapshot>{};
  String? _homeSession;
  String? _searchSession;
  SourceId _homeSource = SourceId.all;
  FeedChannel _homeChannel = FeedChannel.recommend;

  String? get homeSession => _homeSession;
  String? get searchSession => _searchSession;
  SourceId get homeSource => _homeSource;
  FeedChannel get homeChannel => _homeChannel;

  static String sessionKey(
    SourceId source,
    FeedChannel channel,
    String query,
    XhsSearchFilters filters,
  ) => jsonEncode([
    source.id,
    channel.id,
    query,
    query.isEmpty ? '' : filters.key,
  ]);

  void markHome(SourceId source, FeedChannel channel, String key) {
    _homeSession = key;
    _homeSource = source;
    _homeChannel = channel;
  }

  void markSearch(String key) => _searchSession = key;

  void remember(FeedSnapshot snapshot) {
    if (snapshot.items.isEmpty &&
        snapshot.hidden.isEmpty &&
        snapshot.sourceErrors.isEmpty &&
        snapshot.error == null) {
      return;
    }
    final key = sessionKey(
      snapshot.source,
      snapshot.channel,
      snapshot.query,
      snapshot.filters,
    );
    _sessions.remove(key);
    _sessions[key] = snapshot;
    if (_sessions.length > 16) _remove(_sessions.keys.first);
  }

  FeedSnapshot? restore(String? key) {
    if (key == null) return null;
    final saved = _sessions.remove(key);
    if (saved != null) _sessions[key] = saved;
    return saved;
  }

  void _remove(String key) {
    _sessions.remove(key);
    if (_homeSession == key) _homeSession = null;
    if (_searchSession == key) _searchSession = null;
  }

  void removeBySource(SourceId id) {
    final keys = _sessions.keys.where((key) {
      final source = _sessions[key]!.source;
      return source == id || source == SourceId.all;
    }).toList();
    for (final key in keys) {
      _remove(key);
    }
  }
}

@immutable
class FeedSnapshot {
  FeedSnapshot({
    required this.source,
    required this.channel,
    required this.query,
    required this.layout,
    required List<FeedItem> items,
    List<FeedItem> hidden = const [],
    Set<SourceId> stalled = const {},
    this.temporary = false,
    required List<String> notices,
    required Map<SourceId, String> cursors,
    required Set<SourceId> more,
    required this.paginationError,
    this.error,
    Map<SourceId, String> sourceErrors = const <SourceId, String>{},
    required this.filters,
  }) : items = List.unmodifiable(items),
       hidden = List.unmodifiable(hidden),
       stalled = Set.unmodifiable(stalled),
       notices = List.unmodifiable(notices),
       cursors = Map.unmodifiable(cursors),
       more = Set.unmodifiable(more),
       sourceErrors = Map.unmodifiable(sourceErrors);

  final XhsSearchFilters filters;
  final SourceId source;
  final FeedChannel channel;
  final String query;
  final FeedLayout layout;
  final List<FeedItem> items;
  final List<FeedItem> hidden;
  final Set<SourceId> stalled;
  final bool temporary;
  final List<String> notices;
  final Map<SourceId, String> cursors;
  final Set<SourceId> more;
  final String? paginationError;
  final String? error;
  final Map<SourceId, String> sourceErrors;
}

/// Owns in-flight requests and pagination for the active feed. Only completed
/// pages are eligible for restoration from the session cache.
class FeedSession {
  FeedSession({
    required this.settings,
    required this.preferences,
    required this.xhs,
    required this.onCacheMiss,
    required this.selectedSources,
    required this.refreshLimit,
    required this.onChanged,
    SeenStore? seenStore,
  }) : admission = FeedAdmission(preferences, seenStore ?? SeenStore.memory());

  final FeedAdmission admission;
  final _stalled = <SourceId>{};
  int generation = 0;
  bool get supportsSeen =>
      searchQuery.isEmpty &&
      (channel == FeedChannel.recommend || source == SourceId.all);
  List<FeedItem> get hiddenSeenItems => admission.hiddenSeenItems;

  void readmit(Iterable<FeedItem> candidates, {bool temporary = false}) {
    admission.reset();
    admission.temporary = temporary;
    items = admission.apply(candidates, enabled: supportsSeen);
  }

  void updateVisibility({bool temporary = false}) {
    readmit([...items, ...hiddenSeenItems], temporary: temporary);
    onChanged();
  }

  void revealUnread(FeedItem item) {
    final key = ContentIdentity.canonicalKey(item);
    if (!hiddenSeenItems.any(
      (candidate) => ContentIdentity.canonicalKey(candidate) == key,
    )) {
      return;
    }
    items = admission.apply(
      [...items, ...hiddenSeenItems],
      enabled: supportsSeen,
      keep: items.map(ContentIdentity.canonicalKey).toSet(),
    );
  }

  final LocalSettings settings;
  final FilterPreferences preferences;
  final XhsWebSource xhs;
  final Future<void> Function() onCacheMiss;
  final List<FeedSource> Function(SourceId) selectedSources;
  final Duration Function(SourceId) refreshLimit;
  final VoidCallback onChanged;
  final _cache = FeedSessionCache();
  XhsSearchFilters _filters = const XhsSearchFilters();
  SourceId source = SourceId.all;
  FeedChannel channel = FeedChannel.recommend;
  FeedLayout layout = FeedLayout.masonry;
  List<FeedItem> items = const <FeedItem>[];
  List<String> notices = const <String>[];
  String? error;
  bool loading = false;
  bool loadingMore = false;
  String? paginationError;
  String searchQuery = '';
  final Set<SourceId> sourceLoading = {};
  final Map<SourceId, String> sourceErrors = {};

  Map<SourceId, String> _nextCursors = <SourceId, String>{};
  Set<SourceId> _moreSources = <SourceId>{};
  final _feed = FeedCoordinator();
  int _requestVersion = 0;
  int _layoutVersion = 0;
  Future<void> _cacheWrites = Future.value();

  String get sessionKey =>
      FeedSessionCache.sessionKey(source, channel, searchQuery, _filters);

  void _remember() {
    if (loading || loadingMore) return;
    _cache.remember(
      FeedSnapshot(
        source: source,
        channel: channel,
        query: searchQuery,
        layout: layout,
        items: items,
        hidden: hiddenSeenItems,
        temporary: admission.temporary,
        stalled: _stalled,
        notices: notices,
        cursors: _nextCursors,
        more: _moreSources,
        paginationError: paginationError,
        error: error,
        sourceErrors: sourceErrors,
        filters: _filters,
      ),
    );
  }

  bool _restore(String? key) {
    final saved = _cache.restore(key);
    if (saved == null) return false;
    _invalidate();
    source = saved.source;
    channel = saved.channel;
    searchQuery = saved.query;
    readmit([...saved.items, ...saved.hidden], temporary: saved.temporary);
    _stalled.addAll(saved.stalled);
    notices = List.of(saved.notices);
    _nextCursors = Map.of(saved.cursors);
    _moreSources = Set.of(saved.more);
    paginationError = saved.paginationError;
    error = saved.error;
    sourceErrors.addAll(saved.sourceErrors);
    if (saved.query.isNotEmpty) {
      _filters = saved.filters;
      xhs.setSearchFilters(saved.filters);
    }
    onChanged();
    return true;
  }

  Future<void> _loadLayoutFor(SourceId target, int version) async {
    final layoutVersion = _layoutVersion;
    final selectedLayout = await settings.layoutFor(target);
    if (version != _requestVersion ||
        source != target ||
        layoutVersion != _layoutVersion) {
      return;
    }
    if (layout == selectedLayout) return;
    layout = selectedLayout;
    onChanged();
  }

  void enterSearch() {
    _remember();
    _cache.markHome(source, channel, sessionKey);
    final previousSource = source;
    if (_restore(_cache.searchSession)) {
      if (source != previousSource) {
        unawaited(_loadLayoutFor(source, _requestVersion));
      }
      return;
    }
    _invalidate();
    searchQuery = '';
    onChanged();
  }

  Future<void> selectSource(
    SourceId value, {
    bool preserveSearch = false,
  }) async {
    if (source == value) return;
    _remember();
    _invalidate();
    final version = _requestVersion;
    source = value;
    if (!preserveSearch) searchQuery = '';
    onChanged();
    await _loadLayoutFor(value, version);
    if (version != _requestVersion) return;
    if (preserveSearch && searchQuery.isEmpty) return;
    if (_restore(sessionKey)) return;
    await onCacheMiss();
  }

  Future<void> selectChannel(FeedChannel value) async {
    if (channel == value && searchQuery.isEmpty) return;
    _remember();
    _invalidate();
    channel = value;
    searchQuery = '';
    onChanged();
    if (_restore(sessionKey)) return;
    await onCacheMiss();
  }

  Future<void> toggleLayout() async {
    _layoutVersion++;
    layout = layout == FeedLayout.masonry
        ? FeedLayout.list
        : FeedLayout.masonry;
    await settings.setLayout(source, layout);
    onChanged();
  }

  Future<void> search(String value) async {
    final query = value.trim();
    _remember();
    _invalidate();
    searchQuery = query;
    onChanged();
    if (query.isNotEmpty && _restore(sessionKey)) return;
    if (query.isNotEmpty) await onCacheMiss();
  }

  Future<void> setXhsSearchFilters(XhsSearchFilters value) async {
    if (xhs.searchFilters.key == value.key) return;
    _remember();
    _filters = value;
    xhs.setSearchFilters(value);
    onChanged();
    if (searchQuery.isNotEmpty &&
        (source == SourceId.xhs || source == SourceId.all)) {
      if (_restore(sessionKey)) return;
      await onCacheMiss();
    }
  }

  Future<void> restoreFeed() async {
    _remember();
    if (searchQuery.isNotEmpty) _cache.markSearch(sessionKey);
    final previousSource = source;
    if (_restore(_cache.homeSession)) {
      if (source != previousSource) {
        await _loadLayoutFor(source, _requestVersion);
      }
      return;
    }
    if (searchQuery.isEmpty && items.isNotEmpty) return;
    _invalidate();
    final version = _requestVersion;
    searchQuery = '';
    source = _cache.homeSource;
    channel = _cache.homeChannel;
    onChanged();
    if (source != previousSource) {
      await _loadLayoutFor(source, version);
      if (version != _requestVersion) return;
    }
    await onCacheMiss();
  }

  void cancel() {
    _requestVersion++;
    _feed.cancel();
  }

  Future<void> removeBySource(SourceId id) {
    cancel();
    generation++;
    sourceLoading.clear();
    sourceErrors.remove(id);
    _cache.removeBySource(id);
    admission.forget(id);
    _stalled.remove(id);
    items = items.where((item) => item.ref.source != id).toList();
    _nextCursors.remove(id);
    _moreSources.remove(id);
    loading = false;
    loadingMore = false;
    onChanged();
    return _cacheWrites;
  }

  void _recordFailure(
    FeedPublication publication,
    SourceId id,
    String message,
  ) {
    if (publication.hasPublished(id)) {
      _stalled.add(id);
      paginationError = '${id.label}：$message';
    } else {
      sourceErrors[id] = message;
    }
  }

  Future<void> retrySource(SourceId id) async {
    if (loading || sourceLoading.contains(id)) return;
    final version = _requestVersion;
    final limit = refreshLimit(id);
    sourceLoading.add(id);
    sourceErrors.remove(id);
    onChanged();
    try {
      if (id == SourceId.all) throw ArgumentError('全部不是具体数据源');
      final target = selectedSources(id).single;
      final publication = FeedPublication([id], previous: items, append: true);
      await _feed.load(
        sources: {id: target},
        selectedSource: id,
        selectedChannel: channel,
        query: searchQuery,
        waitLimitFor: refreshLimit,
        onPage: (result) {
          if (version != _requestVersion) return false;
          return _publish(publication, result);
        },
        onFailure: (id, message) {
          if (version == _requestVersion) {
            _recordFailure(publication, id, message);
          }
        },
      );
      if (version != _requestVersion) return;
      error = null;
    } catch (failure) {
      if (version == _requestVersion) {
        sourceErrors[id] = failure is PageLoadFailure
            ? failure.message
            : FeedCoordinator.readFailure(failure, limit);
      }
    } finally {
      if (version == _requestVersion) {
        sourceLoading.remove(id);
        onChanged();
      }
    }
  }

  bool get hasMore => _moreSources.isNotEmpty;

  Future<void> refresh({
    required bool clearItems,
    required bool restoreCacheOnFailure,
    required Duration Function(SourceId) waitLimitFor,
  }) async {
    cancel();
    generation++;
    if (clearItems) {
      admission.reset();
    } else {
      readmit([...items, ...hiddenSeenItems]);
    }
    _stalled.clear();
    final requestVersion = _requestVersion;
    final selectedSource = source;
    final selectedChannel = channel;
    final query = searchQuery;
    final previousCursors = Map<SourceId, String>.of(_nextCursors);
    final previousMoreSources = Set<SourceId>.of(_moreSources);
    final providers = {
      for (final provider in selectedSources(selectedSource))
        provider.id: provider,
    };
    final publication = FeedPublication(
      providers.keys,
      previous: clearItems ? const [] : items,
    );
    sourceErrors.clear();
    sourceLoading
      ..clear()
      ..addAll(providers.keys);
    loading = true;
    loadingMore = false;
    error = null;
    paginationError = null;
    _nextCursors = <SourceId, String>{};
    _moreSources = <SourceId>{};
    if (clearItems) {
      items = const <FeedItem>[];
      notices = const <String>[];
    }
    onChanged();
    try {
      final batch = await _feed.load(
        sources: providers,
        selectedSource: selectedSource,
        selectedChannel: selectedChannel,
        query: query,
        waitLimitFor: waitLimitFor,
        onPage: (result) {
          if (requestVersion != _requestVersion) return false;
          final more = _publish(publication, result);
          if (!more) sourceLoading.remove(result.source);
          notices = publication.notices;
          onChanged();
          return more && requestVersion == _requestVersion;
        },
        onFailure: (id, message) {
          if (requestVersion != _requestVersion) return;
          sourceLoading.remove(id);
          _recordFailure(publication, id, message);
          onChanged();
        },
      );
      if (requestVersion != _requestVersion) return;
      if (!clearItems) {
        for (final failedSource in batch.failedSources) {
          if (previousMoreSources.contains(failedSource)) {
            _moreSources.add(failedSource);
            final cursor = previousCursors[failedSource];
            if (cursor != null) _nextCursors[failedSource] = cursor;
          }
        }
      }
      if (query.isEmpty && batch.failures.isEmpty) {
        _cacheWrites = _cacheWrites.then(
          (_) =>
              _saveCache(selectedSource, selectedChannel, publication.merged),
        );
      }
      if (items.isEmpty &&
          hiddenSeenItems.isEmpty &&
          notices.isEmpty &&
          paginationError == null) {
        notices = const <String>['当前频道没有内容'];
      }
    } catch (failure) {
      if (requestVersion != _requestVersion) return;
      error = failure is PageLoadFailure
          ? failure.message
          : SourceFailure.from(failure).message;
      if (!clearItems) {
        _nextCursors = previousCursors;
        _moreSources = previousMoreSources;
      }
      notices = items.isEmpty ? const ['网络更新失败'] : const ['网络更新失败，当前仍显示已有内容'];
      if (items.isEmpty &&
          hiddenSeenItems.isEmpty &&
          restoreCacheOnFailure &&
          query.isEmpty) {
        final cached = await settings.feedCache(
          selectedSource,
          selectedChannel,
        );
        if (requestVersion != _requestVersion) return;
        if (cached.isNotEmpty) {
          readmit(cached);
          if (items.isNotEmpty) {
            notices = const ['网络读取失败，当前显示上次缓存'];
            error = null;
          }
        }
      }
    } finally {
      if (requestVersion == _requestVersion) {
        loading = false;
        onChanged();
      }
    }
  }

  Future<void> _saveCache(
    SourceId source,
    FeedChannel channel,
    List<FeedItem> values,
  ) async {
    try {
      await settings.saveFeedCache(source, channel, values);
    } catch (error) {
      sourceDiagnostics.record(source, '缓存写入', error);
    }
  }

  bool _publish(FeedPublication publication, SourcePage result) {
    final id = result.source;
    final keep = items
        .where((item) => publication.append || item.ref.source != id)
        .map(ContentIdentity.canonicalKey)
        .toSet();
    if (!publication.append && !publication.hasPublished(id)) {
      admission.forget(id);
    }
    items = publication.publish(
      result,
      visible: items,
      weights: preferences.sourceWeights,
      readKeys: preferences.readKeys,
      admit: (candidates) =>
          admission.apply(candidates, enabled: supportsSeen, keep: keep),
    );
    _recordPagination(result);
    _stalled.remove(id);
    if (publication.hasAdditions(id) || !result.page.hasMore) return false;
    if (result.canAdvance) return true;
    _stalled.add(id);
    paginationError = '${id.label}暂未返回新内容，请点击重试继续加载';
    return false;
  }

  Future<void> loadMore({bool automatic = false}) async {
    if (loading || loadingMore || _moreSources.isEmpty) return;
    final requestedSources = _moreSources.difference(sourceLoading);
    if (automatic) requestedSources.removeAll(_stalled);
    if (requestedSources.isEmpty) return;
    final requestVersion = _requestVersion;
    final selectedSource = source;
    final selectedChannel = channel;
    final query = searchQuery;
    final cursors = Map<SourceId, String>.of(_nextCursors);
    // Snapshot the completed prefix and its cursors before the first partial
    // page can advance either. Navigation during this batch keeps that snapshot.
    _remember();
    loadingMore = true;
    if (!automatic || _stalled.isEmpty) paginationError = null;
    onChanged();
    try {
      final providers = {
        for (final provider in selectedSources(selectedSource))
          if (requestedSources.contains(provider.id)) provider.id: provider,
      };
      final publication = FeedPublication(
        providers.keys,
        previous: items,
        append: true,
      );
      final batch = await _feed.load(
        sources: providers,
        selectedSource: selectedSource,
        selectedChannel: selectedChannel,
        query: query,
        cursors: cursors,
        waitLimitFor: refreshLimit,
        onPage: (result) {
          if (requestVersion != _requestVersion) return false;
          final more = _publish(publication, result);
          onChanged();
          return more && requestVersion == _requestVersion;
        },
        onFailure: (id, _) {
          if (requestVersion == _requestVersion) _stalled.add(id);
        },
      );
      if (requestVersion != _requestVersion) return;
      notices = <String>{
        ...notices,
        ...batch.pages.expand((SourcePage result) => result.page.notices),
        ...batch.failures,
      }.toList();
      if (batch.failures.isNotEmpty) {
        paginationError = batch.failures.join('\n');
      }
    } catch (failure) {
      if (requestVersion != _requestVersion) return;
      paginationError = failure is PageLoadFailure
          ? failure.message
          : SourceFailure.from(failure).message;
    } finally {
      if (requestVersion == _requestVersion) {
        loadingMore = false;
        onChanged();
      }
    }
  }

  void _recordPagination(SourcePage result) {
    if (!result.page.hasMore) {
      _moreSources.remove(result.source);
      _nextCursors.remove(result.source);
      return;
    }
    _moreSources.add(result.source);
    _nextCursors[result.source] = result.page.nextCursor.isNotEmpty
        ? result.page.nextCursor
        : 'more';
  }

  void _invalidate() {
    cancel();
    generation++;
    admission.reset();
    _stalled.clear();
    sourceLoading.clear();
    sourceErrors.clear();
    loading = false;
    loadingMore = false;
    error = null;
    paginationError = null;
    _nextCursors = <SourceId, String>{};
    _moreSources = <SourceId>{};
    notices = const <String>[];
    items = const <FeedItem>[];
  }
}
