import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/device_transfer.dart';
import 'package:mixsocial_mobile/src/device_transfer_service.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/login_screen.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/source_diagnostics.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'fake_web_view.dart';

class _FailedCleanup extends LocalSettings {
  _FailedCleanup() : super(SharedPreferencesAsync());
  final started = Completer<void>();
  final cleanup = Completer<void>();
  @override
  Future<void> clearAccountState(SourceId source) {
    started.complete();
    return cleanup.future;
  }
}

class _UnusedXhs implements XhsWebSource {
  Future<bool> status = Future.value(false);
  @override
  Future<bool> isLoggedIn() => status;

  @override
  Future<List<Map<String, String>>> exportCookiesForTransfer() async => [
    {'name': 'guest', 'value': 'guest'},
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mixsocial/core');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = FlutterSecureStorage();
  const old = '{"LoggedIn":true,"UserID":"42","Username":"old"}';
  const next = '{"loggedIn":true,"userId":"99"}';
  const post = ContentRef(source: SourceId.zhihu, id: 'post');
  const comment = ContentRef(source: SourceId.zhihu, id: 'comment');
  const author = ProfileRef(source: SourceId.zhihu, id: 'author');
  const tbAuthor = ProfileRef(source: SourceId.tieba, id: '42');
  late TiebaSource tb;
  late ZhihuSource zh;
  late List<String> calls;
  late Completer<String> candidate;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({
      'tieba.bduss': 'old',
      'zhihu.cookie': 'old',
    });
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    calls = [];
    candidate = Completer();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method.endsWith('.login')) {
        if (call.arguments['credential'] == 'old') return old;
        return candidate.future;
      }
      if (call.method.endsWith('.loginStatus')) return old;
      return null;
    });
    tb = await TiebaSource.create();
    zh = await ZhihuSource.create();
    await Future.wait([tb.checkLogin(), zh.checkLogin()]);
    expect(tb.sessionStatus.userId, '42');
    expect(zh.sessionStatus.userId, '42');
    calls.clear();
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  MixsocialController controllerWith([LocalSettings? settings]) {
    final controller = MixsocialController(
      xhs: _UnusedXhs(),
      tieba: tb,
      zhihu: zh,
      settings: settings ?? LocalSettings(SharedPreferencesAsync()),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<DeviceTransferPayload> withCredentials(
    DeviceTransferService service,
    Map<String, Object> credentials,
  ) async {
    final payload = await service.createPayload(
      includeLibrary: false,
      includePreferences: false,
      accounts: {SourceId.xhs},
    );
    expect(payload.xhsCookies, isEmpty);
    final encoded = jsonDecode(payload.encode()) as Map<String, dynamic>;
    encoded['credentials'] = credentials;
    return DeviceTransferPayload.decode(jsonEncode(encoded));
  }

  test(
    'Tieba checks and profile reads use only non-replacing status calls',
    () async {
      expect((await tb.checkLogin()).verified, isTrue);
      expect((await tb.currentProfile()).id, '42');
      expect(calls, ['tieba.loginStatus', 'tieba.loginStatus']);
    },
  );

  test('ordinary Zhihu logout preserves the WebView login', () async {
    await zh.logout();
    expect(calls, ['zhihu.clearCredential']);
    expect(await storage.readAll(), {'tieba.bduss': 'old'});
    expect(zh.sessionStatus.state, TiebaSessionState.signedOut);
    await expectLater(zh.like(post, true), throwsStateError);
    candidate.complete(next);
    await zh.importCredentialFromTransfer('new');
    expect(calls, containsAllInOrder(['web.clearSession', 'zhihu.login']));
  });

  test(
    'guest-only XHS transfer skips recipient login and account cleanup',
    () async {
      final controller = controllerWith();
      const ref = ProfileRef(source: SourceId.xhs, id: 'original');
      await controller.settings.setFollowing(ref, true);
      controller.items = [
        FeedItem.fromJson({
          'ref': {'source': 'xhs', 'id': 'home'},
        }),
      ];
      final service = DeviceTransferService(controller);
      final payload = await withCredentials(service, {
        'xhs': [
          {'name': 'guest', 'value': 'value'},
        ],
      });
      expect(payload.accountLabels, isEmpty);
      final result = await service.importPayload(payload);
      expect(result.accounts, isEmpty);
      expect(result.warnings, isEmpty);
      expect(controller.items.single.ref.id, 'home');
      expect(controller.isFollowing(ref), isTrue);
      expect(calls, isEmpty);
    },
  );

  for (final id in [SourceId.tieba, SourceId.zhihu]) {
    test('failed cleanup revokes the previous ${id.id} account', () async {
      final settings = _FailedCleanup();
      final service = DeviceTransferService(controllerWith(settings));
      final tieba = id == SourceId.tieba;
      final payload = await withCredentials(service, {
        id.id: tieba ? 'BDUSS=new' : 'z_c0=new',
      });
      candidate.complete(next);
      final importing = service.importPayload(payload);
      await settings.started.future;
      expect(calls, isEmpty);
      settings.cleanup.completeError(StateError('cleanup failed'));
      final result = await importing;
      expect(result.accounts, isEmpty);
      expect(result.warnings.single, contains(id.label));
      expect(calls, [
        '${id.id}.clearCredential',
        if (tieba) 'web.clearSession',
      ]);
      expect(await storage.readAll(), {
        (tieba ? 'zhihu.cookie' : 'tieba.bduss'): 'old',
      });
      expect((tieba ? tb.sessionStatus : zh.sessionStatus).verified, isFalse);
      await expectLater(
        tieba ? tb.follow(tbAuthor, true) : zh.like(post, true),
        throwsStateError,
      );
    });
  }

  test(
    'failed cleanup clears XHS cookies and blocks old account writes',
    () async {
      final web = FakeWebView();
      WebViewPlatform.instance = web;
      final xhs = await XhsWebSource.create();
      final settings = _FailedCleanup();
      final controller = MixsocialController(
        xhs: xhs,
        tieba: tb,
        settings: settings,
      );
      addTearDown(controller.dispose);
      final service = DeviceTransferService(controller);
      final payload = await withCredentials(service, {
        'xhs': [
          {'name': 'web_session', 'value': 'new'},
        ],
      });
      web.cookies.add(
        const WebViewCookie(
          name: 'web_session',
          value: 'old',
          domain: 'www.xiaohongshu.com',
        ),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        expect(call.arguments, {'source': 'xhs'});
        web.cookies.clear();
        return null;
      });
      final importing = service.importPayload(payload);
      await settings.started.future;
      settings.cleanup.completeError(StateError('cleanup failed'));
      final result = await importing;
      expect(result.accounts, isEmpty);
      expect(result.warnings.single, contains(SourceId.xhs.label));
      expect(calls, ['web.clearSession']);
      expect(web.cookies, isEmpty);
      expect(
        await SharedPreferencesAsync().getBool('xhs.unverifiedTransfer'),
        isTrue,
      );
      await expectLater(
        xhs.like(const ContentRef(source: SourceId.xhs, id: 'note'), true),
        throwsStateError,
      );
      expect(web.requests, isEmpty);
    },
  );

  for (final webLogin in [false, true]) {
    testWidgets(
      'rejected ${webLogin ? "WebView" : "manual"} replacement removes old account state and verified UI',
      (tester) async {
        final controller = controllerWith();
        final profile = webLogin ? author : tbAuthor;
        final id = profile.source.id;
        controller.items = [
          FeedItem.fromJson({
            'ref': {'source': id, 'id': 'old'},
          }),
        ];
        await controller.follow(profile, true);
        expect(controller.isFollowing(profile), isTrue);
        final web = FakeWebView();
        WebViewPlatform.instance = web;
        web.cookies.addAll([
          for (final name in ['z_c0', '_xsrf', 'd_c0'])
            WebViewCookie(name: name, value: 'new', domain: 'www.zhihu.com'),
        ]);
        await tester.binding.setSurfaceSize(const Size(1140, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(home: AccountScreen(controller: controller)),
        );
        await tester.pumpAndSettle();
        final verify = find.byKey(Key('$id-verify-login'));
        expect(verify, findsOneWidget);
        if (webLogin) {
          await tester.tap(find.byKey(const Key('zhihu-web-login')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('我已完成'));
        } else {
          await tester.tap(find.text('更换 BDUSS'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('tieba-bduss-input')),
            'rejected',
          );
          await tester.tap(find.text('校验并保存'));
        }
        await tester.pump();
        expect(calls, contains('$id.login'));
        expect(controller.items, isEmpty);
        expect(controller.isFollowing(profile), isFalse);
        candidate.complete('{}');
        await tester.pumpAndSettle();
        if (webLogin) {
          final pending = Completer<bool>();
          (controller.xhs as _UnusedXhs).status = pending.future;
          await tester.pageBack();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(verify, findsNothing);
          pending.complete(false);
          await tester.pumpAndSettle();
        }
        expect(verify, findsNothing);
        expect(find.text(webLogin ? '导入 Cookie' : '导入 BDUSS'), findsOneWidget);
        expect(await controller.settings.followingProfiles(), isEmpty);
        await expectLater(controller.follow(profile, true), throwsStateError);
      },
    );
  }

  Future<void> blocked() async {
    await expectLater(tb.follow(tbAuthor, true), throwsStateError);
    await expectLater(tb.followForum('golang', true), throwsStateError);
    await expectLater(zh.follow(author, true), throwsStateError);
    await expectLater(zh.like(post, true), throwsStateError);
    await expectLater(zh.comment(post, 'body'), throwsStateError);
    await expectLater(zh.reply(post, comment, 'body'), throwsStateError);
    await expectLater(
      tb.interactionController(
        const ContentRef(source: SourceId.tieba, id: '1'),
      ),
      throwsStateError,
    );
    await expectLater(zh.authorInteractionController(author), throwsStateError);
    expect(
      calls.where(
        (method) => RegExp(r'\.(follow|like|comment|reply)').hasMatch(method),
      ),
      isEmpty,
    );
  }

  test(
    'imports revoke both identities before validation and block all writes on rejection',
    () async {
      final imports = [
        expectLater(tb.importCredentialFromTransfer('new'), throwsStateError),
        expectLater(zh.importCredentialFromTransfer('new'), throwsStateError),
      ];
      for (final status in [tb.sessionStatus, zh.sessionStatus]) {
        expect(status.state, TiebaSessionState.unverified);
        expect(status.userId, isEmpty);
        expect(status.username, isEmpty);
      }
      await blocked();
      await Future<void>.delayed(Duration.zero);
      for (final source in ['tieba', 'zhihu']) {
        expect(
          calls,
          containsAllInOrder([
            '$source.clearCredential',
            'web.clearSession',
            '$source.login',
          ]),
        );
      }
      expect(await storage.readAll(), isEmpty);
      expect(await tb.exportCredentialForTransfer(), isNull);
      expect(await zh.exportCredentialForTransfer(), isNull);
      candidate.complete('{"loggedIn":false,"userId":"42"}');
      await Future.wait(imports);
      expect((await tb.checkLogin()).userId, isEmpty);
      expect((await zh.checkLogin()).verified, isFalse);
      expect(await storage.readAll(), isEmpty);
      await blocked();
    },
  );

  test('invalid input and platform errors leave no usable session', () async {
    await expectLater(
      tb.importCredentialFromTransfer('a\nb'),
      throwsFormatException,
    );
    final rejected = expectLater(
      zh.importCredentialFromTransfer('new'),
      throwsA(isA<MixsocialCoreException>()),
    );
    await Future<void>.delayed(Duration.zero);
    candidate.completeError(
      PlatformException(code: 'AUTH', message: 'invalid'),
    );
    await rejected;
    expect(calls, isNot(contains('tieba.login')));
    expect(await storage.readAll(), isEmpty);
    await blocked();
  });

  test(
    'staged credentials become durable and writable only on verification',
    () async {
      final importing = Future.wait([
        tb.importCredentialFromTransfer('new'),
        zh.importCredentialFromTransfer('new'),
      ]);
      await blocked();
      candidate.complete(next);
      await importing;
      expect(await storage.readAll(), {
        'tieba.bduss': 'new',
        'zhihu.cookie': 'new',
      });
      expect(tb.sessionStatus.userId, '99');
      expect(zh.sessionStatus.userId, '99');
      await tb.followForum('golang', true);
      await zh.like(post, true);
      expect(calls, containsAllInOrder(['tieba.followForum', 'zhihu.like']));
    },
  );

  test(
    'a stale login check cannot resurrect the old user after failed transfer',
    () async {
      final pending = Completer<String>();
      final started = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'zhihu.loginStatus') {
          started.complete();
          return pending.future;
        }
        if (call.method == 'zhihu.login') return '{}';
        return null;
      });
      final check = zh.checkLogin();
      await started.future;
      await expectLater(
        zh.importCredentialFromTransfer('new'),
        throwsStateError,
      );
      pending.complete(old);
      expect((await check).verified, isFalse);
      expect(zh.sessionStatus.userId, isEmpty);
      await expectLater(zh.like(post, true), throwsStateError);
    },
  );

  test(
    'transfer result reports failed accounts without listing either as restored',
    () async {
      final service = DeviceTransferService(controllerWith());
      final payload = await withCredentials(service, {
        'tieba': 'BDUSS=rejected',
        'zhihu': 'z_c0=rejected',
      });
      candidate.complete('{}');
      final result = await service.importPayload(payload);
      expect(result.accounts, isEmpty);
      expect(result.warnings, hasLength(2));
      expect(result.warnings.join(), isNot(contains('rejected')));
      await blocked();
    },
  );
}
