import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'feed_coordinator.dart';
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
    if (snapshot.items.isEmpty) return;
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
    required List<String> notices,
    required Map<SourceId, String> cursors,
    required Set<SourceId> more,
    required this.paginationError,
    required this.filters,
  }) : items = List.unmodifiable(items),
       notices = List.unmodifiable(notices),
       cursors = Map.unmodifiable(cursors),
       more = Set.unmodifiable(more);

  final XhsSearchFilters filters;
  final SourceId source;
  final FeedChannel channel;
  final String query;
  final FeedLayout layout;
  final List<FeedItem> items;
  final List<String> notices;
  final Map<SourceId, String> cursors;
  final Set<SourceId> more;
  final String? paginationError;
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
  });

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
    if (items.isEmpty || loading || loadingMore) return;
    _cache.remember(
      FeedSnapshot(
        source: source,
        channel: channel,
        query: searchQuery,
        layout: layout,
        items: items,
        notices: notices,
        cursors: _nextCursors,
        more: _moreSources,
        paginationError: paginationError,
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
    items = preferences.prepareItems(saved.items);
    notices = List.of(saved.notices);
    _nextCursors = Map.of(saved.cursors);
    _moreSources = Set.of(saved.more);
    paginationError = saved.paginationError;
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
    sourceLoading.clear();
    sourceErrors.remove(id);
    _cache.removeBySource(id);
    items = items.where((item) => item.ref.source != id).toList();
    _nextCursors.remove(id);
    _moreSources.remove(id);
    loading = false;
    loadingMore = false;
    return _cacheWrites;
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
      final page = await _feed.fetch(target, channel, searchQuery, '', limit);
      if (version != _requestVersion) return;
      final seen = items.map((item) => item.key).toSet();
      items = [
        ...items,
        ...preferences.prepareItems(
          page.items.where((item) => seen.add(item.key)),
        ),
      ];
      _recordPagination(SourcePage(id, page));
      error = null;
    } catch (failure) {
      if (version == _requestVersion) {
        sourceErrors[id] = FeedCoordinator.readFailure(failure, limit);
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
    final requestVersion = _requestVersion;
    final selectedSource = source;
    final selectedChannel = channel;
    final query = searchQuery;
    final previousCursors = Map<SourceId, String>.of(_nextCursors);
    final previousMoreSources = Set<SourceId>.of(_moreSources);
    final providers = selectedSources(selectedSource);
    final publication = FeedPublication(
      providers,
      previous: clearItems ? const [] : items,
    );
    sourceErrors.clear();
    sourceLoading
      ..clear()
      ..addAll(providers.map((s) => s.id));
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
          if (requestVersion != _requestVersion) return;
          sourceLoading.remove(result.source);
          _publish(publication, result);
          notices = publication.notices;
          onChanged();
        },
        onFailure: (id, message) {
          if (requestVersion != _requestVersion) return;
          sourceLoading.remove(id);
          sourceErrors[id] = message;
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
      if (items.isEmpty && notices.isEmpty) {
        notices = const <String>['当前频道没有内容'];
      }
    } catch (failure) {
      if (requestVersion != _requestVersion) return;
      error = failure is PageLoadFailure
          ? failure.message
          : SourceFailure.from(failure).message;
      if (items.isNotEmpty) {
        _nextCursors = previousCursors;
        _moreSources = previousMoreSources;
        notices = const <String>['网络更新失败，当前仍显示已有内容'];
      } else if (restoreCacheOnFailure && query.isEmpty) {
        final cached = await settings.feedCache(
          selectedSource,
          selectedChannel,
        );
        if (requestVersion != _requestVersion) return;
        if (cached.isNotEmpty) {
          items = preferences.prepareItems(cached);
          notices = <String>['网络读取失败，当前显示上次缓存'];
          error = null;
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

  void _publish(FeedPublication publication, SourcePage result) {
    items = preferences.prepareItems(
      publication.publish(
        result,
        visible: items,
        weights: preferences.sourceWeights,
        readKeys: preferences.readKeys,
      ),
    );
    _recordPagination(result);
  }

  Future<void> loadMore() async {
    if (loading || loadingMore || _moreSources.isEmpty) return;
    final requestedSources = _moreSources.difference(sourceLoading);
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
    paginationError = null;
    onChanged();
    try {
      final providers = selectedSources(
        selectedSource,
      ).where((p) => requestedSources.contains(p.id)).toList();
      final publication = FeedPublication(
        providers,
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
          if (requestVersion != _requestVersion) return;
          _publish(publication, result);
          if (!publication.hasAdditions(result.source) && result.page.hasMore) {
            paginationError = '${result.source.label}暂未返回新内容，请点击重试继续加载';
          }
          onChanged();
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
