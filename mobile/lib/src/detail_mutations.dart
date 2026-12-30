import 'models.dart';

int _confirmedCount(int current, bool? previous, bool next) {
  // An unknown server state cannot establish a count delta.
  if (previous == null || previous == next) return current;
  return (current + (next ? 1 : -1)).clamp(0, 1 << 31);
}

extension ConfirmedMutations on FeedItem {
  FeedItem withLike(bool value) => copyWith(
    liked: value,
    stats: stats.copyWith(likes: _confirmedCount(stats.likes, liked, value)),
  );

  FeedItem withFavorite({required bool? platform, required bool saved}) =>
      copyWith(
        favorited: platform ?? favorited,
        localSaved: saved,
        stats: stats.copyWith(
          favorites: platform == null
              ? stats.favorites
              : _confirmedCount(stats.favorites, favorited, platform),
        ),
      );
}

/// Shared by a detail route and all its nested reply routes.
class CommentLikes {
  final _pending = <String>{};
  final _updates = <String, FeedComment>{};

  bool pending(String id) => _pending.contains(id);
  Map<String, FeedComment> snapshot() => Map.of(_updates);

  Future<void> toggle(
    FeedComment comment, {
    required Future<void> Function(bool) send,
    required void Function() changed,
  }) async {
    final id = comment.ref.id;
    if (!_pending.add(id)) return;
    final value = comment.liked != true;
    try {
      changed();
      await send(value);
      _updates[id] = comment.copyWith(
        liked: value,
        likes: _confirmedCount(comment.likes, comment.liked, value),
      );
    } finally {
      _pending.remove(id);
      changed();
    }
  }

  FeedComment apply(FeedComment comment) {
    final update = _updates[comment.ref.id];
    return comment.copyWith(
      liked: update?.liked,
      likes: update?.likes,
      replies: comment.replies.map(apply).toList(),
    );
  }

  void reconcile(
    Iterable<FeedComment> comments,
    Map<String, FeedComment> beforeRead,
  ) {
    for (final comment in comments) {
      final id = comment.ref.id;
      // An older read cannot supersede a mutation confirmed while it ran.
      if (comment.liked != null && identical(_updates[id], beforeRead[id])) {
        _updates.remove(id);
      }
      reconcile(comment.replies, beforeRead);
    }
  }
}
