import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_system.dart';
import 'detail_mutations.dart';
import 'feed_admission.dart';
import 'feed_session_cache.dart';
import 'filter_preferences.dart';
import 'local_settings.dart';
import 'models.dart';
import 'reading_state_store.dart';
import 'relationship_store.dart';
import 'seen_store.dart';
import 'source.dart';
import 'source_diagnostics.dart';
import 'tieba_source.dart';
import 'xhs_web_source.dart';
import 'zhihu_source.dart';

@immutable
class SearchNavigationRequest {
  const SearchNavigationRequest({
    required this.id,
    required this.source,
    required this.query,
  });

  final int id;
  final SourceId source;
  final String query;
}

enum TiebaFollowingMode {
  forums('forums', '关注的吧'),
  authors('authors', '关注的吧友');

  const TiebaFollowingMode(this.id, this.label);

  final String id;
  final String label;
}

class MixsocialController extends ChangeNotifier {
  MixsocialController({
    required this.xhs,
    required this.tieba,
    ZhihuSource? zhihu,
    required this.settings,
    SeenStore? seenStore,
    Duration? refreshWaitLimit,
    Duration? xhsRefreshWaitLimit,
    Duration? initialWaitLimit,
    this.readWaitLimit = const Duration(seconds: 45),
    this.ownsSettings = false,
  }) : seenStore = seenStore ?? SeenStore.memory(),
       zhihu = zhihu ?? ZhihuSource.unavailable(),
       refreshWaitLimit = refreshWaitLimit ?? const Duration(seconds: 2),
       xhsRefreshWaitLimit =
           xhsRefreshWaitLimit ??
           refreshWaitLimit ??
           const Duration(seconds: 6),
       initialWaitLimit =
           initialWaitLimit ?? refreshWaitLimit ?? const Duration(seconds: 2);

  final XhsWebSource xhs;
  final TiebaSource tieba;
  final ZhihuSource zhihu;
  final LocalSettings settings;
  final SeenStore seenStore;
  final Duration refreshWaitLimit;
  final Duration xhsRefreshWaitLimit;
  final Duration initialWaitLimit;
  final Duration readWaitLimit;
  final bool ownsSettings;

  late final _preferences = FilterPreferences(settings);
  late final _relationships = RelationshipStore(settings)..addListener(_notify);
  late final _feed = FeedSession(
    settings: settings,
    preferences: _preferences,
    seenStore: seenStore,
    xhs: xhs,
    onCacheMiss: () => refresh(clearItems: true),
    selectedSources: _selectedSources,
    refreshLimit: _refreshLimit,
    onChanged: _notify,
  );

  SourceId get source => _feed.source;
  set source(SourceId value) => _feed.source = value;
  FeedChannel get channel => _feed.channel;
  set channel(FeedChannel value) => _feed.channel = value;
  FeedLayout get layout => _feed.layout;
  set layout(FeedLayout value) => _feed.layout = value;
  List<FeedItem> get items => _feed.items;
  set items(List<FeedItem> value) => _feed.items = value;
  List<String> get notices => _feed.notices;
  set notices(List<String> value) => _feed.notices = value;
  String? get error => _feed.error;
  set error(String? value) => _feed.error = value;
  bool get loading => _feed.loading;
  set loading(bool value) => _feed.loading = value;
  bool get loadingMore => _feed.loadingMore;
  set loadingMore(bool value) => _feed.loadingMore = value;
  String? get paginationError => _feed.paginationError;
  set paginationError(String? value) => _feed.paginationError = value;
  String get searchQuery => _feed.searchQuery;
  set searchQuery(String value) => _feed.searchQuery = value;

  String get sessionKey {
    final base = _feed.sessionKey;
    if (searchQuery.isEmpty &&
        channel == FeedChannel.following &&
        (source == SourceId.tieba || source == SourceId.all)) {
      return '$base:${tiebaFollowingMode.id}';
    }
    return base;
  }
  Set<SourceId> get sourceLoading => _feed.sourceLoading;
  Map<SourceId, String> get sourceErrors => _feed.sourceErrors;
  bool get hasMore => _feed.hasMore;
  int get feedGeneration => _feed.generation;
  bool get supportsSeen => _feed.supportsSeen;
  bool get hideSeen => _feed.admission.mode == SeenFeedMode.hideSeen;
  bool get showingSeenTemporarily => _feed.admission.temporary;
  List<FeedItem> get hiddenSeenItems => _feed.hiddenSeenItems;

  Future<void> setHideSeen(bool value) {
    final write = _feed.admission.setMode(
      value ? SeenFeedMode.hideSeen : SeenFeedMode.off,
    );
    _feed.updateVisibility();
    return write;
  }

  void showSeenTemporarily() => _feed.updateVisibility(temporary: true);
  void recordExposure(FeedItem item) => seenStore.recordExposure(item);

  Future<void> setCompleted(FeedItem item, bool value) async {
    final scope = seenStore.scopeFor(item.ref.source);
    await ReadingStateStore().setCompleted(item.key, value);
    if (_disposed || scope != seenStore.scopeFor(item.ref.source)) return;
    if (value) {
      markCompleted(item);
    } else {
      markUnread(item);
    }
  }

  void markCompleted(FeedItem item) {
    _completion[item.key] = true;
    seenStore.markCompleted(item);
    _notify();
  }

  void markUnread(FeedItem item) {
    _completion[item.key] = false;
    seenStore.markUnread(item);
    _feed.revealUnread(item);
    _notify();
  }

  Future<void> flushImpressions() => seenStore.flush();
  Map<SourceId, int> get sourceWeights => _preferences.sourceWeights;
  set sourceWeights(Map<SourceId, int> value) =>
      _preferences.sourceWeights = value;
  bool get unreadFirst => _preferences.unreadFirst;
  set unreadFirst(bool value) => _preferences.unreadFirst = value;

  TiebaFollowingMode tiebaFollowingMode = TiebaFollowingMode.forums;
  FeedDensity density = FeedDensity.standard;
  final ValueNotifier<AppThemePreference> themePreferenceNotifier =
      ValueNotifier<AppThemePreference>(AppThemePreference.system);
  final ValueNotifier<SearchNavigationRequest?> searchNavigationNotifier =
      ValueNotifier<SearchNavigationRequest?>(null);
  final _pendingContentActions = <(int, SourceCapability, String, String?)>{};
  final _reads = <Future<Object?>, ({CoreRequest request, SourceId source})>{};
  final _readKeys = <String>{};
  final _followingModeSnapshots =
      <(SourceId, TiebaFollowingMode), _FollowingModeSnapshot>{};

  int _searchNavigationVersion = 0;
  String? _restoredFeedKey;
  bool _disposed = false;

  bool get readingRestoredFeed =>
      _restoredFeedKey == sessionKey && items.isNotEmpty;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _relationships.removeListener(_notify);
    _relationships.dispose();
    _feed.cancel();
    unawaited(seenStore.close());
    if (ownsSettings) unawaited(settings.close());
    for (final read in _reads.values.toList()) {
      read.request.cancel();
    }
    themePreferenceNotifier.dispose();
    searchNavigationNotifier.dispose();
    super.dispose();
  }

  Future<T> _read<T>(SourceId source, Future<T> Function() operation) {
    final request = CoreRequest(readWaitLimit);
    late final Future<T> result;
    result = request.run(operation).whenComplete(() {
      _reads.remove(result);
    });
    _reads[result] = (request: request, source: source);
    return result;
  }

  void cancelDetail(Future<FeedDetail>? read) => _reads[read]?.request.cancel();

  void enterSearch() => _feed.enterSearch();

  List<FeedSource> _selectedSources(SourceId id) => switch (id) {
    SourceId.all => [
      _wrapBrowse(SourceId.tieba, tieba),
      _wrapBrowse(SourceId.xhs, xhs),
      if (zhihu.enabled) zhihu,
    ],
    _ => [_wrapBrowse(id, _source(id))],
  };

  FeedSource _wrapBrowse(SourceId id, FeedSource target) {
    if (id == SourceId.tieba) {
      return _BrowseFeedSource(
        id,
        target,
        onBrowse: (selectedChannel, cursor) {
          final effectiveCursor =
              cursor.isEmpty &&
                  selectedChannel == FeedChannel.following &&
                  tiebaFollowingMode == TiebaFollowingMode.authors
              ? 'authors'
              : cursor;
          return target.browse(selectedChannel, cursor: effectiveCursor);
        },
      );
    }
    if (id == SourceId.xhs) {
      return _BrowseFeedSource(
        id,
        target,
        onBrowse: (selectedChannel, cursor) =>
            _browseXhs(target, selectedChannel, cursor),
      );
    }
    return target;
  }

  Future<FeedPage> _browseXhs(
    FeedSource target,
    FeedChannel selectedChannel,
    String cursor,
  ) async {
    if (selectedChannel == FeedChannel.following) {
      if (cursor.startsWith('local-xhs:')) {
        return _browseXhsFollowedAuthors(cursor);
      }
      try {
        return await target.browse(selectedChannel, cursor: cursor);
      } catch (error) {
        if (error.toString().contains('没有可用的关注频道入口')) {
          final fallback = await _browseXhsFollowedAuthors('local-xhs:0');
          if (fallback.items.isNotEmpty || fallback.notices.isNotEmpty) {
            return fallback;
          }
        }
        rethrow;
      }
    }
    return target.browse(selectedChannel, cursor: cursor);
  }

  Future<FeedPage> _browseXhsFollowedAuthors(String cursor) async {
    final authors = await localFollowedAuthors(sourceFilter: SourceId.xhs);
    if (authors.isEmpty) {
      throw StateError('当前小红书网页没有可用的关注频道入口；关注小红书作者后可在此聚合其最新笔记');
    }
    var offset = 0;
    if (cursor.startsWith('local-xhs:')) {
      offset = int.tryParse(cursor.substring('local-xhs:'.length)) ?? 0;
    }
    if (offset < 0 || offset >= authors.length) offset = 0;
    const batchSize = 3;
    final end = (offset + batchSize).clamp(0, authors.length);
    final batch = authors.sublist(offset, end);
    final collected = <FeedItem>[];
    final seen = <String>{};
    for (final author in batch) {
      try {
        final prof = await profile(author.ref);
        for (final item in prof.items) {
          if (seen.add(item.key)) {
            collected.add(
              item.copyWith(author: item.author.copyWith(following: true)),
            );
          }
        }
      } catch (_) {}
    }
    return FeedPage(
      items: collected,
      hasMore: end < authors.length,
      nextCursor: end < authors.length ? 'local-xhs:$end' : '',
      notices: <String>['小红书网页未提供关注入口，已聚合本机关注的 ${authors.length} 位小红书作者笔记'],
    );
  }

  Duration _refreshLimit(SourceId id) =>
      id == SourceId.xhs ? xhsRefreshWaitLimit : refreshWaitLimit;

  Future<void> retrySource(SourceId id) => _feed.retrySource(id);
  Future<void> loadMore({bool automatic = false}) =>
      _feed.loadMore(automatic: automatic);

  Future<void> accountChanged(SourceId id) async {
    _restoredFeedKey = null;
    _followingModeSnapshots.removeWhere(
      (key, _) => key.$1 == id || key.$1 == SourceId.all,
    );
    final scope = seenStore.invalidateScope(id);
    final writes = _feed.removeBySource(id);
    _completion.removeWhere((key, _) => key.startsWith('${id.id}:'));
    for (final read in _reads.values.toList()) {
      if (read.source == id) {
        read.request.cancel(StateError('账号已切换，请重新读取'));
      }
    }
    if (!_disposed) _relationships.invalidateSource(id);
    await Future.wait([writes, scope]);
    await settings.clearAccountState(id);
  }

  Set<String> get blockedForums => _preferences.blockedForums;
  List<Author> get blockedAuthors => _preferences.blockedAuthors;
  Set<String> get blockedKeywords => _preferences.blockedKeywords;
  bool get hideVideos => _preferences.hideVideos;
  bool get hideMedia => _preferences.hideMedia;
  AppThemePreference get themePreference => themePreferenceNotifier.value;
  XhsSearchFilters get xhsSearchFilters => xhs.searchFilters;

  static Future<MixsocialController> create() async {
    final (xhs, tieba, zhihu, settings, seenStore) = await (
      XhsWebSource.create(),
      TiebaSource.create(),
      ZhihuSource.create(),
      LocalSettings.create(),
      SeenStore.open(preferences: SharedPreferencesAsync()),
    ).wait;
    final controller = MixsocialController(
      xhs: xhs,
      tieba: tieba,
      zhihu: zhihu,
      seenStore: seenStore,
      settings: settings,
      ownsSettings: true,
    );
    final (cached, _, _) = await (
      settings.feedCache(SourceId.all, FeedChannel.recommend),
      controller._loadPreferences(),
      controller._relationships.reload(),
    ).wait;
    controller._feed.readmit(cached);
    return controller;
  }

  Future<void> _loadPreferences() async {
    final (savedLayout, savedDensity, theme, historyKeys, _, _) = await (
      settings.layoutFor(source),
      settings.feedDensity(),
      settings.themePreference(),
      settings.historyItemKeys(),
      _preferences.reload(),
      _feed.admission.reload(),
    ).wait;
    if (_disposed) return;
    layout = savedLayout;
    density = savedDensity;
    themePreferenceNotifier.value = theme;
    _readKeys
      ..clear()
      ..addAll(historyKeys);
  }

  Future<void> setSourceWeight(SourceId id, int value) async {
    await _preferences.setSourceWeight(id, value);
    _notify();
  }

  Future<void> setUnreadFirst(bool value) async {
    await _preferences.setUnreadFirst(value);
    _notify();
  }

  Future<void> loadInitialFeed() async {
    if (_disposed) return;
    final generation = _feed.generation;
    final key = sessionKey;
    if (items.isNotEmpty && searchQuery.isEmpty) {
      var offset = 0.0;
      try {
        final offsets = await settings.feedSessionOffsets();
        offset = offsets['home:$key'] ?? await settings.scrollOffsetFor(source);
      } catch (_) {
        // A missing position must not prevent normal startup refresh.
      }
      if (_disposed || generation != _feed.generation || key != sessionKey) {
        return;
      }
      if (offset > 0) {
        _restoredFeedKey = key;
        _notify();
        return;
      }
    }
    await refresh();
  }

  Future<void> manualRefresh() async {
    if (_disposed) return;
    if (_restoredFeedKey == sessionKey) _restoredFeedKey = null;
    _followingModeSnapshots.remove((source, tiebaFollowingMode));
    await _feed.refresh(
      clearItems: true,
      restoreCacheOnFailure: false,
      waitLimitFor: _refreshLimit,
    );
  }

  Future<void> refresh({
    bool clearItems = false,
    bool restoreCacheOnFailure = true,
    Duration? waitLimit,
  }) async {
    if (_disposed) return;
    if (_restoredFeedKey == sessionKey) _restoredFeedKey = null;
    _followingModeSnapshots.remove((source, tiebaFollowingMode));
    await _feed.refresh(
      clearItems: clearItems,
      restoreCacheOnFailure: restoreCacheOnFailure,
      waitLimitFor: (id) =>
          waitLimit ??
          (id == SourceId.xhs ? xhsRefreshWaitLimit : initialWaitLimit),
    );
  }

  Future<void> selectSource(SourceId value, {bool preserveSearch = false}) =>
      _feed.selectSource(value, preserveSearch: preserveSearch);
  Future<void> selectChannel(FeedChannel value) => _feed.selectChannel(value);

  Future<void> selectTiebaFollowingMode(TiebaFollowingMode value) async {
    if (_disposed || tiebaFollowingMode == value) return;
    final inFollowing = channel == FeedChannel.following && searchQuery.isEmpty;
    if (inFollowing && !loading && !loadingMore && items.isNotEmpty) {
      _followingModeSnapshots[(source, tiebaFollowingMode)] =
          _FollowingModeSnapshot(List.of(items), List.of(notices));
    }
    tiebaFollowingMode = value;
    _notify();
    if (!inFollowing) return;
    final saved = _followingModeSnapshots[(source, value)];
    if (saved != null) {
      _feed.cancel();
      _feed.generation++;
      loading = false;
      loadingMore = false;
      error = null;
      paginationError = null;
      sourceLoading.clear();
      sourceErrors.clear();
      _feed.readmit(saved.items);
      notices = List.of(saved.notices);
      _notify();
      return;
    }
    await refresh(clearItems: true);
  }

  Future<void> toggleLayout() => _feed.toggleLayout();
  Future<void> search(String value) => _feed.search(value);
  Future<void> setXhsSearchFilters(XhsSearchFilters value) =>
      _feed.setXhsSearchFilters(value);
  Future<void> restoreFeed() => _feed.restoreFeed();

  void requestSearchNavigation(SourceId source, String value) {
    if (_disposed) return;
    final query = value.trim().replaceFirst(RegExp(r'^#'), '');
    if (query.isEmpty || source == SourceId.all) return;
    searchNavigationNotifier.value = SearchNavigationRequest(
      id: ++_searchNavigationVersion,
      source: source,
      query: query,
    );
  }

  Future<FeedDetail> detail(ContentRef ref) =>
      _read(ref.source, () => _source(ref.source).detail(ref));

  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) {
    final target = _source(ref.source);
    if (target is ThreadPageReader) {
      return _read(
        ref.source,
        () => (target as ThreadPageReader).detailPage(
          ref,
          cursor: cursor,
          reverse: reverse,
          onlyOriginalPoster: onlyOriginalPoster,
        ),
      );
    }
    return detail(ref);
  }

  Future<FeedPage> forum(
    String forum, {
    String cursor = '',
    int sortType = 0,
    String query = '',
  }) => _read(
    SourceId.tieba,
    () => query.trim().isEmpty
        ? tieba.forum(forum, cursor: cursor, sortType: sortType)
        : tieba.searchForum(forum, query, cursor: cursor),
  );

  Future<FeedPage> answers(ContentRef ref, {String cursor = ''}) =>
      _read(SourceId.zhihu, () => zhihu.answers(ref, cursor: cursor));

  Future<List<String>> followingForums() =>
      _read(SourceId.tieba, tieba.followingForums);

  Future<List<FollowedForum>> followingForumDetails() =>
      _read(SourceId.tieba, () async {
        try {
          final details = await tieba.followingForumDetails();
          if (details.isNotEmpty) return details;
        } catch (_) {}
        final names = await tieba.followingForums();
        return names.map((name) => FollowedForum(name: name)).toList();
      });

  Future<AuthorPage> followingAuthors(SourceId id, {String cursor = ''}) async {
    final target = _source(id);
    if (target is! FollowingAuthorsReader) {
      return const AuthorPage();
    }
    final page = await _read(
      id,
      () => (target as FollowingAuthorsReader).followingAuthors(cursor: cursor),
    );
    if (page.authors.isNotEmpty) {
      unawaited(settings.upsertFollowedAuthors(page.authors));
    }
    return page;
  }

  Future<List<Author>> localFollowedAuthors({
    SourceId sourceFilter = SourceId.all,
  }) async {
    final stored = await settings.followedAuthors();
    final byKey = <String, Author>{
      for (final author in stored)
        if (!isAuthorBlocked(author.ref) &&
            isFollowing(author.ref, fallback: true))
          author.ref.key: author,
    };
    for (final item in items) {
      final author = item.author;
      if (author.ref.isIdentifiable &&
          !isAuthorBlocked(author.ref) &&
          isFollowing(author.ref, fallback: author.following)) {
        final existing = byKey[author.ref.key];
        if (existing == null ||
            existing.avatar.isEmpty && author.avatar.isNotEmpty) {
          byKey[author.ref.key] = author.copyWith(following: true);
        }
      }
    }
    final list = byKey.values
        .where(
          (author) =>
              sourceFilter == SourceId.all || author.ref.source == sourceFilter,
        )
        .toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  bool? confirmedForumFollowing(String forum) =>
      _relationships.confirmedForumFollowing(forum);

  Future<bool> forumFollowing(String forum) => _relationships.forumFollowing(
    forum,
    (name) => _read(SourceId.tieba, () => tieba.forumFollowing(name)),
  );

  Future<void> followForum(String forum, bool value) =>
      _relationships.followForum(forum, value, tieba.followForum);

  Future<bool> readFollowing(
    ProfileRef profile, {
    bool fallback = false,
  }) async {
    final target = profile.source == SourceId.all
        ? null
        : _source(profile.source);
    return _relationships.readFollowing(
      profile,
      target is RelationshipStateReader
          ? () => _read(
              profile.source,
              () => (target as RelationshipStateReader).following(profile),
            )
          : null,
      fallback: fallback,
    );
  }

  Future<ProfilePage> profile(
    ProfileRef profile, {
    ProfileSection section = ProfileSection.notes,
    String cursor = '',
  }) async {
    final target = _source(profile.source);
    if (target is! ProfileReader) {
      throw StateError('${profile.source.label}暂不支持作者主页');
    }
    final page = await _read(
      profile.source,
      () => (target as ProfileReader).profile(
        profile,
        section: section,
        cursor: cursor,
      ),
    );
    if (page.following == true ||
        isFollowing(page.ref, observed: page.following)) {
      unawaited(
        settings.upsertFollowedAuthors(<Author>[
          Author(
            ref: page.ref,
            id: page.ref.id,
            name: page.name,
            avatar: page.avatar,
            avatarUrls: page.avatarUrls,
            description: page.description,
            following: true,
          ),
        ]),
      );
    }
    return page;
  }

  bool supportsProfile(SourceId id) =>
      id != SourceId.all && _source(id) is ProfileReader;

  Future<FeedCommentPage> floorReplies(ContentRef floor, {String cursor = ''}) {
    final target = _source(floor.source);
    if (target is! FloorReplyReader) {
      throw StateError('${floor.source.label}暂不支持读取全部楼中楼');
    }
    return _read(
      floor.source,
      () => (target as FloorReplyReader).floorReplies(floor, cursor: cursor),
    );
  }

  bool supportsFloorReplies(SourceId source) =>
      source != SourceId.all && _source(source) is FloorReplyReader;

  bool supports(SourceId id, SourceCapability capability) =>
      id != SourceId.all && _source(id).capabilities.contains(capability);

  Future<String?> follow(
    ProfileRef profile,
    bool value, {
    Author? author,
  }) async {
    Author? matchedAuthor = author;
    final warning = await _relationships.follow(
      profile,
      value,
      () {
        final target = _source(profile.source);
        if (target is! RelationshipInteractor) {
          throw StateError('${profile.source.label}暂不支持关注用户');
        }
        return (target as RelationshipInteractor).follow(profile, value);
      },
      onConfirmed: () {
        if (_disposed) return;
        items = items.map((FeedItem item) {
          if (item.author.ref.key == profile.key) {
            matchedAuthor ??= item.author;
            return item.copyWith(author: item.author.copyWith(following: value));
          }
          return item;
        }).toList();
      },
    );
    if (warning == null && value && matchedAuthor != null) {
      try {
        await settings.upsertFollowedAuthors(<Author>[matchedAuthor!]);
      } catch (failure) {
        return '${profile.source.label}已关注，但本地记录保存失败：${safeLocalMessage(failure)}';
      }
    }
    return warning;
  }

  bool isFollowing(
    ProfileRef profile, {
    bool fallback = false,
    bool? observed,
  }) => _relationships.isFollowing(
    profile,
    fallback: fallback,
    observed: observed,
  );

  bool isForumBlocked(String forum) => _preferences.isForumBlocked(forum);
  bool isAuthorBlocked(ProfileRef profile) =>
      _preferences.isAuthorBlocked(profile);
  bool isItemBlocked(FeedItem item) => _preferences.isItemBlocked(item);

  List<FeedItem> prepareItems(Iterable<FeedItem> values) =>
      _preferences.prepareItems(values);
  List<FeedComment> prepareComments(Iterable<FeedComment> values) =>
      _preferences.prepareComments(values);

  Future<void> _filtersChanged(bool enabled, {bool media = false}) async {
    if (_disposed) return;
    if (enabled || !media) {
      items = prepareItems(items);
      _feed.admission.filterHidden();
    }
    _notify();
    if (!enabled && !_disposed) await refresh(clearItems: true);
  }

  Future<void> setAuthorBlocked(Author author, bool value) async {
    await _preferences.setAuthorBlocked(author, value);
    await _filtersChanged(value);
  }

  Future<void> setForumBlocked(String forum, bool value) async {
    if (await _preferences.setForumBlocked(forum, value)) {
      await _filtersChanged(value);
    }
  }

  Future<void> setKeywordBlocked(String keyword, bool value) async {
    if (await _preferences.setKeywordBlocked(keyword, value)) {
      await _filtersChanged(value);
    }
  }

  Future<void> setHideVideos(bool value) async {
    await _preferences.setHideVideos(value);
    await _filtersChanged(value, media: true);
  }

  Future<void> setHideMedia(bool value) async {
    await _preferences.setHideMedia(value);
    await _filtersChanged(value, media: true);
  }

  Future<void> setDensity(FeedDensity value) async {
    if (density == value) return;
    density = value;
    await settings.setFeedDensity(value);
    _notify();
  }

  Future<void> setThemePreference(AppThemePreference value) async {
    if (_disposed || themePreference == value) return;
    themePreferenceNotifier.value = value;
    _notify();
    await settings.setThemePreference(value);
  }

  /// Reloads preferences written by a device migration without a network fetch.
  Future<void> reloadLocalPreferences() async {
    await _loadPreferences();
    if (_disposed) return;
    _feed.updateVisibility();
    await _relationships.reload();
  }

  Future<T> _contentAction<T>(
    SourceCapability kind,
    ContentRef ref,
    Future<T> Function(void Function() checkAccount) action, {
    ContentRef? comment,
  }) async {
    final generation = _relationships.generation(ref.source);
    final key = (generation, kind, ref.key, comment?.key);
    if (!_pendingContentActions.add(key)) {
      throw StateError('正在提交此操作，请稍候');
    }
    void checkAccount() {
      if (generation != _relationships.generation(ref.source)) {
        throw StateError('账号已切换，请在原账号确认操作结果');
      }
    }

    try {
      return await action(checkAccount);
    } catch (_) {
      // Revoking the previous session can also fail an outstanding request.
      checkAccount();
      rethrow;
    } finally {
      _pendingContentActions.remove(key);
    }
  }

  ContentInteractor _interactor(ContentRef ref) {
    final target = _source(ref.source);
    if (target is! ContentInteractor) {
      throw StateError('${ref.source.label}暂不支持此操作');
    }
    return target as ContentInteractor;
  }

  Future<void> like(ContentRef ref, bool value) =>
      _contentAction(SourceCapability.like, ref, (checkAccount) async {
        await _interactor(ref).like(ref, value);
        checkAccount();
        _updateItem(ref, (item) => item.withLike(value));
      });

  Future<String?> favorite(FeedItem item, bool value) =>
      _contentAction(SourceCapability.favorite, item.ref, (checkAccount) async {
        final target = _source(item.ref.source);
        final usesPlatform =
            target is ContentInteractor &&
            target.capabilities.contains(SourceCapability.favorite);
        if (usesPlatform) {
          await (target as ContentInteractor).favorite(item.ref, value);
          checkAccount();
        }

        final warning = await _preferences.setLocalSaved(
          item,
          value,
          platformConfirmed: usesPlatform,
          checkAccount: checkAccount,
        );
        checkAccount();
        _updateItem(
          item.ref,
          (current) => current.withFavorite(
            platform: usesPlatform ? value : null,
            saved: isSaved(item),
          ),
        );
        return warning;
      });

  bool isSaved(FeedItem item) => _preferences.isSaved(item);

  bool isRead(FeedItem item) => _readKeys.contains(item.key);

  Future<void> recordHistory(FeedItem item) {
    seenStore.recordOpen(item);
    _readKeys.add(item.key);
    return _preferences.recordHistory(item);
  }

  // Library screens reload their lists after a completion toggle. Observe
  // transitions only: a pre-existing reading position is shared across logins.
  final _completion = <String, bool>{};
  Future<List<FeedItem>> _libraryItems(Future<List<FeedItem>> read) async {
    final scopes = {
      for (final id in SourceId.values) id: seenStore.scopeFor(id),
    };
    final values = prepareItems(await read);
    if (_disposed || values.isEmpty) return values;
    final states = await ReadingStateStore().all();
    if (_disposed) return values;
    for (final item in values) {
      if (scopes[item.ref.source] != seenStore.scopeFor(item.ref.source)) {
        continue;
      }
      final completed = states[item.key]?.completed ?? false;
      final previous = _completion.putIfAbsent(item.key, () => completed);
      if (previous == completed) continue;
      if (completed) {
        markCompleted(item);
      } else {
        markUnread(item);
      }
    }
    return values;
  }

  Future<List<FeedItem>> historyItems() =>
      _libraryItems(_preferences.historyItems());
  Future<List<FeedItem>> savedItems() => _libraryItems(settings.savedItems());
  Future<List<FeedItem>> readLaterItems() =>
      _libraryItems(settings.readLaterItems());

  Future<bool> isReadLater(FeedItem item) => settings.isReadLater(item.key);

  Future<void> setReadLater(FeedItem item, bool value) async {
    await settings.setReadLater(item, value);
    _notify();
  }

  Future<void> setLocalSaved(FeedItem item, bool value) async {
    await _preferences.setLocalSaved(item, value);
    if (_disposed) return;
    items = items
        .map(
          (current) => current.key == item.key
              ? current.copyWith(localSaved: value)
              : current,
        )
        .toList();
    _notify();
  }

  Future<void> clearHistory() async {
    _readKeys.clear();
    await _preferences.clearHistory();
    _notify();
  }

  Future<List<String>> recentForums() => settings.recentForums();

  Future<void> recordForumVisit(String forum) => settings.addRecentForum(forum);

  Future<void> comment(ContentRef ref, String body) =>
      _contentAction(SourceCapability.comment, ref, (checkAccount) async {
        await _interactor(ref).comment(ref, body);
        checkAccount();
        _incrementComments(ref);
      });

  Future<void> reply(ContentRef ref, ContentRef comment, String body) =>
      _contentAction(SourceCapability.reply, ref, (checkAccount) async {
        await _interactor(ref).reply(ref, comment, body);
        checkAccount();
        _incrementComments(ref);
      }, comment: comment);

  void _incrementComments(ContentRef ref) {
    _updateItem(
      ref,
      (item) => item.copyWith(
        stats: item.stats.copyWith(comments: item.stats.comments + 1),
      ),
    );
  }

  Future<void> commentLike(ContentRef ref, ContentRef comment, bool value) =>
      _contentAction(SourceCapability.commentLike, ref, (checkAccount) async {
        if (comment.source != ref.source || comment.id.isEmpty) {
          throw ArgumentError('评论目标与内容来源不一致或为空');
        }
        final target = _source(ref.source);
        if (target is! CommentInteractor ||
            !target.capabilities.contains(SourceCapability.commentLike)) {
          throw StateError('${ref.source.label}暂不支持评论点赞');
        }
        await (target as CommentInteractor).commentLike(ref, comment, value);
        checkAccount();
      }, comment: comment);

  FeedSource _source(SourceId id) => switch (id) {
    SourceId.xhs => xhs,
    SourceId.tieba => tieba,
    SourceId.zhihu => zhihu,
    SourceId.all => throw ArgumentError('全部不是具体数据源'),
  };

  void _updateItem(ContentRef ref, FeedItem Function(FeedItem) update) {
    if (_disposed) return;
    var changed = false;
    items = items.map((FeedItem item) {
      if (item.ref.key != ref.key) {
        return item;
      }
      changed = true;
      return update(item);
    }).toList();
    if (changed) _notify();
  }
}
class _FollowingModeSnapshot {
  const _FollowingModeSnapshot(this.items, this.notices);
  final List<FeedItem> items;
  final List<String> notices;
}

class _BrowseFeedSource implements FeedSource {
  const _BrowseFeedSource(this.id, this._delegate, {required this.onBrowse});

  @override
  final SourceId id;
  final FeedSource _delegate;
  final Future<FeedPage> Function(FeedChannel channel, String cursor) onBrowse;

  @override
  Set<SourceCapability> get capabilities => _delegate.capabilities;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      onBrowse(channel, cursor);

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) =>
      _delegate.search(query, cursor: cursor);

  @override
  Future<FeedDetail> detail(ContentRef ref) => _delegate.detail(ref);
}
