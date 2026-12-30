import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:mixsocial_mobile/src/app_controller.dart';
import 'package:mixsocial_mobile/src/local_settings.dart';
import 'package:mixsocial_mobile/src/models.dart';
import 'package:mixsocial_mobile/src/tieba_source.dart';
import 'package:mixsocial_mobile/src/web_operation_queue.dart';
import 'package:mixsocial_mobile/src/xhs_web_source.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _Xhs implements XhsWebSource {
  @override
  SourceId get id => SourceId.xhs;

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      Completer<FeedPage>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mixsocial/core');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final override in [null, const Duration(milliseconds: 500)]) {
    testWidgets('XHS honors custom refresh limits with override $override', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const shared = Duration(milliseconds: 250);
      final controller = MixsocialController(
        xhs: _Xhs(),
        tieba: await TiebaSource.create(),
        settings: LocalSettings(SharedPreferencesAsync()),
        refreshWaitLimit: shared,
        xhsRefreshWaitLimit: override,
      )..source = SourceId.xhs;
      addTearDown(controller.dispose);
      final limit = override ?? shared;
      final refresh = controller.manualRefresh();
      await tester.pump(limit - const Duration(milliseconds: 1));
      expect(controller.sourceLoading, {SourceId.xhs});
      await tester.pump(const Duration(milliseconds: 1));
      await refresh;
      expect(
        controller.sourceErrors[SourceId.xhs],
        contains('${limit.inMilliseconds / 1000} 秒'),
      );
    });
  }

  for (final source in [SourceId.tieba, SourceId.zhihu]) {
    testWidgets(
      '${source.id} sends one deadline and cancels the exact read at the controller timeout',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        final calls = <MethodCall>[];
        final pending = Completer<String>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method.endsWith('.configure')) return null;
          calls.add(call);
          if (call.method.endsWith('.cancel')) return null;
          return pending.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final controller = MixsocialController(
          xhs: _Xhs(),
          tieba: await TiebaSource.create(),
          zhihu: await ZhihuSource.create(),
          settings: LocalSettings(SharedPreferencesAsync()),
          refreshWaitLimit: const Duration(milliseconds: 250),
        )..source = source;
        addTearDown(controller.dispose);
        final before = DateTime.now().millisecondsSinceEpoch;
        final refresh = controller.manualRefresh();
        await tester.pump();
        expect(calls.single.method, '${source.id}.browse');
        final arguments = calls.first.arguments as Map;
        expect(
          arguments['deadlineMillis'],
          inInclusiveRange(
            before + 250,
            DateTime.now().millisecondsSinceEpoch + 250,
          ),
        );
        expect(arguments['requestId'], isNotEmpty);
        await tester.pump(const Duration(milliseconds: 249));
        expect(calls, hasLength(1));
        await tester.pump(const Duration(milliseconds: 1));
        await refresh;
        expect(calls, hasLength(2));
        expect(calls.last.method, '${source.id}.cancel');
        expect(calls.last.arguments, {'requestId': arguments['requestId']});
        expect(controller.sourceErrors[source], contains('超时'));
        pending.complete('{"items":[]}');
        await tester.pump();
        expect(calls, hasLength(2));
      },
    );
  }

  test(
    'Dart and Android expose identical method names and deadline fields',
    () async {
      final dart = await File(
        'packages/mixsocial_core/lib/mixsocial_core.dart',
      ).readAsString();
      final kotlin = await File(
        'packages/mixsocial_core/android/src/main/kotlin/com/xjz/mixsocial/core/MixsocialCorePlugin.kt',
      ).readAsString();
      Set<String> methods(String text) => RegExp(
        r'''["']((?:tieba|zhihu|web|media)\.[a-zA-Z]+)["']''',
      ).allMatches(text).map((m) => m[1]!).toSet();
      final cases = kotlin
          .split('\n')
          .where(
            (line) => line.contains(' -> ') || line.contains('call.method == '),
          )
          .map((line) => line.split(' -> ').first)
          .join('\n');
      expect(methods(cases), {
        ...methods(dart),
        'zhihu.cancel',
        'tieba.cancel',
      });
      expect(
        kotlin,
        contains('MethodChannel(binding.binaryMessenger, "mixsocial/core")'),
      );
      for (final key in ['deadlineMillis', 'requestId']) {
        expect(kotlin, contains('arguments["$key"]'));
        expect(dart, contains("'$key'"));
      }
    },
  );

  testWidgets('expired source startup never dispatches a late native read', (
    tester,
  ) async {
    final startup = Completer<void>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final request = CoreRequest(const Duration(milliseconds: 50));
    final done = expectLater(
      request.run(() async {
        await startup.future;
        return MixsocialCore.browseTieba('hot', '');
      }),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump(const Duration(milliseconds: 50));
    await done;
    startup.complete();
    await tester.pump();
    expect(calls, isEmpty);
  });

  testWidgets(
    'superseded and expired WebView reads release navigation and polling immediately',
    (tester) async {
      var stops = 0;
      final queue = WebOperationQueue(() => stops++);
      final never = Completer<String>();
      Future<String> blocked() => WebOperationQueue.wait(() => never.future);
      final first = expectLater(
        queue.read(blocked),
        throwsA(isA<MixsocialCoreException>()),
      );
      await tester.pump();
      final next = queue.read(() async => 'next');
      await tester.pump();
      await first;
      expect(await next, 'next');
      expect(stops, 1);
      final request = CoreRequest(const Duration(milliseconds: 100));
      final timed = expectLater(
        request.run(() => queue.read(blocked)),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await timed;
      expect(stops, 2);
      expect(await queue.read(() async => 'ready'), 'ready');
      never.complete('late');
    },
  );
}
