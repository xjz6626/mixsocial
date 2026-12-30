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
      _settings.savedItems(),
      _settings.sourceWeights(),
      _settings.unreadFirst(),
      _settings.historyItems(),
    ).wait;
    _blockedAuthors = authors;
    _filters = ContentFilters(
      blockedProfiles: authors.map((author) => author.ref.key).toSet(),
      blockedForums: forums,
      blockedKeywords: keywords,
      hideVideos: videos,
      hideMedia: media,
    );
    _savedKeys = saved.map((item) => item.key).toSet();
    sourceWeights = weights;
    unreadFirst = unread;
    _readKeys = history.reversed.map((item) => item.key).toSet();
  }

  Future<void> setSourceWeight(SourceId id, int value) async {
    await _settings.setSourceWeight(id, value);
    sourceWeights[id] = value.clamp(1, 3);
  }

  Future<void> setUnreadFirst(bool value) async {
    await _settings.setUnreadFirst(value);
    unreadFirst = value;
    _readKeys = (await _settings.historyItems()).reversed
        .map((item) => item.key)
        .toSet();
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

  Future<void> recordHistory(FeedItem item) async {
    await _settings.addHistory(item);
    _readKeys.remove(item.key);
    _readKeys.add(item.key);
    while (_readKeys.length > LocalDatabase.historyLimit) {
      _readKeys.remove(_readKeys.first);
    }
  }

  Future<void> clearHistory() async {
    await _settings.clearHistory();
    _readKeys.clear();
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
