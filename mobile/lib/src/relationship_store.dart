import 'package:flutter/foundation.dart';

import 'content_filters.dart';
import 'local_settings.dart';
import 'models.dart';
import 'source_diagnostics.dart';

typedef _Target = (SourceId, String);

class RelationshipStore extends ChangeNotifier {
  RelationshipStore(this._settings);

  final LocalSettings _settings;
  final _confirmedFollowing = <String, bool>{};
  final _followingProfiles = <String>{};
  final _confirmedForums = <String, bool>{};
  final _pendingFollows = <_Target>{};
  final _relationshipReadVersions = <_Target, int>{};
  final _accountGeneration = <SourceId, int>{};
  int _mutationGeneration = 0;
  bool _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  int generation(SourceId id) => _accountGeneration[id] ?? 0;

  void invalidateSource(SourceId id) {
    _accountGeneration[id] = generation(id) + 1;
    if (id == SourceId.tieba) _confirmedForums.clear();
    _confirmedFollowing.removeWhere((key, _) => key.startsWith('${id.id}:'));
    _followingProfiles.removeWhere((key) => key.startsWith('${id.id}:'));
    _pendingFollows.removeWhere((key) => key.$1 == id);
    _relationshipReadVersions.removeWhere((key, _) => key.$1 == id);
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final id in SourceId.values) {
      _accountGeneration[id] = generation(id) + 1;
    }
    super.dispose();
  }

  Future<void> reload() async {
    final accounts = Map.of(_accountGeneration);
    final mutations = _mutationGeneration;
    final (profiles, confirmed) = await (
      _settings.followingProfiles(),
      _settings.confirmedFollowing(),
    ).wait;
    if (_disposed) return;
    if (!mapEquals(accounts, _accountGeneration)) {
      throw StateError('账号已切换，请重新读取关注状态');
    }
    if (mutations != _mutationGeneration) return;
    _followingProfiles
      ..clear()
      ..addAll(profiles);
    _confirmedFollowing
      ..clear()
      ..addAll(confirmed);
    _notify();
  }

  bool isFollowing(
    ProfileRef profile, {
    bool fallback = false,
    bool? observed,
  }) =>
      _confirmedFollowing[profile.key] ??
      observed ??
      (_followingProfiles.contains(profile.key) || fallback);

  bool? confirmedForumFollowing(String forum) =>
      _confirmedForums[normalizeForumName(forum)];

  void _confirmAuthor(ProfileRef profile, bool value) {
    _mutationGeneration++;
    _confirmedFollowing[profile.key] = value;
    value
        ? _followingProfiles.add(profile.key)
        : _followingProfiles.remove(profile.key);
  }

  int _advance(_Target key) => _relationshipReadVersions[key] =
      (_relationshipReadVersions[key] ?? 0) + 1;

  Future<bool> _read(
    _Target key,
    Future<bool> Function() read,
    void Function(bool) confirm,
    bool Function(bool) current,
  ) async {
    final version = _advance(key);
    final account = generation(key.$1);
    final value = await read();
    if (account != generation(key.$1)) {
      throw StateError('账号已切换，请重新读取关注状态');
    }
    if (version == _relationshipReadVersions[key]) {
      confirm(value);
      _notify();
    }
    return current(value);
  }

  Future<bool> readFollowing(
    ProfileRef profile,
    Future<bool> Function()? read, {
    bool fallback = false,
  }) async {
    if (!profile.isIdentifiable) throw ArgumentError('无法识别该作者');
    final key = (profile.source, profile.key);
    if (read == null || _pendingFollows.contains(key)) {
      return isFollowing(profile, fallback: fallback);
    }
    return _read(
      key,
      read,
      (value) => _confirmAuthor(profile, value),
      (value) => isFollowing(profile, fallback: value),
    );
  }

  Future<bool> forumFollowing(
    String forum,
    Future<bool> Function(String) read,
  ) async {
    final name = normalizeForumName(forum);
    if (name.isEmpty) throw ArgumentError('贴吧名称不能为空');
    final key = (SourceId.tieba, 'forum:$name');
    if (_pendingFollows.contains(key)) {
      return _confirmedForums[name] ?? (throw StateError('正在更新关注状态，请稍候'));
    }
    return _read(
      key,
      () => read(name),
      (value) => _confirmedForums[name] = value,
      (value) => _confirmedForums[name] ?? value,
    );
  }

  Future<T> _write<T>(
    _Target key,
    Future<void> Function() write,
    Future<T> Function() commit,
    String accountError,
  ) async {
    if (!_pendingFollows.add(key)) throw StateError('正在更新关注状态，请稍候');
    _advance(key);
    final account = generation(key.$1);
    try {
      await write();
      if (account != generation(key.$1)) throw StateError(accountError);
      return await commit();
    } finally {
      // A replacement account may already have a write for this target.
      if (account == generation(key.$1)) _pendingFollows.remove(key);
    }
  }

  Future<void> followForum(
    String forum,
    bool value,
    Future<void> Function(String, bool) write,
  ) async {
    final name = normalizeForumName(forum);
    if (name.isEmpty) throw ArgumentError('贴吧名称不能为空');
    return _write<void>(
      (SourceId.tieba, 'forum:$name'),
      () => write(name, value),
      () async {
        _confirmedForums[name] = value;
        _notify();
      },
      '账号已切换，请重新读取关注状态',
    );
  }

  Future<String?> follow(
    ProfileRef profile,
    bool value,
    Future<void> Function() write, {
    VoidCallback? onConfirmed,
  }) async {
    if (!profile.isIdentifiable) throw ArgumentError('无法识别该作者');
    return _write<String?>((profile.source, profile.key), write, () async {
      _confirmAuthor(profile, value);
      onConfirmed?.call();
      _notify();
      try {
        await _settings.setFollowing(profile, value);
      } catch (failure) {
        return '${profile.source.label}${value ? '已关注' : '已取消关注'}，但本地记录保存失败：${safeLocalMessage(failure)}';
      }
      return null;
    }, '账号已切换，请在原账号确认关注状态');
  }
}
