import 'dart:convert';

enum SourceId {
  all('all', '全部'),
  xhs('xhs', '小红书'),
  tieba('tieba', '贴吧'),
  zhihu('zhihu', '知乎');

  const SourceId(this.id, this.label);
  final String id;
  final String label;

  static SourceId parse(Object? value) => switch (value?.toString()) {
    'xhs' => SourceId.xhs,
    'tieba' => SourceId.tieba,
    'zhihu' => SourceId.zhihu,
    _ => SourceId.all,
  };
}

enum FeedChannel {
  recommend('recommend', '推荐'),
  hot('hot', '热榜'),
  following('following', '关注');

  const FeedChannel(this.id, this.label);
  final String id;
  final String label;
}

enum FeedLayout { masonry, list }

enum FeedDensity {
  compact('紧凑'),
  standard('标准'),
  comfortable('舒适');

  const FeedDensity(this.label);
  final String label;
}

enum ProfileSection {
  notes('note', '笔记'),
  favorites('fav', '收藏'),
  liked('liked', '点赞');

  const ProfileSection(this.id, this.label);
  final String id;
  final String label;
}

enum SourceCapability {
  feed,
  search,
  detail,
  like,
  favorite,
  comment,
  commentLike,
  reply,
  hot,
  followingFeed,
  login,
  follow,
}

final RegExp _internalEmoticonPattern = RegExp(
  r'(?:#\()?image_emoticon(\d*)(?:\))?',
  caseSensitive: false,
);
final RegExp _namedEmoticonPattern = RegExp(r'#\(([^()\n]{1,16})\)');

const Map<String, String> _emoticonGlyphById = <String, String>{
  '1': '🙂',
  '2': '😄',
  '3': '😛',
  '4': '😮',
  '5': '😎',
  '6': '😠',
  '7': '😊',
  '8': '😅',
  '9': '😢',
  '10': '😑',
  '11': '🙄',
  '12': '☹️',
  '13': '👍',
  '14': '🤑',
  '15': '🤔',
  '16': '😏',
  '17': '🤮',
  '18': '🤨',
  '19': '🥺',
  '20': '😍',
  '21': '😮‍💨',
  '22': '😆',
  '23': '🥶',
  '24': '🤣',
  '25': '😏',
  '26': '😬',
  '27': '😰',
  '28': '😇',
  '29': '😴',
  '30': '😱',
  '31': '😡',
  '32': '😲',
  '33': '💦',
  '34': '❤️',
  '35': '💔',
  '36': '🌹',
  '37': '🎁',
  '38': '🌈',
  '39': '🌙⭐',
  '40': '☀️',
  '41': '🪙',
  '42': '💡',
  '43': '☕',
  '44': '🎂',
  '45': '🎵',
  '46': '😂',
  '47': '✌️',
  '48': '👍',
  '49': '👎',
  '50': '👌',
  '61': '😡',
  '77': '🛋️',
  '78': '🧻',
  '79': '🍌',
  '80': '💩',
  '81': '💊',
  '82': '🧣',
  '83': '🕯️',
  '84': '☰',
  '89': '🤭',
};

const Map<String, String> _emoticonGlyphByName = <String, String>{
  '呵呵': '🙂',
  '哈哈': '😄',
  '吐舌': '😛',
  '啊': '😮',
  '酷': '😎',
  '怒': '😠',
  '开心': '😊',
  '汗': '😅',
  '泪': '😢',
  '黑线': '😑',
  '鄙视': '🙄',
  '不高兴': '☹️',
  '真棒': '👍',
  '钱': '🤑',
  '疑问': '🤔',
  '阴险': '😏',
  '吐': '🤮',
  '咦': '🤨',
  '委屈': '🥺',
  '花心': '😍',
  '呼~': '😮‍💨',
  '笑眼': '😆',
  '冷': '🥶',
  '太开心': '🤣',
  '滑稽': '😏',
  '勉强': '😬',
  '狂汗': '😰',
  '乖': '😇',
  '睡觉': '😴',
  '惊哭': '😱',
  '生气': '😡',
  '惊讶': '😲',
  '喷': '💦',
  '爱心': '❤️',
  '心碎': '💔',
  '玫瑰': '🌹',
  '礼物': '🎁',
  '彩虹': '🌈',
  '星星月亮': '🌙⭐',
  '太阳': '☀️',
  '钱币': '🪙',
  '灯泡': '💡',
  '茶杯': '☕',
  '蛋糕': '🎂',
  '音乐': '🎵',
  'haha': '😂',
  '胜利': '✌️',
  '大拇指': '👍',
  '弱': '👎',
  'OK': '👌',
  '沙发': '🛋️',
  '手纸': '🧻',
  '香蕉': '🍌',
  '便便': '💩',
  '药丸': '💊',
  '红领巾': '🧣',
  '蜡烛': '🕯️',
  '三道杠': '☰',
  '噗': '🤭',
  '狗头': '🐶',
  '笑哭': '😂',
  '捂脸': '🤦',
  '酸了': '🍋',
  '吃瓜': '🍉',
  '点赞': '👍',
  '牛啤': '🐮',
  '泪目': '🥹',
  '抱抱': '🤗',
  '打call': '📣',
};

/// Converts source-internal emoticon asset IDs into a readable inline glyph.
///
/// Known classic/emoji resources use a meaning-preserving Unicode fallback.
/// Unknown IDs render as a neutral label instead of leaking an implementation
/// resource name into user-visible text.
String normalizeSocialText(String value) {
  final resources = value.replaceAllMapped(_internalEmoticonPattern, (
    Match match,
  ) {
    return _emoticonGlyphById[match.group(1)] ?? '[表情]';
  });
  return resources.replaceAllMapped(_namedEmoticonPattern, (Match match) {
    return _emoticonGlyphByName[match.group(1)] ?? match.group(0)!;
  });
}

class ContentRef {
  const ContentRef({
    required this.source,
    required this.id,
    this.parentId = '',
    this.token = '',
    this.url = '',
    this.kind = '',
  });

  final SourceId source;
  final String id;
  final String parentId;
  final String token;
  final String url;
  final String kind;

  String get contentKind {
    if (kind.isNotEmpty) return kind;
    if (source == SourceId.zhihu) {
      if (const {'question', 'answer', 'article', 'pin'}.contains(token)) {
        return token;
      }
      final uri = Uri.tryParse(url);
      if (uri?.host == 'zhuanlan.zhihu.com') return 'article';
      if (uri?.path.contains('/answer/') ?? false) return 'answer';
      if (uri?.path.startsWith('/question/') ?? false) return 'question';
      if (uri?.path.startsWith('/pin/') ?? false) return 'pin';
      return 'answer';
    }
    return source == SourceId.tieba ? 'thread' : 'note';
  }

  String get legacyKey => '${source.id}:$id';
  String get key =>
      source == SourceId.zhihu ? '${source.id}:$contentKind:$id' : legacyKey;

  factory ContentRef.fromJson(Map<String, Object?> json) => ContentRef(
    source: SourceId.parse(json['source']),
    id: json['id']?.toString() ?? '',
    parentId: json['parentId']?.toString() ?? '',
    token: json['token']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
    kind: json['kind']?.toString() ?? '',
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source.id,
    'id': id,
    if (parentId.isNotEmpty) 'parentId': parentId,
    if (token.isNotEmpty) 'token': token,
    if (url.isNotEmpty) 'url': url,
    if (source == SourceId.zhihu) 'kind': contentKind,
  };
}

class ProfileRef {
  const ProfileRef({
    required this.source,
    required this.id,
    this.token = '',
    this.url = '',
  });

  final SourceId source;
  final String id;
  final String token;
  final String url;

  String get key => '${source.id}:$id';

  /// Anonymous / missing IDs must never group unrelated authors together.
  bool get isIdentifiable =>
      source != SourceId.all &&
      id.trim().isNotEmpty &&
      !RegExp(r'^0+$').hasMatch(id.trim());

  factory ProfileRef.fromJson(Map<String, Object?> json) => ProfileRef(
    source: SourceId.parse(json['source']),
    id: json['id']?.toString() ?? '',
    token: json['token']?.toString() ?? '',
    url: json['url']?.toString() ?? '',
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source.id,
    'id': id,
    if (token.isNotEmpty) 'token': token,
    if (url.isNotEmpty) 'url': url,
  };
}

class Author {
  const Author({
    required this.ref,
    required this.id,
    required this.name,
    this.avatar = '',
    this.avatarUrls = const <String>[],
    this.description = '',
    this.following = false,
  });

  final ProfileRef ref;
  final String id;
  final String name;
  final String avatar;
  final List<String> avatarUrls;
  final String description;
  final bool following;

  factory Author.fromJson(Map<String, Object?> json, SourceId source) {
    final refJson = mapOf(json['ref']);
    final avatars = _authorAvatarUrls(json);
    return Author(
      ref: refJson.isEmpty
          ? ProfileRef(source: source, id: json['id']?.toString() ?? '')
          : ProfileRef.fromJson(refJson),
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '未知用户',
      avatar: avatars.firstOrNull ?? '',
      avatarUrls: avatars.skip(1).toList(),
      description: json['description']?.toString() ?? '',
      following: json['following'] == true,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'ref': ref.toJson(),
    'id': id,
    'name': name,
    if (avatar.isNotEmpty) 'avatar': avatar,
    if (avatarUrls.isNotEmpty) 'avatar_urls': avatarUrls,
    if (description.isNotEmpty) 'description': description,
    if (following) 'following': true,
  };

  Author copyWith({
    ProfileRef? ref,
    String? id,
    String? name,
    String? avatar,
    List<String>? avatarUrls,
    String? description,
    bool? following,
  }) => Author(
    ref: ref ?? this.ref,
    id: id ?? this.id,
    name: name ?? this.name,
    avatar: avatar ?? this.avatar,
    avatarUrls:
        avatarUrls ?? (avatar == null ? this.avatarUrls : const <String>[]),
    description: description ?? this.description,
    following: following ?? this.following,
  );
}

class AuthorPage {
  const AuthorPage({
    this.authors = const <Author>[],
    this.nextCursor = '',
    this.hasMore = false,
  });

  final List<Author> authors;
  final String nextCursor;
  final bool hasMore;

  factory AuthorPage.fromJson(
    Map<String, Object?> json, {
    SourceId source = SourceId.all,
  }) => AuthorPage(
    authors: listOfMaps(json['authors'])
        .map((Map<String, Object?> item) => Author.fromJson(item, source))
        .toList(),
    nextCursor: json['nextCursor']?.toString() ?? '',
    hasMore: json['hasMore'] == true,
  );

  static AuthorPage decode(String value, {SourceId source = SourceId.all}) =>
      AuthorPage.fromJson(mapOf(jsonDecode(value)), source: source);
}

class FollowedForum {
  const FollowedForum({
    this.id = '',
    required this.name,
    this.avatar = '',
    this.level = 0,
    this.levelName = '',
    this.score = 0,
    this.nextScore = 0,
    this.signed = false,
    this.hotNum = 0,
  });

  final String id;
  final String name;
  final String avatar;
  final int level;
  final String levelName;
  final int score;
  final int nextScore;
  final bool signed;
  final int hotNum;

  factory FollowedForum.fromJson(Map<String, Object?> json) => FollowedForum(
    id: json['id']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    avatar: json['avatar']?.toString() ?? '',
    level: integer(json['level']),
    levelName: json['levelName']?.toString() ?? '',
    score: integer(json['score']),
    nextScore: integer(json['nextScore']),
    signed: json['signed'] == true,
    hotNum: integer(json['hotNum']),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    if (id.isNotEmpty) 'id': id,
    'name': name,
    if (avatar.isNotEmpty) 'avatar': avatar,
    if (level != 0) 'level': level,
    if (levelName.isNotEmpty) 'levelName': levelName,
    if (score != 0) 'score': score,
    if (nextScore != 0) 'nextScore': nextScore,
    if (signed) 'signed': true,
    if (hotNum != 0) 'hotNum': hotNum,
  };
}

List<String> _authorAvatarUrls(Map<String, Object?> json) {
  final urls = <String>{};
  void collect(Object? value) {
    if (value is String) {
      final url = value.trim();
      if (url.isNotEmpty) urls.add(url);
    } else if (value is List) {
      for (final item in value) {
        collect(item);
      }
    } else if (value is Map) {
      for (final key in <String>['url', 'urlDefault', 'url_default', 'urls']) {
        collect(value[key]);
      }
    }
  }

  for (final key in <String>[
    'avatar',
    'avatar_urls',
    'avatarUrls',
    'avatarUrl',
    'avatar_url',
    'image',
    'image_url',
    'imageb',
    'images',
  ]) {
    collect(json[key]);
  }
  return urls.toList();
}

class ItemStats {
  const ItemStats({
    this.views = 0,
    this.likes = 0,
    this.comments = 0,
    this.favorites = 0,
    this.shares = 0,
  });

  final int views;
  final int likes;
  final int comments;
  final int favorites;
  final int shares;

  factory ItemStats.fromJson(Map<String, Object?> json) => ItemStats(
    views: integer(json['views']),
    likes: integer(json['likes']),
    comments: integer(json['comments']),
    favorites: integer(json['favorites']),
    shares: integer(json['shares']),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    if (views != 0) 'views': views,
    if (likes != 0) 'likes': likes,
    if (comments != 0) 'comments': comments,
    if (favorites != 0) 'favorites': favorites,
    if (shares != 0) 'shares': shares,
  };

  ItemStats copyWith({
    int? views,
    int? likes,
    int? comments,
    int? favorites,
    int? shares,
  }) => ItemStats(
    views: views ?? this.views,
    likes: likes ?? this.likes,
    comments: comments ?? this.comments,
    favorites: favorites ?? this.favorites,
    shares: shares ?? this.shares,
  );
}

class MediaItem {
  const MediaItem({
    required this.kind,
    this.url = '',
    this.previewUrl = '',
    this.format = '',
    this.width = 0,
    this.height = 0,
    this.durationMilliseconds = 0,
    this.imageUrls = const <String>[],
  });

  final String kind;
  final String url;
  final String previewUrl;
  final String format;
  final int width;
  final int height;
  final int durationMilliseconds;
  final List<String> imageUrls;

  // A video URL is not an image. Render its cover when present and otherwise
  // show the video placeholder/play button instead of feeding MP4 bytes to an
  // image decoder (which previously resulted in an unexplained grey tile).
  String get previewImageUrl => kind == 'video'
      ? previewUrl
      : previewUrl.isNotEmpty
      ? previewUrl
      : url;
  String get fullImageUrl => kind == 'video'
      ? (imageUrls.firstOrNull ?? previewUrl)
      : url.isNotEmpty
      ? url
      : previewUrl;
  String get displayUrl => previewImageUrl;
  double get aspectRatio => width > 0 && height > 0 ? width / height : 3 / 4;
  bool get isLongImage =>
      kind == 'image' && width > 0 && height > 0 && height / width >= 2.35;
  bool get isGif {
    if (kind != 'image') return false;
    final lowerFormat = format.toLowerCase();
    if (lowerFormat.contains('gif')) return true;
    final pattern = RegExp(r'\.gif(?:$|[?#&!])', caseSensitive: false);
    return pattern.hasMatch(url) || pattern.hasMatch(previewUrl);
  }

  String get formattedDuration {
    if (durationMilliseconds <= 0) return '';
    final totalSeconds = (durationMilliseconds / 1000).round();
    if (totalSeconds <= 0) return '';
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  factory MediaItem.fromJson(Map<String, Object?> json) => MediaItem(
    kind: json['kind']?.toString() ?? 'image',
    url: json['url']?.toString() ?? '',
    previewUrl: json['previewUrl']?.toString() ?? '',
    format: json['format']?.toString() ?? '',
    width: integer(json['width']),
    height: integer(json['height']),
    imageUrls: listOf(json['imageUrls']).whereType<String>().toList(),
    // Go's time.Duration JSON value is nanoseconds. WebView adapters return
    // durationMilliseconds directly.
    durationMilliseconds: json.containsKey('durationMilliseconds')
        ? integer(json['durationMilliseconds'])
        : integer(json['duration']) ~/ 1000000,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    if (url.isNotEmpty) 'url': url,
    if (previewUrl.isNotEmpty) 'previewUrl': previewUrl,
    if (format.isNotEmpty) 'format': format,
    if (width != 0) 'width': width,
    if (height != 0) 'height': height,
    if (imageUrls.isNotEmpty) 'imageUrls': imageUrls,
    if (durationMilliseconds != 0) 'durationMilliseconds': durationMilliseconds,
  };
}

class FeedItem {
  const FeedItem({
    required this.ref,
    required this.title,
    required this.author,
    required this.stats,
    this.summary = '',
    this.publishedAt,
    this.media = const <MediaItem>[],
    this.tags = const <String>[],
    this.liked = false,
    this.favorited = false,
    this.localSaved = false,
  });

  final ContentRef ref;
  final String title;
  final String summary;
  final Author author;
  final DateTime? publishedAt;
  final ItemStats stats;
  final List<MediaItem> media;
  final List<String> tags;
  final bool liked;
  final bool favorited;
  final bool localSaved;

  String get key => ref.key;

  String get forumName {
    if (ref.source != SourceId.tieba || tags.isEmpty) return '';
    final value = tags
        .firstWhere((tag) => tag.trim().endsWith('吧'), orElse: () => tags.first)
        .trim();
    if (value == '置顶' || value == '精华') return '';
    return value.endsWith('吧') ? value.substring(0, value.length - 1) : value;
  }

  bool get isTop => ref.source == SourceId.tieba && tags.contains('置顶');

  bool get isGood => ref.source == SourceId.tieba && tags.contains('精华');

  factory FeedItem.fromJson(Map<String, Object?> json) {
    final ref = ContentRef.fromJson(mapOf(json['ref']));
    return FeedItem(
      ref: ref,
      title: normalizeSocialText(json['title']?.toString() ?? ''),
      summary: normalizeSocialText(json['summary']?.toString() ?? ''),
      author: Author.fromJson(mapOf(json['author']), ref.source),
      publishedAt: DateTime.tryParse(json['publishedAt']?.toString() ?? ''),
      stats: ItemStats.fromJson(mapOf(json['stats'])),
      media: listOfMaps(json['media']).map(MediaItem.fromJson).toList(),
      tags: listOf(
        json['tags'],
      ).map((Object? value) => value.toString()).toList(),
      liked: json['liked'] == true,
      favorited: json['favorited'] == true,
      localSaved: json['localSaved'] == true,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'ref': ref.toJson(),
    'title': title,
    if (summary.isNotEmpty) 'summary': summary,
    'author': author.toJson(),
    if (publishedAt != null)
      'publishedAt': publishedAt!.toUtc().toIso8601String(),
    'stats': stats.toJson(),
    if (media.isNotEmpty)
      'media': media.map((MediaItem item) => item.toJson()).toList(),
    if (tags.isNotEmpty) 'tags': tags,
    if (liked) 'liked': true,
    if (favorited) 'favorited': true,
    if (localSaved) 'localSaved': true,
  };

  FeedItem copyWith({
    String? title,
    String? summary,
    Author? author,
    ItemStats? stats,
    List<MediaItem>? media,
    List<String>? tags,
    bool? liked,
    bool? favorited,
    bool? localSaved,
  }) => FeedItem(
    ref: ref,
    title: title ?? this.title,
    summary: summary ?? this.summary,
    author: author ?? this.author,
    publishedAt: publishedAt,
    stats: stats ?? this.stats,
    media: media ?? this.media,
    tags: tags ?? this.tags,
    liked: liked ?? this.liked,
    favorited: favorited ?? this.favorited,
    localSaved: localSaved ?? this.localSaved,
  );
}

class FeedPage {
  const FeedPage({
    this.items = const <FeedItem>[],
    this.nextCursor = '',
    this.hasMore = false,
    this.notices = const <String>[],
  });

  final List<FeedItem> items;
  final String nextCursor;
  final bool hasMore;
  final List<String> notices;

  factory FeedPage.fromJson(Map<String, Object?> json) => FeedPage(
    items: listOfMaps(json['items']).map(FeedItem.fromJson).toList(),
    nextCursor: json['nextCursor']?.toString() ?? '',
    hasMore: json['hasMore'] == true,
    notices: listOf(
      json['notices'],
    ).map((Object? value) => value.toString()).toList(),
  );

  static FeedPage decode(String value) =>
      FeedPage.fromJson(mapOf(jsonDecode(value)));
}

class FeedComment {
  const FeedComment({
    required this.ref,
    required this.author,
    required this.body,
    this.publishedAt,
    this.floor = 0,
    this.likes = 0,
    this.liked,
    this.replyCount = 0,
    this.media = const <MediaItem>[],
    this.replies = const <FeedComment>[],
  });

  final ContentRef ref;
  final Author author;
  final String body;
  final DateTime? publishedAt;
  final int floor;
  final int likes;
  // An absent web state is unknown, not evidence that the user has not liked it.
  final bool? liked;
  final int replyCount;
  final List<MediaItem> media;
  final List<FeedComment> replies;

  factory FeedComment.fromJson(Map<String, Object?> json, SourceId source) {
    final refJson = mapOf(json['ref']);
    return FeedComment(
      ref: refJson.isEmpty
          ? ContentRef(source: source, id: json['id']?.toString() ?? '')
          : ContentRef.fromJson(refJson),
      author: Author.fromJson(mapOf(json['author']), source),
      body: normalizeSocialText(json['body']?.toString() ?? ''),
      publishedAt: DateTime.tryParse(json['publishedAt']?.toString() ?? ''),
      floor: integer(json['floor']),
      likes: integer(json['likes']),
      liked: json['liked'] is bool ? json['liked'] as bool : null,
      replyCount: integer(json['replyCount']),
      media: listOfMaps(json['media']).map(MediaItem.fromJson).toList(),
      replies: listOfMaps(json['replies'])
          .map(
            (Map<String, Object?> value) => FeedComment.fromJson(value, source),
          )
          .toList(),
    );
  }

  FeedComment copyWith({
    int? likes,
    bool? liked,
    List<MediaItem>? media,
    List<FeedComment>? replies,
  }) => FeedComment(
    ref: ref,
    author: author,
    body: body,
    publishedAt: publishedAt,
    floor: floor,
    likes: likes ?? this.likes,
    liked: liked ?? this.liked,
    replyCount: replyCount,
    media: media ?? this.media,
    replies: replies ?? this.replies,
  );
}

class FeedCommentPage {
  const FeedCommentPage({
    this.comments = const <FeedComment>[],
    this.nextCursor = '',
    this.hasMore = false,
  });

  final List<FeedComment> comments;
  final String nextCursor;
  final bool hasMore;

  factory FeedCommentPage.fromJson(
    Map<String, Object?> json, {
    SourceId source = SourceId.tieba,
  }) => FeedCommentPage(
    comments: listOfMaps(json['comments'])
        .map(
          (Map<String, Object?> value) => FeedComment.fromJson(value, source),
        )
        .toList(),
    nextCursor: json['nextCursor']?.toString() ?? '',
    hasMore: json['hasMore'] == true,
  );

  static FeedCommentPage decode(
    String value, {
    SourceId source = SourceId.tieba,
  }) => FeedCommentPage.fromJson(mapOf(jsonDecode(value)), source: source);
}

class ProfileStat {
  const ProfileStat({required this.name, required this.count});

  final String name;
  final String count;

  factory ProfileStat.fromJson(Map<String, Object?> json) => ProfileStat(
    name: json['name']?.toString() ?? '',
    count: json['count']?.toString() ?? '0',
  );
}

class ProfilePage {
  const ProfilePage({
    required this.ref,
    required this.name,
    this.avatar = '',
    this.avatarUrls = const <String>[],
    this.description = '',
    this.redId = '',
    this.location = '',
    this.stats = const <ProfileStat>[],
    this.items = const <FeedItem>[],
    this.nextCursor = '',
    this.hasMore = false,
    this.following,
  });

  final ProfileRef ref;
  final String name;
  final String avatar;
  final List<String> avatarUrls;
  final String description;
  final String redId;
  final String location;
  final List<ProfileStat> stats;
  final List<FeedItem> items;
  final String nextCursor;
  final bool hasMore;
  final bool? following;

  factory ProfilePage.fromJson(Map<String, Object?> json) {
    final avatars = _authorAvatarUrls(json);
    return ProfilePage(
      ref: ProfileRef.fromJson(mapOf(json['ref'])),
      name: json['name']?.toString() ?? '未知用户',
      avatar: avatars.firstOrNull ?? '',
      avatarUrls: avatars.skip(1).toList(),
      description: json['description']?.toString() ?? '',
      redId: json['redId']?.toString() ?? '',
      location: json['location']?.toString() ?? '',
      stats: listOfMaps(json['stats']).map(ProfileStat.fromJson).toList(),
      items: listOfMaps(json['items']).map(FeedItem.fromJson).toList(),
      nextCursor: json['nextCursor']?.toString() ?? '',
      hasMore: json['hasMore'] == true,
      following: json['following'] is bool ? json['following'] as bool : null,
    );
  }

  static ProfilePage decode(String value) =>
      ProfilePage.fromJson(mapOf(jsonDecode(value)));
}

class FeedDetail {
  const FeedDetail({
    required this.item,
    required this.body,
    this.comments = const <FeedComment>[],
    this.nextCursor = '',
    this.hasMore = false,
    this.currentPage = 1,
    this.totalPages = 0,
    this.contentHtml = '',
    this.answers = const [],
    this.answersNextCursor = '',
    this.answersHasMore = false,
    this.commentsPending = false,
    this.commentsError = '',
  });
  final FeedItem item;
  final String body;
  final List<FeedComment> comments;
  final String nextCursor;
  final bool hasMore;
  final int currentPage;
  final String contentHtml;
  final List<FeedItem> answers;
  final String answersNextCursor;
  final bool answersHasMore;
  final bool commentsPending;
  final String commentsError;

  /// Zero means that the server did not expose a total.
  final int totalPages;

  factory FeedDetail.fromJson(Map<String, Object?> json) {
    final item = FeedItem.fromJson(json);
    return FeedDetail(
      item: item,
      body: normalizeSocialText(json['body']?.toString() ?? item.summary),
      comments: listOfMaps(json['comments'])
          .map(
            (Map<String, Object?> value) =>
                FeedComment.fromJson(value, item.ref.source),
          )
          .toList(),
      nextCursor: json['nextCursor']?.toString() ?? '',
      hasMore: json['hasMore'] == true,
      currentPage: integer(json['currentPage']).clamp(1, 100000),
      totalPages: integer(json['totalPages']).clamp(0, 100000),
      contentHtml: json['contentHtml']?.toString() ?? '',
      answers: listOfMaps(json['answers']).map(FeedItem.fromJson).toList(),
      answersNextCursor: json['answersNextCursor']?.toString() ?? '',
      answersHasMore: json['answersHasMore'] == true,
      commentsPending: json['commentsPending'] == true,
      commentsError: json['commentsError']?.toString() ?? '',
    );
  }

  static FeedDetail decode(String value) =>
      FeedDetail.fromJson(mapOf(jsonDecode(value)));
}

Map<String, Object?> mapOf(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) => MapEntry(key.toString(), item),
    );
  }
  return <String, Object?>{};
}

List<Object?> listOf(Object? value) =>
    value is List ? value : const <Object?>[];

List<Map<String, Object?>> listOfMaps(Object? value) =>
    listOf(value).map(mapOf).toList();

int integer(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
