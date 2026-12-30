import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'credential_session.dart';
import 'models.dart';
import 'source.dart';
import 'source_diagnostics.dart';

class ZhihuSource
    implements
        FeedSource,
        ContentInteractor,
        ThreadPageReader,
        RelationshipInteractor,
        RelationshipStateReader {
  ZhihuSource._(this._secureStorage, {this.enabled = true});

  static const _credentialKey = 'zhihu.cookie';
  static final _webCookieDomains = <Uri>[
    Uri.parse('https://www.zhihu.com/'),
    Uri.parse('https://zhihu.com/'),
    Uri.parse('https://api.zhihu.com/'),
  ];

  final FlutterSecureStorage _secureStorage;
  final bool enabled;
  late final _session = CredentialSession(
    source: id,
    storage: _secureStorage,
    key: _credentialKey,
    login: MixsocialCore.loginZhihu,
    clear: MixsocialCore.clearZhihuCredential,
    maxLength: 65536,
    loginStatus: MixsocialCore.zhihuLoginStatus,
  );
  TiebaSessionStatus get sessionStatus => _session.status;
  Future<void> _startup = Future<void>.value();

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
    source._startup = source._session.check();
    return source;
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
    _session.requireVerified();
    await MixsocialCore.likeZhihu(jsonEncode(ref.toJson()), value);
  }

  @override
  Future<void> follow(ProfileRef profile, bool value) async {
    _requireEnabled();
    if (profile.source != SourceId.zhihu || !profile.isIdentifiable) {
      throw ArgumentError('无效的知乎作者引用');
    }
    _session.requireVerified();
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
  Future<void> favorite(ContentRef ref, bool value) async {
    throw StateError('知乎暂不支持选择收藏夹；可使用本地收藏');
  }

  @override
  Future<void> comment(ContentRef ref, String body) async {
    _validateRef(ref);
    _session.requireVerified();
    await MixsocialCore.commentZhihu(jsonEncode(ref.toJson()), body);
  }

  @override
  Future<void> reply(ContentRef ref, ContentRef comment, String body) async {
    _validateRef(ref);
    _session.requireVerified();
    if (comment.source != SourceId.zhihu || comment.id.trim().isEmpty) {
      throw ArgumentError('知乎回复目标无效');
    }
    await MixsocialCore.replyZhihu(
      jsonEncode(ref.toJson()),
      jsonEncode(comment.toJson()),
      body,
    );
  }

  Future<void> loginWithCredential(
    String credential, {
    Future<void> Function(SourceId)? onRevoked,
  }) async {
    _requireEnabled();
    await _session.replace(credential, onRevoked: onRevoked);
  }

  Future<TiebaSessionStatus> checkLogin() =>
      enabled ? _session.check() : Future.value(sessionStatus);

  Future<bool> loginFromWebViewCookies({
    Future<void> Function(SourceId)? onRevoked,
  }) async {
    _requireEnabled();
    final generation = _session.generation;
    final manager = WebViewCookieManager();
    final groups = await Future.wait<List<WebViewCookie>>(
      _webCookieDomains.map((Uri domain) => manager.getCookies(domain: domain)),
    );
    final credential = zhihuCredentialFromCookies(
      groups.expand((items) => items),
    );
    if (credential == null || generation != _session.generation) return false;
    await loginWithCredential(credential, onRevoked: onRevoked);
    return true;
  }

  Future<bool> hasCredential() async =>
      (await exportCredentialForTransfer()) != null;

  Future<String?> exportCredentialForTransfer() async {
    if (!enabled) return null;
    return _session.stored();
  }

  Future<void> importCredentialFromTransfer(String credential) async {
    _requireEnabled();
    await _session.replace(credential, transfer: true);
  }

  /// Ordinary logout leaves the official website signed in.
  Future<void> logout() async {
    if (!enabled) return;
    await _session.replace(null);
  }

  Future<WebViewController> authorInteractionController(ProfileRef ref) async {
    _requireEnabled();
    if (ref.source != SourceId.zhihu || ref.id.trim().isEmpty) {
      throw ArgumentError('无效的知乎作者引用');
    }
    final credential = await _session.interactionCredential();
    final cookies = WebViewCookieManager();
    for (final part in credential.split(';')) {
      final separator = part.indexOf('=');
      if (separator <= 0) continue;
      final name = part.substring(0, separator).trim();
      final value = part.substring(separator + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      await cookies.setCookie(
        WebViewCookie(
          name: name,
          value: value,
          domain: '.zhihu.com',
          path: '/',
        ),
      );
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
