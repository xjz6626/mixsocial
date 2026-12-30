import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'models.dart';
import 'source_diagnostics.dart';

/// Owns the transition between a stored credential and a verified native session.
class CredentialSession {
  CredentialSession({
    required this.source,
    required this.storage,
    required this.key,
    required this.login,
    required this.clear,
    required this.maxLength,
    required this.loginStatus,
  });

  final SourceId source;
  final FlutterSecureStorage storage;
  final String key;
  final int maxLength;
  final Future<String> Function(String) login;
  final Future<String> Function() loginStatus;
  final Future<void> Function() clear;
  static const _signedOut = TiebaSessionStatus(TiebaSessionState.signedOut);
  TiebaSessionStatus _status = _signedOut;
  TiebaSessionStatus get status => _status;
  int _generation = 0;
  int get generation => _generation;
  bool _replacing = false;
  Future<TiebaSessionStatus>? _check;

  Future<String?> stored() async {
    if (_replacing || status.state == TiebaSessionState.unverified) return null;
    final generation = _generation;
    final value = (await storage.read(key: key))?.trim();
    return generation == _generation && value != null && value.isNotEmpty
        ? value
        : null;
  }

  Future<String> interactionCredential() async {
    requireVerified();
    final value = await stored();
    if (value == null) throw StateError('登录凭据已失效');
    requireVerified();
    return value;
  }

  void requireVerified() {
    if (!_status.verified) throw StateError('${source.label}登录尚未验证');
  }

  TiebaSessionStatus _parse(String response) =>
      TiebaSessionStatus.fromResponse(mapOf(jsonDecode(response)));

  Future<TiebaSessionStatus> check() {
    if (_replacing || status.state == TiebaSessionState.unverified) {
      return Future.value(status);
    }
    final generation = _generation;
    return _check ??= _restore(generation).whenComplete(() {
      if (generation == _generation) _check = null;
    });
  }

  Future<TiebaSessionStatus> _restore(int generation) async {
    try {
      if (status.verified) {
        final current = _parse(await loginStatus());
        if (generation == _generation) _status = current;
        return status;
      }
      final value = await stored();
      if (generation != _generation) return status;
      if (value == null) return _status = _signedOut;
      _status = const TiebaSessionStatus(TiebaSessionState.saved);
      final restored = _parse(await login(value));
      if (generation == _generation) _status = restored;
    } catch (error) {
      if (generation == _generation) {
        _status = TiebaSessionStatus.fromFailure(error);
        sourceDiagnostics.record(source, '登录验证', error);
      }
    }
    return status;
  }

  /// Stage only in memory. Neither a restart nor check() can revive the old
  /// account or promote a rejected import.
  Future<void> replace(
    String? credential, {
    bool transfer = false,
    bool clearWeb = false,
    Future<void> Function(SourceId)? onRevoked,
  }) async {
    if (_replacing) throw StateError('正在切换账号');
    _replacing = true;
    _generation++;
    _check = null;
    _status = credential == null
        ? _signedOut
        : const TiebaSessionStatus(TiebaSessionState.unverified);
    try {
      try {
        await Future.wait([
          clear(),
          storage.delete(key: key),
          if (transfer || clearWeb) MixsocialCore.clearWebSession(source.id),
        ]);
      } finally {
        // Revocation also invalidates the previous account's feed and follows
        // when validation or a storage operation fails.
        await onRevoked?.call(source);
      }
      if (credential == null) return;
      final candidate = credential.trim();
      if (candidate.isEmpty ||
          candidate.length > maxLength ||
          credential.contains(RegExp(r'[\r\n]'))) {
        throw FormatException('${source.label}登录凭据无效');
      }
      final next = _parse(await login(candidate));
      if (!next.verified) throw StateError('${source.label}未确认登录成功');
      await storage.write(key: key, value: candidate);
      _status = next;
    } catch (error) {
      _status = const TiebaSessionStatus(TiebaSessionState.unverified);
      sourceDiagnostics.record(source, transfer ? '迁移后登录验证' : '登录验证', error);
      // Also revoke a successful native login if decoding or persistence failed.
      await clear();
      rethrow;
    } finally {
      _replacing = false;
    }
  }
}
