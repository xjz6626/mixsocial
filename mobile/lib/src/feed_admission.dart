import 'package:shared_preferences/shared_preferences.dart';

import 'filter_preferences.dart';
import 'models.dart';
import 'seen_store.dart';

enum SeenFeedMode { off, demoteSeen, hideSeen }

class FeedAdmission {
  FeedAdmission(this.preferences, this.store);
  final FilterPreferences preferences;
  final SeenStore store;
  static const preferenceKey = 'feed.seenMode';
  static const hiddenLimit = 200;
  SeenFeedMode mode = SeenFeedMode.off;
  bool temporary = false;
  final _hidden = <String, FeedItem>{};
  SimilarityIndex _peers = SimilarityIndex();
  List<FeedItem> get hiddenSeenItems => List.unmodifiable(_hidden.values);

  Future<void> reload() async {
    final name = await SharedPreferencesAsync().getString(preferenceKey);
    mode = SeenFeedMode.values.asNameMap()[name] ?? SeenFeedMode.off;
  }

  Future<void> setMode(SeenFeedMode value) {
    mode = value;
    return SharedPreferencesAsync().setString(preferenceKey, value.name);
  }

  void reset() {
    _hidden.clear();
    _peers = SimilarityIndex();
    temporary = false;
  }

  void filterHidden() {
    _hidden.removeWhere((_, item) => preferences.isItemBlocked(item));
  }

  void forget(SourceId id) {
    _hidden.removeWhere((_, item) => item.ref.source == id);
  }

  // Keep a card in place once displayed. Its viewport timer may fire while
  // other providers are still returning or while appending another page.
  List<FeedItem> apply(
    Iterable<FeedItem> candidates, {
    required bool enabled,
    Set<String> keep = const {},
  }) {
    final effective = enabled && !temporary ? mode : SeenFeedMode.off;
    final visible = <FeedItem>[];
    final demoted = <FeedItem>[];
    final keys = <String>{};
    _peers.retain(keep);
    for (final item in preferences.prepareItems(candidates)) {
      final key = ContentIdentity.canonicalKey(item);
      if (!keys.add(key)) continue;
      if (effective != SeenFeedMode.off && !keep.contains(key)) {
        final title = TitleFingerprint.fromTitle(item.title);
        final source = item.ref.source;
        final seen = store.matches(item, title, peers: _peers);
        if (seen && effective == SeenFeedMode.hideSeen) {
          _hidden[key] = item;
          if (_hidden.length > hiddenLimit) _hidden.remove(_hidden.keys.first);
          continue;
        }
        if (seen) {
          demoted.add(item);
          continue;
        }
        if (title != null) {
          _peers.add(key, source, title, store.similarityDeadline);
        }
      }
      _hidden.remove(key);
      visible.add(item);
    }
    return visible..addAll(demoted);
  }
}
