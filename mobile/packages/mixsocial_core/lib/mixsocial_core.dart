import 'dart:async';

import 'package:flutter/services.dart';

import 'core_request.dart';
export 'core_request.dart';

class MixsocialCore {
  MixsocialCore._();

  static const MethodChannel _channel = MethodChannel('mixsocial/core');
  static final Map<String, Duration> _operationTimeoutBySource =
      <String, Duration>{
        'tieba': const Duration(seconds: 45),
        'zhihu': const Duration(seconds: 45),
      };

  static Future<void> configureTieba({
    List<String> forums = const <String>[],
    String timeout = '45s',
  }) async {
    await _channel.invokeMethod<void>('tieba.configure', <String, Object>{
      'forums': forums,
      'timeout': timeout,
    });
    _operationTimeoutBySource['tieba'] = _durationFromGo(timeout);
  }

  static Future<void> configureZhihu({
    String timeout = '45s',
    int pageSize = 10,
  }) async {
    await _channel.invokeMethod<void>('zhihu.configure', <String, Object>{
      'timeout': timeout,
      'pageSize': pageSize,
    });
    _operationTimeoutBySource['zhihu'] = _durationFromGo(timeout);
  }

  static Future<String> browseTieba(String channel, String cursor) async {
    return (await _invoke<String>('tieba.browse', <String, Object>{
          'channel': channel,
          'cursor': cursor,
        })) ??
        '{"items":[]}';
  }

  static Future<String> searchTieba(String query, String cursor) async {
    return (await _invoke<String>('tieba.search', <String, Object>{
          'query': query,
          'cursor': cursor,
        })) ??
        '{"items":[]}';
  }

  static Future<String> forumTieba(
    String forum,
    String cursor, {
    int sortType = 0,
  }) async {
    return (await _invoke<String>('tieba.forum', <String, Object>{
          'forum': forum,
          'cursor': cursor,
          'sortType': sortType,
        })) ??
        '{"items":[]}';
  }

  static Future<String> searchForumTieba(
    String forum,
    String query,
    String cursor,
  ) async {
    return (await _invoke<String>('tieba.searchForum', <String, Object>{
          'forum': forum,
          'query': query,
          'cursor': cursor,
        })) ??
        '{"items":[]}';
  }

  static Future<String> followingForumsTieba() async {
    return (await _invoke<String>(
          'tieba.followingForums',
          const <String, Object>{},
        )) ??
        '[]';
  }

  static Future<String> followingForumDetailsTieba() async {
    return (await _invoke<String>(
          'tieba.followingForumDetails',
          const <String, Object>{},
        )) ??
        '[]';
  }

  static Future<String> followingAuthorsTieba({String cursor = ''}) async {
    return (await _invoke<String>('tieba.followingAuthors', <String, Object>{
          'cursor': cursor,
        })) ??
        '{"authors":[]}';
  }

  static Future<void> followTieba(String refJson, bool value) =>
      _invoke<void>('tieba.follow', {'ref': refJson, 'value': value});

  static Future<String> followingTieba(String refJson) async =>
      (await _invoke<String>('tieba.following', {'ref': refJson})) ?? '{}';

  static Future<void> followForumTieba(String forum, bool value) =>
      _invoke<void>('tieba.followForum', {'forum': forum, 'value': value});

  static Future<String> forumFollowingTieba(String forum) async =>
      (await _invoke<String>('tieba.forumFollowing', {'forum': forum})) ?? '{}';

  static Future<String> profileTieba(
    String refJson, {
    String cursor = '',
  }) async =>
      (await _invoke<String>('tieba.profile', <String, Object>{
        'ref': refJson,
        'cursor': cursor,
      })) ??
      '{}';

  static Future<String> tiebaDetail(String refJson) async {
    return (await _invoke<String>('tieba.detail', <String, Object>{
          'ref': refJson,
        })) ??
        '{}';
  }

  static Future<String> tiebaDetailPage(
    String refJson,
    String cursor, {
    bool reverse = false,
    bool onlyOriginalPoster = false,
  }) async {
    return (await _invoke<String>('tieba.detailPage', <String, Object>{
          'ref': refJson,
          'cursor': cursor,
          'reverse': reverse,
          'onlyOriginalPoster': onlyOriginalPoster,
        })) ??
        '{}';
  }

  static Future<String> floorRepliesTieba(String refJson, String cursor) async {
    return (await _invoke<String>('tieba.floorReplies', <String, Object>{
          'ref': refJson,
          'cursor': cursor,
        })) ??
        '{"comments":[]}';
  }

  static Future<String> loginTieba(String credential) async {
    return (await _invoke<String>('tieba.login', <String, Object>{
          'credential': credential,
        })) ??
        '{}';
  }

  static Future<String> tiebaLoginStatus() async =>
      (await _invoke<String>('tieba.loginStatus', const <String, Object>{})) ??
      '{}';

  static Future<void> clearWebSession(String source) =>
      _channel.invokeMethod<void>('web.clearSession', {'source': source});

  static Future<void> clearTiebaCredential() async {
    await _channel.invokeMethod<void>('tieba.clearCredential');
  }

  static Future<String> browseZhihu(String channel, String cursor) async =>
      (await _invoke<String>('zhihu.browse', <String, Object>{
        'channel': channel,
        'cursor': cursor,
      })) ??
      '{"items":[]}';

  static Future<String> searchZhihu(String query, String cursor) async =>
      (await _invoke<String>('zhihu.search', <String, Object>{
        'query': query,
        'cursor': cursor,
      })) ??
      '{"items":[]}';

  static Future<String> zhihuWebCookieHeader() async =>
      (await _channel.invokeMethod<String>('zhihu.webCookieHeader')) ?? '';

  static Future<void> restoreZhihuWebCookies(String credential) =>
      _channel.invokeMethod<void>('zhihu.restoreWebCookies', {
        'credential': credential,
      });

  static Future<String> zhihuDetail(String refJson) async =>
      (await _invoke<String>('zhihu.detail', <String, Object>{
        'ref': refJson,
      })) ??
      '{}';

  static Future<String> zhihuComments(String refJson, String cursor) async =>
      (await _invoke<String>('zhihu.comments', <String, Object>{
        'ref': refJson,
        'cursor': cursor,
      })) ??
      '{"comments":[]}';

  static Future<String> zhihuAnswers(String refJson, String cursor) async =>
      (await _invoke<String>('zhihu.answers', <String, Object>{
        'ref': refJson,
        'cursor': cursor,
      })) ??
      '{"items":[]}';

  static Future<void> likeZhihu(String refJson, bool value) => _invoke<void>(
    'zhihu.like',
    <String, Object>{'ref': refJson, 'value': value},
  );

  static Future<void> followZhihu(String refJson, bool value) =>
      _invoke<void>('zhihu.follow', {'ref': refJson, 'value': value});

  static Future<String> followingZhihu(String refJson) async =>
      (await _invoke<String>('zhihu.following', {'ref': refJson})) ?? '{}';

  static Future<String> profileZhihu(
    String refJson, {
    String cursor = '',
  }) async =>
      (await _invoke<String>('zhihu.profile', <String, Object>{
        'ref': refJson,
        'cursor': cursor,
      })) ??
      '{}';

  static Future<String> followingAuthorsZhihu({String cursor = ''}) async =>
      (await _invoke<String>('zhihu.followingAuthors', <String, Object>{
        'cursor': cursor,
      })) ??
      '{"authors":[]}';

  static Future<void> commentZhihu(String refJson, String body) =>
      _invoke<void>('zhihu.comment', <String, Object>{
        'ref': refJson,
        'body': body,
      });

  static Future<void> replyZhihu(
    String refJson,
    String commentJson,
    String body,
  ) => _invoke<void>('zhihu.reply', <String, Object>{
    'ref': refJson,
    'comment': commentJson,
    'body': body,
  });

  static Future<String> loginZhihu(String credential) async =>
      (await _invoke<String>('zhihu.login', <String, Object>{
        'credential': credential,
      })) ??
      '{}';

  static Future<String> zhihuLoginStatus() async =>
      (await _invoke<String>('zhihu.loginStatus', const <String, Object>{})) ??
      '{}';

  static Future<void> clearZhihuCredential() async {
    await _channel.invokeMethod<void>('zhihu.clearCredential');
  }

  static Future<({int bytes, int fileCount})> cacheStats() async {
    final stats = await _channel.invokeMapMethod<String, int>(
      'media.cacheStats',
    );
    if (stats case {'bytes': final bytes, 'fileCount': final count}) {
      return (bytes: bytes, fileCount: count);
    }
    throw const FormatException('无效的图片缓存统计');
  }

  static Future<void> clearDiskCache() =>
      _channel.invokeMethod<void>('media.clearDiskCache');

  static int _imageSequence = 0;

  static String newImageRequestId() =>
      'image-${DateTime.now().microsecondsSinceEpoch}-${_imageSequence++}';

  static Future<void> cancelImageFetch(String requestId) =>
      _channel.invokeMethod<void>('media.cancel', {'requestId': requestId});

  /// Downloads and normalizes an image with Android's native image stack.
  ///
  /// Some Tieba/XHS CDN responses that Android image loaders accept are not
  /// rendered reliably by Flutter's NetworkImage on every device. The native
  /// bridge decodes the response with BitmapFactory and returns a conventional
  /// JPEG/PNG, so the Flutter side only has to paint known-good bytes.
  static Future<Uint8List> fetchImage(
    String url, {
    required String source,
    String? requestId,
    Map<String, String> headers = const <String, String>{},
    int maxDimension = 2048,
  }) async {
    final id = requestId ?? newImageRequestId();
    const limit = Duration(seconds: 20);
    final bytes = await _channel
        .invokeMethod<Uint8List>('media.fetchImage', <String, Object>{
          'source': source,
          'requestId': id,
          'url': url,
          'headers': headers,
          'maxDimension': maxDimension,
        })
        .timeout(
          limit,
          onTimeout: () {
            unawaited(cancelImageFetch(id));
            throw TimeoutException('图片加载超时', limit);
          },
        );
    if (bytes == null || bytes.isEmpty) {
      throw const MixsocialCoreException('MEDIA_EMPTY', '媒体响应为空');
    }
    return bytes;
  }

  static Future<T?> _invoke<T>(
    String method,
    Map<String, Object> arguments,
  ) async {
    final source = method.split('.').first;
    final scope = CoreRequest.current;
    final request = scope ?? CoreRequest(_operationTimeoutBySource[source]!);
    Future<T?> send() async {
      request.check();
      request.onCancel = () => unawaited(
        _channel.invokeMethod<void>('$source.cancel', {
          'requestId': request.id,
        }),
      );
      try {
        return await _channel.invokeMethod<T>(method, {
          ...arguments,
          'requestId': request.id,
          'deadlineMillis': request.deadlineMillis,
        });
      } on PlatformException catch (error) {
        throw MixsocialCoreException(error.code, error.message ?? '移动核心调用失败');
      } finally {
        request.onCancel = null;
      }
    }

    if (scope != null) return send();
    try {
      return await request.run(send);
    } on TimeoutException {
      final label = source == 'zhihu' ? '知乎' : '贴吧';
      throw MixsocialCoreException('TIMEOUT', '$label请求超时');
    }
  }

  static Duration _durationFromGo(String value) {
    final match = RegExp(r'^(\d+)(ms|s|m)$').firstMatch(value.trim());
    if (match == null) return const Duration(seconds: 45);
    final amount = int.parse(match.group(1)!);
    return switch (match.group(2)) {
      'ms' => Duration(milliseconds: amount),
      'm' => Duration(minutes: amount),
      _ => Duration(seconds: amount),
    };
  }
}
