import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

class FakeWebView extends WebViewPlatform {
  final controllers = <FakeWebViewController>[];
  final cookies = <WebViewCookie>[];
  final requests = <Uri>[];
  final scripts = <String>[];
  bool autoStart = true;
  bool autoFinish = true;
  late PageEventCallback finish;
  Object Function(String) result = (_) => true;
  Future<void> Function(String)? onRunJavaScript;
  int scrolls = 0;
  int unloads = 0;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final controller = FakeWebViewController(params, this);
    controllers.add(controller);
    return controller;
  }

  @override
  PlatformWebViewCookieManager createPlatformCookieManager(
    PlatformWebViewCookieManagerCreationParams params,
  ) => _Cookies(params, this);
  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => _Delegate(params);
  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _Widget(params);
}

class _Widget extends PlatformWebViewWidget {
  _Widget(super.params) : super.implementation();
  @override
  Widget build(BuildContext context) => const SizedBox();
}

class _Cookies extends PlatformWebViewCookieManager {
  _Cookies(super.params, this.web) : super.implementation();
  final FakeWebView web;
  @override
  Future<void> setCookie(WebViewCookie cookie) async => web.cookies.add(cookie);
  @override
  Future<List<WebViewCookie>> getCookies(Uri url) async => web.cookies;
}

class FakeWebViewController extends PlatformWebViewController {
  FakeWebViewController(super.params, this.web) : super.implementation();
  final FakeWebView web;
  final requests = <Uri>[];
  final scripts = <String>[];
  final commands = <String>[];
  int scrolls = 0;
  int unloads = 0;
  late _Delegate _delegate;

  void start(String url) => _delegate.start?.call(url);
  void finish(String url) => _delegate.finish(url);
  void fail(WebResourceError error) => _delegate.error?.call(error);
  NavigationRequestCallback get onNavigationRequest => _delegate.navigate;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {}
  @override
  Future<void> setUserAgent(String? userAgent) async {}
  @override
  Future<void> enableZoom(bool enabled) async {}
  @override
  Future<void> setBackgroundColor(Color color) async {}
  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {
    _delegate = handler as _Delegate;
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    if (params.uri.toString() == 'about:blank') {
      unloads++;
      web.unloads++;
      if (web.autoStart) start('about:blank');
      if (web.autoFinish) finish('about:blank');
      return;
    }
    requests.add(params.uri);
    web.requests.add(params.uri);
    web.finish = finish;
    if (web.autoStart) start(params.uri.toString());
    if (web.autoFinish) finish(params.uri.toString());
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    commands.add(javaScript);
    await web.onRunJavaScript?.call(javaScript);
  }
  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    scripts.add(javaScript);
    web.scripts.add(javaScript);
    return web.result(javaScript);
  }

  @override
  Future<void> scrollBy(int x, int y) async {
    scrolls++;
    web.scrolls++;
  }
}

class _Delegate extends PlatformNavigationDelegate {
  _Delegate(super.params) : super.implementation();
  PageEventCallback? start;
  late PageEventCallback finish;
  late NavigationRequestCallback navigate;
  WebResourceErrorCallback? error;

  @override
  Future<void> setOnPageFinished(PageEventCallback cb) async => finish = cb;
  @override
  Future<void> setOnPageStarted(PageEventCallback cb) async => start = cb;
  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback cb) async =>
      navigate = cb;
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback cb) async =>
      error = cb;
}
