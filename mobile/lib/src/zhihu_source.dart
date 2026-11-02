import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'models.dart';
import 'source.dart';
import 'source_diagnostics.dart';

class ZhihuSource
    implements
        FeedSource,
        ContentInteractor,
        ThreadPageReader,
        ProfileReader,
        RelationshipInteractor,
        RelationshipStateReader,
        FollowingAuthorsReader {
  ZhihuSource._(this._secureStorage, {this.enabled = true});

  static const _credentialKey = 'zhihu.cookie';

  final FlutterSecureStorage _secureStorage;
  final bool enabled;
  TiebaSessionStatus _sessionStatus = const TiebaSessionStatus(
    TiebaSessionState.signedOut,
  );
  Future<TiebaSessionStatus>? _loginCheck;
  Future<void> _startup = Future<void>.value();

  TiebaSessionStatus get sessionStatus => _sessionStatus;

  static ZhihuSource unavailable() =>
      ZhihuSource._(const FlutterSecureStorage(), enabled: false);

  static Future<ZhihuSource> create({
    FlutterSecureStorage? secureStorage,
  }) async {
    final storage = secureStorage ?? const FlutterSecureStorage();
    final source = ZhihuSource._(storage);
    await MixsocialCore.configureZhihu();
    // Restoring the cookie includes remote validation. Keep it behind source
    // operations so cached content and navigation can render immediately.
    source._startup = source._restoreStoredCredential();
    return source;
  }

  Future<void> _restoreStoredCredential() async {
    try {
      final credential = await _secureStorage.read(key: _credentialKey);
      if (credential != null && credential.isNotEmpty) {
        var restored = credential;
        try {
          restored = zhihuCredentialForSameAccount(
            credential,
            await MixsocialCore.zhihuWebCookieHeader().timeout(
              const Duration(milliseconds: 500),
            ),
          );
        } catch (_) {
          // WebView may be unavailable; keep the saved credential intact.
        }
        _sessionStatus = TiebaSessionStatus.fromResponse(
          mapOf(
            jsonDecode(
              await MixsocialCore.loginZhihu(
                restored,
              ).timeout(const Duration(milliseconds: 2200)),
            ),
          ),
        );
        if (_sessionStatus.verified && restored != credential) {
          await _secureStorage.write(key: _credentialKey, value: restored);
        }
      }
    } catch (error) {
      _sessionStatus = TiebaSessionStatus.fromFailure(error);
      sourceDiagnostics.record(SourceId.zhihu, '登录验证', error);
      // Keep the cookie through transient network or risk-control failures.
    }
  }

  @override
  SourceId get id => SourceId.zhihu;

  @override
  Set<SourceCapability> get capabilities => const <SourceCapability>{
    SourceCapability.feed,
    SourceCapability.search,
    SourceCapability.detail,
    SourceCapability.like,
    SourceCapability.comment,
    SourceCapability.reply,
    SourceCapability.hot,
    SourceCapability.followingFeed,
    SourceCapability.login,
    SourceCapability.follow,
  };

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) async {
    _requireEnabled();
    await _startup;
    return FeedPage.decode(await MixsocialCore.browseZhihu(channel.id, cursor));
  }

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) async {
    _requireEnabled();
    await _startup;
    return FeedPage.decode(await MixsocialCore.searchZhihu(query, cursor));
  }

  @override
  Future<FeedDetail> detail(ContentRef ref) async {
    _validateRef(ref);
    await _startup;
    return FeedDetail.decode(
      await MixsocialCore.zhihuDetail(jsonEncode(ref.toJson())),
    );
  }

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) async {
    _validateRef(ref);
    await _startup;
    if (cursor.isEmpty) return detail(ref);
    final page = FeedCommentPage.decode(
      await MixsocialCore.zhihuComments(
        jsonEncode(ref.toJson()),
        cursor == 'initial-comments' ? '' : cursor,
      ),
      source: SourceId.zhihu,
    );
    return FeedDetail(
      item: FeedItem(
        ref: ref,
        title: '',
        author: const Author(
          ref: ProfileRef(source: SourceId.zhihu, id: ''),
          id: '',
          name: '未知用户',
        ),
        stats: const ItemStats(),
      ),
      body: '',
      comments: page.comments,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore,
    );
  }

  Future<FeedPage> answers(ContentRef ref, {String cursor = ''}) async {
    _validateRef(ref);
    await _startup;
    return FeedPage.decode(
      await MixsocialCore.zhihuAnswers(jsonEncode(ref.toJson()), cursor),
    );
  }

  @override
  Future<void> like(ContentRef ref, bool value) async {
    _validateRef(ref);
    await _startup;
    await MixsocialCore.likeZhihu(jsonEncode(ref.toJson()), value);
  }

  @override
  Future<void> follow(ProfileRef profile, bool value) async {
    _requireEnabled();
    if (profile.source != SourceId.zhihu || !profile.isIdentifiable) {
      throw ArgumentError('无效的知乎作者引用');
    }
    await _startup;
    await MixsocialCore.followZhihu(jsonEncode(profile.toJson()), value);
  }

  @override
  Future<bool> following(ProfileRef profile) async {
    _requireEnabled();
    if (profile.source != SourceId.zhihu || !profile.isIdentifiable) {
      throw ArgumentError('无效的知乎作者引用');
    }
    await _startup;
    final value = mapOf(
      jsonDecode(
        await MixsocialCore.followingZhihu(jsonEncode(profile.toJson())),
      ),
    )['following'];
    if (value is! bool) throw StateError('知乎未返回关注状态，请刷新核对');
    return value;
  }

  @override
  Future<ProfilePage> profile(
    ProfileRef profile, {
    ProfileSection section = ProfileSection.notes,
    String cursor = '',
  }) async {
    _requireEnabled();
    if (profile.source != SourceId.zhihu || !profile.isIdentifiable) {
      throw ArgumentError('无效的知乎作者引用');
    }
    if (section != ProfileSection.notes) {
      throw StateError('知乎主页当前提供公开回答动态；收藏夹与赞同记录请到官方网页查看');
    }
    await _startup;
    try {
      return ProfilePage.decode(
        await MixsocialCore.profileZhihu(
          jsonEncode(profile.toJson()),
          cursor: cursor,
        ),
      );
    } catch (error) {
      sourceDiagnostics.record(SourceId.zhihu, '作者主页', error);
      throw StateError(SourceFailure.from(error).message);
    }
  }

  @override
  Future<AuthorPage> followingAuthors({String cursor = ''}) async {
    _requireEnabled();
    await _startup;
    return AuthorPage.decode(
      await MixsocialCore.followingAuthorsZhihu(cursor: cursor),
      source: SourceId.zhihu,
    );
  }

  Future<Author> currentProfile() async {
    final status = await checkLogin();
    if (!status.verified) throw StateError(status.label);
    return Author(
      ref: ProfileRef(source: SourceId.zhihu, id: status.userId),
      id: status.userId,
      name: status.username.isEmpty ? '我的知乎主页' : status.username,
    );
  }

  @override
  Future<void> favorite(ContentRef ref, bool value) async {
    throw StateError('知乎暂不支持选择收藏夹；可使用本地收藏');
  }

  @override
  Future<void> comment(ContentRef ref, String body) async {
    _validateRef(ref);
    await _startup;
    await MixsocialCore.commentZhihu(jsonEncode(ref.toJson()), body);
  }

  @override
  Future<void> reply(ContentRef ref, ContentRef comment, String body) async {
    _validateRef(ref);
    await _startup;
    if (comment.source != SourceId.zhihu || comment.id.trim().isEmpty) {
      throw ArgumentError('知乎回复目标无效');
    }
    await MixsocialCore.replyZhihu(
      jsonEncode(ref.toJson()),
      jsonEncode(comment.toJson()),
      body,
    );
  }

  Future<void> loginWithCredential(String credential) async {
    _requireEnabled();
    await _startup;
    final value = credential.trim();
    if (value.isEmpty) throw ArgumentError('知乎 Cookie 不能为空');
    _sessionStatus = TiebaSessionStatus.fromResponse(
      mapOf(jsonDecode(await MixsocialCore.loginZhihu(value))),
    );
    if (!_sessionStatus.verified) throw StateError('知乎未确认登录成功');
    await _secureStorage.write(key: _credentialKey, value: value);
  }

  Future<TiebaSessionStatus> checkLogin() {
    if (!enabled) {
      return Future<TiebaSessionStatus>.value(
        const TiebaSessionStatus(TiebaSessionState.signedOut),
      );
    }
    if (_loginCheck != null) return _loginCheck!;
    final check = _checkLogin();
    _loginCheck = check;
    return check.whenComplete(() => _loginCheck = null);
  }

  Future<TiebaSessionStatus> _checkLogin() async {
    await _startup;
    try {
      final value = await _secureStorage.read(key: _credentialKey);
      if (value == null || value.isEmpty) {
        return _sessionStatus = const TiebaSessionStatus(
          TiebaSessionState.signedOut,
        );
      }
      _sessionStatus = TiebaSessionStatus.fromResponse(
        mapOf(jsonDecode(await MixsocialCore.zhihuLoginStatus())),
      );
      if (!_sessionStatus.verified) {
        _sessionStatus = TiebaSessionStatus.fromResponse(
          mapOf(jsonDecode(await MixsocialCore.loginZhihu(value))),
        );
      }
    } catch (error) {
      _sessionStatus = TiebaSessionStatus.fromFailure(error);
      sourceDiagnostics.record(SourceId.zhihu, '登录验证', error);
    }
    return _sessionStatus;
  }

  Future<bool> loginFromWebViewCookies() async {
    _requireEnabled();
    // Read the raw Android header: webview_flutter's getCookies currently
    // truncates values containing '=' (including Zhihu's d_c0).
    final credential = zhihuCredentialFromCookieHeader(
      await MixsocialCore.zhihuWebCookieHeader(),
    );
    if (credential == null) return false;
    await loginWithCredential(credential);
    return true;
  }

  Future<bool> hasCredential() async {
    if (!enabled) return false;
    final value = await _secureStorage.read(key: _credentialKey);
    return value != null && value.isNotEmpty;
  }

  /// Only used by the user-initiated, end-to-end encrypted device transfer.
  Future<String?> exportCredentialForTransfer() async {
    if (!enabled) return null;
    final value = (await _secureStorage.read(key: _credentialKey))?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  /// Persists first so a temporary network failure cannot lose the transfer.
  Future<void> importCredentialFromTransfer(String credential) async {
    _requireEnabled();
    await _startup;
    final value = credential.trim();
    if (value.isEmpty ||
        value.length > 65536 ||
        value.contains(RegExp(r'[\r\n]'))) {
      throw const FormatException('知乎登录凭据无效');
    }
    await _secureStorage.write(key: _credentialKey, value: value);
    try {
      _sessionStatus = TiebaSessionStatus.fromResponse(
        mapOf(jsonDecode(await MixsocialCore.loginZhihu(value))),
      );
    } catch (error) {
      _sessionStatus = TiebaSessionStatus.fromFailure(error);
      sourceDiagnostics.record(SourceId.zhihu, '迁移后登录验证', error);
    }
  }

  Future<void> logout() async {
    if (!enabled) return;
    await _startup;
    await MixsocialCore.clearZhihuCredential();
    _sessionStatus = const TiebaSessionStatus(TiebaSessionState.signedOut);
    await _secureStorage.delete(key: _credentialKey);
  }

  Future<WebViewController> authorInteractionController(ProfileRef ref) async {
    _requireEnabled();
    if (ref.source != SourceId.zhihu || ref.id.trim().isEmpty) {
      throw ArgumentError('无效的知乎作者引用');
    }
    await _startup;
    final credential = await _secureStorage.read(key: _credentialKey);
    if (credential != null && credential.isNotEmpty) {
      // Preserve literal '=', '+', '%' and quotes when returning the session
      // to the browser; the generic WebView setter URL-encodes cookie values.
      await MixsocialCore.restoreZhihuWebCookies(credential);
    }
    final supplied = Uri.tryParse(ref.url);
    final uri =
        supplied != null &&
            supplied.host == 'www.zhihu.com' &&
            supplied.userInfo.isEmpty &&
            supplied.path.startsWith('/people/')
        ? supplied.replace(scheme: 'https')
        : Uri.https('www.zhihu.com').replace(
            pathSegments: ['people', ref.token.isNotEmpty ? ref.token : ref.id],
          );
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            final next = Uri.tryParse(request.url);
            return next != null &&
                    next.scheme == 'https' &&
                    next.userInfo.isEmpty &&
                    (next.host == 'zhihu.com' ||
                        next.host.endsWith('.zhihu.com'))
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      );
    await controller.loadRequest(uri);
    return controller;
  }

  void _validateRef(ContentRef ref) {
    _requireEnabled();
    if (ref.source != SourceId.zhihu || ref.id.trim().isEmpty) {
      throw ArgumentError('无效的知乎内容引用');
    }
  }

  void _requireEnabled() {
    if (!enabled) throw StateError('知乎移动核心尚未启用');
  }
}

String? zhihuCredentialFromCookies(Iterable<WebViewCookie> cookies) {
  final values = <String, String>{};
  for (final cookie in cookies) {
    final name = cookie.name.trim().toLowerCase();
    final value = cookie.value.trim();
    if (value.isNotEmpty && const {'_xsrf', 'd_c0', 'z_c0'}.contains(name)) {
      values[name] = value;
    }
  }
  if (const {
    '_xsrf',
    'd_c0',
    'z_c0',
  }.any((name) => !values.containsKey(name))) {
    return null;
  }
  return <String>[
    '_xsrf=${values['_xsrf']}',
    'd_c0=${values['d_c0']}',
    'z_c0=${values['z_c0']}',
  ].join('; ');
}

Map<String, String> _zhihuCookieValues(String header) {
  final values = <String, String>{};
  if (header.contains(RegExp(r'[\r\n]'))) return values;
  for (final part in header.split(';')) {
    final separator = part.indexOf('=');
    if (separator <= 0) continue;
    final name = part.substring(0, separator).trim();
    final value = part.substring(separator + 1).trim();
    if (const {'_xsrf', 'd_c0', 'z_c0'}.contains(name) && value.isNotEmpty) {
      values[name] = value;
    }
  }
  return values;
}

String? zhihuCredentialFromCookieHeader(String header) =>
    zhihuCredentialFromCookies(
      _zhihuCookieValues(header).entries.map(
        (entry) => WebViewCookie(
          name: entry.key,
          value: entry.value,
          domain: '.zhihu.com',
        ),
      ),
    );

/// Repair older truncated device cookies only for the exact saved login ticket.
/// A different account in the shared browser must never replace the app account.
String zhihuCredentialForSameAccount(String stored, String webHeader) {
  final web = zhihuCredentialFromCookieHeader(webHeader);
  if (web == null) return stored;
  final savedValues = _zhihuCookieValues(stored);
  final webValues = _zhihuCookieValues(web);
  return savedValues['z_c0'] == webValues['z_c0'] ? web : stored;
}
