import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixsocial_mobile/src/zhihu_source.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _domain = 'https://www.zhihu.com/';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('raw cookie header preserves equals, quotes and encoded characters', () {
    const raw = 'ignored=no; _xsrf=xs; d_c0="device+/%2F==|123"; z_c0=ticket==';
    expect(
      zhihuCredentialFromCookieHeader(raw),
      '_xsrf=xs; d_c0="device+/%2F==|123"; z_c0=ticket==',
    );
    expect(
      zhihuCredentialFromCookieHeader('_xsrf=xs; d_c0=; z_c0=ticket'),
      isNull,
    );
    expect(zhihuCredentialFromCookieHeader('$raw\r\nInjected=value'), isNull);
  });

  test('startup repair never imports a different browser account', () {
    const stored = '_xsrf=old; d_c0=|123; z_c0=account-a';
    expect(
      zhihuCredentialForSameAccount(
        stored,
        '_xsrf=new; d_c0=device=|123; z_c0=account-a',
      ),
      '_xsrf=new; d_c0=device=|123; z_c0=account-a',
    );
    expect(
      zhihuCredentialForSameAccount(
        stored,
        '_xsrf=new; d_c0=device=|123; z_c0=account-b',
      ),
      stored,
    );
    expect(zhihuCredentialForSameAccount(stored, 'z_c0=account-a'), stored);
  });

  test(
    'validated startup repairs truncated cookies before native search',
    () async {
      const stored = '_xsrf=xs; d_c0=|123; z_c0=ticket';
      const repaired = '_xsrf=xs; d_c0=device=|123; z_c0=ticket';
      FlutterSecureStorage.setMockInitialValues({'zhihu.cookie': stored});
      const channel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'zhihu.webCookieHeader' => repaired,
          'zhihu.login' => '{"loggedIn":true,"userId":"user"}',
          'zhihu.search' => '{"items":[]}',
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final source = await ZhihuSource.create();
      await source.search('Flutter');
      expect(
        (calls.singleWhere((call) => call.method == 'zhihu.login').arguments
            as Map)['credential'],
        repaired,
      );
      expect(
        await const FlutterSecureStorage().read(key: 'zhihu.cookie'),
        repaired,
      );
      expect(
        calls.where((call) => call.method == 'zhihu.search'),
        hasLength(1),
      );
    },
  );

  test('failed repair validation retains the saved credential', () async {
    const stored = '_xsrf=xs; d_c0=|123; z_c0=ticket';
    FlutterSecureStorage.setMockInitialValues({'zhihu.cookie': stored});
    const channel = MethodChannel('mixsocial/core');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'zhihu.webCookieHeader') {
        return '_xsrf=xs; d_c0=device=|123; z_c0=ticket';
      }
      if (call.method == 'zhihu.login') {
        throw PlatformException(
          code: 'NETWORK',
          message: 'network unavailable',
        );
      }
      if (call.method == 'zhihu.search') return '{"items":[]}';
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final source = await ZhihuSource.create();
    await source.search('Flutter');
    expect(
      await const FlutterSecureStorage().read(key: 'zhihu.cookie'),
      stored,
    );
  });

  test(
    'web login passes complete raw values to the core and secure storage',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      const raw = '_xsrf=xs; d_c0="device=|123"; z_c0=ticket==';
      const channel = MethodChannel('mixsocial/core');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'zhihu.webCookieHeader') return raw;
        if (call.method == 'zhihu.login') {
          expect((call.arguments as Map)['credential'], raw);
          return '{"loggedIn":true,"userId":"user"}';
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final source = await ZhihuSource.create();
      expect(await source.loginFromWebViewCookies(), isTrue);
      expect(await const FlutterSecureStorage().read(key: 'zhihu.cookie'), raw);
    },
  );

  test('builds a minimal Zhihu credential from WebView cookies', () {
    final credential = zhihuCredentialFromCookies(const <WebViewCookie>[
      WebViewCookie(name: 'z_c0', value: 'zc=value', domain: _domain),
      WebViewCookie(name: '_xsrf', value: 'xsrf-value', domain: _domain),
      WebViewCookie(name: 'd_c0', value: 'dc-value', domain: _domain),
      WebViewCookie(name: 'SESSIONID', value: 'ignored', domain: _domain),
    ]);

    expect(credential, '_xsrf=xsrf-value; d_c0=dc-value; z_c0=zc=value');
  });

  test('cookie names are case insensitive and later values win', () {
    final credential = zhihuCredentialFromCookies(const <WebViewCookie>[
      WebViewCookie(name: 'Z_C0', value: 'old', domain: _domain),
      WebViewCookie(name: 'z_c0', value: 'new', domain: _domain),
      WebViewCookie(name: '_XSRF', value: 'xs', domain: _domain),
      WebViewCookie(name: 'D_C0', value: 'dc', domain: _domain),
    ]);

    expect(credential, contains('z_c0=new'));
  });

  test('returns null unless all required cookies are present', () {
    expect(
      zhihuCredentialFromCookies(const <WebViewCookie>[
        WebViewCookie(name: 'z_c0', value: 'zc', domain: _domain),
        WebViewCookie(name: '_xsrf', value: 'xs', domain: _domain),
      ]),
      isNull,
    );
  });
}
