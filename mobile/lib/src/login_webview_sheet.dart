import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'source_diagnostics.dart';
import 'models.dart';

class TiebaLoginScreen extends StatefulWidget {
  const TiebaLoginScreen({super.key, required this.controller});

  final MixsocialController controller;

  @override
  State<TiebaLoginScreen> createState() => _TiebaLoginScreenState();
}

class _TiebaLoginScreenState extends _CookieLoginState<TiebaLoginScreen> {
  @override
  final loginUri = Uri.parse(
    'https://passport.baidu.com/v2/?login&tpl=tb&u='
    'https%3A%2F%2Ftieba.baidu.com%2Findex.html',
  );

  @override
  String get domain => 'baidu.com';
  @override
  String get title => '贴吧登录';
  @override
  Key get webViewKey => const Key('tieba-login-webview');
  @override
  Widget get loadingView =>
      const AppLoadingView(title: '正在打开百度登录', message: '登录凭据只会保存在系统安全存储');
  @override
  String get errorTitle => '百度登录页加载失败';
  @override
  String get instructions => '请在百度官方页面完成登录。检测到的 BDUSS 经贴吧接口校验后才会写入系统安全存储。';
  @override
  String get missingCookie => '尚未检测到 BDUSS，请在网页内完成登录后重试';

  @override
  Future<bool> captureCookies() => widget.controller.tieba
      .loginFromWebViewCookies(onRevoked: widget.controller.accountChanged);
}

class ZhihuLoginScreen extends StatefulWidget {
  const ZhihuLoginScreen({super.key, required this.controller});

  final MixsocialController controller;

  @override
  State<ZhihuLoginScreen> createState() => _ZhihuLoginScreenState();
}

class _ZhihuLoginScreenState extends _CookieLoginState<ZhihuLoginScreen> {
  @override
  final loginUri = Uri.parse('https://www.zhihu.com/signin?next=%2F');

  @override
  String get domain => 'zhihu.com';
  @override
  String get title => '知乎登录';
  @override
  Key get webViewKey => const Key('zhihu-login-webview');
  @override
  Widget get loadingView => const AppLoadingView(
    title: '正在打开知乎登录',
    message: '登录 Cookie 经校验后保存到系统安全存储',
  );
  @override
  String get errorTitle => '知乎登录页加载失败';
  @override
  String get instructions =>
      '请在知乎官方页面完成登录。应用只提取 z_c0、_xsrf 和 d_c0，并交给本地 Go 核心校验。';
  @override
  String get missingCookie => '尚未检测到完整知乎 Cookie，请在网页内完成登录后重试';

  @override
  Future<bool> captureCookies() => widget.controller.zhihu
      .loginFromWebViewCookies(onRevoked: widget.controller.accountChanged);
}

abstract class _CookieLoginState<T extends StatefulWidget> extends State<T> {
  Uri get loginUri;
  String get domain;
  String get title;
  Key get webViewKey;
  Widget get loadingView;
  String get errorTitle;
  String get instructions;
  String get missingCookie;
  Future<bool> captureCookies();

  bool _allows(Uri uri) =>
      uri.scheme == 'https' &&
      (uri.host == domain || uri.host.endsWith('.$domain'));

  WebViewController? _webViewController;
  bool _loading = true;
  bool _checking = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    try {
      final controller = WebViewController();
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (NavigationRequest request) {
            final uri = Uri.tryParse(request.url);
            return uri != null && _allows(uri)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (_) {
            if (mounted) {
              setState(() {
                _loading = false;
                _error = null;
              });
            }
          },
          onWebResourceError: (WebResourceError error) {
            if (error.isForMainFrame != true || !mounted) return;
            setState(() {
              _loading = false;
              _error = StateError('$errorTitle：${error.description}');
            });
          },
        ),
      );
      if (!mounted) return;
      setState(() => _webViewController = controller);
      await controller.loadRequest(loginUri);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _reload() async {
    if (_checking) return;
    final controller = _webViewController;
    setState(() {
      _loading = true;
      _error = null;
    });
    if (controller == null) {
      await _prepare();
      return;
    }
    try {
      await controller.loadRequest(loginUri);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error;
      });
    }
  }

  Future<void> _finish() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final loggedIn = await captureCookies();
      if (!mounted) return;
      if (loggedIn) {
        Navigator.pop(context, true);
      } else {
        _showMessage(missingCookie);
      }
    } catch (error) {
      if (mounted) _showMessage(safeSourceMessage(error));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _showMessage(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final webViewController = _webViewController;
    final page = Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: <Widget>[
          IconButton(
            tooltip: '重新加载',
            onPressed: _loading || _checking ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Expanded(
            child: Stack(
              children: <Widget>[
                if (webViewController != null)
                  Positioned.fill(
                    child: WebViewWidget(
                      key: webViewKey,
                      controller: webViewController,
                    ),
                  ),
                if (_error == null && (_loading || webViewController == null))
                  Positioned.fill(
                    child: ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: loadingView,
                    ),
                  ),
                if (_error != null)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: AppStateView(
                        icon: Icons.cloud_off_outlined,
                        iconColor: Theme.of(context).colorScheme.error,
                        title: errorTitle,
                        message: safeSourceMessage(_error!),
                        actionLabel: '重新加载',
                        onAction: _reload,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Row(
                children: <Widget>[
                  Expanded(child: Text(instructions)),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _loading || _checking ? null : _finish,
                    child: _checking
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('我已完成'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return PopScope(canPop: !_checking, child: page);
  }
}

class XhsLoginScreen extends StatefulWidget {
  const XhsLoginScreen({super.key, required this.controller});

  final MixsocialController controller;

  @override
  State<XhsLoginScreen> createState() => _XhsLoginScreenState();
}

class _XhsLoginScreenState extends State<XhsLoginScreen> {
  bool _loading = true;
  bool _checking = false;
  bool _polling = false;
  bool _completed = false;
  Object? _error;
  Timer? _loginPoll;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  void _completeLogin() {
    if (!mounted || _completed) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    _completed = true;
    _loginPoll?.cancel();
    Navigator.pop(context, true);
  }

  Future<void> _open() async {
    _loginPoll?.cancel();
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      await widget.controller.xhs.openLogin();
      if (!mounted || _completed) return;
      _loginPoll = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => unawaited(_pollLogin()),
      );
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pollLogin() async {
    if (_polling || _checking || _completed || !mounted) return;
    _polling = true;
    try {
      final loggedIn = await widget.controller.xhs.isLoggedIn();
      if (!mounted || _completed || _checking) return;
      if (loggedIn) {
        _completeLogin();
      }
    } catch (error) {
      // A QR redirect may briefly interrupt the WebView session check.
      sourceDiagnostics.record(SourceId.xhs, '登录验证', error);
    } finally {
      _polling = false;
    }
  }

  @override
  void dispose() {
    _loginPoll?.cancel();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_checking || _completed) return;
    setState(() => _checking = true);
    try {
      final loggedIn = await widget.controller.xhs.isLoggedIn();
      if (!mounted || _completed) return;
      if (loggedIn) {
        _completeLogin();
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('尚未检测到登录状态，请在网页内完成登录后重试')));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(safeSourceMessage(error))));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = Scaffold(
      appBar: AppBar(
        title: const Text('小红书登录'),
        actions: <Widget>[
          IconButton(
            tooltip: '重新加载',
            onPressed: _loading || _checking ? null : _open,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          Expanded(
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: widget.controller.xhs.webView(
                    key: const Key('xhs-login-webview'),
                  ),
                ),
                if (_loading)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: const AppLoadingView(
                        title: '正在打开小红书登录',
                        message: '登录状态将由系统 WebView 安全保存',
                      ),
                    ),
                  ),
                if (_error != null)
                  Positioned.fill(
                    child: ColoredBox(
                      color: Theme.of(context).scaffoldBackgroundColor,
                      child: AppStateView(
                        icon: Icons.cloud_off_outlined,
                        iconColor: Theme.of(context).colorScheme.error,
                        title: '小红书登录页加载失败',
                        message: safeSourceMessage(_error!),
                        actionLabel: '重新加载',
                        onAction: _open,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              child: Row(
                children: <Widget>[
                  const Expanded(
                    child: Text(
                      '上方是 PC 网页端，可扫码或验证码登录。'
                      '登录成功后会自动返回，Cookie 仅保存在系统 WebView。',
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _loading || _checking ? null : _finish,
                    child: _checking
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('我已完成'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return PopScope(canPop: !_checking, child: page);
  }
}
