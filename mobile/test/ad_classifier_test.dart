import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/ad_classifier.dart';
import 'package:mixsocial_mobile/src/ad_feedback_store.dart';
import 'package:mixsocial_mobile/src/filter_preferences.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FailingLoadPreferences extends SharedPreferencesAsync {
  @override
  Future<String?> getString(String key) {
    if (key == 'filters.adSensitivity') {
      return Future<String?>.error(StateError('prefs unavailable'));
    }
    return super.getString(key);
  }
}

FeedItem post(
  int id, {
  String author = 'writer',
  String text = '',
  CommercialSignals? signals,
}) => FeedItem(
  ref: ContentRef(source: SourceId.xhs, id: '$id'),
  title: text,
  author: Author(
    ref: ProfileRef(source: SourceId.xhs, id: author),
    id: author,
    name: '用户',
  ),
  stats: const ItemStats(),
  commercialSignals: signals,
);

FeedComment comment(String author, {bool pinned = false}) => FeedComment(
  ref: const ContentRef(source: SourceId.xhs, id: 'c'),
  body: '立即购买 https://u.jd.com/abc',
  author: post(1, author: author).author,
  commercialSignals: CommercialSignals(pinned: pinned),
);

void main() {
  const standard = AdClassifier();
  const strict = AdClassifier(sensitivity: AdSensitivity.strict);
  const conservative = AdClassifier(sensitivity: AdSensitivity.conservative);
  const off = AdClassifier(sensitivity: AdSensitivity.off);

  test('one family never collapses even at threshold', () {
    for (final item in [
      post(1, text: '苹果 199元 #测评'),
      post(7, text: '#品牌合作'),
      post(2, signals: const CommercialSignals(pinned: true, mcn: true)),
      post(
        3,
        signals: const CommercialSignals(
          shoppingTags: ['shop'],
          productCard: true,
        ),
      ),
      post(
        4,
        text: 'https://s.click.taobao.com/a https://u.jd.com/b',
        signals: const CommercialSignals(affiliateMarkers: ['aff_id']),
      ),
      post(5, text: '优惠券 到手价 领券 返利'),
      post(6, text: '立即购买 https://u.jd.com.example.com'),
    ]) {
      expect(strict.classify(item).collapsed, isFalse, reason: item.title);
    }
    expect(
      strict
          .classify(post(1), comments: [comment('other', pinned: true)])
          .collapsed,
      isFalse,
    );
    expect(
      strict.classify(post(1), comments: [comment('other')]).matchedSignals,
      isEmpty,
    );
  });

  test(
    'disclosure overrides thresholds, paid toggle independent of sensitivity',
    () {
      for (final signals in [
        const CommercialSignals(sponsored: true),
        const CommercialSignals(explicitAd: true),
      ]) {
        final item = post(1, signals: signals);
        expect(conservative.classify(item).collapsed, isTrue);
        expect(conservative.classify(item).score, greaterThanOrEqualTo(85));
        expect(off.classify(item).collapsed, isFalse);
      }
      final paid = post(2, signals: const CommercialSignals(paidContent: true));
      expect(strict.classify(paid).collapsed, isFalse);
      const paidOnly = AdClassifier(
        sensitivity: AdSensitivity.off,
        hidePaidContent: true,
      );
      expect(paidOnly.classify(paid).collapsed, isTrue);
      expect(
        paidOnly.classify(post(3, text: '盐选专栏')).category,
        AdCategory.paidContent,
      );
    },
  );

  test('thresholds, normalization, merchant domains and criticism', () {
    final low = post(1, text: '立即下单 限时优惠');
    expect(standard.classify(low).collapsed, isFalse);
    expect(strict.classify(low).collapsed, isTrue);
    final medium = post(2, text: '立​即购买 加 Ｖ·Ｘ：abc123');
    expect(standard.classify(medium).collapsed, isTrue);
    expect(conservative.classify(medium).collapsed, isFalse);
    final high = post(3, text: '立即购买 领券 HTTPS://Ｕ．ＪＤ．ＣＯＭ/abc');
    expect(conservative.classify(high).collapsed, isTrue);
    for (final host in [
      'item.jd.com',
      'detail.tmall.com',
      'pinduoduo.com',
      'k.youshop10.com',
    ]) {
      final text = '限时优惠 https://$host/buy';
      final normal = standard.classify(post(1, text: text));
      final warning = standard.classify(post(2, text: '避雷 $text'));
      expect(normal.collapsed, isTrue);
      expect(warning.score, normal.score - 25);
      expect(warning.collapsed, isFalse);
    }
  });

  test('detail evidence retains the card and checks author identity', () {
    final card = post(1, signals: const CommercialSignals(productCard: true));
    final detail = FeedDetail(item: post(1), body: '立即购买');
    expect(standard.classify(card, detail: detail).collapsed, isTrue);
    expect(
      standard.classify(post(1), comments: [comment('writer')]).collapsed,
      isTrue,
    );
    expect(
      standard
          .classify(
            post(1, signals: const CommercialSignals(authorInferred: true)),
            comments: [comment('writer')],
          )
          .collapsed,
      isFalse,
    );
    expect(
      standard
          .classify(
            post(1, text: 'item.jd.com'),
            comments: [comment('other', pinned: true)],
          )
          .collapsed,
      isTrue,
    );
  });

  test(
    'three distinct posts, expiry, undo, content and author exceptions',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      final store = AdFeedbackStore.memory(clock: () => now);
      final classifier = AdClassifier(rules: store);
      FeedItem example(int id) => post(id, text: 'https://item.jd.com/buy');
      await store.mark(example(1));
      await store.mark(example(1));
      await store.mark(example(2));
      expect(store.learnedRuleCount, 0);
      now = now.add(const Duration(days: 1));
      await store.mark(example(3));
      expect(store.learnedRuleCount, 2);
      final verdict = classifier.classify(example(4));
      expect(verdict.score, 90);
      expect(verdict.collapsed, isTrue);
      expect(
        classifier
            .classify(post(4, author: 'other', text: 'item.jd.com'))
            .collapsed,
        isFalse,
      );
      await store.undo(example(2));
      expect(store.learnedRuleCount, 0);
      await store.mark(example(2));
      await store.allow(example(4));
      expect(classifier.classify(example(4)).collapsed, isFalse);
      await store.allow(example(4), value: false);
      expect(classifier.classify(example(4)).collapsed, isTrue);
      await store.allow(example(4), author: true);
      expect(classifier.classify(example(5)).collapsed, isFalse);
      await store.allow(example(4), author: true, value: false);
      now = now.add(const Duration(days: 29));
      expect(store.learnedRuleCount, 0);
      expect(classifier.classify(example(4)).collapsed, isFalse);
      await store.allow(example(1));
      expect(store.isConfirmed(example(1).key), isFalse);
    },
  );

  test('inferred owners and anonymous IDs cannot train author rules', () async {
    final store = AdFeedbackStore.memory();
    for (var i = 0; i < 3; i++) {
      await store.mark(
        post(i, signals: const CommercialSignals(authorInferred: true)),
      );
      await store.mark(post(10 + i, author: '0'));
    }
    expect(store.learnedRuleCount, 0);
    expect(store.learned(('author', 'xhs:writer')), isFalse);
  });

  test('dedicated SQLite restores rules, exceptions and undo', () async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp(
      'mixsocial-feedback',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = '${directory.path}/mixsocial_ad_feedback.db';
    Future<AdFeedbackStore> open() =>
        AdFeedbackStore.open(factory: databaseFactoryFfi, databasePath: file);
    var store = await open();
    for (var i = 0; i < 3; i++) {
      await store.mark(post(i, text: '立即下单 https://u.jd.com/deal'));
    }
    await store.allow(post(4));
    await store.close();
    store = await open();
    expect(store.learnedRuleCount, 2);
    expect(store.learned(('phrase', '立即下单')), isTrue);
    expect(store.isAllowed(post(4).key, null), isTrue);
    await store.undo(post(1));
    await store.close();
    store = await open();
    expect(store.learnedRuleCount, 0);
    await store.reset();
    await store.close();
    store = await open();
    expect(store.isConfirmed(post(0).key), isFalse);
    expect(store.isAllowed(post(4).key, null), isFalse);
    await store.close();
  });

  test(
    'settings persist without changing manual filters or dropping items',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final prefs = SharedPreferencesAsync();
      final settings = LocalSettings(prefs);
      final filters = FilterPreferences(settings);
      final item = post(1);
      expect(settings.adSensitivity, AdSensitivity.standard);
      expect(settings.hidePaidContent, isFalse);
      await settings.setAdSensitivity(AdSensitivity.strict);
      await settings.setHidePaidContent(true);
      await settings.adFeedback.mark(item);
      expect(settings.adFilterVersion.value, 3);
      expect(filters.classifyAd(item).collapsed, isTrue);
      expect(filters.prepareItems([item]).single.key, item.key);
      expect(await settings.blockedAuthors(), isEmpty);
      final restored = LocalSettings(prefs);
      await restored.loadAdFilters();
      expect(restored.adSensitivity, AdSensitivity.strict);
      expect(restored.hidePaidContent, isTrue);
      await settings.close();
      await restored.close();
    },
  );

  test(
    'contact regex avoids technical/version false positives while catching obfuscated handles',
    () {
      for (final safe in [
        'AVX2 性能测试',
        'AVX2 2026 指令集对比',
        'wxWidgets 跨平台开发',
        '微信 2026 更新日志',
        'WeChat 8.0.50 正式版发布',
        '如何申请加V认证',
        '去搜 V2EX 讨论帖',
      ]) {
        final verdict = strict.classify(post(1, text: '立即购买 $safe'));
        expect(
          verdict.matchedSignals,
          isNot(contains('contact')),
          reason: safe,
        );
        expect(verdict.collapsed, isFalse, reason: safe);
      }
      for (final lure in [
        '加 Ｖ·Ｘ：abc123',
        '加微信',
        '加微·信',
        '联系v信',
        '加v：shop_888',
        'wx: shop_888',
        '微信号：abc_123',
        '加QQ123456',
        '私信领取',
        '扫码进群',
      ]) {
        final verdict = standard.classify(post(2, text: '立即购买 $lure'));
        expect(verdict.matchedSignals, contains('contact'), reason: lure);
        expect(verdict.collapsed, isTrue, reason: lure);
      }
    },
  );

  test(
    'disclosure requires explicit self-disclosure and warning suppresses text-only disclosure',
    () {
      for (final innocent in [
        '品牌合作 避雷这家MCN',
        '商业推广，大家怎么看？',
        '品牌合作：大家怎么看？',
        '#品牌合作',
        '本文为品牌合作，避雷这家MCN',
        '【品牌合作】曝光骗局',
        '【广告】吐槽这个产品',
        '本文为商业推广，实测拔草',
      ]) {
        final verdict = strict.classify(post(1, text: innocent));
        expect(verdict.collapsed, isFalse, reason: innocent);
        expect(
          verdict.matchedSignals,
          isNot(contains('sponsored')),
          reason: innocent,
        );
      }

      for (final disclosedText in [
        '本文为品牌合作内容，使用体验如下',
        '【品牌合作】新品首发体验',
        '使用总结\n品牌合作\n具体细节',
        '品牌合作：某某品牌',
        'Sponsored by Acme',
      ]) {
        final verdict = conservative.classify(post(2, text: disclosedText));
        expect(verdict.collapsed, isTrue, reason: disclosedText);
        expect(verdict.category, AdCategory.disclosed, reason: disclosedText);
      }

      // Authoritative protocol flags remain untouched even when warning words appear.
      for (final signals in [
        const CommercialSignals(sponsored: true),
        const CommercialSignals(explicitAd: true),
      ]) {
        final verdict = conservative.classify(
          post(3, text: '避雷这家MCN 曝光吐槽', signals: signals),
        );
        expect(verdict.collapsed, isTrue);
        expect(verdict.score, 100);
      }
    },
  );

  test(
    'paywall matching requires specific phrases and hides reason when toggle is off',
    () {
      FeedItem zhihuPost(String text, {CommercialSignals? signals}) => FeedItem(
        ref: const ContentRef(source: SourceId.zhihu, id: 'z1'),
        title: text,
        author: const Author(
          ref: ProfileRef(source: SourceId.zhihu, id: 'a1'),
          id: 'a1',
          name: '知友',
        ),
        stats: const ItemStats(),
        commercialSignals: signals,
      );

      const hidePaid = AdClassifier(
        sensitivity: AdSensitivity.off,
        hidePaidContent: true,
      );
      expect(
        hidePaid.classify(zhihuPost('大家对知乎盐选怎么看？')).collapsed,
        isFalse,
      );
      expect(
        hidePaid.classify(zhihuPost('大家对知乎盐选怎么看？')).reasons,
        isEmpty,
      );

      for (final phrase in ['盐选专栏', '盐选故事', '开通盐选', '盐选会员专享', '付费专栏']) {
        final hidden = hidePaid.classify(zhihuPost(phrase));
        expect(hidden.collapsed, isTrue, reason: phrase);
        expect(hidden.reasons, contains('盐选或付费内容'), reason: phrase);

        final shown = standard.classify(zhihuPost(phrase));
        expect(shown.collapsed, isFalse, reason: phrase);
        expect(shown.reasons, isNot(contains('盐选或付费内容')), reason: phrase);
        expect(
          shown.matchedSignals,
          isNot(contains('paidContent')),
          reason: phrase,
        );
      }
    },
  );

  test(
    'detail verified author overrides profile-card authorInferred signal',
    () async {
      final profileCard = post(
        1,
        author: 'owner',
        signals: const CommercialSignals(authorInferred: true),
      );
      final verifiedDetail = FeedDetail(
        item: post(1, author: 'real'),
        body: '开箱分享',
      );
      final evidence = AdEvidence.from(
        profileCard,
        detail: verifiedDetail,
        comments: [comment('real')],
      );
      expect(evidence.authorKey, 'xhs:real');
      expect(
        standard
            .classify(
              profileCard,
              detail: verifiedDetail,
              comments: [comment('real')],
            )
            .collapsed,
        isTrue,
      );

      final store = AdFeedbackStore.memory();
      for (var i = 0; i < 3; i++) {
        await store.mark(
          post(
            10 + i,
            author: 'owner',
            signals: const CommercialSignals(authorInferred: true),
          ),
          detail: FeedDetail(item: post(10 + i, author: 'real'), body: '分享'),
        );
      }
      expect(store.learned(('author', 'xhs:real')), isTrue);
      expect(store.learned(('author', 'xhs:owner')), isFalse);
      await store.close();
    },
  );

  test(
    'AdFeedbackStore serializes concurrent writes with close and skips corrupt rows',
    () async {
      sqfliteFfiInit();
      final directory = await Directory.systemTemp.createTemp(
        'mixsocial-feedback-race',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = '${directory.path}/mixsocial_ad_feedback.db';
      Future<AdFeedbackStore> open() =>
          AdFeedbackStore.open(factory: databaseFactoryFfi, databasePath: file);

      final store = await open();
      var notifications = 0;
      store.addListener(() => notifications++);
      await Future.wait([
        for (var i = 0; i < 6; i++)
          store.mark(post(i, text: '立即下单 https://u.jd.com/$i')),
        store.undo(post(1)),
        store.allow(post(2)),
        store.close(),
      ]);
      // Calls after close are safe no-ops and do not notify a disposed notifier.
      final afterCloseCount = notifications;
      await store.mark(post(99));
      await store.undo(post(0));
      await store.reset();
      await store.close();
      expect(notifications, afterCloseCount);

      final reopened = await open();
      expect(reopened.isConfirmed(post(0).key), isTrue);
      expect(reopened.isConfirmed(post(1).key), isFalse);
      expect(reopened.isAllowed(post(2).key, null), isTrue);
      expect(reopened.isConfirmed(post(99).key), isFalse);
      await reopened.close();

      // Inject corrupt rows directly into SQLite and confirm open() skips them.
      final raw = await databaseFactoryFfi.openDatabase(file);
      await raw.insert('ad_feedback', {
        'content_key': 'xhs:corrupt-json',
        'source': 'xhs',
        'author_key': 'xhs:bad',
        'domains': '{broken-json',
        'phrases': '[]',
        'created_at': 1000,
      });
      await raw.insert('ad_feedback', {
        'content_key': 'xhs:corrupt-type',
        'source': 'xhs',
        'author_key': 'xhs:bad2',
        'domains': '[123]',
        'phrases': '[]',
        'created_at': 1000,
      });
      await raw.close();

      sourceDiagnostics.clear();
      addTearDown(sourceDiagnostics.clear);
      final recovered = await open();
      expect(recovered.isConfirmed(post(0).key), isTrue);
      expect(recovered.isConfirmed('xhs:corrupt-json'), isFalse);
      expect(recovered.isConfirmed('xhs:corrupt-type'), isFalse);
      expect(sourceDiagnostics.events, hasLength(2));
      await recovered.close();
    },
  );

  test(
    'LocalSettings.close disposes resources and create cleans up on partial failure',
    () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final settings = LocalSettings(SharedPreferencesAsync());
      await settings.close();
      expect(
        () => settings.adFilterVersion.addListener(() {}),
        throwsFlutterError,
      );

      final externalFeedback = AdFeedbackStore.memory();
      await expectLater(
        LocalSettings.create(
          preferences: _FailingLoadPreferences(),
          adFeedback: externalFeedback,
        ),
        throwsA(isA<ParallelWaitError>()),
      );
      // External feedback store remains usable and detached from the failed LocalSettings.
      await externalFeedback.mark(post(1));
      expect(externalFeedback.isConfirmed(post(1).key), isTrue);
      await externalFeedback.close();
    },
  );
}
