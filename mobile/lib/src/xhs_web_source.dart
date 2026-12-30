import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:mixsocial_core/mixsocial_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'models.dart';
import 'source.dart';
import 'source_diagnostics.dart';
import 'web_operation_queue.dart';
import 'xhs_account_scripts.dart';
import 'xhs_comment_interaction_scripts.dart';
import 'xhs_interaction_scripts.dart';
import 'xhs_scripts.dart';
import 'xhs_web_session.dart';

class XhsSearchFilters {
  const XhsSearchFilters({
    this.sortBy = '综合',
    this.noteType = '不限',
    this.publishTime = '不限',
    this.searchScope = '不限',
    this.location = '不限',
  });

  final String sortBy;
  final String noteType;
  final String publishTime;
  final String searchScope;
  final String location;

  bool get isDefault =>
      sortBy == '综合' &&
      noteType == '不限' &&
      publishTime == '不限' &&
      searchScope == '不限' &&
      location == '不限';

  String get key => '$sortBy|$noteType|$publishTime|$searchScope|$location';

  Map<String, String> get selections => <String, String>{
    '排序依据': sortBy,
    '笔记类型': noteType,
    '发布时间': publishTime,
    '搜索范围': searchScope,
    '位置距离': location,
  };

  XhsSearchFilters copyWith({
    String? sortBy,
    String? noteType,
    String? publishTime,
    String? searchScope,
    String? location,
  }) => XhsSearchFilters(
    sortBy: sortBy ?? this.sortBy,
    noteType: noteType ?? this.noteType,
    publishTime: publishTime ?? this.publishTime,
    searchScope: searchScope ?? this.searchScope,
    location: location ?? this.location,
  );
}

class XhsWebSource
    implements
        FeedSource,
        ThreadPageReader,
        FloorReplyReader,
        ProfileReader,
        ContentInteractor,
        CommentInteractor,
        RelationshipInteractor {
  XhsWebSource._();

  static const _exploreUrl = 'https://www.xiaohongshu.com/explore';
  final _listSession = XhsWebSession();
  late final _detailSession = XhsWebSession(onCancel: _resetDetail);

  WebViewController get controller => _detailSession.controller;

  static const _unverifiedKey = 'xhs.unverifiedTransfer';
  final _preferences = SharedPreferencesAsync();
  bool _unverified = false;
  Future<void>? _accountChange;
  bool get _importing => _accountChange != null;
  bool _manualLogin = false;
  String? _activeListKey;
  int _listGeneration = -1;
  final _emittedNotes = <String>{};
  bool _listPageEmitted = false;
  final _appliedFilters = <String>{};
  Future<void>? _listSettling;
  String? _activeDetailId;
  int _detailCommentCount = 0;
  String? _activeProfileKey;
  int _profileItemCount = 0;
  XhsSearchFilters _searchFilters = const XhsSearchFilters();
  final WebViewCookieManager _cookieManager = WebViewCookieManager();

  XhsSearchFilters get searchFilters => _searchFilters;

  void setSearchFilters(XhsSearchFilters value) {
    if (_searchFilters.key == value.key) return;
    _searchFilters = value;
    _activeListKey = null;
  }

  static Future<XhsWebSource> create() async {
    final source = XhsWebSource._();
    await Future.wait([
      source._detailSession.configure(),
      source._listSession.configure(blockNetworkImages: true),
    ]);
    source._unverified =
        await source._preferences.getBool(_unverifiedKey) ?? false;
    if (source._unverified) {
      // An interrupted import can leave persistent WebView cookies. No source
      // operation may use them, even before the first login check.
      await source._clearSession();
      await source._clearUnverifiedMarker();
    }
    return source;
  }

  @override
  SourceId get id => SourceId.xhs;

  @override
  Set<SourceCapability> get capabilities => const <SourceCapability>{
    SourceCapability.feed,
    SourceCapability.search,
    SourceCapability.detail,
    SourceCapability.like,
    SourceCapability.favorite,
    SourceCapability.comment,
    SourceCapability.commentLike,
    SourceCapability.reply,
    SourceCapability.hot,
    SourceCapability.followingFeed,
    SourceCapability.login,
    SourceCapability.follow,
  };

  Widget webView({Key? key}) => WebViewWidget(key: key, controller: controller);

  Future<void> openLogin() async {
    if (_importing) throw StateError('正在切换账号');
    if (!_unverified) return _detailSession.read(_showLogin);
    await _resetAccount(() async {
      await _showLogin();
      _manualLogin = true;
    });
  }

  Future<void> _showLogin() async {
    await _navigateDetail(Uri.parse(_exploreUrl));
    await _detailSession.desktopizePage();
    for (var attempt = 0; attempt < 12; attempt++) {
      final state = await _detailSession.scriptString(xhsOpenLoginScript);
      if (state == 'loggedIn' || state == 'ready') return;
      await _delay(const Duration(milliseconds: 250));
    }
  }

  Future<void> openContentPage(ContentRef ref) => _readDetail(() async {
    _requireXhs(ref);
    await _navigateDetail(_contentUri(ref));
  });

  Future<Author> currentProfile() => _readDetail(() async {
    // Refresh the website's own account state; a persisted session cookie alone
    // is not enough to identify an authenticated user.
    await _navigateDetail(Uri.parse(_exploreUrl));
    try {
      final value = await _detailSession.waitForJson(
        xhsCurrentProfileScript,
        attempts: 24,
      );
      return Author.fromJson(mapOf(jsonDecode(value)), SourceId.xhs);
    } on TimeoutException {
      throw StateError('无法确认当前小红书账号，请打开登录页重新登录或完成验证');
    }
  });

  Future<bool> isLoggedIn() => _detailSession.exclusive(() async {
    if (_unverified) {
      if (!_manualLogin ||
          !await _detailSession.scriptBool(xhsLoginStatusScript)) {
        return false;
      }
      await _detailSession.waitForJson(xhsCurrentProfileScript);
      await _clearUnverifiedMarker();
      return true;
    }
    for (var attempt = 0; attempt < 4; attempt++) {
      if (await _detailSession.scriptBool(xhsLoginStatusScript)) return true;
      await _delay(const Duration(milliseconds: 250));
    }
    if (await _detailSession.scriptBool(
      "document.querySelector('.login-container .qrcode-img') !== null",
    )) {
      return false;
    }
    try {
      final cookies = await _cookieManager.getCookies(
        domain: Uri.parse('https://www.xiaohongshu.com'),
      );
      return cookies.any(
        (WebViewCookie cookie) =>
            cookie.name == 'web_session' && cookie.value.isNotEmpty,
      );
    } on UnimplementedError {
      return false;
    }
  });

  /// Returns cookies only for the Xiaohongshu origin. Callers must protect the
  /// result as account credentials and never log it or place it directly in QR.
  Future<List<Map<String, String>>> exportCookiesForTransfer() async {
    if (_unverified || _importing) return [];
    final cookies = await _cookieManager.getCookies(
      domain: Uri.parse('https://www.xiaohongshu.com/'),
    );
    if (_unverified || _importing) return [];
    final seen = <String>{};
    return <Map<String, String>>[
      for (final cookie in cookies)
        if (cookie.name.trim().isNotEmpty &&
            cookie.value.isNotEmpty &&
            seen.add(cookie.name.trim()))
          <String, String>{'name': cookie.name.trim(), 'value': cookie.value},
    ];
  }

  Future<void> importCookiesFromTransfer(
    Iterable<Map<String, String>> cookies,
  ) async {
    if (!hasXhsSession(cookies)) return;
    await _resetAccount(() => _importCookies(cookies));
  }

  Future<void> revokeSession() => _resetAccount();

  Future<void> _resetAccount([Future<void> Function()? afterClear]) async {
    if (_importing) throw StateError('正在切换账号');
    _detailSession.cancelRead();
    _listSession.cancelRead();
    try {
      // Always acquire detail before list. Keep both until verification or
      // rollback finishes, including when an earlier write is still draining.
      _accountChange = _detailSession.exclusive(
        () => _listSession.exclusive(() async {
          _unverified = true;
          _manualLogin = false;
          await Future.wait([
            _preferences.setBool(_unverifiedKey, true),
            _clearSession(),
          ]);
          await afterClear?.call();
        }),
      );
      await _accountChange;
    } finally {
      _accountChange = null;
    }
  }

  Future<void> _clearSession() async {
    _resetList();
    _resetDetail();
    await Future.wait([
      _detailSession.clearStorage(),
      _listSession.clearStorage(),
    ]);
    await MixsocialCore.clearWebSession(id.id);
  }

  Future<void> _importCookies(Iterable<Map<String, String>> cookies) async {
    try {
      for (final cookie in cookies) {
        final name = cookie['name'] ?? '';
        final value = cookie['value'] ?? '';
        if (!RegExp(r'^[!#$%&\x27*+.^_`|~0-9A-Za-z-]{1,256}$').hasMatch(name) ||
            value.isEmpty ||
            value.length > 16384 ||
            value.contains(RegExp(r'[\r\n]'))) {
          throw const FormatException('小红书 Cookie 无效');
        }
        await _cookieManager.setCookie(
          WebViewCookie(
            name: name,
            value: value,
            domain: 'www.xiaohongshu.com',
            path: '/',
          ),
        );
      }
      await _navigateDetail(
        Uri.parse(_exploreUrl).replace(
          queryParameters: {
            '_': DateTime.now().microsecondsSinceEpoch.toString(),
          },
        ),
      );
      final raw = await _detailSession.waitForJson(xhsCurrentProfileScript);
      final profile = Author.fromJson(mapOf(jsonDecode(raw)), SourceId.xhs);
      if (!profile.ref.isIdentifiable) throw StateError('小红书未确认登录成功');
      await _clearUnverifiedMarker();
    } catch (_) {
      await _clearSession();
      rethrow;
    }
  }

  Future<void> _clearUnverifiedMarker() async {
    await _preferences.remove(_unverifiedKey);
    _unverified = false;
    _manualLogin = false;
  }

  Future<void> _write(Future<void> Function() operation) async {
    if (_unverified || _importing) throw StateError('小红书登录尚未验证');
    await _detailSession.exclusive(() {
      if (_unverified || _importing) throw StateError('小红书登录尚未验证');
      return operation();
    });
  }

  Future<void> _waitForAccountChange() async {
    final change = _accountChange;
    if (change != null) {
      await WebOperationQueue.wait(
        () => change.then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }

  Future<T> _readDetail<T>(Future<T> Function() operation) async {
    await _waitForAccountChange();
    if (_unverified || _importing) throw StateError('小红书登录尚未验证');
    return _detailSession.read(() {
      if (_unverified || _importing) throw StateError('小红书登录尚未验证');
      return operation();
    });
  }

  Future<FeedPage> _readList(Future<FeedPage> Function() operation) async {
    // A switch can still be waiting for the detail queue before locking list.
    await _waitForAccountChange();
    if (_unverified || _importing) throw StateError('小红书登录尚未验证');
    return _listSession.read(() {
      if (_unverified || _importing) throw StateError('小红书登录尚未验证');
      return operation();
    });
  }

  @override
  Future<FeedPage> browse(FeedChannel channel, {String cursor = ''}) =>
      _readList(() async {
        final listKey = 'browse:${channel.id}';
        if (cursor.isEmpty || _activeListKey != listKey) {
          await _navigateList(Uri.parse(_exploreUrl));
          if (channel == FeedChannel.following) {
            final before = await _listSession.scriptString(xhsFeedIdsScript);
            final activated = await _listSession.scriptBool(
              xhsActivateChannelScript('关注'),
            );
            if (!activated) throw StateError('当前小红书网页没有可用的关注频道入口');
            for (final delay in XhsWebSession.pollDelays(900)) {
              await _delay(delay);
              final ids = await _listSession.scriptString(xhsFeedIdsScript);
              if (ids.isNotEmpty && ids != before) break;
            }
          }
          _activeListKey = listKey;
        }
        await _waitForList();
        var page = cursor.isNotEmpty
            ? await _loadMoreFeed(xhsFeedScript, cursor: cursor)
            : _scrollablePage(
                FeedPage.decode(await _listSession.waitForJson(xhsFeedScript)),
              );
        if (channel == FeedChannel.hot) {
          final items = List<FeedItem>.of(page.items)
            ..sort(
              (FeedItem left, FeedItem right) =>
                  _heat(right).compareTo(_heat(left)),
            );
          page = FeedPage(
            items: items,
            nextCursor: page.nextCursor,
            hasMore: page.hasMore,
            notices: const <String>['小红书网页没有官方全站热榜，当前按本次推荐样本的互动量排序'],
          );
        }
        return page;
      });

  @override
  Future<FeedPage> search(String query, {String cursor = ''}) =>
      _readList(() async {
        final keyword = query.trim();
        if (keyword.isEmpty) throw ArgumentError('请输入搜索词');
        final uri = Uri.https(
          'www.xiaohongshu.com',
          // The slashless endpoint redirects to HTTP on some deployments.
          // Request the canonical HTTPS route directly.
          '/search_result/',
          <String, String>{'keyword': keyword, 'source': 'web_explore_feed'},
        );
        final listKey = 'search:$keyword:${_searchFilters.key}';
        final script = xhsSearchFeedScript(keyword);
        if (cursor.isEmpty || _activeListKey != listKey) {
          await _navigateList(uri);
          // The SSR shell can finish before login checks, results and filter
          // controls mount. Wait for the initial search before changing filters.
          if (!_searchFilters.isDefault) await _waitForListJson(script);
          _activeListKey = listKey;
        }
        await _applySearchFilters();
        await _waitForList();
        return cursor.isNotEmpty
            ? _loadMoreFeed(
                script,
                cursor: cursor,
                allowGenerationFastReturn: false,
              )
            : _scrollablePage(
                FeedPage.decode(await _waitForListJson(script)),
              );
      });

  @override
  Future<FeedDetail> detail(ContentRef ref) => detailPage(ref);

  @override
  Future<FeedDetail> detailPage(
    ContentRef ref, {
    String cursor = '',
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) => _readDetail(() async {
    _requireXhs(ref);
    if (reverse || onlyOriginalPoster) {
      throw StateError('小红书评论页不支持倒序或只看作者');
    }
    final initialComments = cursor == 'initial-comments';
    if (cursor.isEmpty || _activeDetailId != ref.id) {
      await _navigateDetail(_contentUri(ref));
      _activeDetailId = ref.id;
    } else if (!initialComments) {
      await _loadMoreComments();
    }
    final script = xhsDetailScript(ref.id, ref.token);
    Future<({FeedDetail detail, bool commentsSettled})> read(
      int attempts,
    ) async {
      final raw = await _detailSession.waitForJson(script, attempts: attempts);
      final json = mapOf(jsonDecode(raw));
      return (
        detail: FeedDetail.fromJson(json),
        commentsSettled:
            json['reachedEnd'] == true || json['commentsSettled'] == true,
      );
    }

    var snapshot = await read(40);
    var detail = snapshot.detail;
    if (cursor.isEmpty &&
        detail.comments.isEmpty &&
        detail.item.stats.comments > 0 &&
        !snapshot.commentsSettled) {
      return FeedDetail(
        item: detail.item,
        body: detail.body,
        commentsPending: true,
        hasMore: true,
        nextCursor: 'initial-comments',
      );
    }

    // Initial snapshots can report hasMore=false before the first comments
    // arrive. Subsequent pages must grow the cumulative list or reach its end.
    bool waiting() => initialComments
        ? detail.comments.isEmpty &&
              detail.item.stats.comments > 0 &&
              !snapshot.commentsSettled
        : cursor.isNotEmpty &&
              detail.hasMore &&
              !snapshot.commentsSettled &&
              detail.comments.length <= _detailCommentCount;
    if (waiting()) {
      if (initialComments) await _loadMoreComments();
      var elapsed = 0;
      for (final delay in XhsWebSession.pollDelays(4900)) {
        await _delay(delay);
        snapshot = await read(4);
        detail = snapshot.detail;
        if (!waiting()) break;
        if (elapsed < 2000 && elapsed + delay.inMilliseconds >= 2000) {
          await _loadMoreComments();
        }
        elapsed += delay.inMilliseconds;
      }
      if (waiting()) throw StateError('小红书评论暂未加载，请重试');
    }
    if (snapshot.commentsSettled && detail.comments.isEmpty) {
      detail = FeedDetail(
        item: detail.item,
        body: detail.body,
        comments: const <FeedComment>[],
        nextCursor: '',
        hasMore: false,
        currentPage: detail.currentPage,
        totalPages: detail.totalPages,
        contentHtml: detail.contentHtml,
        answers: detail.answers,
        answersNextCursor: detail.answersNextCursor,
        answersHasMore: detail.answersHasMore,
        commentsPending: false,
        commentsError: detail.commentsError,
      );
    }
    _detailCommentCount = detail.comments.length;
    return detail;
  });

  @override
  Future<FeedCommentPage> floorReplies(
    ContentRef floor, {
    String cursor = '',
  }) => _readDetail(() async {
    _requireXhs(floor);
    if (floor.parentId.isEmpty) throw ArgumentError('小红书评论缺少笔记 ID');
    if (_activeDetailId != floor.parentId) {
      final note = ContentRef(
        source: SourceId.xhs,
        id: floor.parentId,
        token: floor.token,
      );
      await _navigateDetail(_contentUri(note));
      _activeDetailId = floor.parentId;
      await _detailSession.waitForJson(
        xhsDetailScript(floor.parentId, floor.token),
        attempts: 40,
      );
    }
    final script = xhsFloorRepliesScript(floor.parentId, floor.id);
    var raw = await _detailSession.scriptString(script);
    // Another screen may have reused the WebView. Restore the requested parent
    // by paging through root comments instead of polling a missing SSR entry.
    for (var attempt = 0; raw.isEmpty && attempt < 16; attempt++) {
      await _loadMoreComments();
      for (final delay in XhsWebSession.pollDelays(900)) {
        await _delay(delay);
        raw = await _detailSession.scriptString(script);
        if (raw.isNotEmpty) break;
      }
      if (raw.isEmpty && attempt >= 2) {
        final detail = FeedDetail.decode(
          await _detailSession.waitForJson(
            xhsDetailScript(floor.parentId, floor.token),
            attempts: 4,
          ),
        );
        if (!detail.hasMore) break;
      }
    }
    if (raw.isEmpty) throw StateError('当前小红书页面没有加载到这条评论，请返回详情刷新后重试');
    var page = FeedCommentPage.decode(raw, source: SourceId.xhs);
    var previousCount = int.tryParse(cursor) ?? 0;
    if (cursor.startsWith('{')) {
      final decoded = jsonDecode(cursor);
      if (decoded is Map && decoded['count'] is num) {
        previousCount = (decoded['count'] as num).toInt();
      }
    }
    // Opening a floor expands its first page immediately. Later requests also
    // restore previously expanded pages after the shared WebView navigates.
    for (var round = 0; page.hasMore && round < 12; round++) {
      final before = page.comments.length;
      final beforeCursor = page.nextCursor;
      var clicked = await _detailSession.scriptBool(
        xhsLoadMoreFloorRepliesScript(floor.id),
      );
      if (!clicked) {
        await _delay(const Duration(milliseconds: 250));
        clicked = await _detailSession.scriptBool(
          xhsLoadMoreFloorRepliesScript(floor.id),
        );
      }
      if (!clicked) {
        if (cursor.isEmpty && page.comments.isNotEmpty) return page;
        throw StateError('小红书尚未显示展开回复按钮，请重试');
      }
      for (final delay in XhsWebSession.pollDelays(5000)) {
        await _delay(delay);
        raw = await _detailSession.scriptString(script);
        if (raw.isEmpty) continue;
        page = FeedCommentPage.decode(raw, source: SourceId.xhs);
        if (page.comments.length > before ||
            page.nextCursor != beforeCursor ||
            !page.hasMore) {
          break;
        }
      }
      if (page.comments.length <= before &&
          page.nextCursor == beforeCursor &&
          page.hasMore) {
        if (cursor.isEmpty && page.comments.isNotEmpty) return page;
        throw StateError('小红书回复暂未加载出下一页，请重试');
      }
      if (cursor.isEmpty || page.comments.length > previousCount) return page;
    }
    if (cursor.isNotEmpty &&
        page.hasMore &&
        page.comments.length <= previousCount) {
      throw StateError('小红书正在恢复已展开的回复，请继续重试');
    }
    return page;
  });

  @override
  Future<ProfilePage> profile(
    ProfileRef profile, {
    ProfileSection section = ProfileSection.notes,
    String cursor = '',
  }) => _readDetail(() async {
    _requireXhsProfile(profile);
    final key = '${profile.id}:${section.id}';
    if (cursor.isEmpty || _activeProfileKey != key) {
      final uri = _profileUri(profile, section: section);
      await _navigateDetail(uri);
      _activeProfileKey = key;
    } else {
      await _detailSession.scrollBy(0, 1800);
      await _delay(const Duration(milliseconds: 900));
    }
    final page = ProfilePage.decode(
      await _detailSession.waitForJson(
        xhsProfileScript(profile.id, profile.token, section.id),
        attempts: 32,
      ),
    );
    final madeProgress =
        cursor.isEmpty || page.items.length > _profileItemCount;
    _profileItemCount = page.items.length;
    final following = await _detailSession.scriptString(
      xhsFollowStateScript(profile.id),
    );
    return ProfilePage(
      ref: page.ref,
      name: page.name,
      avatar: page.avatar,
      avatarUrls: page.avatarUrls,
      description: page.description,
      redId: page.redId,
      location: page.location,
      stats: page.stats,
      items: page.items,
      nextCursor: page.nextCursor,
      hasMore: page.hasMore && madeProgress,
      following: following == 'true'
          ? true
          : following == 'false'
          ? false
          : null,
    );
  });

  @override
  Future<void> like(ContentRef ref, bool value) => _toggleContent(
    ref,
    field: 'liked',
    action: 'like',
    value: value,
    label: value ? '点赞' : '取消点赞',
  );

  @override
  Future<void> favorite(ContentRef ref, bool value) => _toggleContent(
    ref,
    field: 'collected',
    action: 'favorite',
    value: value,
    label: value ? '收藏' : '取消收藏',
  );

  @override
  Future<void> comment(ContentRef ref, String body) => _write(() async {
    _requireXhs(ref);
    final content = body.trim();
    if (content.isEmpty) throw ArgumentError('评论不能为空');
    await _navigateDetail(_contentUri(ref));
    await _submitComment(ref, content);
  });

  @override
  Future<void> reply(ContentRef ref, ContentRef comment, String body) =>
      _write(() async {
        _requireXhs(ref);
        _requireXhs(comment);
        if (comment.id.isEmpty) throw ArgumentError('回复目标不能为空');
        final content = body.trim();
        if (content.isEmpty) throw ArgumentError('回复不能为空');
        await _navigateDetail(_contentUri(ref));
        var found = await _detailSession.scriptBool(
          xhsSelectReplyTargetScript(comment.id),
        );
        for (var attempt = 0; !found && attempt < 10; attempt++) {
          await _loadMoreComments();
          if (comment.parentId.isNotEmpty && comment.parentId != ref.id) {
            await controller.runJavaScript(
              xhsLoadMoreFloorRepliesScript(comment.parentId),
            );
            await _delay(const Duration(milliseconds: 350));
          }
          for (final delay in XhsWebSession.pollDelays(900)) {
            await _delay(delay);
            found = await _detailSession.scriptBool(
              xhsSelectReplyTargetScript(comment.id),
            );
            if (found) break;
          }
        }
        if (!found) {
          throw StateError('当前评论区中没有找到回复目标');
        }
        await _submitComment(ref, content, targetId: comment.id);
      });

  @override
  Future<void> commentLike(ContentRef ref, ContentRef comment, bool value) =>
      _write(() async {
        _requireXhs(ref);
        _requireXhs(comment);
        if (comment.id.isEmpty) throw ArgumentError('点赞评论目标不能为空');
        await _navigateDetail(_contentUri(ref));
        // Never retry a write while locating the comment.
        final script = xhsCommentLikeStateScript(ref.id, comment.id);
        var current = await _detailSession.scriptString(script);
        bool known() => current == 'true' || current == 'false';
        for (var attempt = 0; !known() && attempt < 12; attempt++) {
          await _loadMoreComments();
          if (comment.parentId.isNotEmpty && comment.parentId != ref.id) {
            await controller.runJavaScript(
              xhsLoadMoreFloorRepliesScript(comment.parentId),
            );
          }
          for (final delay in XhsWebSession.pollDelays(1250)) {
            await _delay(delay);
            current = await _detailSession.scriptString(script);
            if (known()) break;
          }
        }
        if (!known()) {
          throw StateError('未找到这条评论的可用点赞状态，请刷新评论或在网页检查登录');
        }
        if (current == value.toString()) return;
        await _performObservedInteraction(
          ref,
          action: 'commentLike',
          targetId: comment.id,
          value: value,
          trigger: xhsClickCommentLikeScript(comment.id),
          label: value ? '点赞评论' : '取消评论点赞',
        );
      });

  @override
  Future<void> follow(ProfileRef profile, bool value) => _write(() async {
    _requireXhsProfile(profile);
    var current = await _detailSession.scriptString(
      xhsFollowStateScript(profile.id),
    );
    if (current != 'true' && current != 'false') {
      await _navigateDetail(_profileUri(profile));
      for (var attempt = 0; attempt < 32; attempt++) {
        current = await _detailSession.scriptString(
          xhsFollowStateScript(profile.id),
        );
        if (current == 'true' || current == 'false') break;
        await _delay(const Duration(milliseconds: 250));
      }
    }
    if (current != 'true' && current != 'false') {
      throw StateError('小红书关注状态尚未加载，请在网页检查登录或验证状态');
    }
    if (current == value.toString()) return;
    await _performObservedInteraction(
      null,
      action: 'follow',
      profileId: profile.id,
      value: value,
      trigger: xhsClickFollowScript(value, profile.id),
      confirmationTrigger: value ? null : xhsConfirmUnfollowScript,
      label: value ? '关注' : '取消关注',
    );
  });

  Future<void> _toggleContent(
    ContentRef ref, {
    required String field,
    required String action,
    required bool value,
    required String label,
  }) => _write(() async {
    _requireXhs(ref);
    await _navigateDetail(_contentUri(ref));
    var current = '';
    for (var attempt = 0; attempt < 32; attempt++) {
      current = await _detailSession.scriptString(
        xhsCurrentInteractionStateScript(ref.id, field),
      );
      if (current == 'true' || current == 'false') break;
      await _delay(const Duration(milliseconds: 250));
    }
    if (current != 'true' && current != 'false') {
      throw StateError('小红书互动状态尚未加载，请在网页检查登录或验证状态');
    }
    if (current == value.toString()) return;
    await _performObservedInteraction(
      ref,
      action: action,
      value: value,
      trigger: xhsClickInteractionScript(action),
      label: label,
    );
  });

  Future<void> _submitComment(
    ContentRef ref,
    String content, {
    String targetId = '',
  }) async {
    final label = targetId.isEmpty ? '评论' : '回复';
    await _detailSession.waitForBool(
      xhsFillCommentScript(content),
      label: '填写$label输入框',
    );
    await _detailSession.waitForBool(
      xhsSubmitCommentInteractionScript(submit: false),
      label: '等待$label按钮可用',
    );
    await _performObservedInteraction(
      ref,
      action: 'comment',
      content: content,
      targetId: targetId,
      trigger: xhsSubmitCommentInteractionScript(),
      label: label,
    );
  }

  Future<void> _performObservedInteraction(
    ContentRef? ref, {
    required String action,
    required String trigger,
    required String label,
    bool value = false,
    String content = '',
    String targetId = '',
    String profileId = '',
    String? confirmationTrigger,
  }) async {
    final operationId = '${DateTime.now().microsecondsSinceEpoch}';
    await controller.runJavaScript(xhsInstallInteractionObserverScript);
    if (!await _detailSession.scriptBool(
      xhsBeginInteractionScript(
        operationId: operationId,
        noteId: ref?.id ?? '',
        action: action,
        value: value,
        content: content,
        targetId: targetId,
        profileId: profileId,
      ),
    )) {
      throw StateError('小红书仍有互动等待确认，请刷新检查结果');
    }
    try {
      // Only the readiness checks above may repeat. Never retry this click or
      // switch transports after submission: the server may have accepted it.
      if (!await _detailSession.scriptBool(trigger)) {
        throw StateError('小红书网页没有找到可用的$label按钮');
      }
      var confirmationClicked = false;
      for (var attempt = 0; attempt < 60; attempt++) {
        final result =
            jsonDecode(
                  await _detailSession.scriptString(
                    xhsInteractionResultScript(operationId),
                  ),
                )
                as Map<String, dynamic>;
        if (result['status'] == 'success') return;
        if (result['status'] == 'error' || result['status'] == 'unknown') {
          throw StateError('$label：${result['message']}');
        }
        // Some website versions unfollow immediately, others open a dialog.
        // Never click a confirmation after a request has already been sent.
        if (confirmationTrigger != null &&
            !confirmationClicked &&
            result['sent'] != true) {
          confirmationClicked = await _detailSession.scriptBool(
            confirmationTrigger,
          );
        }
        await _delay(const Duration(milliseconds: 250));
      }
      throw StateError('$label结果尚未确认，请刷新检查后再操作，避免重复提交');
    } finally {
      try {
        await controller.runJavaScript(xhsCancelInteractionScript(operationId));
      } catch (error) {
        sourceDiagnostics.record(id, '官方网页', error);
      }
    }
  }

  Future<FeedPage> _loadMoreFeed(
    String script, {
    required String cursor,
    bool allowGenerationFastReturn = true,
  }) async {
    final before = FeedPage.decode(await _waitForListJson(script));
    final generation = _listGeneration;
    final parsedCursor = int.tryParse(cursor);
    final cursorGeneration = parsedCursor == null ? null : parsedCursor >>> 32;
    if (!before.hasMore ||
        (allowGenerationFastReturn &&
            cursorGeneration != null &&
            cursorGeneration != generation) ||
        (_listPageEmitted && _hasNewNotes(before))) {
      return _scrollablePage(before);
    }
    // A restored cursor may be the first request for this document.
    final baseline = before.items.map((item) => item.ref.id).toSet();
    await _listSession.scrollBy(0, 1800);
    await _listSession.runJavaScript(xhsLoadMoreFeedScript);
    for (var attempt = 0; attempt < 20; attempt++) {
      await _delay(const Duration(milliseconds: 250));
      final page = FeedPage.decode(await _waitForListJson(script));
      if (generation != _listGeneration) throw StateError('小红书列表已切换');
      if (!page.hasMore ||
          page.items.any(
            (item) =>
                !baseline.contains(item.ref.id) &&
                !_emittedNotes.contains(item.ref.id),
          )) {
        return _scrollablePage(page);
      }
      if (attempt > 0 && attempt % 4 == 0) {
        await _listSession.scrollBy(0, 1800);
        await _listSession.runJavaScript(xhsLoadMoreFeedScript);
      }
    }
    throw TimeoutException('小红书新内容仍在加载，请重试');
  }

  void _resetList() {
    _listGeneration++;
    _emittedNotes.clear();
    _listPageEmitted = false;
    _activeListKey = null;
    _appliedFilters.clear();
    _listSettling = null;
  }

  void _resetDetail() {
    _activeDetailId = null;
    _activeProfileKey = null;
    _detailCommentCount = 0;
    _profileItemCount = 0;
  }

  Future<void> _navigateList(Uri uri) {
    _resetList();
    return _listSession.navigate(uri);
  }

  Future<void> _navigateDetail(Uri uri) {
    _resetDetail();
    return _detailSession.navigate(uri);
  }

  Future<void> _delay(Duration duration) =>
      WebOperationQueue.wait(() => Future<void>.delayed(duration));

  Future<void> _loadMoreComments() =>
      _detailSession.runJavaScript(xhsLoadMoreCommentsScript);

  Future<void> _waitForList() async {
    final settling = _listSettling;
    if (settling == null) return;
    await WebOperationQueue.wait(() => settling);
    _listSettling = null;
  }

  Future<void> _applySearchFilters() async {
    if (_searchFilters.isDefault) return;
    for (final MapEntry<String, String> entry
        in _searchFilters.selections.entries) {
      final defaultValue = entry.key == '排序依据' ? '综合' : '不限';
      if (entry.value == defaultValue || _appliedFilters.contains(entry.key)) {
        continue;
      }
      await _ensureSearchFilterPanel();
      if (!await _listSession.scriptBool(
        xhsSelectSearchFilterScript(entry.key, entry.value),
      )) {
        throw StateError('小红书搜索页不支持「${entry.value}」筛选');
      }
      _appliedFilters.add(entry.key);
      _listSettling = Future<void>.delayed(const Duration(milliseconds: 1080));
      await _delay(const Duration(milliseconds: 180));
    }
  }

  Future<void> _ensureSearchFilterPanel() async {
    var opened = false;
    for (var attempt = 0; attempt < 12; attempt++) {
      if (await _listSession.scriptBool(
        "document.querySelector('div.filter-panel') !== null",
      )) {
        return;
      }
      if (!opened) {
        opened = await _listSession.scriptBool(xhsOpenSearchFiltersScript);
      }
      await _delay(const Duration(milliseconds: 200));
    }
    throw StateError(opened ? '小红书搜索筛选面板未打开' : '小红书搜索页没有找到筛选入口');
  }

  Future<String> _waitForListJson(String script, {int attempts = 24}) async {
    final value = await _listSession.waitForJson(script, attempts: attempts);
    final decoded = jsonDecode(value);
    if (decoded is Map && decoded['sourceError'] != null) {
      throw StateError(
        decoded['sourceError'] == 'login'
            ? '小红书搜索需要登录，请在官方网页登录后重试'
            : '小红书搜索暂时不可用，请重试或打开官方网页查看',
      );
    }
    return value;
  }
  Uri _contentUri(ContentRef ref) => ref.url.isNotEmpty
      ? Uri.parse(ref.url)
      : Uri.https('www.xiaohongshu.com', '/explore/${ref.id}', <String, String>{
          'xsec_token': ref.token,
          'xsec_source': 'pc_feed',
        });

  Uri _profileUri(
    ProfileRef ref, {
    ProfileSection section = ProfileSection.notes,
  }) {
    final base = ref.url.isNotEmpty
        ? Uri.parse(ref.url)
        : Uri.https(
            'www.xiaohongshu.com',
            '/user/profile/${ref.id}',
            <String, String>{'xsec_token': ref.token, 'xsec_source': 'pc_note'},
          );
    if (section == ProfileSection.notes) return base;
    return base.replace(
      queryParameters: <String, String>{
        ...base.queryParameters,
        'tab': section.id,
        'subTab': 'note',
      },
    );
  }

  void _requireXhs(ContentRef ref) {
    if (ref.source != SourceId.xhs || ref.id.isEmpty) {
      throw ArgumentError('无效的小红书内容引用');
    }
  }

  void _requireXhsProfile(ProfileRef ref) {
    if (ref.source != SourceId.xhs || ref.id.isEmpty) {
      throw ArgumentError('无效的小红书用户引用');
    }
  }

  int _heat(FeedItem item) =>
      item.stats.likes +
      item.stats.favorites * 2 +
      item.stats.comments * 3 +
      item.stats.shares * 2;

  bool _hasNewNotes(FeedPage page) =>
      page.items.any((item) => !_emittedNotes.contains(item.ref.id));

  FeedPage _scrollablePage(FeedPage page) {
    final items = page.items
        .where((item) => _emittedNotes.add(item.ref.id))
        .toList();
    _listPageEmitted = true;
    // The high word identifies a navigation. The low word only advances
    // for unique notes, even if the website recycles its visible array.
    final cursor = (_listGeneration << 32) | _emittedNotes.length;
    return FeedPage(
      items: items,
      nextCursor: page.hasMore ? '$cursor' : '',
      hasMore: page.hasMore,
      notices: page.notices,
    );
  }
}
