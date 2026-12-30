import 'dart:async';

import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'design_system.dart';
import 'following_screen.dart';
import 'login_account_cards.dart';
import 'login_webview_sheet.dart';
import 'models.dart';
import 'profile_screen.dart';
import 'settings_preferences_section.dart';
import 'source_diagnostics.dart';

export 'login_webview_sheet.dart'
    show TiebaLoginScreen, XhsLoginScreen, ZhihuLoginScreen;

class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, required this.controller});

  final MixsocialController controller;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  bool _checking = true;
  bool _xhsLoggedIn = false;
  bool _tiebaCredentialSaved = false;
  bool _zhihuCredentialSaved = false;
  TiebaSessionStatus _tiebaStatus = const TiebaSessionStatus(
    TiebaSessionState.signedOut,
  );
  TiebaSessionStatus _zhihuStatus = const TiebaSessionStatus(
    TiebaSessionState.signedOut,
  );
  int _statusGeneration = 0;
  bool _openingXhsProfile = false;
  bool _openingTiebaProfile = false;
  Object? _xhsStatusError;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshStatus());
  }

  Future<void> _refreshStatus() async {
    if (!mounted) return;
    final generation = ++_statusGeneration;
    // A returning login or transfer route can have revoked the displayed
    // identity. Drop it before waiting on storage or the shared WebView.
    setState(() {
      _checking = true;
      _discardRevokedStatuses();
    });
    var tiebaSaved = _tiebaCredentialSaved;
    var tiebaStatus = _tiebaStatus;
    try {
      tiebaSaved = await widget.controller.tieba.hasCredential();
      tiebaStatus = tiebaSaved
          ? widget.controller.tieba.sessionStatus
          : const TiebaSessionStatus(TiebaSessionState.signedOut);
      if (tiebaSaved && tiebaStatus.state == TiebaSessionState.signedOut) {
        tiebaStatus = const TiebaSessionStatus(TiebaSessionState.saved);
      }
    } catch (error) {
      sourceDiagnostics.record(SourceId.tieba, '登录验证', error);
      tiebaStatus = TiebaSessionStatus.fromFailure(error);
    }
    if (!mounted || generation != _statusGeneration) return;
    var xhsLoggedIn = false;
    Object? xhsError;
    try {
      xhsLoggedIn = await widget.controller.xhs.isLoggedIn();
    } catch (error) {
      sourceDiagnostics.record(SourceId.xhs, '登录验证', error);
      xhsError = SourceFailure.from(error).message;
    }
    if (!mounted || generation != _statusGeneration) return;
    var zhihuSaved = _zhihuCredentialSaved;
    var zhihuStatus = _zhihuStatus;
    try {
      zhihuSaved = await widget.controller.zhihu.hasCredential();
      zhihuStatus = zhihuSaved
          ? widget.controller.zhihu.sessionStatus
          : const TiebaSessionStatus(TiebaSessionState.signedOut);
      if (zhihuSaved && zhihuStatus.state == TiebaSessionState.signedOut) {
        zhihuStatus = const TiebaSessionStatus(TiebaSessionState.saved);
      }
    } catch (error) {
      sourceDiagnostics.record(SourceId.zhihu, '登录验证', error);
      zhihuStatus = TiebaSessionStatus.fromFailure(error);
    }
    if (!mounted || generation != _statusGeneration) return;
    setState(() {
      _checking = false;
      _tiebaCredentialSaved = tiebaSaved;
      _tiebaStatus = tiebaStatus;
      _xhsLoggedIn = xhsLoggedIn;
      _xhsStatusError = xhsError;
      _zhihuCredentialSaved = zhihuSaved;
      _zhihuStatus = zhihuStatus;
    });
  }

  Future<void> _verifyTieba() async {
    if (_checking) return;
    final generation = ++_statusGeneration;
    setState(() => _checking = true);
    try {
      final status = await widget.controller.tieba.checkLogin();
      if (mounted && generation == _statusGeneration) {
        setState(() => _tiebaStatus = status);
      }
    } catch (error) {
      sourceDiagnostics.record(SourceId.tieba, '登录验证', error);
      if (mounted && generation == _statusGeneration) {
        setState(() => _tiebaStatus = TiebaSessionStatus.fromFailure(error));
      }
    } finally {
      if (mounted && generation == _statusGeneration) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _verifyZhihu() async {
    if (_checking) return;
    final generation = ++_statusGeneration;
    setState(() => _checking = true);
    try {
      final status = await widget.controller.zhihu.checkLogin();
      if (mounted && generation == _statusGeneration) {
        setState(() => _zhihuStatus = status);
      }
    } catch (error) {
      sourceDiagnostics.record(SourceId.zhihu, '登录验证', error);
      if (mounted && generation == _statusGeneration) {
        setState(() => _zhihuStatus = TiebaSessionStatus.fromFailure(error));
      }
    } finally {
      if (mounted && generation == _statusGeneration) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _openXhsLogin() async {
    final loggedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => XhsLoginScreen(controller: widget.controller),
      ),
    );
    if (!mounted) return;
    if (loggedIn == true) {
      setState(() {
        _xhsLoggedIn = true;
        _xhsStatusError = null;
      });
      await _refreshFeed(SourceId.xhs);
    }
  }

  Future<void> _openTiebaLogin() async {
    final loggedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => TiebaLoginScreen(controller: widget.controller),
      ),
    );
    if (!mounted) return;
    await _refreshStatus();
    if (loggedIn == true && mounted) await widget.controller.refresh();
  }

  Future<void> _openZhihuLogin() async {
    final loggedIn = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => ZhihuLoginScreen(controller: widget.controller),
      ),
    );
    if (!mounted) return;
    await _refreshStatus();
    if (loggedIn == true && mounted) await widget.controller.refresh();
  }

  Future<void> _openXhsProfile() async {
    if (_checking || _openingXhsProfile || !_xhsLoggedIn) return;
    setState(() => _openingXhsProfile = true);
    try {
      final author = await widget.controller.xhs.currentProfile();
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ProfileScreen(
            controller: widget.controller,
            author: author,
            isOwnProfile: true,
          ),
        ),
      );
    } catch (error) {
      if (mounted) _showMessage(safeSourceMessage(error), error: true);
    } finally {
      if (mounted) setState(() => _openingXhsProfile = false);
    }
  }

  Future<void> _openTiebaProfile() async {
    if (_checking || _openingTiebaProfile) return;
    setState(() => _openingTiebaProfile = true);
    try {
      final author = await widget.controller.tieba.currentProfile();
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ProfileScreen(
            controller: widget.controller,
            author: author,
            isOwnProfile: true,
          ),
        ),
      );
    } catch (error) {
      if (mounted) _showMessage(SourceFailure.from(error).message, error: true);
    } finally {
      if (mounted) {
        setState(() {
          _openingTiebaProfile = false;
          _tiebaStatus = widget.controller.tieba.sessionStatus;
        });
      }
    }
  }

  void _discardRevokedStatuses() {
    if (_tiebaCredentialSaved &&
        widget.controller.tieba.sessionStatus.state ==
            TiebaSessionState.unverified) {
      _tiebaCredentialSaved = false;
      _tiebaStatus = widget.controller.tieba.sessionStatus;
    }
    if (_zhihuCredentialSaved &&
        widget.controller.zhihu.sessionStatus.state ==
            TiebaSessionState.unverified) {
      _zhihuCredentialSaved = false;
      _zhihuStatus = widget.controller.zhihu.sessionStatus;
    }
  }

  Future<void> _onRevoked(
    MixsocialController controller,
    SourceId source, {
    void Function(int generation)? onGeneration,
  }) async {
    if (mounted) {
      final generation = ++_statusGeneration;
      onGeneration?.call(generation);
      setState(_discardRevokedStatuses);
    }
    await controller.accountChanged(source);
  }
  Future<void> _importBduss() async {
    final credential = await promptTiebaBduss(context);
    if (credential == null || !mounted) return;
    await _withProgress((onRevoked) async {
      final controller = widget.controller;
      await controller.tieba.loginWithCredential(
        credential,
        onRevoked: (source) => onRevoked(controller, source),
      );
      if (!mounted) return;
      setState(() {
        _tiebaCredentialSaved = true;
        _tiebaStatus = widget.controller.tieba.sessionStatus;
      });
      await widget.controller.refresh();
      if (mounted) _showMessage('贴吧登录成功，BDUSS 已保存到系统安全存储');
    });
  }

  Future<void> _importZhihuCookie() async {
    final credential = await promptZhihuCookie(context);
    if (credential == null || !mounted) return;
    await _withProgress((onRevoked) async {
      final controller = widget.controller;
      await controller.zhihu.loginWithCredential(
        credential,
        onRevoked: (source) => onRevoked(controller, source),
      );
      if (!mounted) return;
      setState(() {
        _zhihuCredentialSaved = true;
        _zhihuStatus = widget.controller.zhihu.sessionStatus;
      });
      await widget.controller.refresh();
      if (mounted) _showMessage('知乎登录成功，Cookie 已保存到系统安全存储');
    });
  }

  Future<void> _logoutTieba() async {
    final confirmed = await confirmTiebaLogout(context);
    if (confirmed != true || !mounted) return;
    await _withProgress((_) async {
      await widget.controller.tieba.logout();
      if (!mounted) return;
      setState(() {
        _tiebaCredentialSaved = false;
        _tiebaStatus = const TiebaSessionStatus(TiebaSessionState.signedOut);
      });
      await _refreshFeed(SourceId.tieba);
    });
  }

  Future<void> _logoutZhihu() async {
    final confirmed = await confirmZhihuLogout(context);
    if (confirmed != true || !mounted) return;
    await _withProgress((_) async {
      await widget.controller.zhihu.logout();
      if (!mounted) return;
      setState(() {
        _zhihuCredentialSaved = false;
        _zhihuStatus = const TiebaSessionStatus(TiebaSessionState.signedOut);
      });
      await _refreshFeed(SourceId.zhihu);
    });
  }

  Future<void> _refreshFeed(SourceId source) async {
    final controller = widget.controller;
    await controller.accountChanged(source);
    if (mounted) await controller.refresh();
  }

  Future<void> _withProgress(
    Future<void> Function(
      Future<void> Function(MixsocialController, SourceId) onRevoked,
    )
    action,
  ) async {
    if (_checking) return;
    var generation = ++_statusGeneration;
    var handedOff = false;
    setState(() => _checking = true);
    try {
      await action(
        (controller, source) => _onRevoked(
          controller,
          source,
          onGeneration: (next) => generation = next,
        ),
      );
    } catch (error) {
      if (mounted) {
        _showMessage(safeSourceMessage(error), error: true);
        handedOff = true;
        await _refreshStatus();
      }
    } finally {
      if (mounted && !handedOff && generation == _statusGeneration) {
        setState(() => _checking = false);
      }
    }
  }

  void _showMessage(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final xhsCard = XhsAccountCard(
      checking: _checking,
      loggedIn: _xhsLoggedIn,
      statusError: _xhsStatusError,
      openingProfile: _openingXhsProfile,
      onLogin: _openXhsLogin,
      onProfile: _openXhsProfile,
    );
    final tiebaCard = TiebaAccountCard(
      checking: _checking,
      status: _tiebaStatus,
      credentialSaved: _tiebaCredentialSaved,
      openingProfile: _openingTiebaProfile,
      onLogin: _openTiebaLogin,
      onVerify: _verifyTieba,
      onProfile: _openTiebaProfile,
      onImport: _importBduss,
      onLogout: _logoutTieba,
    );
    final zhihuCard = ZhihuAccountCard(
      checking: _checking,
      status: _zhihuStatus,
      credentialSaved: _zhihuCredentialSaved,
      onLogin: _openZhihuLogin,
      onVerify: _verifyZhihu,
      onImport: _importZhihuCookie,
      onLogout: _logoutZhihu,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('我的'),
        actions: <Widget>[
          IconButton(
            tooltip: '重新检查',
            onPressed: _checking ? null : _refreshStatus,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshStatus,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final wide = constraints.maxWidth >= 760;
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: <Widget>[
                Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1040),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (_checking)
                          const LinearProgressIndicator(minHeight: 2),
                        const SizedBox(height: AppSpacing.md),
                        if (wide)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Expanded(child: xhsCard),
                              const SizedBox(width: AppSpacing.lg),
                              Expanded(child: tiebaCard),
                              const SizedBox(width: AppSpacing.lg),
                              Expanded(child: zhihuCard),
                            ],
                          )
                        else ...<Widget>[
                          xhsCard,
                          const SizedBox(height: AppSpacing.md),
                          tiebaCard,
                          const SizedBox(height: AppSpacing.md),
                          zhihuCard,
                        ],
                        const SizedBox(height: AppSpacing.xl),
                        SettingsPreferencesSection(
                          controller: widget.controller,
                          onTransferComplete: _refreshStatus,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Card(
                          child: ListTile(
                            key: const Key('open-following-hub'),
                            leading: const Icon(Icons.people_alt_outlined),
                            title: const Text('我的关注'),
                            subtitle: const Text('管理关注的作者与贴吧（含吧等级与经验）'),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.push<void>(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => FollowingHubScreen(
                                  controller: widget.controller,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                const Icon(Icons.security_outlined),
                                const SizedBox(width: AppSpacing.md),
                                Expanded(
                                  child: Text(
                                    'Cookie 和 BDUSS 不进入信息流、详情或普通缓存数据库。它们等同登录凭据，请勿发给他人。',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xl),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
