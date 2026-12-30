import 'dart:collection';

import 'content_filters.dart';
import 'local_database.dart';
import 'local_settings.dart';
import 'models.dart';
import 'source_diagnostics.dart';

class FilterPreferences {
  FilterPreferences(this._settings);

  final LocalSettings _settings;
  Map<SourceId, int> sourceWeights = {};
  bool unreadFirst = false;
  Set<String> _readKeys = {};
  Future<void> _historyWrites = Future<void>.value();
  int _historyVersion = 0;
  ContentFilters _filters = const ContentFilters();
  List<Author> _blockedAuthors = <Author>[];
  Set<String> _savedKeys = <String>{};

  Set<String>? get readKeys =>
      unreadFirst ? UnmodifiableSetView(_readKeys) : null;
  Set<String> get blockedForums =>
      Set<String>.unmodifiable(_filters.blockedForums);
  List<Author> get blockedAuthors => List<Author>.unmodifiable(_blockedAuthors);
  Set<String> get blockedKeywords =>
      Set<String>.unmodifiable(_filters.blockedKeywords);
  bool get hideVideos => _filters.hideVideos;
  bool get hideMedia => _filters.hideMedia;

  Future<void> reload() async {
    final historyVersion = _historyVersion;
    final (
      authors,
      forums,
      keywords,
      videos,
      media,
      saved,
      weights,
      unread,
      history,
    ) = await (
      _settings.blockedAuthors(),
      _settings.blockedForums(),
      _settings.blockedKeywords(),
      _settings.hideVideos(),
      _settings.hideMedia(),
      _settings.savedItemKeys(),
      _settings.sourceWeights(),
      _settings.unreadFirst(),
      _historyWrites.then((_) => _settings.historyItemKeys()),
    ).wait;
    _blockedAuthors = authors;
    _filters = ContentFilters(
      blockedProfiles: authors.map((author) => author.ref.key).toSet(),
      blockedForums: forums,
      blockedKeywords: keywords,
      hideVideos: videos,
      hideMedia: media,
    );
    _savedKeys = saved.toSet();
    sourceWeights = weights;
    unreadFirst = unread;
    if (historyVersion == _historyVersion) _readKeys = history.reversed.toSet();
  }

  Future<void> setSourceWeight(SourceId id, int value) async {
    await _settings.setSourceWeight(id, value);
    sourceWeights[id] = value.clamp(1, 3);
  }

  Future<void> setUnreadFirst(bool value) async {
    await _settings.setUnreadFirst(value);
    unreadFirst = value;
    final version = _historyVersion;
    await _historyWrites;
    final history = await _settings.historyItemKeys();
    if (version == _historyVersion) _readKeys = history.reversed.toSet();
  }

  bool isForumBlocked(String forum) =>
      _filters.blockedForums.contains(normalizeForumName(forum));

  bool isAuthorBlocked(ProfileRef profile) =>
      _filters.blockedProfiles.contains(profile.key);

  bool isItemBlocked(FeedItem item) => _filters.blocks(item);

  Future<void> setAuthorBlocked(Author author, bool value) async {
    await _settings.setAuthorBlocked(author, value);
    _blockedAuthors = await _settings.blockedAuthors();
    _filters = _filters.copyWith(
      blockedProfiles: _blockedAuthors.map((author) => author.ref.key).toSet(),
    );
  }

  Future<bool> setForumBlocked(String forum, bool value) async {
    final normalized = normalizeForumName(forum);
    if (normalized.isEmpty) return false;
    await _settings.setForumBlocked(normalized, value);
    final forums = Set<String>.of(_filters.blockedForums);
    value ? forums.add(normalized) : forums.remove(normalized);
    _filters = _filters.copyWith(blockedForums: forums);
    return true;
  }

  Future<bool> setKeywordBlocked(String keyword, bool value) async {
    final normalized = normalizeKeyword(keyword);
    if (normalized.isEmpty) return false;
    await _settings.setKeywordBlocked(normalized, value);
    final keywords = Set<String>.of(_filters.blockedKeywords);
    value ? keywords.add(normalized) : keywords.remove(normalized);
    _filters = _filters.copyWith(blockedKeywords: keywords);
    return true;
  }

  Future<void> setHideVideos(bool value) async {
    await _settings.setHideVideos(value);
    _filters = _filters.copyWith(hideVideos: value);
  }

  Future<void> setHideMedia(bool value) async {
    await _settings.setHideMedia(value);
    _filters = _filters.copyWith(hideMedia: value);
  }

  bool isSaved(FeedItem item) => _savedKeys.contains(item.key);

  Future<void> recordHistory(FeedItem item) {
    _historyVersion++;
    _readKeys.remove(item.key);
    _readKeys.add(item.key);
    while (_readKeys.length > LocalDatabase.historyLimit) {
      _readKeys.remove(_readKeys.first);
    }
    // SQLite writes are serialized by LibraryRecovery so adjacent writes can
    // share one snapshot. Queue preference-only writes here as well.
    final write = _settings.databaseEnabled
        ? _settings.addHistory(item)
        : _historyWrites.then((_) => _settings.addHistory(item));
    return _historyWrites = write.catchError((Object error) {
      sourceDiagnostics.record(item.ref.source, '缓存写入', error);
    });
  }

  Future<List<FeedItem>> historyItems() async {
    await _historyWrites;
    return _settings.historyItems();
  }

  Future<void> clearHistory() async {
    _historyVersion++;
    final previous = _readKeys;
    _readKeys = {};
    final write = _settings.databaseEnabled
        ? _settings.clearHistory()
        : _historyWrites.then((_) => _settings.clearHistory());
    _historyWrites = write.then<void>(
      (_) {},
      onError: (Object error) {
        _readKeys = {...previous, ..._readKeys};
      },
    );
    await write;
  }

  Future<String?> setLocalSaved(
    FeedItem item,
    bool value, {
    bool platformConfirmed = false,
    void Function()? checkAccount,
  }) async {
    String? warning;
    try {
      await _settings.setSaved(item, value);
    } catch (failure) {
      if (!platformConfirmed) rethrow;
      warning = value
          ? '小红书已收藏，但本地副本保存失败：${safeLocalMessage(failure)}'
          : '小红书已取消收藏，但本地副本移除失败：${safeLocalMessage(failure)}';
    }
    if (warning == null) {
      value ? _savedKeys.add(item.key) : _savedKeys.remove(item.key);
    }
    checkAccount?.call();
    return warning;
  }

  List<FeedItem> prepareItems(Iterable<FeedItem> values) => _filters
      .apply(values)
      .map((item) => item.copyWith(localSaved: _savedKeys.contains(item.key)))
      .toList();

  List<FeedComment> prepareComments(Iterable<FeedComment> values) => values
      .where(
        (FeedComment item) =>
            !_filters.blocksAuthor(item.author) &&
            !_filters.blocksText(item.body),
      )
      .map(
        (FeedComment item) => item.copyWith(
          media: hideMedia ? const <MediaItem>[] : item.media,
          replies: prepareComments(item.replies),
        ),
      )
      .toList();
}
