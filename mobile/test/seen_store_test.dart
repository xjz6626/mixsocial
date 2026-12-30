import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/seen_store.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

FeedItem item(
  String id, {
  SourceId source = SourceId.tieba,
  String title = '',
}) => FeedItem(
  ref: ContentRef(source: source, id: id),
  title: title,
  author: Author(
    ref: ProfileRef(source: source, id: 'u'),
    id: 'u',
    name: '作者',
  ),
  stats: const ItemStats(),
);

void main() {
  late DateTime now;
  late SeenStore store;
  setUp(() {
    now = DateTime.utc(2026);
    store = SeenStore.memory(clock: () => now);
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });
  tearDown(() => store.close());

  test(
    'canonical keys ignore tracking and distinguish topics, notes, answers and questions',
    () {
      final key = ContentIdentity.canonicalKeyForRef;
      expect(
        key(
          const ContentRef(
            source: SourceId.tieba,
            id: '42?fr=app#1',
            token: 'extra',
          ),
        ),
        'tieba:thread:42',
      );
      expect(
        key(
          const ContentRef(
            source: SourceId.tieba,
            id: '42',
            token: 'tieba-hottopic',
          ),
        ),
        'tieba:topic:42',
      );
      expect(
        key(
          const ContentRef(
            source: SourceId.xhs,
            id: '',
            url: 'https://www.xiaohongshu.com/explore/AF12?xsec_token=123',
            token: 'secret',
          ),
        ),
        'xhs:note:af12',
      );
      expect(
        key(
          const ContentRef(source: SourceId.zhihu, id: '42', token: 'question'),
        ),
        'zhihu:question:42',
      );
      for (final answer in ['7', '8']) {
        expect(
          key(
            ContentRef(
              source: SourceId.zhihu,
              id: answer,
              parentId: '42',
              url:
                  'https://www.zhihu.com/question/42/answer/$answer?utm_source=x',
            ),
          ),
          'zhihu:answer:$answer',
        );
      }
      expect(
        key(
          const ContentRef(source: SourceId.zhihu, id: '42', kind: 'article'),
        ),
        'zhihu:article:42',
      );
    },
  );

  test(
    'TTL tiers expire independently, later exposures cannot shorten a completion',
    () {
      final a = item('1'), b = item('2'), c = item('3');
      store.recordExposure(a);
      store.recordOpen(b);
      store.markCompleted(c);
      now = now.add(const Duration(days: 13));
      expect(store.isSeen(a), isTrue);
      store.recordExposure(c);
      now = now.add(const Duration(days: 1));
      expect(store.isSeen(a), isFalse);
      expect(store.isSeen(b), isTrue);
      now = now.add(const Duration(days: 76));
      expect(store.isSeen(b), isFalse);
      expect(store.isSeen(c), isTrue);
      now = now.add(const Duration(days: 90));
      expect(store.isSeen(c), isFalse);
    },
  );

  test(
    'NFKC, case, width and punctuation match across sources for 72 hours',
    () {
      final a = item('1', title: 'ＡＢＣ ①，城市轨道交通建设计划ﬀ');
      final b = item('2', source: SourceId.xhs, title: 'abc1城市轨道交通建设计划ff!');
      store.recordExposure(a);
      expect(store.isSeen(b), isTrue);
      expect(
        store.isSeen(item('3', source: SourceId.zhihu, title: '本周美术展览正式向市民开放')),
        isFalse,
      );
      now = now.add(const Duration(hours: 72));
      expect(store.isSeen(b), isFalse);
      expect(store.isSeen(a), isTrue);
      expect(TitleFingerprint.fromTitle('测试abc1234！！'), isNull);
      expect(
        TitleFingerprint.fromTitle('Café 城市轨道交通建设计划')!.hash,
        TitleFingerprint.fromTitle('Cafe\u0301城市轨道交通建设计划')!.hash,
      );
    },
  );

  test(
    'band retrieval verifies distance and same-source answers stay distinct',
    () {
      final index = SimilarityIndex();
      const original = TitleFingerprint(1, 0);
      index.add('a', SourceId.tieba, original, 10);
      expect(
        index.contains(SourceId.xhs, const TitleFingerprint(2, 0x100010001), 0),
        isTrue,
      );
      expect(
        index.contains(SourceId.xhs, const TitleFingerprint(2, 15), 0),
        isFalse,
      );
      expect(index.contains(SourceId.tieba, original, 0), isFalse);
      const title = '同一个问题有许多不同的回答';
      store.recordOpen(item('1', source: SourceId.zhihu, title: title));
      expect(
        store.isSeen(item('2', source: SourceId.zhihu, title: title)),
        isFalse,
      );
      store.recordOpen(item('3', title: '早上好'));
      expect(
        store.isSeen(item('4', source: SourceId.xhs, title: '早上好')),
        isFalse,
      );
    },
  );

  group('SQLite', () {
    late String path;
    late Database db;
    Future<void> open() async {
      store = await SeenStore.open(
        factory: databaseFactoryFfi,
        databasePath: path,
        clock: () => now,
        preferences: SharedPreferencesAsync(),
      );
      db = await databaseFactoryFfi.openDatabase(path);
    }

    setUp(() async {
      final dir = await Directory('build').createTemp('seen-');
      addTearDown(() => dir.delete(recursive: true));
      path = '${dir.path}/mixsocial_seen.db';
      await open();
    });

    test(
      '32 pending events and a quiet 500ms both trigger automatic transactions',
      () async {
        final a = item('1');
        for (var i = 0; i < 31; i++) {
          store.recordExposure(a);
        }
        expect(await db.query('seen_items'), isEmpty);
        store.recordExposure(a);
        await Future<void>.delayed(Duration.zero);
        expect((await db.query('seen_items')).single['exposure_count'], 32);
        store.recordOpen(a);
        await Future<void>.delayed(const Duration(milliseconds: 550));
        expect((await db.query('seen_items')).single['open_count'], 1);
      },
    );

    test(
      'overlay coalesces writes, survives reopen and unread clears every tier and band',
      () async {
        const title = '城市轨道交通建设计划最新进展';
        final a = item('1', title: title);
        final b = item('2', source: SourceId.xhs, title: title);
        store.recordExposure(a);
        store.recordExposure(a);
        store.recordOpen(a);
        store.markCompleted(a);
        expect(store.isSeen(a), isTrue);
        expect(await db.query('seen_items'), isEmpty);
        await store.flush();
        final row = (await db.query('seen_items')).single;
        expect(row['exposure_count'], 2);
        expect(row['open_count'], 1);
        expect(await db.query('seen_bands'), hasLength(4));
        await store.close();
        await open();
        expect(store.isSeen(b), isTrue);
        store.markUnread(a);
        expect(store.isSeen(a), isFalse);
        expect(store.isSeen(b), isFalse);
        await store.flush();
        expect(await db.query('seen_bands'), isEmpty);
        final unread = (await db.query('seen_items')).single;
        for (final key in ['exposed_at', 'opened_at', 'completed_at']) {
          expect(unread[key], isNull);
        }
        await store.close();
        await open();
        expect(store.isSeen(a), isFalse);
        store.recordExposure(a);
        expect(store.isSeen(a), isTrue);
        now = now.add(const Duration(days: 14));
        await store.flush();
        expect(await db.query('seen_items'), isEmpty);
        expect(await db.query('seen_bands'), isEmpty);
      },
    );

    test(
      'switch drops pending writes and active similarity only for that provider',
      () async {
        final a = item('1', title: '城市轨道交通建设计划最新进展');
        final other = item('2', source: SourceId.xhs);
        final old = store.scopeFor(SourceId.tieba);
        store.recordOpen(a);
        await store.flush();
        store.recordExposure(item('pending'));
        store.recordExposure(other);
        await store.invalidateScope(SourceId.tieba);
        expect(store.scopeFor(SourceId.tieba), isNot(old));
        expect(store.isSeen(a), isFalse);
        expect(
          store.isSeen(item('3', source: SourceId.xhs, title: a.title)),
          isFalse,
        );
        await store.close();
        await open();
        expect(store.isSeen(a), isFalse);
        expect(store.isSeen(other), isTrue);
        expect(
          await db.query('seen_items', where: "item_key LIKE '%pending'"),
          isEmpty,
        );
      },
    );

    test('expiry and 50000 row retention apply per scope', () async {
      await db.rawInsert(
        '''
        WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM numbers WHERE n<50001)
        INSERT INTO seen_items(scope_id,item_key,source,first_seen_at,last_seen_at,expires_at,exposure_count,open_count)
        SELECT ?, 'tieba:thread:'||n, 'tieba',n,n,?,1,0 FROM numbers
      ''',
        [
          store.scopeFor(SourceId.tieba),
          now.add(const Duration(days: 1)).millisecondsSinceEpoch,
        ],
      );
      store.recordOpen(item('other', source: SourceId.xhs));
      await store.flush();
      expect(
        (await db.rawQuery('SELECT count(*) AS n FROM seen_items')).single['n'],
        50001,
      );
      expect(
        await db.query('seen_items', where: "item_key='tieba:thread:1'"),
        isEmpty,
      );
      now = now.add(const Duration(days: 1));
      // Empty flush short-circuits instead of opening an idle DB transaction.
      await store.flush();
      expect(
        (await db.rawQuery('SELECT count(*) AS n FROM seen_items')).single['n'],
        50001,
      );
      store.recordOpen(item('other', source: SourceId.xhs));
      await store.flush();
      expect((await db.query('seen_items')).single['source'], 'xhs');
    });

    test(
      'invalidateScope cleans old scope rows and bands from SQLite and prune removes orphans',
      () async {
        final a = item('1', title: '城市轨道交通建设计划最新进展');
        final b = item('2', source: SourceId.xhs, title: '本周美术展览正式向市民开放');
        store.recordOpen(a);
        store.recordOpen(b);
        await store.flush();
        expect(await db.query('seen_items'), hasLength(2));
        expect(await db.query('seen_bands'), hasLength(8));

        await store.invalidateScope(SourceId.tieba);
        expect(
          await db.query(
            'seen_items',
            where: 'source = ?',
            whereArgs: ['tieba'],
          ),
          isEmpty,
        );
        expect(
          await db.query('seen_bands', where: "scope_id LIKE 'tieba:%'"),
          isEmpty,
        );
        expect((await db.query('seen_items')).single['source'], 'xhs');

        await db.insert('seen_items', {
          'scope_id': 'xhs:999',
          'item_key': 'xhs:note:orphan',
          'source': 'xhs',
          'first_seen_at': now.millisecondsSinceEpoch,
          'last_seen_at': now.millisecondsSinceEpoch,
          'exposure_count': 1,
          'open_count': 0,
          'expires_at': now
              .add(const Duration(days: 10))
              .millisecondsSinceEpoch,
        });
        store.recordExposure(b);
        await store.flush();
        expect(
          await db.query('seen_items', where: "scope_id = 'xhs:999'"),
          isEmpty,
        );
      },
    );

    test(
      'close serializes pending flush, ignores later records and handles DB errors safely',
      () async {
        final beforeClose = item('before-close');
        final afterClose = item('after-close');
        store.recordExposure(beforeClose);
        final closing = store.close();
        store.recordExposure(afterClose);
        final secondClose = store.close();
        await Future.wait([closing, secondClose]);
        await store.flush();

        await open();
        expect(store.isSeen(beforeClose), isTrue);
        expect(store.isSeen(afterClose), isFalse);

        sourceDiagnostics.clear();
        addTearDown(sourceDiagnostics.clear);
        await db.execute('DROP TABLE seen_items');
        store.recordExposure(item('broken'));
        await store.flush();
        await store.close();
        expect(
          sourceDiagnostics.events.any((e) => e.operation == '缓存写入'),
          isTrue,
        );
      },
    );
  });
}
