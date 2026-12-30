import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'ad_classifier.dart';
import 'models.dart';
import 'source_diagnostics.dart';

typedef _Confirmation = ({
  String? author,
  Set<String> domains,
  Set<String> phrases,
  int time,
});

class AdFeedbackStore extends ChangeNotifier implements AdRules {
  AdFeedbackStore.memory({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  Database? _db;
  Future<void> _writes = Future<void>.value();
  Future<void>? _closing;
  bool _disposed = false;
  final _posts = <String, _Confirmation>{};
  final _allowedItems = <String>{};
  final _allowedAuthors = <String>{};
  final _features = <AdFeature, ({int count, int last})>{};
  int? _expires;
  static const _window = Duration(days: 30);

  static Future<AdFeedbackStore> open({
    DatabaseFactory? factory,
    String? databasePath,
    DateTime Function()? clock,
  }) async {
    final store = AdFeedbackStore.memory(clock: clock);
    final DatabaseFactory driver;
    try {
      driver = factory ?? databaseFactory;
    } on StateError catch (error) {
      // sqflite has no registered factory in a headless Flutter test.
      await store._fallback(error);
      return store;
    }
    try {
      final file =
          databasePath ??
          path.join(
            await driver.getDatabasesPath(),
            'mixsocial_ad_feedback.db',
          );
      final db = await driver.openDatabase(
        file,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              '''CREATE TABLE ad_feedback (
            content_key TEXT PRIMARY KEY, source TEXT NOT NULL, author_key TEXT,
            domains TEXT NOT NULL, phrases TEXT NOT NULL, created_at INTEGER NOT NULL)''',
            );
            await db.execute('''CREATE TABLE ad_features (
            feature_type TEXT NOT NULL, feature_value TEXT NOT NULL,
            confirmed_count INTEGER NOT NULL, last_seen_at INTEGER NOT NULL,
            PRIMARY KEY (feature_type,feature_value))''');
            await db.execute('''CREATE TABLE ad_allowlist (
            content_key TEXT UNIQUE, author_key TEXT UNIQUE,
            CHECK ((content_key IS NULL) != (author_key IS NULL)))''');
          },
        ),
      );
      store._db = db;
      for (final row in await db.query('ad_feedback')) {
        try {
          Set<String> strings(String key) =>
              (jsonDecode(row[key] as String) as List).cast<String>().toSet();
          store._posts[row['content_key'] as String] = (
            author: row['author_key'] as String?,
            domains: strings('domains'),
            phrases: strings('phrases'),
            time: row['created_at'] as int,
          );
        } on FormatException catch (error) {
          sourceDiagnostics.record(SourceId.all, '缓存读取', error);
        } on TypeError catch (error) {
          sourceDiagnostics.record(SourceId.all, '缓存读取', error);
        }
      }
      for (final row in await db.query('ad_allowlist')) {
        try {
          if (row['content_key'] case final String key) {
            store._allowedItems.add(key);
          }
          if (row['author_key'] case final String key) {
            store._allowedAuthors.add(key);
          }
        } on TypeError catch (error) {
          sourceDiagnostics.record(SourceId.all, '缓存读取', error);
        }
      }
      await store._commit(db.batch(), notify: false);
    } on Exception catch (error) {
      if (!_outage(error)) {
        await store._closeDb();
        rethrow;
      }
      await store._fallback(error);
    } catch (_) {
      await store._closeDb();
      rethrow;
    }
    return store;
  }

  static bool _outage(Exception error) =>
      error is DatabaseException ||
      error is PlatformException ||
      error is MissingPluginException;

  Future<void> _closeDb() async {
    final db = _db;
    _db = null;
    if (db != null) {
      try {
        await db.close();
      } catch (_) {}
    }
  }

  Future<void> _fallback(Object error) async {
    sourceDiagnostics.record(SourceId.all, '缓存写入', error);
    await _closeDb();
    _recount();
  }

  Future<void> _serial(Future<void> Function() action) {
    final write = _writes.then((_) => action());
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  @override
  bool isAllowed(String contentKey, String? authorKey) =>
      _allowedItems.contains(contentKey) || _allowedAuthors.contains(authorKey);

  @override
  bool isConfirmed(String contentKey) => _posts.containsKey(contentKey);

  // A post contributes at most once to each feature. Refresh on the first
  // lookup after expiry even if there have been no writes since startup.
  void _recount() {
    _features.clear();
    _expires = null;
    final now = _clock().millisecondsSinceEpoch;
    for (final post in _posts.values) {
      final until = post.time + _window.inMilliseconds;
      if (until <= now || _allowedAuthors.contains(post.author)) continue;
      if (_expires == null || until < _expires!) _expires = until;
      void count(AdFeature key) {
        final previous = _features[key];
        _features[key] = (
          count: (previous?.count ?? 0) + 1,
          last: previous != null && previous.last > post.time
              ? previous.last
              : post.time,
        );
      }

      if (post.author != null) count(('author', post.author!));
      for (final domain in post.domains) {
        count(('domain', domain));
      }
      for (final phrase in post.phrases) {
        count(('phrase', phrase));
      }
    }
  }

  void _refresh() {
    if (_expires != null && _clock().millisecondsSinceEpoch >= _expires!) {
      _recount();
    }
  }

  @override
  bool learned(AdFeature feature) {
    _refresh();
    return (_features[feature]?.count ?? 0) >= 3;
  }

  int get learnedRuleCount {
    _refresh();
    return _features.entries
        .where((e) => e.key.$1 != 'phrase' && e.value.count >= 3)
        .length;
  }

  Future<void> _commit(Batch? batch, {bool notify = true}) async {
    _recount();
    if (batch != null) {
      batch.delete('ad_features');
      for (final entry in _features.entries) {
        batch.insert('ad_features', {
          'feature_type': entry.key.$1,
          'feature_value': entry.key.$2,
          'confirmed_count': entry.value.count,
          'last_seen_at': entry.value.last,
        });
      }
      try {
        await batch.commit(noResult: true);
      } on Exception catch (error) {
        if (!_outage(error)) rethrow;
        await _fallback(error);
      }
    }
    if (notify && !_disposed) notifyListeners();
  }

  Future<void> mark(
    FeedItem item, {
    FeedDetail? detail,
    List<FeedComment>? comments,
  }) {
    if (_disposed || _closing != null) return Future<void>.value();
    final evidence = AdEvidence.from(item, detail: detail, comments: comments);
    return _serial(() async {
      if (_disposed) return;
      final key = item.key;
      final batch = _db?.batch();
      final author = evidence.authorKey;
      if (_allowedItems.remove(key)) {
        batch?.delete(
          'ad_allowlist',
          where: 'content_key = ?',
          whereArgs: [key],
        );
      }
      final time = _clock().millisecondsSinceEpoch;
      _posts[key] = (
        author: author,
        domains: evidence.domains,
        phrases: evidence.phrases,
        time: time,
      );
      batch?.insert('ad_feedback', {
        'content_key': key,
        'source': item.ref.source.id,
        'author_key': author,
        'domains': jsonEncode(evidence.domains.toList()),
        'phrases': jsonEncode(evidence.phrases.toList()),
        'created_at': time,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await _commit(batch);
    });
  }

  Future<void> undo(FeedItem item) {
    if (_disposed || _closing != null) return Future<void>.value();
    return _serial(() async {
      if (_disposed) return;
      _posts.remove(item.key);
      final batch = _db?.batch();
      batch?.delete(
        'ad_feedback',
        where: 'content_key = ?',
        whereArgs: [item.key],
      );
      await _commit(batch);
    });
  }

  Future<void> allow(FeedItem item, {bool author = false, bool value = true}) {
    if (_disposed || _closing != null) return Future<void>.value();
    final key = author ? verifiedAdAuthor(item) : item.key;
    if (key == null) throw ArgumentError('缺少可验证的作者编号');
    return _serial(() async {
      if (_disposed) return;
      final column = author ? 'author_key' : 'content_key';
      final entries = author ? _allowedAuthors : _allowedItems;
      final batch = _db?.batch();
      if (value) {
        entries.add(key);
        batch?.insert('ad_allowlist', {
          column: key,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        if (!author) {
          _posts.remove(key);
          batch?.delete(
            'ad_feedback',
            where: 'content_key = ?',
            whereArgs: [key],
          );
        }
      } else {
        entries.remove(key);
        batch?.delete('ad_allowlist', where: '$column = ?', whereArgs: [key]);
      }
      await _commit(batch);
    });
  }

  Future<void> reset() {
    if (_disposed || _closing != null) return Future<void>.value();
    return _serial(() async {
      if (_disposed) return;
      _posts.clear();
      _allowedItems.clear();
      _allowedAuthors.clear();
      final batch = _db?.batch();
      batch?.delete('ad_feedback');
      batch?.delete('ad_allowlist');
      await _commit(batch);
    });
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }

  Future<void> close() => _closing ??= _serial(() async {
    final alreadyDisposed = _disposed;
    _disposed = true;
    final db = _db;
    _db = null;
    await db?.close();
    if (!alreadyDisposed) super.dispose();
  });
}
