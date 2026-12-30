import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'models.dart';
import 'source_diagnostics.dart';
import 'web_operation_queue.dart';
import 'xhs_scripts.dart';

/// Owns one document, its navigation callbacks and its operation queue.
class XhsWebSession {
  XhsWebSession({this._onCancel});

  static const _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final WebViewController controller = WebViewController();
  final VoidCallback? _onCancel;
  Completer<Uri>? _pageFinished;
  late final _queue = WebOperationQueue(_stopLoading);
  Uri? _navigationTarget;
  bool _navigationStarted = false;
  bool _navigationStopIssued = false;
  Future<void>? _pendingStop;

  Future<T> read<T>(Future<T> Function() operation) => _queue.read(operation);

  Future<T> exclusive<T>(Future<T> Function() operation) =>
      _queue.exclusive(operation);

  void cancelRead() => _queue.cancelRead();

  Future<void> configure({bool blockNetworkImages = false}) async {
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setUserAgent(_desktopUserAgent);
    await controller.enableZoom(!blockNetworkImages);
    await controller.setBackgroundColor(const Color(0xFFFFFFFF));
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      await platform.setUseWideViewPort(true);
      await platform.setMixedContentMode(MixedContentMode.neverAllow);
      // webview_flutter_android exposes no public network-image toggle.
      await platform.setMediaPlaybackRequiresUserGesture(blockNetworkImages);
    }
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: (NavigationRequest request) {
          final uri = Uri.tryParse(request.url);
          return uri != null && _allowed(uri)
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
        onPageStarted: (String url) {
          final started = Uri.tryParse(url);
          if (started == null || !_matchesTarget(started, _navigationTarget)) {
            return;
          }
          _navigationStarted = true;
        },
        onPageFinished: (String url) {
          final target = _navigationTarget;
          final finished = Uri.tryParse(url);
          if (finished == null || !_allowed(finished)) return;
          if (target != null &&
              (!_navigationStarted || !_matchesTarget(finished, target))) {
            return;
          }
          unawaited(desktopizePage());
          final completer = _pageFinished;
          if (completer != null && !completer.isCompleted) {
            completer.complete(finished);
          }
        },
        onWebResourceError: (WebResourceError error) {
          if (error.isForMainFrame != true) return;
          final target = _navigationTarget;
          final completer = _pageFinished;
          if (target == null ||
              completer == null ||
              completer.isCompleted ||
              !_navigationStarted) {
            return;
          }
          if (error.url != null) {
            final failed = Uri.tryParse(error.url!);
            if (failed == null || !_matchesTarget(failed, target)) return;
          }
          completer.completeError(
            StateError('小红书页面加载失败：${error.description}'),
          );
        },
      ),
    );
  }

  // Android clearLocalStorage would erase data for unrelated origins.
  Future<void> clearStorage() async {
    final stop = _pendingStop;
    if (stop != null) await stop;
    await controller.runJavaScript("""
      window.stop();
      if (location.origin === 'https://www.xiaohongshu.com' ||
          location.origin === 'https://xiaohongshu.com') {
        localStorage.clear();
        sessionStorage.clear();
      }
    """);
    await controller.loadRequest(Uri.parse('about:blank'));
  }

  Future<void> scrollBy(int x, int y) =>
      WebOperationQueue.wait(() => controller.scrollBy(x, y));

  Future<void> runJavaScript(String script) =>
      WebOperationQueue.wait(() => controller.runJavaScript(script));

  void _stopLoading() {
    _onCancel?.call();
    if (_navigationTarget == null) return;
    _issueStop();
  }

  void _issueStop() {
    if (_navigationStopIssued) return;
    _navigationStopIssued = true;
    final previous = _pendingStop ?? Future<void>.value();
    late final Future<void> stop;
    stop = previous.then(
      (_) => controller.runJavaScript('window.stop()').catchError((
        Object error,
      ) {
        sourceDiagnostics.record(SourceId.xhs, '官方网页', error);
      }),
    );
    _pendingStop = stop.whenComplete(() {
      if (identical(_pendingStop, stop)) _pendingStop = null;
    });
  }

  Future<void> _awaitPendingStop() async {
    final stop = _pendingStop;
    if (stop != null) {
      await WebOperationQueue.wait(() => stop);
    }
  }

  Future<void> _delay(Duration duration) =>
      WebOperationQueue.wait(() => Future<void>.delayed(duration));

  Future<void> navigate(Uri uri) async {
    if (!_allowed(uri)) throw StateError('已阻止非小红书页面：$uri');
    await _awaitPendingStop();
    final completer = Completer<Uri>();
    _pageFinished = completer;
    _navigationTarget = uri;
    _navigationStarted = false;
    _navigationStopIssued = false;
    try {
      await WebOperationQueue.wait(() {
        final navigation = Future.wait<Object?>([
          completer.future,
          controller.loadRequest(uri),
        ], eagerError: true);
        return CoreRequest.current == null
            ? navigation.timeout(const Duration(seconds: 45))
            : navigation;
      });
    } catch (_) {
      _issueStop();
      rethrow;
    } finally {
      if (identical(_pageFinished, completer)) {
        _pageFinished = null;
        _navigationTarget = null;
        _navigationStarted = false;
      }
    }
  }

  Future<void> desktopizePage() async {
    try {
      await controller.runJavaScript(xhsDesktopPageScript);
    } catch (error) {
      sourceDiagnostics.record(SourceId.xhs, '官方网页', error);
    }
  }

  // Keep the existing wait budgets while probing early during hydration.
  static Iterable<Duration> pollDelays(int budgetMs) sync* {
    var delay = 50;
    while (budgetMs > 0) {
      final step = delay.clamp(1, budgetMs);
      yield Duration(milliseconds: step);
      budgetMs -= step;
      delay = (delay * 2).clamp(50, 300);
    }
  }

  Future<String> waitForJson(String script, {int attempts = 24}) async {
    for (final delay in pollDelays(attempts * 300)) {
      final value = await scriptString(script);
      if (value.startsWith('{') || value.startsWith('[')) return value;
      await _delay(delay);
    }
    throw TimeoutException('等待小红书页面数据超时');
  }

  Future<void> waitForBool(String script, {required String label}) async {
    for (final delay in pollDelays(4800)) {
      if (await scriptBool(script)) return;
      await _delay(delay);
    }
    throw StateError('$label失败');
  }

  Future<bool> scriptBool(String script) async {
    final result = await WebOperationQueue.wait(
      () => controller.runJavaScriptReturningResult(script),
    );
    if (result is bool) return result;
    return _decodeScriptString(result) == 'true';
  }

  Future<String> scriptString(String script) async {
    final result = await WebOperationQueue.wait(
      () => controller.runJavaScriptReturningResult(script),
    );
    return _decodeScriptString(result);
  }

  String _decodeScriptString(Object result) {
    if (result is! String) return result.toString();
    try {
      final decoded = jsonDecode(result);
      return decoded is String ? decoded : result;
    } on FormatException {
      return result;
    }
  }

  bool _matchesTarget(Uri actual, Uri? target) {
    if (target == null) return false;
    return target.origin == actual.origin &&
        target.path == actual.path &&
        target.queryParameters['_'] == actual.queryParameters['_'] &&
        target.queryParameters['keyword'] ==
            actual.queryParameters['keyword'] &&
        target.queryParameters['tab'] == actual.queryParameters['tab'];
  }

  bool _allowed(Uri uri) =>
      uri.scheme == 'https' &&
      (uri.host == 'xiaohongshu.com' || uri.host.endsWith('.xiaohongshu.com'));
}
