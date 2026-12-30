import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/feed_admission.dart';
import 'package:mixsocial_mobile/src/feed_session_cache.dart';
import 'package:mixsocial_mobile/src/reading_state_store.dart';
import 'package:mixsocial_mobile/src/seen_store.dart';
import 'package:mixsocial_mobile/src/filter_preferences.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/relationship_store.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _profile = ProfileRef(source: SourceId.tieba, id: '17');
const _other = ProfileRef(source: SourceId.xhs, id: '17');
const _author = Author(ref: _profile, id: '17', name: 'Alex');
const _note = FeedItem(
  ref: ContentRef(source: SourceId.xhs, id: 'post'),
  title: 'Note',
  author: Author(ref: _other, id: '17', name: 'Alex'),
  stats: ItemStats(),
  media: [MediaItem(kind: 'image')],
);
const _thread = FeedItem(
  ref: ContentRef(source: SourceId.tieba, id: 'post'),
  title: 'Thread',
  author: _author,
  stats: ItemStats(),
  tags: ['Dart吧'],
);

class _StubXhs implements XhsWebSource {
  XhsSearchFilters _filters = const XhsSearchFilters();
  int browseCalls = 0;

  @override
  SourceId get id => SourceId.xhs;

  @override
  XhsSearchFilters get searchFilters => _filters;

  @override
  void setSearchFilters(XhsSearchFilters value) => _filters = value;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async {
    browseCalls++;
    return FeedPage(items: [_note]);
  }

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async {
    browseCalls++;
    return FeedPage(items: [_note.copyWith(title: 'search:$query')]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubTieba implements TiebaSource {
  @override
  SourceId get id => SourceId.tieba;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async =>
      FeedPage(items: [_thread]);

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async =>
      FeedPage(items: [_thread.copyWith(title: 'search:$query')]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DelayedHistory extends LocalSettings {
  _DelayedHistory() : super(SharedPreferencesAsync());
  final gate = Completer<void>();
  final writes = <String>[];

  @override
  Future<void> addHistory(FeedItem item) async {
    writes.add(item.key);
    if (writes.length == 1) await gate.future;
    await super.addHistory(item);
  }
}

class _DelayedLayoutSettings extends LocalSettings {
  _DelayedLayoutSettings() : super(SharedPreferencesAsync());
  final layoutGates = <SourceId, List<Completer<FeedLayout>>>{};

  @override
  Future<FeedLayout> layoutFor(SourceId source) {
    final gates = layoutGates[source];
    if (gates != null && gates.isNotEmpty) {
      return gates.removeAt(0).future;
    }
    return super.layoutFor(source);
  }
}

class _DelayedRelationshipSettings extends LocalSettings {
  _DelayedRelationshipSettings() : super(SharedPreferencesAsync());
  Completer<Set<String>>? followingGate;
  Completer<Map<String, bool>>? confirmedGate;

  @override
  Future<Set<String>> followingProfiles() {
    final gate = followingGate;
    if (gate != null) {
      followingGate = null;
      return gate.future;
    }
    return super.followingProfiles();
  }

  @override
  Future<Map<String, bool>> confirmedFollowing() {
    final gate = confirmedGate;
    if (gate != null) {
      confirmedGate = null;
      return gate.future;
    }
    return super.confirmedFollowing();
  }
}

class _DelayedPreferenceSettings extends LocalSettings {
  _DelayedPreferenceSettings() : super(SharedPreferencesAsync());
  final hideVideosGate = Completer<void>();
  final densityGate = Completer<void>();
  final readLaterGate = Completer<void>();

  @override
  Future<void> setHideVideos(bool value) => hideVideosGate.future;

  @override
  Future<void> setFeedDensity(FeedDensity value) => densityGate.future;

  @override
  Future<void> setReadLater(FeedItem item, bool value) => readLaterGate.future;
}

final class _GatedPrefsPlatform extends InMemorySharedPreferencesAsync {
  _GatedPrefsPlatform() : super.empty();
  Completer<void>? getStringListGate;
  String? gatedKey;

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) async {
    if (key == gatedKey && getStringListGate != null) {
      final gate = getStringListGate!;
      getStringListGate = null;
      await gate.future;
    }
    return super.getStringList(key, options);
  }
}

String _key(
  String query, {
  SourceId source = SourceId.xhs,
  XhsSearchFilters filters = const XhsSearchFilters(),
}) => FeedSessionCache.sessionKey(source, FeedChannel.hot, query, filters);

FeedSnapshot _snapshot(
  String query, {
  SourceId source = SourceId.xhs,
  XhsSearchFilters filters = const XhsSearchFilters(),
  List<FeedItem>? items,
  Map<SourceId, String>? cursors,
}) => FeedSnapshot(
  source: source,
  channel: FeedChannel.hot,
  query: query,
  filters: filters,
  layout: FeedLayout.list,
  items: items ?? [source == SourceId.tieba ? _thread : _note],
  notices: ['loaded'],
  cursors: cursors ?? {source: 'next'},
  more: {source},
  paginationError: 'retry',
);

void main() {
  late LocalSettings settings;
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    settings = LocalSettings(SharedPreferencesAsync());
  });

  test(
    'seen preference persists, off tracks opens and searches remain unfiltered',
    () async {
      final controller = MixsocialController(
        xhs: _StubXhs(),
        tieba: _StubTieba(),
        settings: settings,
      );
      addTearDown(controller.dispose);
      await controller.recordHistory(_note);
      await controller.refresh();
      expect(controller.items, hasLength(2));
      await controller.setHideSeen(true);
      expect(controller.items.single.key, _thread.key);
      expect(
        await SharedPreferencesAsync().getString('feed.seenMode'),
        'hideSeen',
      );
      final restored = FeedAdmission(
        FilterPreferences(settings),
        controller.seenStore,
      );
      await restored.reload();
      expect(restored.mode, SeenFeedMode.hideSeen);
      controller.enterSearch();
      await controller.search('dart');
      expect(controller.items, hasLength(2));
      await controller.restoreFeed();
      expect(controller.hiddenSeenItems.single.key, _note.key);
      await controller.accountChanged(SourceId.xhs);
      await controller.manualRefresh();
      expect(controller.items, hasLength(2));
    },
  );

  test(
    'library completion changes and explicit unread update admission',
    () async {
      final controller = MixsocialController(
        xhs: _StubXhs(),
        tieba: _StubTieba(),
        settings: settings,
      );
      addTearDown(controller.dispose);
      await controller.recordHistory(_note);
      await controller.historyItems();
      final reading = ReadingStateStore();
      await reading.setCompleted(_note.key, true);
      await controller.historyItems();
      await controller.setHideSeen(true);
      await controller.refresh();
      expect(controller.hiddenSeenItems.single.key, _note.key);
      await reading.setCompleted(_note.key, false);
      await controller.historyItems();
      expect(controller.items, hasLength(2));
      expect(controller.seenStore.isSeen(_note), isFalse);
    },
  );

  test(
    'admission caps hidden buffer, demotes hits and detects cross-source peers',
    () async {
      final store = SeenStore.memory();
      final admission = FeedAdmission(FilterPreferences(settings), store);
      await admission.setMode(SeenFeedMode.hideSeen);
      const title = '一篇关于城市轨道交通规划的报道';
      final peers = [
        _thread.copyWith(title: title),
        _note.copyWith(title: title),
      ];
      expect(admission.apply(peers, enabled: true), hasLength(1));
      final many = List.generate(
        220,
        (i) => FeedItem(
          ref: ContentRef(source: SourceId.tieba, id: '$i'),
          title: '$i',
          author: _author,
          stats: const ItemStats(),
        ),
      );
      many.forEach(store.recordExposure);
      expect(admission.apply(many, enabled: true), isEmpty);
      expect(admission.hiddenSeenItems, hasLength(FeedAdmission.hiddenLimit));
      await admission.setMode(SeenFeedMode.demoteSeen);
      expect(
        admission.apply([many.first, _note], enabled: true).first.key,
        _note.key,
      );
    },
  );

  group('FeedSessionCache', () {
    late FeedSessionCache cache;
    setUp(() => cache = FeedSessionCache());

    test('restoring and replacing promote entries before eviction at 17', () {
      for (var i = 0; i < 16; i++) {
        cache.remember(_snapshot('$i'));
      }
      expect(cache.restore(_key('0')), isNotNull);
      cache.remember(_snapshot('1', items: [_note.copyWith(title: 'updated')]));
      cache.remember(_snapshot('16'));
      expect(cache.restore(_key('2')), isNull);
      expect(cache.restore(_key('0')), isNotNull);
      expect(cache.restore(_key('1'))!.items.single.title, 'updated');
      for (var i = 3; i <= 16; i++) {
        expect(cache.restore(_key('$i')), isNotNull);
      }
    });

    test('snapshots isolate mutable lists and pagination state', () {
      final items = [_note];
      final cursors = {SourceId.xhs: 'before'};
      cache.remember(_snapshot('term', items: items, cursors: cursors));
      items.clear();
      cursors.clear();
      cache.remember(_snapshot('term', items: []));
      final saved = cache.restore(_key('term'))!;
      expect(saved.items.single.key, _note.key);
      expect(saved.cursors, {SourceId.xhs: 'before'});
      expect(saved.more, {SourceId.xhs});
      expect(saved.notices, ['loaded']);
      expect(saved.paginationError, 'retry');
      expect(saved.items.clear, throwsUnsupportedError);
    });

    test('switching accounts drops source and mixed pointers only', () {
      final mixed = _key('', source: SourceId.all);
      final search = _key('term');
      final tieba = _key('term', source: SourceId.tieba);
      cache
        ..remember(_snapshot('', source: SourceId.all))
        ..markHome(SourceId.all, FeedChannel.hot, mixed)
        ..remember(_snapshot('term'))
        ..markSearch(search)
        ..remember(_snapshot('term', source: SourceId.tieba));
      expect(cache.homeSession, mixed);
      expect(cache.searchSession, search);
      cache.removeBySource(SourceId.xhs);
      expect(cache.homeSession, isNull);
      expect(cache.searchSession, isNull);
      expect(cache.homeSource, SourceId.all);
      expect(cache.homeChannel, FeedChannel.hot);
      expect(cache.restore(mixed), isNull);
      expect(cache.restore(search), isNull);
      expect(cache.restore(tieba)!.source, SourceId.tieba);
    });

    test('only searches include XHS filters in the key', () {
      const query = 'a|b,"c"';
      const newest = XhsSearchFilters(sortBy: '最新');
      const video = XhsSearchFilters(noteType: '视频');
      expect(_key('', filters: newest), _key(''));
      expect({
        _key(query),
        _key(query, filters: newest),
        _key(query, filters: video),
        _key(query, source: SourceId.all),
        _key('other'),
        FeedSessionCache.sessionKey(
          SourceId.xhs,
          FeedChannel.recommend,
          query,
          const XhsSearchFilters(),
        ),
      }, hasLength(6));
      cache
        ..remember(_snapshot(query, filters: newest))
        ..remember(_snapshot(query, filters: video));
      expect(cache.restore(_key(query, filters: newest))!.filters, newest);
      expect(cache.restore(_key(query, filters: video))!.filters, video);
    });
  });

  group('RelationshipStore', () {
    late RelationshipStore store;
    late int notifications;
    setUp(() {
      notifications = 0;
      store = RelationshipStore(settings)..addListener(() => notifications++);
    });
    tearDown(() => store.dispose());

    test(
      'only the latest read publishes and confirmed writes supersede reads',
      () async {
        final first = Completer<bool>();
        final reading = store.readFollowing(_profile, () => first.future);
        expect(await store.readFollowing(_profile, () async => true), isTrue);
        first.complete(false);
        expect(await reading, isTrue);
        expect(notifications, 1);

        final stale = Completer<bool>();
        final lateRead = store.readFollowing(_profile, () => stale.future);
        await store.follow(_profile, false, () async {});
        stale.complete(true);
        expect(await lateRead, isFalse);
        expect(store.isFollowing(_profile, observed: true), isFalse);
        expect(notifications, 2);
        expect(await settings.confirmedFollowing(), {_profile.key: false});
      },
    );

    test(
      'normalized forum names share one lock and one read version',
      () async {
        final lookup = Completer<bool>();
        final read = store.forumFollowing('Dart吧', (_) => lookup.future);
        final pending = Completer<void>();
        final write = store.followForum(' DART ', true, (name, value) {
          expect(name, 'dart');
          expect(value, isTrue);
          return pending.future;
        });
        await expectLater(
          store.followForum('dart吧', false, (_, _) => fail('duplicate')),
          throwsStateError,
        );
        await expectLater(
          store.forumFollowing('DART', (_) => fail('pending')),
          throwsStateError,
        );
        pending.complete();
        await write;
        lookup.complete(false);
        expect(await read, isTrue);
        expect(store.confirmedForumFollowing('Dart吧'), isTrue);
        expect(notifications, 1);
      },
    );

    test(
      'failed writes release locks and pending reads use confirmed values',
      () async {
        await store.follow(_profile, true, () async {});
        final pending = Completer<void>();
        final writing = store.follow(_profile, false, () => pending.future);
        expect(
          await store.readFollowing(_profile, () => fail('pending')),
          isTrue,
        );
        await expectLater(
          store.follow(_profile, false, () => fail('duplicate')),
          throwsStateError,
        );
        pending.completeError(StateError('rejected'));
        await expectLater(writing, throwsStateError);
        expect(store.isFollowing(_profile), isTrue);
        await store.follow(_profile, false, () async {});
        expect(store.isFollowing(_profile), isFalse);
        expect(notifications, 2);
      },
    );

    test(
      'stale completion cannot release a replacement account lock',
      () async {
        final old = Completer<void>();
        final stale = store.follow(_profile, true, () => old.future);
        store.invalidateSource(SourceId.tieba);
        final current = Completer<void>();
        final writing = store.follow(_profile, false, () => current.future);
        old.complete();
        await expectLater(stale, throwsStateError);
        await expectLater(
          store.follow(_profile, true, () => fail('duplicate')),
          throwsStateError,
        );
        expect(await settings.confirmedFollowing(), isEmpty);
        expect(notifications, 1);
        current.complete();
        await writing;
        expect(await settings.confirmedFollowing(), {_profile.key: false});
        expect(notifications, 2);
      },
    );

    test(
      'invalidation rejects old reads and retains unrelated profiles',
      () async {
        await settings.mergeFollowingProfiles([_profile.key, _other.key]);
        await store.reload();
        expect(store.isFollowing(_profile), isTrue);
        await store.followForum('dart', true, (_, _) async {});
        final result = Completer<bool>();
        final author = store.readFollowing(_profile, () => result.future);
        final forum = store.forumFollowing('dart', (_) => result.future);
        store.invalidateSource(SourceId.tieba);
        final rejected = [
          expectLater(author, throwsStateError),
          expectLater(forum, throwsStateError),
        ];
        result.complete(true);
        await Future.wait(rejected);
        expect(store.confirmedForumFollowing('dart'), isNull);
        expect(store.isFollowing(_profile), isFalse);
        expect(store.isFollowing(_other), isTrue);
        expect(store.generation(SourceId.tieba), 1);
        expect(store.generation(SourceId.xhs), 0);
        expect(notifications, 3);
      },
    );
  });

  group('FilterPreferences', () {
    late FilterPreferences filters;
    setUp(() => filters = FilterPreferences(settings));

    test(
      'blocks authors by source and normalizes forum and keyword filters',
      () async {
        await filters.setAuthorBlocked(_author, true);
        expect(filters.isAuthorBlocked(_profile), isTrue);
        expect(filters.isAuthorBlocked(_other), isFalse);
        expect(filters.prepareItems([_thread, _note]).single.key, _note.key);
        await filters.setAuthorBlocked(_author, false);
        expect(await filters.setForumBlocked('  ', true), isFalse);
        expect(await filters.setForumBlocked(' DART吧 ', true), isTrue);
        expect(filters.isForumBlocked('dart'), isTrue);
        expect(filters.isItemBlocked(_thread), isTrue);
        expect(filters.isItemBlocked(_note.copyWith(tags: ['Dart吧'])), isFalse);
        await filters.setForumBlocked('dart', false);
        expect(filters.isItemBlocked(_thread), isFalse);
        expect(await filters.setKeywordBlocked(' ', true), isFalse);
        await filters.setKeywordBlocked(' SPAM ', true);
        expect(filters.blockedKeywords, {'spam'});
        expect(
          filters.isItemBlocked(_note.copyWith(title: 'spam title')),
          isTrue,
        );
        expect(
          filters.isItemBlocked(_thread.copyWith(summary: 'SpAm')),
          isTrue,
        );
        await filters.setKeywordBlocked('spam', false);
        expect(filters.blockedKeywords, isEmpty);
      },
    );

    test(
      'videos are filtered before stripping media without modifying input',
      () async {
        final video = _thread.copyWith(media: [const MediaItem(kind: 'video')]);
        await filters.setHideMedia(true);
        expect(filters.prepareItems([video]).single.media, isEmpty);
        await filters.setHideVideos(true);
        final visible = filters.prepareItems([video, _note]);
        expect(visible.single.key, _note.key);
        expect(visible.single.media, isEmpty);
        expect(_note.media.single.kind, 'image');
        expect(video.media.single.kind, 'video');
        await filters.setHideMedia(false);
        expect(filters.prepareItems([_note]).single.media, _note.media);
      },
    );

    test(
      'comment trees prune blocked subtrees and strip media at every depth',
      () async {
        FeedComment comment(
          String body, {
          Author? author,
          List<FeedComment> replies = const [],
        }) => FeedComment(
          ref: ContentRef(source: SourceId.xhs, id: body),
          author: author ?? _note.author,
          body: body,
          media: _note.media,
          replies: replies,
        );
        final blocked = comment(
          'blocked',
          author: _author,
          replies: [comment('orphan')],
        );
        final spam = comment('SPAM');
        final parent = comment(
          'parent',
          replies: [
            blocked,
            spam,
            comment('keep', replies: [spam, blocked, comment('leaf')]),
          ],
        );
        await filters.setAuthorBlocked(_author, true);
        await filters.setKeywordBlocked('spam', true);
        await filters.setHideMedia(true);
        final root = filters.prepareComments([blocked, parent, spam]).single;
        final reply = root.replies.single;
        final leaf = reply.replies.single;
        expect([root.body, reply.body, leaf.body], ['parent', 'keep', 'leaf']);
        expect([root.media, reply.media, leaf.media], everyElement(isEmpty));
        expect(parent.replies, hasLength(3));
        expect(parent.media, isNotEmpty);
      },
    );

    test(
      'saved keys overlay stale snapshots independently of platform favorites',
      () async {
        final stale = _note.copyWith(localSaved: true, favorited: true);
        expect(filters.prepareItems([stale]).single.localSaved, isFalse);
        await filters.setLocalSaved(_note, true);
        expect(filters.isSaved(_note), isTrue);
        expect(filters.isSaved(_thread), isFalse);
        final prepared = filters.prepareItems([_note]).single;
        expect(prepared.localSaved, isTrue);
        expect(prepared.favorited, isFalse);
        await filters.setLocalSaved(_note, false);
        expect(filters.prepareItems([stale]).single.favorited, isTrue);
        expect(filters.isSaved(_note), isFalse);
        expect(await settings.savedItems(), isEmpty);
      },
    );

    test(
      'reload replaces filters, saved keys and unread mixing preferences',
      () async {
        await filters.setSourceWeight(SourceId.xhs, 9);
        await filters.recordHistory(_note);
        expect(filters.readKeys, isNull);
        await filters.setUnreadFirst(true);
        expect(filters.readKeys, {_note.key});
        expect(filters.sourceWeights[SourceId.xhs], 3);
        await settings.setAuthorBlocked(_author, true);
        await settings.setForumBlocked('Dart', true);
        await settings.setKeywordBlocked('SPAM', true);
        await settings.setHideVideos(true);
        await settings.setHideMedia(true);
        await settings.setSaved(_note, true);
        await settings.setSourceWeight(SourceId.xhs, 2);
        await settings.clearHistory();
        await settings.addHistory(_thread);
        await filters.reload();
        expect(filters.readKeys, {_thread.key});
        expect(filters.sourceWeights[SourceId.xhs], 2);
        expect(filters.blockedAuthors.single.ref.key, _profile.key);
        expect(filters.blockedForums, {'dart'});
        expect(filters.blockedKeywords, {'spam'});
        expect(filters.hideVideos, isTrue);
        expect(filters.hideMedia, isTrue);
        expect(filters.prepareItems([_note]).single.localSaved, isTrue);
        await settings.setSaved(_note, false);
        await settings.setUnreadFirst(false);
        await filters.reload();
        expect(filters.isSaved(_note), isFalse);
        expect(filters.readKeys, isNull);
      },
    );

    test(
      'setLocalSaved syncs in-memory state on disk success even if checkAccount throws',
      () async {
        await expectLater(
          filters.setLocalSaved(
            _note,
            true,
            checkAccount: () => throw StateError('账号已切换'),
          ),
          throwsStateError,
        );
        expect(await settings.savedItems(), hasLength(1));
        expect(filters.isSaved(_note), isTrue);
      },
    );

    test(
      'history marks read synchronously and serializes writes through failure',
      () async {
        final delayed = _DelayedHistory();
        final preferences = FilterPreferences(delayed)..unreadFirst = true;
        sourceDiagnostics.clear();
        addTearDown(sourceDiagnostics.clear);
        final first = preferences.recordHistory(_note);
        expect(preferences.readKeys, {_note.key});
        final second = preferences.recordHistory(_thread);
        expect(preferences.readKeys, {_note.key, _thread.key});
        await Future<void>.delayed(Duration.zero);
        expect(delayed.writes, [_note.key]);
        delayed.gate.completeError(StateError('disk full'));
        await first;
        expect(sourceDiagnostics.events.single.source, SourceId.xhs);
        await second;
        expect(delayed.writes, [_note.key, _thread.key]);
        expect((await delayed.historyItems()).single.key, _thread.key);
      },
    );

    test('queued history clear precedes later reads', () async {
      final delayed = _DelayedHistory();
      final preferences = FilterPreferences(delayed)..unreadFirst = true;
      final first = preferences.recordHistory(_note);
      final clear = preferences.clearHistory();
      final last = preferences.recordHistory(_thread);
      delayed.gate.complete();
      await Future.wait([first, clear, last]);
      expect(preferences.readKeys, {_thread.key});
      expect((await delayed.historyItems()).single.key, _thread.key);
    });

    test(
      'clearHistory clears readKeys and recordHistory bounds to 100',
      () async {
        await filters.setUnreadFirst(true);
        for (var i = 0; i < 105; i++) {
          await filters.recordHistory(
            FeedItem(
              ref: ContentRef(source: SourceId.xhs, id: 'n$i'),
              title: 'Note $i',
              author: _note.author,
              stats: const ItemStats(),
            ),
          );
        }
        expect(filters.readKeys, hasLength(100));
        expect(filters.readKeys, isNot(contains('xhs:n0')));
        expect(filters.readKeys, contains('xhs:n104'));
        await filters.clearHistory();
        expect(filters.readKeys, isEmpty);
        expect(await settings.historyItems(), isEmpty);
      },
    );
  });

  group('FeedSession & LocalSettings & MixsocialController regression', () {
    test(
      'selectSource aborts across layoutFor await on rapid ABA and concurrent changes',
      () async {
        final delayed = _DelayedLayoutSettings();
        final firstTieba = Completer<FeedLayout>();
        final secondTieba = Completer<FeedLayout>();
        final xhsGate = Completer<FeedLayout>();
        delayed.layoutGates[SourceId.tieba] = [firstTieba, secondTieba];
        delayed.layoutGates[SourceId.xhs] = [xhsGate];
        var cacheMisses = 0;
        final session = FeedSession(
          settings: delayed,
          preferences: FilterPreferences(delayed),
          xhs: _StubXhs(),
          onCacheMiss: () async => cacheMisses++,
          selectedSources: (_) => const [],
          refreshLimit: (_) => const Duration(seconds: 2),
          onChanged: () {},
        );
        final first = session.selectSource(SourceId.tieba);
        final middle = session.selectSource(SourceId.xhs);
        final last = session.selectSource(SourceId.tieba);
        secondTieba.complete(FeedLayout.masonry);
        await last;
        expect(session.source, SourceId.tieba);
        expect(session.layout, FeedLayout.masonry);
        expect(cacheMisses, 1);
        // Completing the stale ABA requests must not clobber layout or refetch.
        firstTieba.complete(FeedLayout.list);
        xhsGate.complete(FeedLayout.list);
        await Future.wait([first, middle]);
        expect(session.source, SourceId.tieba);
        expect(session.layout, FeedLayout.masonry);
        expect(cacheMisses, 1);

        // Concurrent selectChannel during selectSource layoutFor must also cancel it.
        final xhsGate2 = Completer<FeedLayout>();
        delayed.layoutGates[SourceId.xhs] = [xhsGate2];
        final switching = session.selectSource(SourceId.xhs);
        await session.selectChannel(FeedChannel.hot);
        xhsGate2.complete(FeedLayout.list);
        await switching;
        expect(session.channel, FeedChannel.hot);
        expect(cacheMisses, 2);
      },
    );

    test(
      'restore keeps current layout on same source and reloads layout on source change',
      () async {
        final xhs = _StubXhs();
        final tieba = _StubTieba();
        final controller = MixsocialController(
          xhs: xhs,
          tieba: tieba,
          settings: settings,
        );
        addTearDown(controller.dispose);
        await controller.selectSource(SourceId.xhs);
        expect(controller.layout, FeedLayout.masonry);
        await controller.selectChannel(FeedChannel.hot);
        // Toggle layout to list on xhs; restoring recommend snapshot must keep list.
        await controller.toggleLayout();
        expect(controller.layout, FeedLayout.list);
        await controller.selectChannel(FeedChannel.recommend);
        expect(controller.layout, FeedLayout.list);

        // Enter search, switch search source to tieba (persisted masonry), then restore home (xhs=list).
        await settings.setLayout(SourceId.tieba, FeedLayout.masonry);
        controller.enterSearch();
        await controller.selectSource(SourceId.tieba, preserveSearch: true);
        await controller.search('dart');
        expect(controller.source, SourceId.tieba);
        expect(controller.layout, FeedLayout.masonry);
        await controller.restoreFeed();
        expect(controller.source, SourceId.xhs);
        expect(controller.layout, FeedLayout.list);
        // Re-entering search switches back to tieba and loads tieba's layout.
        controller.enterSearch();
        await Future<void>.delayed(Duration.zero);
        expect(controller.source, SourceId.tieba);
        expect(controller.layout, FeedLayout.masonry);
      },
    );

    test(
      'LocalSettings serializes clearAccountState, setFollowing and mergeFollowingProfiles',
      () async {
        final platform = _GatedPrefsPlatform();
        SharedPreferencesAsyncPlatform.instance = platform;
        final serialized = LocalSettings(SharedPreferencesAsync());
        await serialized.setFollowing(_other, true);
        await serialized.setFollowing(_profile, true);
        final gate = Completer<void>();
        platform
          ..gatedKey = 'relationships.following'
          ..getStringListGate = gate;
        const zhihuAuthor = ProfileRef(source: SourceId.zhihu, id: '9');
        final clearing = serialized.clearAccountState(SourceId.xhs);
        final following = serialized.setFollowing(zhihuAuthor, true);
        final merging = serialized.mergeFollowingProfiles(['tieba:88']);
        gate.complete();
        await Future.wait([clearing, following, merging]);
        final profiles = await serialized.followingProfiles();
        expect(profiles, isNot(contains(_other.key)));
        expect(
          profiles,
          containsAll([_profile.key, zhihuAuthor.key, 'tieba:88']),
        );
        final confirmed = await serialized.confirmedFollowing();
        expect(confirmed, isNot(contains(_other.key)));
        expect(confirmed[zhihuAuthor.key], isTrue);
      },
    );

    test(
      'RelationshipStore reload does not clobber newer in-memory follow mutations',
      () async {
        final delayed = _DelayedRelationshipSettings();
        final store = RelationshipStore(delayed);
        addTearDown(store.dispose);
        final followingGate = Completer<Set<String>>();
        final confirmedGate = Completer<Map<String, bool>>();
        delayed
          ..followingGate = followingGate
          ..confirmedGate = confirmedGate;
        final reloading = store.reload();
        await store.follow(_profile, true, () async {});
        expect(store.isFollowing(_profile), isTrue);
        followingGate.complete(<String>{});
        confirmedGate.complete(<String, bool>{});
        await reloading;
        expect(store.isFollowing(_profile), isTrue);
      },
    );

    test(
      'MixsocialController guards against use-after-dispose and clears history readKeys',
      () async {
        final delayed = _DelayedPreferenceSettings();
        final xhs = _StubXhs();
        final controller = MixsocialController(
          xhs: xhs,
          tieba: _StubTieba(),
          settings: delayed,
        );
        await controller.setUnreadFirst(true);
        await controller.recordHistory(_note);
        await controller.clearHistory();
        expect(await delayed.historyItems(), isEmpty);

        final hideVideos = controller.setHideVideos(false);
        final density = controller.setDensity(FeedDensity.compact);
        final readLater = controller.setReadLater(_note, true);
        controller.dispose();
        delayed.hideVideosGate.complete();
        delayed.densityGate.complete();
        delayed.readLaterGate.complete();
        await Future.wait([hideVideos, density, readLater]);
        expect(xhs.browseCalls, 0);
      },
    );

    test(
      'setCompleted, markCompleted and markUnread keep completion state and SeenStore synchronized',
      () async {
        final controller = MixsocialController(
          xhs: _StubXhs(),
          tieba: _StubTieba(),
          settings: settings,
        );
        addTearDown(controller.dispose);
        var notifications = 0;
        controller.addListener(() => notifications++);

        await controller.recordHistory(_note);
        await controller.setCompleted(_note, true);
        expect(controller.seenStore.isSeen(_note), isTrue);
        expect((await ReadingStateStore().all())[_note.key]?.completed, isTrue);
        expect(notifications, 1);

        await controller.setHideSeen(true);
        await controller.refresh();
        expect(controller.hiddenSeenItems.single.key, _note.key);

        await controller.setCompleted(_note, false);
        expect(controller.seenStore.isSeen(_note), isFalse);
        expect(
          (await ReadingStateStore().all())[_note.key]?.completed,
          isFalse,
        );
        expect(controller.items.map((item) => item.key), contains(_note.key));

        // Direct markCompleted syncs _completion so an external unread change
        // observed by historyItems() triggers markUnread.
        controller.markCompleted(_note);
        expect(controller.seenStore.isSeen(_note), isTrue);
        await ReadingStateStore().setCompleted(_note.key, false);
        await controller.historyItems();
        expect(controller.seenStore.isSeen(_note), isFalse);

        // Guard setCompleted across account switch.
        final platform = _GatedPrefsPlatform();
        SharedPreferencesAsyncPlatform.instance = platform;
        final other = MixsocialController(
          xhs: _StubXhs(),
          tieba: _StubTieba(),
          settings: LocalSettings(SharedPreferencesAsync()),
        );
        addTearDown(other.dispose);
        final pending = other.setCompleted(_note, true);
        await other.accountChanged(SourceId.xhs);
        await pending;
        expect(other.seenStore.isSeen(_note), isFalse);
      },
    );
  });
}
