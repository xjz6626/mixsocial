import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'models.dart';
import 'source_diagnostics.dart';

abstract final class ContentIdentity {
  static String canonicalKey(FeedItem item) => canonicalKeyForRef(item.ref);

  static final _suffix = RegExp(r'[?#&]');

  static String canonicalKeyForRef(ContentRef ref) {
    final raw = ref.id.trim();
    final end = raw.indexOf(_suffix);
    var id = end < 0 ? raw : raw.substring(0, end);
    final link = id.isEmpty || id.contains('/')
        ? Uri.tryParse(raw.isEmpty ? ref.url : raw)
        : null;
    final parts =
        link?.pathSegments.where((p) => p.isNotEmpty).toList() ??
        const <String>[];
    if (parts.isNotEmpty) id = parts.last;
    switch (ref.source) {
      case SourceId.tieba:
        if (ref.token == 'tieba-hottopic' ||
            ref.token == 'topic' ||
            ref.kind == 'topic' ||
            id.startsWith('topic:')) {
          if (id.startsWith('topic:')) id = id.substring(6);
          return 'tieba:topic:$id';
        }
        return 'tieba:thread:${link?.queryParameters['tid'] ?? id}';
      case SourceId.xhs:
        return 'xhs:note:${id.toLowerCase()}';
      case SourceId.zhihu:
        var kind = ref.contentKind;
        if (parts.length >= 2 && ref.kind.isEmpty) {
          final segment = parts[parts.length - 2];
          kind = segment == 'p' ? 'article' : segment;
        }
        return 'zhihu:$kind:$id';
      case SourceId.all:
        return 'all:$id';
    }
  }
}

class TitleFingerprint {
  const TitleFingerprint(this.hash, this.simhash);
  final int hash;
  final int simhash;
  static final _punctuation = RegExp(r'[^\p{L}\p{N}]', unicode: true);

  static TitleFingerprint? fromTitle(String title) {
    final chars = _nfkc(
      title,
    ).toLowerCase().replaceAll(_punctuation, '').runes.toList();
    if (chars.length < 10) return null;
    // Hash overlapping character trigrams so word boundaries are unnecessary.
    var hash = 0xcbf29ce484222325;
    final votes = List<int>.filled(64, 0);
    for (var i = 0; i < chars.length; i++) {
      hash = (hash ^ chars[i]) * 0x100000001b3;
      if (i < 2) continue;
      var bits = (chars[i - 2] << 42) | (chars[i - 1] << 21) | chars[i];
      bits = (bits ^ (bits >>> 30)) * 0xbf58476d1ce4e5b9;
      bits = (bits ^ (bits >>> 27)) * 0x94d049bb133111eb;
      bits ^= bits >>> 31;
      for (var bit = 0; bit < 64; bit++) {
        votes[bit] += ((bits >>> bit) & 1) == 0 ? -1 : 1;
      }
    }
    var simhash = 0;
    for (var bit = 0; bit < 64; bit++) {
      if (votes[bit] > 0) simhash |= 1 << bit;
    }
    return TitleFingerprint(hash, simhash);
  }

  int band(int index) => (simhash >>> (16 * index)) & 0xffff;

  bool matches(TitleFingerprint other) {
    if (hash == other.hash) return true;
    var diff = simhash ^ other.simhash;
    for (var i = 0; i < 3 && diff != 0; i++) {
      diff &= diff - 1;
    }
    return diff == 0;
  }
}

// At distance <= 3 at least one of the four bands must be identical.
class SimilarityIndex {
  final _bands = <(int, int), Set<String>>{};
  final _titles = <String, (SourceId, TitleFingerprint, int)>{};

  void retain(Set<String> keys) {
    for (final key
        in _titles.keys.where((key) => !keys.contains(key)).toList()) {
      remove(key);
    }
  }

  void remove(String key) {
    final old = _titles.remove(key);
    if (old == null) return;
    for (var i = 0; i < 4; i++) {
      final band = (i, old.$2.band(i));
      final keys = _bands[band]!..remove(key);
      if (keys.isEmpty) _bands.remove(band);
    }
  }

  void add(String key, SourceId source, TitleFingerprint title, int until) {
    remove(key);
    _titles[key] = (source, title, until);
    for (var i = 0; i < 4; i++) {
      (_bands[(i, title.band(i))] ??= {}).add(key);
    }
  }

  bool contains(SourceId source, TitleFingerprint title, int now) {
    for (var i = 0; i < 4; i++) {
      final keys = _bands[(i, title.band(i))];
      if (keys == null) continue;
      for (final key in keys) {
        final (other, candidate, until) = _titles[key]!;
        if (source != other && now < until && title.matches(candidate)) {
          return true;
        }
      }
    }
    return false;
  }
}

enum _Event { exposure, opened, completed, unread }

class SeenStore {
  SeenStore.memory({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const retentionLimit = 50000;
  static const similarityWindow = Duration(hours: 72);
  static const _scopePrefix = 'feed.seenScope.';
  final DateTime Function() _clock;
  final _scopes = <SourceId, int>{};
  final _rows = <SourceId, Map<String, Map<String, Object?>>>{};
  final _titles = SimilarityIndex();
  final _pending = <String, Map<String, Object?>>{};
  int _pendingWrites = 0;
  int? _nextExpiry;
  Future<void> _writes = Future.value();
  bool _closed = false;
  Timer? _timer;
  Database? _database;
  SharedPreferencesAsync? _preferences;
  int get _now => _clock().millisecondsSinceEpoch;
  int get similarityDeadline => _now + similarityWindow.inMilliseconds;

  static Future<SeenStore> open({
    DatabaseFactory? factory,
    String? databasePath,
    DateTime Function()? clock,
    SharedPreferencesAsync? preferences,
  }) async {
    final store = SeenStore.memory(clock: clock);
    store._preferences = preferences;
    if (preferences != null) {
      for (final id in SourceId.values) {
        store._scopes[id] =
            await preferences.getInt('$_scopePrefix${id.id}') ?? 0;
      }
    }
    try {
      final db = store._database = await (factory ?? databaseFactory)
          .openDatabase(
            databasePath ??
                path.join(await getDatabasesPath(), 'mixsocial_seen.db'),
            options: OpenDatabaseOptions(
              version: 1,
              onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
              onCreate: _create,
            ),
          );
      await store._prune(db);
      for (final source in SourceId.values) {
        final scope = store.scopeFor(source);
        final rows = await db.query(
          'seen_items',
          where: 'scope_id=?',
          whereArgs: [scope],
          orderBy: 'last_seen_at, rowid',
        );
        for (final row in rows) {
          store._index(source, row);
        }
      }
    } catch (error) {
      sourceDiagnostics.record(SourceId.all, '缓存读取', error);
      await store._closeDatabase();
    }
    return store;
  }

  static Future<void> _create(Database db, int version) async {
    await db.execute('''
CREATE TABLE seen_items (
 scope_id TEXT NOT NULL, item_key TEXT NOT NULL, source TEXT NOT NULL,
 first_seen_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL,
 exposed_at INTEGER, opened_at INTEGER, completed_at INTEGER, unread_at INTEGER,
 exposure_count INTEGER NOT NULL, open_count INTEGER NOT NULL,
 expires_at INTEGER NOT NULL, title_hash INTEGER, simhash INTEGER,
 PRIMARY KEY(scope_id,item_key)
)''');
    await db.execute('''
CREATE TABLE seen_bands (
 scope_id TEXT NOT NULL, band INTEGER NOT NULL, value INTEGER NOT NULL, item_key TEXT NOT NULL,
 PRIMARY KEY(scope_id,item_key,band),
 FOREIGN KEY(scope_id,item_key) REFERENCES seen_items(scope_id,item_key) ON DELETE CASCADE
)''');
    await db.execute('CREATE INDEX seen_expiry ON seen_items(expires_at)');
    await db.execute(
      'CREATE INDEX seen_retention ON seen_items(scope_id,last_seen_at)',
    );
    await db.execute(
      'CREATE INDEX seen_title ON seen_items(scope_id,title_hash,last_seen_at)',
    );
    await db.execute(
      'CREATE INDEX seen_lookup ON seen_bands(scope_id,band,value)',
    );
  }

  String scopeFor(SourceId source) => '${source.id}:${_scopes[source] ?? 0}';

  Future<void> invalidateScope(SourceId source) async {
    final next = (_scopes[source] ?? 0) + 1;
    _scopes[source] = next;
    _pending.removeWhere((_, row) => row['source'] == source.id);
    final rows = _rows.remove(source);
    if (rows != null) {
      for (final key in rows.keys) {
        _titles.remove(key);
      }
    }
    final cleanup = _write((db) async {
      await db.delete(
        'seen_items',
        where: 'source = ? AND scope_id != ?',
        whereArgs: [source.id, scopeFor(source)],
      );
    });
    await _preferences?.setInt('$_scopePrefix${source.id}', next);
    await cleanup;
  }

  bool isSeen(FeedItem item) =>
      matches(item, TitleFingerprint.fromTitle(item.title));

  bool matches(
    FeedItem item,
    TitleFingerprint? title, {
    SimilarityIndex? peers,
  }) {
    final source = item.ref.source;
    final row = _rows[source]?[ContentIdentity.canonicalKey(item)];
    final now = _now;
    if (row != null && (row['expires_at'] as int) > now) {
      return row['unread_at'] == null;
    }
    return title != null &&
        (_titles.contains(source, title, now) ||
            (peers?.contains(source, title, now) ?? false));
  }

  void recordExposure(FeedItem item) => _record(item, _Event.exposure);
  void recordOpen(FeedItem item) => _record(item, _Event.opened);
  void markCompleted(FeedItem item) => _record(item, _Event.completed);
  void markUnread(FeedItem item) => _record(item, _Event.unread);

  void _record(FeedItem item, _Event event) {
    if (_closed) return;
    final source = item.ref.source;
    final key = ContentIdentity.canonicalKey(item);
    final now = _now;
    _expireRows(now);
    final previous = _rows[source]?[key];
    final unread = event == _Event.unread;
    final old =
        previous != null && (previous['expires_at'] as int) > now && !unread
        ? previous
        : null;
    final title = unread ? null : TitleFingerprint.fromTitle(item.title);
    final ttl = switch (event) {
      _Event.exposure => const Duration(days: 14),
      _Event.opened => const Duration(days: 90),
      _Event.completed => const Duration(days: 180),
      _Event.unread => similarityWindow,
    };
    final row = <String, Object?>{
      'scope_id': scopeFor(source),
      'item_key': key,
      'source': source.id,
      'first_seen_at': old?['first_seen_at'] ?? now,
      'last_seen_at': now,
      'exposed_at': event == _Event.exposure ? now : old?['exposed_at'],
      'opened_at': event == _Event.opened ? now : old?['opened_at'],
      'completed_at': event == _Event.completed ? now : old?['completed_at'],
      'unread_at': unread ? now : null,
      'exposure_count':
          (old?['exposure_count'] as int? ?? 0) +
          (event == _Event.exposure ? 1 : 0),
      'open_count':
          (old?['open_count'] as int? ?? 0) + (event == _Event.opened ? 1 : 0),
      'expires_at': max(
        now + ttl.inMilliseconds,
        old?['expires_at'] as int? ?? 0,
      ),
      'title_hash': title?.hash,
      'simhash': title?.simhash,
    };
    _index(source, row);
    if (_database == null) return;
    _pending.remove(key);
    _pending[key] = row;
    _timer?.cancel();
    if (++_pendingWrites >= 32) {
      unawaited(flush());
    } else {
      _timer = Timer(const Duration(milliseconds: 500), flush);
    }
  }

  void _expireRows(int now) {
    if (_nextExpiry == null || _nextExpiry! > now) return;
    _nextExpiry = null;
    for (final rows in _rows.values) {
      rows.removeWhere((key, row) {
        final expiry = row['expires_at'] as int;
        if (expiry > now) {
          _nextExpiry = min(_nextExpiry ?? expiry, expiry);
          return false;
        }
        _titles.remove(key);
        _pending.remove(key);
        return true;
      });
    }
  }

  void _index(SourceId source, Map<String, Object?> row) {
    final expiry = row['expires_at'] as int;
    _nextExpiry = min(_nextExpiry ?? expiry, expiry);
    final rows = _rows[source] ??= {};
    final key = row['item_key'] as String;
    rows.remove(key);
    rows[key] = row;
    _titles.remove(key);
    final until =
        (row['last_seen_at'] as int) + similarityWindow.inMilliseconds;
    if (row['simhash'] != null && until > _now) {
      _titles.add(
        key,
        source,
        TitleFingerprint(row['title_hash'] as int, row['simhash'] as int),
        until,
      );
    }
    if (rows.length > retentionLimit) {
      final oldest = rows.keys.first;
      rows.remove(oldest);
      _titles.remove(oldest);
      _pending.remove(oldest);
    }
  }

  Future<void> _prune(DatabaseExecutor db) async {
    final scopes = SourceId.values.map(scopeFor);
    await db.delete(
      'seen_items',
      where:
          "expires_at <= ? OR scope_id NOT IN (${scopes.map((_) => '?').join(',')})",
      whereArgs: [_now, ...scopes],
    );
    for (final source in SourceId.values) {
      await db.rawDelete(
        '''DELETE FROM seen_items WHERE rowid IN (
        SELECT rowid FROM seen_items WHERE scope_id=?
        ORDER BY last_seen_at DESC,rowid DESC LIMIT -1 OFFSET ?)''',
        [scopeFor(source), retentionLimit],
      );
    }
  }

  Future<void> flush() {
    if (_pending.isEmpty) return _writes;
    _timer?.cancel();
    _expireRows(_now);
    _pendingWrites = 0;
    final rows = _pending.values.toList();
    _pending.clear();
    return _write(
      (db) => db.transaction((txn) async {
        final batch = txn.batch();
        for (final row in rows) {
          final scope = row['scope_id'];
          if (scope != scopeFor(SourceId.parse(row['source']))) continue;
          batch.insert(
            'seen_items',
            row,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          final hash = row['simhash'] as int?;
          if (hash == null) continue;
          for (var i = 0; i < 4; i++) {
            batch.insert('seen_bands', {
              'scope_id': scope,
              'item_key': row['item_key'],
              'band': i,
              'value': (hash >>> (16 * i)) & 0xffff,
            });
          }
        }
        await batch.commit(noResult: true);
        await _prune(txn);
      }),
    );
  }

  Future<void> _write(Future<void> Function(Database) operation) {
    return _writes = _writes.then((_) async {
      final db = _database;
      if (db == null) return;
      try {
        await operation(db);
      } catch (error) {
        sourceDiagnostics.record(SourceId.all, '缓存写入', error);
        await _closeDatabase();
      }
    });
  }

  Future<void> _closeDatabase() async {
    final db = _database;
    _database = null;
    if (db == null) return;
    try {
      await db.close();
    } catch (error) {
      sourceDiagnostics.record(SourceId.all, '缓存关闭', error);
    }
  }

  Future<void> close() {
    if (_closed) return _writes;
    _closed = true;
    _timer?.cancel();
    if (_pending.isNotEmpty) unawaited(flush());
    return _writes = _writes.then((_) => _closeDatabase());
  }
}

// Unicode 16 normalization data. Each stream is a sequence of code point
// deltas, a count and that many values, encoded as UTF-8 scalar values.
// Streams: NFKD excluding algorithmic Hangul, nonzero combining classes,
// and canonical decomposition pairs that recompose under NFC.
final _normalization = _Normalization();

class _Normalization {
  final decomposition = <int, List<int>>{};
  final classes = <int, int>{};
  final composition = <int, int>{};

  _Normalization() {
    final data = utf8
        .decode(zlib.decode(base64.decode(_unicodeData)))
        .runes
        .toList();
    var pos = 0;
    void read(void Function(int, List<int>) entry) {
      var code = 0;
      final count = data[pos++];
      for (var i = 0; i < count; i++) {
        code += data[pos++];
        final length = data[pos++];
        entry(code, data.sublist(pos, pos + length));
        pos += length;
      }
    }

    read((code, values) => decomposition[code] = values);
    read((code, values) => classes[code] = values.single);
    read(
      (code, values) => composition[(values.first << 21) | values.last] = code,
    );
  }

  int? compose(int a, int b) {
    if (a >= 0x1100 && a < 0x1113 && b >= 0x1161 && b < 0x1176) {
      return 0xac00 + ((a - 0x1100) * 21 + b - 0x1161) * 28;
    }
    if (a >= 0xac00 &&
        a <= 0xd7a3 &&
        (a - 0xac00) % 28 == 0 &&
        b > 0x11a7 &&
        b < 0x11c3) {
      return a + b - 0x11a7;
    }
    return composition[(a << 21) | b];
  }
}

String _nfkc(String value) {
  if (value.codeUnits.every((c) => c < 128 || (c >= 0x4e00 && c <= 0x9fff))) {
    return value;
  }
  final tables = _normalization;
  final chars = <int>[];
  for (final code in value.runes) {
    final index = code - 0xac00;
    if (index >= 0 && index < 11172) {
      chars.add(0x1100 + index ~/ 588);
      chars.add(0x1161 + index % 588 ~/ 28);
      if (index % 28 != 0) chars.add(0x11a7 + index % 28);
    } else {
      chars.addAll(tables.decomposition[code] ?? [code]);
    }
  }
  for (var i = 1; i < chars.length; i++) {
    final order = tables.classes[chars[i]];
    if (order == null) continue;
    var j = i;
    final code = chars[i];
    while (j > 0 && (tables.classes[chars[j - 1]] ?? 0) > order) {
      chars[j] = chars[j - 1];
      j--;
    }
    chars[j] = code;
  }
  final result = <int>[];
  var starter = -1, previous = 0;
  for (final c in chars) {
    final order = tables.classes[c] ?? 0;
    if (starter >= 0 && (previous == 0 || previous < order)) {
      final composed = tables.compose(result[starter], c);
      if (composed != null) {
        result[starter] = composed;
        continue;
      }
    }
    if (order == 0) starter = result.length;
    result.add(c);
    previous = order;
  }
  return String.fromCharCodes(result);
}

const _unicodeData =
    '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'
    'dunF0bowXlYZAZH2HpypxVtLZxIV0MChHUxm2hI4hIcL/iBO59WjApI89yQ91BFnkhghSaxqG9AZkxGM1Q4M6GSssnhWjyEJR14A'
    'x7G47MJbsLB8X0y04SUAOB7fhvrqwUyc7OotnO9L4x2g/Vif9uM4fz9KmkEn7uDj/Xgv6lIHfg6y1OFB1A50W34950ymsvhSznG8'
    'hdMFwAncsUp5KedSR7V1KjFp5Z9HfOaG2vdM/SoDt+pruMP4xHxa9xuYVX8fC/JJ1HtFXi8OuxnXcFsVvn2VnRr8TIeY1fo/u4rf'
    'Lr+Wo+/aJVztduoTauJ6lXut9JBWi9Y/p9Tnlfo9pb6g1M1K/b5Sf6DUF5X6klJf5v8/VOqPlPpPhvqKob6q1B9LJVJlfunBTyzz'
    'f1bqm0pt2Ki+rtQ3lPqToouSn+d9jH7iE6qi/ovqW8/fIE/LdaIX3I1VyX1bffub18jlOhWbuIZ+LabXk4nTTTeuMw74OZJ/vMrP'
    '+BT9y/iE8N9dVpgfXL+ARfOXn76n/UZTjnHjSr9OnsWudP0+cj1Sd6l1X1TrS1bFeJFdN5L216wdW4anrQXtJmwb/e3zrB9V65Va'
    'T8o/Qn+BH/utvxkP/OT/iOIPK8DxLVX43ynMvqGnIpjqO9RpfKXWbqjTzrUk1TJjYfcC+/UF9YcU9cdqncEcdpHlp5FlRZzKsPs3'
    'ifoptf7z5HImQIP9dESPei440dDKA2r9H31CG9G4qd/4G844xrVnoU8zzNlQZf+BWv/n1/FdbrZxof9Krfs9Vu5R607XrOho6lPM'
    'jivcDXWNvzXkuY48pQclzrhvwP4GpcMVpHLZxTLxW2ja5RrRIjxrl10Ri9PaT6PFCHLhXpWMWumxhitvmUv9isgfa4V8z8Sy5E6H'
    '1Pq9/8o1816nrooWqSIMqkaYl9RNSt00X1Uhxfw0id0i8keFtUCFWv9nNHKr1fpvfEZ8v7+sRinpv1frvqDW03JpxRWivnB1XLvs'
    '6rGFwmXV+pmxtPrapP2TO/cNp4PzIcw7cYLTlddI4ldlsjy7tdAdztSvoYpISPLvja+KcPe1VlLjV6uzSOD+668HP0a8dJXfGZta'
    '/xdq/e+r9d/HtLLuvmVpbOSJ5odq3U61/nNq3SEOcLpfrSPXHwFxnfjjG9RayTXcnuVE6f8VXKXWfZWc9nPCZ8ZY/JNa/zorr6r1'
    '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'
    'iPduE2Mj4pFuZd3Lupd1B+sO1uOsx9GX4uhLrHmhISyP7Xd7GXs4pV7GHvbtlTAO1h2sx1mPo39Y0dpWaHFo7OaF5oXmgOZYh1VB'
    'Ga8N6HJ0ecyKCJfHbFpYkTFsLKz47jTZ+PPTUY4V1bE8OrhXC48O7tXCo2N5OVaGY2V0rIgOHtUiooNH+WvaFRyuQoer1gFqtKjW'
    '4Wo4XJbDZXW4Rh2gSYtGHa5Ji0bNoolZVHGsKh2rXQdPatGugye1aNexkvL17zJGjtWrg6e16NXB01r06lhp+RJ4GSPHGtLBh7UY'
    '0sGHtRjSsYY51gTHmuBYOd0mOd0mOd0mZEP5Gzhcgw6nWyGnWyGnW4FsFI5WcmW8nuNwut5zut5zut5zUS0izCIXfd/Oq0laj1zO'
    '1WDhD2Fjwd8s93KCXp2grvicrvicrvicrvicrvicrvgk003qWLric7ric7ric7ric7ric7ri08ifOg0wyzjMOAGkQgGp0CXcRV26'
    'i7Kwa+HQwqmFSwtTC7cWHi28Wvi08GsR0CKoRUiLsBaNWjRp0axFXIsWLVq1SGjRpkW7FkktOrTo1KJLi5QW3Vr0sMjp/HI6v5zO'
    'L6fzy+n8cjq/nM4vp/PL6fxyOr+czi+n88vp/HI6v5zOL8f5Uc2bjLji5nq1E2MXvh4/xT388vggO0U5bJS/Rx/l9om+71pDty26'
    'KQc4UJaxm2Nn2WOCG4KGOmJUaWQK4xPcMcb5VoSEjEGT0cn3N9TkUzxezvtkrJmMTkYrLRQnxjkREjYWHNiFYIROvvVB77Fxb7ah'
    'X553cRg/J9jKCbZygq3MrQlh6FbMuobKNAai57nTnA+hTOe9uky6Rho4RlLj+653T32W3xv/+r/3L4nnMw3/zr7G+jn5AuvN/0G/'
    'vDrfZZevFH5Dy2aRcZEtIltFJkS2iWwXmRTZIbJTZJfIlMhukT0ie0WmRfaJ7Bc5IDIDaROeNuFpE5424WkTnjbhaROeNuFpE542'
    '4WkTnjbhaROeNuFpE5424WkTnjbhaROeNuFpE5524WkXnnbhaReeduFpF5524WkXnnbhaReeduFpF5524WkXnnbhaReeduFpF552'
    '4WkXnnbh6RCeDuHpEJ4O4ekQng7h6RCeDuHpEJ4O4ekQng7h6RCeDuHpEJ4O4ekQng7h6RCeDuHpEJ5O4ekUnk7h6RSeTuHpFJ5O'
    '4ekUnk7h6RSeTuHpFJ5O4ekUnk7h6RSeTuHpFJ5O4ekUnk7h6RKeLuHpEp4u4ekSni7h6RKeLuHpEp4u4ekSni7h6RKeLuHpEp4u'
    '4ekSni7h6RKeLuHpEp6m8DSFpyk8TeFpCk9TeJrC0xSepvA0hacpPE3haQpPU3iawtMUnqbwNIWnKTxN4WkKT7fwdAtPt/B0C0+3'
    '8HQLT7fwdAtPt/B0C0+38HQLT7fwdAtPt/B0C0+38HQLT7fwdAtPt/D0CE+P8PQIT4/w9AhPj/D0CE+P8PQIT4/w9AhPj/D0CE+P'
    '8PQIT4/w9AhPj/D0CE+P8PQIT6/w9ApPr/D0Ck+v8PQKT6/w9ApPr/D0Ck+v8PQKT6/w9ApPr/D0Ck+v8PQKT6/w9ApPr/D0CU+f'
    '8PQJT5/w9AlPn/D0CU+f8PQJT5/w9AlPn/D0CU+f8PQJT5/w9AlPn/D0CU+f8PQJT7/w9AtPv/D0C0+/8PQLT7/w9AtPv/D0C0+/'
    '8PQLT7/w9AtPv/D0C0+/8PQLT7/w9AtPv/AMCM+A8AwIz4DwDAjPgPAMCM+A8AwIz4DwDAjPgPAMCM+A8AwIz4DwDAjPgPAMCM+A'
    '8AwIz6DwDArPoPAMCs+g8AwKz6DwDArPoPAMCs+g8AwKz6DwDArPoPAMCs+g8AwKz6DwDArPoPAMCc+Q8AwJz5DwDAnPkPAMCc+Q'
    '8AwJz5DwDAnPkPAMCc+Q8AwJz5DwDAnPkPAMCc+Q8AwJz7DwDAvPsPAMC8+w8AwLz7DwDAvPsPAMC8+w8AwLz7DwDAvPsPAMC8+w'
    '8AwLz7DwDAvPsPCMCM+I8IwIz4jwjAjPiPCMCM+I8IwIz4jwjAjPiPCMCM+I8IwIz4jwjAjPiPCMCM+I8IwIz6jwjArPqPCMCs+o'
    '8IwKz6jwjArPqPCMCs+o8IwKz6jwjArPqPCMCs+o8IwKz6jwjArPqPCMCc+Y8IwJz5jwjAnPmPCMCc+Y8IwJz5jwjAnPmPCMCc+Y'
    '8IwJz5jwjAnPmPCMCc+Y8CSZuTJsW/WOxnzH4H/4VxZCayq6NRe1phu8phBaEtr/BW7Tukw=';
