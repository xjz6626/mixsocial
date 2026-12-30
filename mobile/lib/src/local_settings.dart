import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ad_classifier.dart';
import 'ad_feedback_store.dart';
import 'content_filters.dart';
import 'content_identity_migration.dart';
import 'design_system.dart';
import 'local_database.dart';
import 'library_recovery.dart';
import 'library_organizer.dart';
import 'models.dart';
import 'source_diagnostics.dart';

class LocalSettings {
  LocalSettings(this._preferences, [this._database, AdFeedbackStore? feedback])
    : adFeedback = feedback ?? AdFeedbackStore.memory() {
    adFeedback.addListener(_adFiltersChanged);
  }

  final AdFeedbackStore adFeedback;
  final adFilterVersion = ValueNotifier<int>(0);
  AdSensitivity _adSensitivity = AdSensitivity.standard;
  bool _hidePaidContent = false;
  bool _disposed = false;
  Future<void>? _closing;
  AdSensitivity get adSensitivity => _adSensitivity;
  bool get hidePaidContent => _hidePaidContent;

  void _adFiltersChanged() {
    if (!_disposed) adFilterVersion.value++;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    adFeedback.removeListener(_adFiltersChanged);
    adFilterVersion.dispose();
  }

  Future<void> close() => _closing ??= () async {
    dispose();
    await adFeedback.close();
  }();

  Future<void> loadAdFilters() async {
    final (name, paid) = await (
      _preferences.getString('filters.adSensitivity'),
      _preferences.getBool('filters.hidePaidContent'),
    ).wait;
    final sensitivity =
        AdSensitivity.values.where((v) => v.name == name).firstOrNull ??
        AdSensitivity.standard;
    if (_adSensitivity == sensitivity && _hidePaidContent == (paid ?? false)) {
      return;
    }
    _adSensitivity = sensitivity;
    _hidePaidContent = paid ?? false;
    _adFiltersChanged();
  }

  Future<void> setAdSensitivity(AdSensitivity value) => _writeFilter(() async {
    await _preferences.setString('filters.adSensitivity', value.name);
    _adSensitivity = value;
    _adFiltersChanged();
  });

  Future<void> setHidePaidContent(bool value) => _writeFilter(() async {
    await _preferences.setBool('filters.hidePaidContent', value);
    _hidePaidContent = value;
    _adFiltersChanged();
  });

  AdVerdict classifyAd(
    FeedItem item, {
    FeedDetail? detail,
    List<FeedComment>? comments,
  }) => AdClassifier(
    sensitivity: adSensitivity,
    hidePaidContent: hidePaidContent,
    rules: adFeedback,
  ).classify(item, detail: detail, comments: comments);

  final SharedPreferencesAsync _preferences;
  final LocalDatabase? _database;
  late final LibraryRecovery _historyRecovery = LibraryRecovery(
    _preferences,
    'history',
  );
  late final LibraryRecovery _savedRecovery = LibraryRecovery(
    _preferences,
    'saved',
  );
  late final LibraryOrganizerStore organization = LibraryOrganizerStore(
    preferences: _preferences,
    database: _database,
  );
  static const _readLaterClean = 'storage.recovery.readLater.clean.v1';
  Future<void> _readLaterWrites = Future<void>.value();
  Future<void>? _relationshipWrites;
  Future<void>? _filterWrites;

  bool get databaseEnabled => _database != null;

  Future<void> runMaintenance() async {
    await _database?.runMaintenance();
  }

  Future<void> _writeRelationship(Future<void> Function() action) {
    final write = (_relationshipWrites ?? Future<void>.value()).then(
      (_) => action(),
    );
    _relationshipWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  Future<void> clearAccountState(SourceId source) =>
      _writeRelationship(() async {
        final following = await followingProfiles();
        following.removeWhere((key) => key.startsWith('${source.id}:'));
        await _preferences.setStringList(
          'relationships.following',
          following.toList()..sort(),
        );
        final confirmed = await confirmedFollowing();
        confirmed.removeWhere((key, _) => key.startsWith('${source.id}:'));
        await _preferences.setString(
          'relationships.confirmed',
          jsonEncode(confirmed),
        );
        final authors = await followedAuthors();
        authors.removeWhere((author) => author.ref.source == source);
        await _preferences.setString(
          'relationships.authors',
          jsonEncode(authors.map((item) => item.toJson()).toList()),
        );
        await _database?.clearAccountFeeds(source);
        for (final channel in FeedChannel.values) {
          await _preferences.remove(_cacheKey(source, channel));
          await _preferences.remove(_cacheKey(SourceId.all, channel));
        }
      });

  static Future<LocalSettings> create({
    SharedPreferencesAsync? preferences,
    LocalDatabase? database,
    AdFeedbackStore? adFeedback,
  }) async {
    final selectedPreferences = preferences ?? SharedPreferencesAsync();
    var selectedDatabase = database;
    var openedDatabase = false;
    if (selectedDatabase == null) {
      try {
        selectedDatabase = await LocalDatabase.open();
        openedDatabase = true;
      } catch (_) {
        // Keep the reader usable on devices whose SQLite service fails to open.
        // Existing SharedPreferences data remains the recovery path.
      }
    }
    AdFeedbackStore? openedFeedback;
    LocalSettings? settings;
    try {
      openedFeedback = adFeedback == null ? await AdFeedbackStore.open() : null;
      final created = LocalSettings(
        selectedPreferences,
        selectedDatabase,
        adFeedback ?? openedFeedback,
      );
      settings = created;
      await created.loadAdFilters();
      await created._migrateLegacyStorage();
      if (selectedDatabase != null) {
        await Future.wait([
          created._migrateReadLater(),
          created._historyRecovery.reconcile(selectedDatabase),
          created._savedRecovery.reconcile(selectedDatabase),
        ]);
      }
      await migrateStoredContentPreferences(
        selectedPreferences,
        () async => [
          ...await created.historyItems(),
          ...await created.savedItems(),
          ...await created.readLaterItems(),
          if (selectedDatabase != null)
            ...await selectedDatabase.organizedItems(),
        ],
        recoveryOnly: selectedDatabase == null,
      );
      return created;
    } catch (_) {
      settings?.dispose();
      if (openedFeedback != null) {
        try {
          await openedFeedback.close();
        } catch (_) {}
      }
      if (openedDatabase) {
        try {
          await selectedDatabase?.close();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<FeedLayout> layoutFor(SourceId source) async {
    final saved = await _preferences.getString('layout.${source.id}');
    if (saved == FeedLayout.list.name) return FeedLayout.list;
    if (saved == FeedLayout.masonry.name) return FeedLayout.masonry;
    return source == SourceId.tieba || source == SourceId.zhihu
        ? FeedLayout.list
        : FeedLayout.masonry;
  }

  Future<void> setLayout(SourceId source, FeedLayout layout) =>
      _preferences.setString('layout.${source.id}', layout.name);

  Future<Map<SourceId, int>> sourceWeights() async => {
    for (final source in [SourceId.xhs, SourceId.tieba, SourceId.zhihu])
      source: (await _preferences.getInt('reader.weight.${source.id}') ?? 1)
          .clamp(1, 3),
  };
  Future<void> setSourceWeight(SourceId source, int value) =>
      _preferences.setInt('reader.weight.${source.id}', value.clamp(1, 3));
  Future<bool> unreadFirst() async =>
      await _preferences.getBool('reader.unreadFirst') ?? false;
  Future<void> setUnreadFirst(bool value) =>
      _preferences.setBool('reader.unreadFirst', value);

  Future<double> scrollOffsetFor(SourceId source) async {
    final saved = await _preferences.getDouble('scroll.${source.id}');
    if (saved == null || !saved.isFinite || saved < 0) return 0;
    return saved;
  }

  Future<void> setScrollOffset(SourceId source, double offset) =>
      _preferences.setDouble(
        'scroll.${source.id}',
        offset.isFinite && offset > 0 ? offset : 0,
      );

  Future<Set<String>> blockedForums() async =>
      (await _preferences.getStringList('filters.forums') ?? const <String>[])
          .map(normalizeForumName)
          .where((String value) => value.isNotEmpty)
          .toSet();

  Future<List<Author>> blockedAuthors() async {
    final encoded = await _preferences.getString('filters.authors');
    if (encoded == null) return <Author>[];
    try {
      return listOfMaps(jsonDecode(encoded))
          .map((value) => Author.fromJson(value, SourceId.all))
          .where((author) => author.ref.isIdentifiable)
          .toList();
    } catch (_) {
      return <Author>[];
    }
  }

  Future<void> _writeFilter(Future<void> Function() action) {
    final write = (_filterWrites ?? Future<void>.value()).then((_) => action());
    _filterWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  Future<void> setAuthorBlocked(Author author, bool value) =>
      _writeFilter(() async {
        if (!author.ref.isIdentifiable) {
          throw ArgumentError('无法屏蔽缺少用户编号的作者');
        }
        final authors = await blockedAuthors();
        authors.removeWhere((existing) => existing.ref.key == author.ref.key);
        if (value) authors.add(author);
        await _preferences.setString(
          'filters.authors',
          jsonEncode(authors.map((author) => author.toJson()).toList()),
        );
      });

  Future<Set<String>> blockedKeywords() async =>
      (await _preferences.getStringList('filters.keywords') ?? const <String>[])
          .map(normalizeKeyword)
          .where((String value) => value.isNotEmpty)
          .toSet();

  Future<bool> hideVideos() async =>
      await _preferences.getBool('filters.hideVideos') ?? false;

  Future<bool> hideMedia() async =>
      await _preferences.getBool('filters.hideMedia') ?? false;

  Future<FeedDensity> feedDensity() async {
    final value = await _preferences.getString('reader.density');
    return FeedDensity.values.firstWhere(
      (FeedDensity item) => item.name == value,
      orElse: () => FeedDensity.standard,
    );
  }

  Future<AppThemePreference> themePreference() async {
    final value = await _preferences.getString('appearance.theme');
    return AppThemePreference.values.firstWhere(
      (AppThemePreference item) => item.name == value,
      orElse: () => AppThemePreference.system,
    );
  }

  Future<Set<String>> followingProfiles() async {
    final profiles =
        (await _preferences.getStringList('relationships.following') ??
                const <String>[])
            .toSet();
    for (final entry in (await confirmedFollowing()).entries) {
      entry.value ? profiles.add(entry.key) : profiles.remove(entry.key);
    }
    return profiles;
  }

  Future<Map<String, bool>> confirmedFollowing() async {
    final encoded = await _preferences.getString('relationships.confirmed');
    if (encoded == null) return <String, bool>{};
    try {
      final values = mapOf(jsonDecode(encoded));
      return {
        for (final entry in values.entries)
          if (entry.value is bool) entry.key: entry.value! as bool,
      };
    } catch (_) {
      return <String, bool>{};
    }
  }

  Future<List<Author>> followedAuthors() async {
    final encoded = await _preferences.getString('relationships.authors');
    final confirmed = await confirmedFollowing();
    final profiles = await followingProfiles();
    final byKey = <String, Author>{};
    if (encoded != null) {
      try {
        for (final raw in listOfMaps(jsonDecode(encoded))) {
          final author = Author.fromJson(raw, SourceId.all);
          if (author.ref.isIdentifiable && confirmed[author.ref.key] != false) {
            byKey[author.ref.key] = author.copyWith(following: true);
          }
        }
      } catch (_) {}
    }
    for (final key in profiles) {
      if (byKey.containsKey(key) || confirmed[key] == false) continue;
      final parts = key.split(':');
      if (parts.length < 2) continue;
      final source = SourceId.parse(parts.first);
      final id = parts.sublist(1).join(':');
      final ref = ProfileRef(source: source, id: id);
      if (ref.isIdentifiable) {
        byKey[key] = Author(
          ref: ref,
          id: id,
          name: '${source.label}用户 $id',
          following: true,
        );
      }
    }
    return byKey.values.toList();
  }

  Future<void> setForumBlocked(String forum, bool value) =>
      _writeFilter(() async {
        final forums = await blockedForums();
        final normalized = normalizeForumName(forum);
        if (normalized.isEmpty) return;
        value ? forums.add(normalized) : forums.remove(normalized);
        await _preferences.setStringList(
          'filters.forums',
          forums.toList()..sort(),
        );
      });

  Future<void> setKeywordBlocked(String keyword, bool value) =>
      _writeFilter(() async {
        final keywords = await blockedKeywords();
        final normalized = normalizeKeyword(keyword);
        if (normalized.isEmpty) return;
        value ? keywords.add(normalized) : keywords.remove(normalized);
        await _preferences.setStringList(
          'filters.keywords',
          keywords.toList()..sort(),
        );
      });

  Future<void> setHideVideos(bool value) =>
      _preferences.setBool('filters.hideVideos', value);

  Future<void> setHideMedia(bool value) =>
      _preferences.setBool('filters.hideMedia', value);

  Future<void> setFeedDensity(FeedDensity value) =>
      _preferences.setString('reader.density', value.name);

  Future<void> setThemePreference(AppThemePreference value) =>
      _preferences.setString('appearance.theme', value.name);

  Future<void> setFollowing(ProfileRef profile, bool value, {Author? author}) =>
      _writeRelationship(() async {
        final profiles = await followingProfiles();
        value ? profiles.add(profile.key) : profiles.remove(profile.key);
        final confirmed = await confirmedFollowing();
        confirmed[profile.key] = value;
        await _preferences.setString(
          'relationships.confirmed',
          jsonEncode(confirmed),
        );
        await _preferences.setStringList(
          'relationships.following',
          profiles.toList()..sort(),
        );
        final existing = await followedAuthors();
        final byKey = <String, Author>{
          for (final item in existing) item.ref.key: item,
        };
        if (value) {
          if (author != null && author.ref.isIdentifiable) {
            byKey[profile.key] = _mergeAuthorSnapshot(
              byKey[profile.key],
              author.copyWith(following: true),
            );
          } else if (!byKey.containsKey(profile.key)) {
            byKey[profile.key] = Author(
              ref: profile,
              id: profile.id,
              name: '${profile.source.label}用户 ${profile.id}',
              following: true,
            );
          }
        } else {
          byKey.remove(profile.key);
        }
        await _preferences.setString(
          'relationships.authors',
          jsonEncode(byKey.values.map((item) => item.toJson()).toList()),
        );
      });

  Future<void> upsertFollowedAuthors(Iterable<Author> authors) =>
      _writeRelationship(() async {
        final confirmed = await confirmedFollowing();
        final profiles = await followingProfiles();
        final existing = await followedAuthors();
        final byKey = <String, Author>{
          for (final item in existing) item.ref.key: item,
        };
        var changed = false;
        for (final author in authors) {
          if (!author.ref.isIdentifiable) continue;
          if (confirmed[author.ref.key] == false) continue;
          profiles.add(author.ref.key);
          byKey[author.ref.key] = _mergeAuthorSnapshot(
            byKey[author.ref.key],
            author.copyWith(following: true),
          );
          changed = true;
        }
        if (!changed) return;
        await _preferences.setStringList(
          'relationships.following',
          profiles.toList()..sort(),
        );
        await _preferences.setString(
          'relationships.authors',
          jsonEncode(byKey.values.map((item) => item.toJson()).toList()),
        );
      });

  Author _mergeAuthorSnapshot(Author? existing, Author incoming) {
    if (existing == null) return incoming;
    final defaultPrefix = '${incoming.ref.source.label}用户 ';
    final useIncomingName =
        incoming.name.trim().isNotEmpty &&
        incoming.name != '未知用户' &&
        (!incoming.name.startsWith(defaultPrefix) ||
            existing.name.startsWith(defaultPrefix));
    return Author(
      ref: ProfileRef(
        source: incoming.ref.source,
        id: incoming.ref.id,
        token: incoming.ref.token.isNotEmpty
            ? incoming.ref.token
            : existing.ref.token,
        url: incoming.ref.url.isNotEmpty ? incoming.ref.url : existing.ref.url,
      ),
      id: incoming.id.isNotEmpty ? incoming.id : existing.id,
      name: useIncomingName ? incoming.name : existing.name,
      avatar: incoming.avatar.isNotEmpty ? incoming.avatar : existing.avatar,
      avatarUrls: incoming.avatarUrls.isNotEmpty
          ? incoming.avatarUrls
          : existing.avatarUrls,
      description: incoming.description.isNotEmpty
          ? incoming.description
          : existing.description,
      following: true,
    );
  }

  Future<List<String>> historyItemKeys() async {
    final database = _database;
    if (database != null) return database.historyItemKeys();
    return (await historyItems()).map((item) => item.key).toList();
  }

  Future<List<String>> savedItemKeys() async {
    final database = _database;
    if (database != null) return database.savedItemKeys();
    return (await savedItems()).map((item) => item.key).toList();
  }

  Future<void> mergeFollowingProfiles(Iterable<String> values) =>
      _writeRelationship(() async {
        final profiles = await followingProfiles();
        profiles.addAll(values.where((value) => value.trim().isNotEmpty));
        await _preferences.setStringList(
          'relationships.following',
          profiles.toList()..sort(),
        );
      });

  Future<List<FeedItem>> historyItems() =>
      _database?.historyItems() ?? _historyRecovery.read();

  Future<void> addHistory(FeedItem item) async {
    final database = _database;
    if (database == null) return _historyRecovery.addHistory(item);
    await _historyRecovery.commit(database, () => database.addHistory(item));
  }

  Future<void> clearHistory() async {
    final database = _database;
    if (database == null) return _historyRecovery.clearHistory();
    await _historyRecovery.commit(database, database.clearHistory);
  }

  Future<List<FeedItem>> savedItems() =>
      _database?.savedItems() ?? _savedRecovery.read();

  Future<void> removeRecentForum(String forum) async {
    final normalized = normalizeForumName(forum);
    final values = await recentForums();
    values.removeWhere((value) => normalizeForumName(value) == normalized);
    await _preferences.setStringList('forums.recent', values);
  }

  Future<void> clearRecentForums() =>
      _preferences.setStringList('forums.recent', <String>[]);

  Future<void> setSaved(FeedItem item, bool value) async {
    final database = _database;
    if (database == null) return _savedRecovery.setSaved(item, value);
    await _savedRecovery.commit(database, () => database.setSaved(item, value));
  }

  Future<List<FeedItem>> readLaterItems() async {
    await _readLaterWrites;
    final database = _database;
    if (database != null) return database.readLaterItems();
    return (await _readReadLaterState()).items;
  }

  Future<bool> isReadLater(String itemKey) async {
    await _readLaterWrites;
    final database = _database;
    if (database != null) return database.isReadLater(itemKey);
    return (await _readReadLaterState()).items.any(
      (FeedItem item) => item.key == itemKey,
    );
  }

  Future<void> setReadLater(FeedItem item, bool value) {
    // SharedPreferences updates read and replace a whole list. Serialize them
    // so rapid taps on different cards cannot overwrite one another.
    final write = _readLaterWrites.then((_) async {
      final state = await _readReadLaterState();
      await _preferences.setBool(_readLaterClean, false);
      final database = _database;
      if (database != null) {
        // Establish SQLite as authoritative before committing a change. If this
        // marker cannot be written, the requested database mutation has not run.
        if (!state.sqliteAuthoritative) {
          await _writeReadLaterState(_ReadLaterState(items: state.items));
        }
        await database.setReadLater(item, value);
        await _backupReadLater(database);
        return;
      }
      final values = state.items;
      if (value &&
          values.where((existing) => existing.key != item.key).length >=
              LocalDatabase.readLaterLimit) {
        throw const FormatException('稍后阅读已满（300 条），请先整理；已有内容不会被移除');
      }
      final changes = !state.sqliteAuthoritative
          ? state.changes
          : <String, _ReadLaterChange>{};
      void recordChange(FeedItem changedItem, bool queued) {
        final previous = changes.remove(changedItem.key);
        final initiallyQueued =
            previous?.initiallyQueued ??
            values.any((FeedItem value) => value.key == changedItem.key);
        // Adding and then removing a new item cancels its pending change. This
        // bounds the journal to the original queue plus the current queue.
        if (queued || initiallyQueued) {
          changes[changedItem.key] = _ReadLaterChange(
            changedItem,
            queued,
            initiallyQueued,
          );
        }
      }

      recordChange(item, value);
      values.removeWhere((FeedItem existing) => existing.key == item.key);
      if (value) values.insert(0, item);
      // Queue, pending changes, and authority are one atomic preference write.
      // A failed write cannot leave a visible queue with a stale recovery flag.
      await _writeReadLaterState(
        _ReadLaterState(
          items: values,
          changes: changes,
          sqliteAuthoritative: false,
        ),
      );
    });
    // A failed write is reported to its caller, while later retries still run.
    _readLaterWrites = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> saveFeedCache(
    SourceId source,
    FeedChannel channel,
    Iterable<FeedItem> items,
  ) =>
      _database?.saveFeedCache(source, channel, items) ??
      _writeItems(_cacheKey(source, channel), items.take(120));

  Future<List<FeedItem>> feedCache(SourceId source, FeedChannel channel) =>
      _database?.feedCache(source, channel) ??
      _readItems(_cacheKey(source, channel));

  Future<List<String>> recentForums() async =>
      (await _preferences.getStringList('forums.recent') ?? <String>[])
          .toList();

  Future<Map<String, double>> feedSessionOffsets() async {
    try {
      final raw = await _preferences.getString('feed.sessionOffsets.v1');
      if (raw == null) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry
            in decoded.entries.toList().reversed.take(40).toList().reversed)
          if (entry.key is String &&
              entry.value is num &&
              (entry.value as num).isFinite &&
              entry.value >= 0)
            entry.key as String: (entry.value as num).toDouble().clamp(0, 1e7),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> setFeedSessionOffsets(Map<String, double> offsets) =>
      _preferences.setString(
        'feed.sessionOffsets.v1',
        jsonEncode({
          for (final entry
              in offsets.entries.toList().reversed.take(40).toList().reversed)
            if (entry.value.isFinite && entry.value >= 0)
              entry.key: entry.value.clamp(0, 1e7),
        }),
      );

  Future<void> addRecentForum(String forum) async {
    final normalized = normalizeForumName(forum);
    if (normalized.isEmpty) return;
    final values = await recentForums();
    values.removeWhere(
      (String value) => normalizeForumName(value) == normalized,
    );
    values.insert(0, normalized);
    await _preferences.setStringList('forums.recent', values.take(20).toList());
  }

  String _cacheKey(SourceId source, FeedChannel channel) =>
      'cache.feed.${source.id}.${channel.id}';

  Future<List<FeedItem>> _readItems(String key) async {
    final encoded = await _preferences.getString(key);
    if (encoded == null || encoded.isEmpty) return <FeedItem>[];
    try {
      return listOfMaps(jsonDecode(encoded)).map(FeedItem.fromJson).toList();
    } catch (_) {
      return <FeedItem>[];
    }
  }

  Future<void> _writeItems(String key, Iterable<FeedItem> items) =>
      _preferences.setString(
        key,
        jsonEncode(items.map((FeedItem item) => item.toJson()).toList()),
      );

  Future<void> _migrateLegacyStorage() async {
    final database = _database;
    if (database == null ||
        await _preferences.getBool('storage.sqliteMigrated.v1') == true) {
      return;
    }
    final history = await _readItems('library.history');
    final saved = await _readItems('library.saved');
    await database.importLegacyLibrary(history: history, saved: saved);
    for (final source in SourceId.values) {
      for (final channel in FeedChannel.values) {
        final cached = await _readItems(_cacheKey(source, channel));
        if (cached.isNotEmpty) {
          await database.saveFeedCache(source, channel, cached);
        }
      }
    }
    await _preferences.setBool('storage.sqliteMigrated.v1', true);
  }

  Future<void> _migrateReadLater() async {
    final database = _database;
    if (database == null) return;
    if (await _preferences.getBool(_readLaterClean) == true &&
        await _preferences.containsKey('library.readLaterState.v1')) {
      return;
    }
    final state = await _readReadLaterState();
    if (!state.sqliteAuthoritative) {
      // Replay only actual fallback edits. An older recovery snapshot cannot
      // erase newer SQLite items or resurrect items already removed there.
      for (final change in state.changes.values) {
        await database.setReadLater(change.item, change.value);
      }
      // Do not expose a partially restored instance if this checkpoint fails.
      await _writeReadLaterState(
        _ReadLaterState(items: await database.readLaterItems()),
      );
      await _preferences.setBool(_readLaterClean, true);
      return;
    }
    await _backupReadLater(database);
  }

  Future<_ReadLaterState> _readReadLaterState() async {
    final encoded = await _preferences.getString('library.readLaterState.v1');
    if (encoded == null) {
      final seen = <String>{};
      final items = (await _readItems('library.readLater'))
          .where((item) => seen.add(item.key))
          .take(LocalDatabase.readLaterLimit)
          .toList();
      return _ReadLaterState(
        items: items,
        changes: <String, _ReadLaterChange>{
          for (final item in items.reversed)
            item.key: _ReadLaterChange(item, true, false),
        },
        sqliteAuthoritative: items.isEmpty,
      );
    }
    try {
      final decoded = jsonDecode(encoded) as Map;
      final seen = <String>{};
      final items = (decoded['items'] as List)
          .map(
            (value) =>
                FeedItem.fromJson((value as Map).cast<String, Object?>()),
          )
          .where((item) => seen.add(item.key))
          .take(LocalDatabase.readLaterLimit)
          .toList();
      final changes = (decoded['changes'] as List).map((value) {
        final row = value as Map;
        return _ReadLaterChange(
          FeedItem.fromJson((row['item'] as Map).cast<String, Object?>()),
          row['value'] as bool,
          row['initiallyQueued'] as bool,
        );
      });
      return _ReadLaterState(
        items: items,
        changes: <String, _ReadLaterChange>{
          for (final change in changes) change.item.key: change,
        },
        sqliteAuthoritative: decoded['sqliteAuthoritative'] as bool,
      );
    } catch (_) {
      // Corrupt recovery data must not replace a valid SQLite queue.
      return _ReadLaterState(items: <FeedItem>[]);
    }
  }

  Future<void> _writeReadLaterState(_ReadLaterState state) => _preferences
      .setString('library.readLaterState.v1', jsonEncode(state.toJson()));

  Future<void> _backupReadLater(LocalDatabase database) async {
    try {
      // Keep the latest queue available if SQLite cannot open on a later launch.
      await _writeReadLaterState(
        _ReadLaterState(items: await database.readLaterItems()),
      );
      await _preferences.setBool(_readLaterClean, true);
    } catch (error) {
      // SQLite has committed. Retry the dirty recovery copy at startup.
      sourceDiagnostics.record(SourceId.all, '缓存写入', error);
    }
  }
}

class _ReadLaterState {
  _ReadLaterState({
    required this.items,
    this.changes = const <String, _ReadLaterChange>{},
    this.sqliteAuthoritative = true,
  });

  final List<FeedItem> items;
  final Map<String, _ReadLaterChange> changes;
  final bool sqliteAuthoritative;

  Map<String, Object?> toJson() => <String, Object?>{
    'items': items.map((item) => item.toJson()).toList(),
    'changes': changes.values.map((change) => change.toJson()).toList(),
    'sqliteAuthoritative': sqliteAuthoritative,
  };
}

class _ReadLaterChange {
  const _ReadLaterChange(this.item, this.value, this.initiallyQueued);

  final FeedItem item;
  final bool value;
  final bool initiallyQueued;

  Map<String, Object?> toJson() => <String, Object?>{
    'item': item.toJson(),
    'value': value,
    'initiallyQueued': initiallyQueued,
  };
}
