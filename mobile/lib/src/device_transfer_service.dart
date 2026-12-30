import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_controller.dart';
import 'device_transfer.dart';
import 'design_system.dart';
import 'library_backup.dart';
import 'library_organizer.dart';
import 'models.dart';
import 'reading_state_store.dart';
import 'search_history.dart';
import 'source_diagnostics.dart';
import 'xhs_account_scripts.dart';

class DeviceTransferImportResult {
  const DeviceTransferImportResult({
    required this.localItems,
    required this.accounts,
    this.warnings = const <String>[],
  });

  final int localItems;
  final List<String> accounts;
  final List<String> warnings;
}

class DeviceTransferService {
  DeviceTransferService(this.controller, {SharedPreferencesAsync? preferences})
    : _preferences = preferences ?? SharedPreferencesAsync();

  static const String _journalKey = 'deviceTransfer.importJournal.v1';

  final MixsocialController controller;
  final SharedPreferencesAsync _preferences;

  Future<DeviceTransferPayload> createPayload({
    bool includeLibrary = true,
    bool includePreferences = true,
    Set<SourceId> accounts = const {
      SourceId.xhs,
      SourceId.tieba,
      SourceId.zhihu,
    },
  }) async {
    final saved = includeLibrary ? await controller.savedItems() : <FeedItem>[];
    final readLater = includeLibrary
        ? await controller.readLaterItems()
        : <FeedItem>[];
    final history = includeLibrary
        ? await controller.historyItems()
        : <FeedItem>[];
    final organization = includeLibrary
        ? await controller.settings.organization.read()
        : LibraryOrganization();
    final reading = includeLibrary
        ? await ReadingStateStore().all()
        : <String, ReadingState>{};
    final search = SearchHistoryStore();
    final searchHistory = <SourceId, List<String>>{};
    for (final source in SourceId.values) {
      if (includeLibrary) searchHistory[source] = await search.read(source);
    }
    final layouts = <SourceId, FeedLayout>{};
    for (final source in SourceId.values) {
      if (includePreferences) {
        layouts[source] = await controller.settings.layoutFor(source);
      }
    }
    final libraryJson = LibraryBackup.encode(
      saved: saved,
      readLater: readLater,
      organization: organization,
    );
    final historyJson = LibraryBackup.encode(
      saved: history.take(100).toList(),
      readLater: const <FeedItem>[],
      organization: LibraryOrganization(),
    );
    final tiebaCredential = accounts.contains(SourceId.tieba)
        ? await controller.tieba.exportCredentialForTransfer()
        : null;
    final zhihuCredential = accounts.contains(SourceId.zhihu)
        ? await controller.zhihu.exportCredentialForTransfer()
        : null;
    final xhsCookies = accounts.contains(SourceId.xhs)
        ? await controller.xhs.exportCookiesForTransfer()
        : <Map<String, String>>[];
    return DeviceTransferPayload(
      includePreferences: includePreferences,
      sourceWeights: includePreferences
          ? await controller.settings.sourceWeights()
          : {},
      unreadFirst:
          includePreferences && await controller.settings.unreadFirst(),
      createdAt: DateTime.now(),
      libraryJson: libraryJson,
      historyJson: historyJson,
      layouts: layouts,
      theme: includePreferences
          ? await controller.settings.themePreference()
          : AppThemePreference.system,
      density: includePreferences
          ? await controller.settings.feedDensity()
          : FeedDensity.standard,
      blockedForums: includePreferences
          ? await controller.settings.blockedForums()
          : {},
      blockedAuthors: includePreferences
          ? await controller.settings.blockedAuthors()
          : [],
      blockedKeywords: includePreferences
          ? await controller.settings.blockedKeywords()
          : {},
      hideVideos: includePreferences && await controller.settings.hideVideos(),
      hideMedia: includePreferences && await controller.settings.hideMedia(),
      followingProfiles: {},
      recentForums: includeLibrary
          ? await controller.settings.recentForums()
          : [],
      searchHistory: searchHistory,
      readingStates: reading,
      tiebaCredential: tiebaCredential,
      zhihuCredential: zhihuCredential,
      xhsCookies: hasXhsSession(xhsCookies) ? xhsCookies : const [],
    );
  }

  Future<DeviceTransferImportResult> importPayload(
    DeviceTransferPayload payload,
  ) async {
    // Re-encode and decode before any write. This also catches payloads created
    // programmatically rather than by the QR receiver.
    final checked = DeviceTransferPayload.decode(payload.encode());
    final payloadId = await _payloadId(checked);
    final completed = await _readJournal(payloadId);
    await _checkLibraryLimits(checked.library);

    await _runPhase(payloadId, completed, 'library', () async {
      await _mergeLibrary(checked.library);
    });
    await _runPhase(payloadId, completed, 'history', () async {
      for (final entry in checked.history.entries.reversed) {
        await controller.settings.addHistory(entry.item);
      }
    });
    await _runPhase(payloadId, completed, 'reader', () async {
      final readingStore = ReadingStateStore();
      final existingReading = await readingStore.all();
      for (final entry in checked.readingStates.entries) {
        final previous = existingReading[entry.key];
        if (previous == null ||
            previous.updatedAt.isBefore(entry.value.updatedAt)) {
          await readingStore.save(entry.key, entry.value);
        }
      }
      final searchStore = SearchHistoryStore();
      for (final entry in checked.searchHistory.entries) {
        await searchStore.merge(entry.key, entry.value);
      }
      for (final forum in checked.recentForums.reversed) {
        await controller.settings.addRecentForum(forum);
      }
    });
    if (checked.includePreferences) {
      await _runPhase(payloadId, completed, 'preferences', () async {
        for (final entry in checked.sourceWeights.entries) {
          await controller.settings.setSourceWeight(entry.key, entry.value);
        }
        await controller.settings.setUnreadFirst(checked.unreadFirst);
        for (final entry in checked.layouts.entries) {
          await controller.settings.setLayout(entry.key, entry.value);
        }
        await controller.settings.setThemePreference(checked.theme);
        await controller.settings.setFeedDensity(checked.density);
        await controller.settings.setHideVideos(checked.hideVideos);
        await controller.settings.setHideMedia(checked.hideMedia);
        for (final forum in checked.blockedForums) {
          await controller.settings.setForumBlocked(forum, true);
        }
        for (final author in checked.blockedAuthors) {
          await controller.settings.setAuthorBlocked(author, true);
        }
        for (final keyword in checked.blockedKeywords) {
          await controller.settings.setKeywordBlocked(keyword, true);
        }
        await controller.settings.mergeFollowingProfiles(
          checked.followingProfiles,
        );
      });
    }

    final restoredAccounts = <String>[];
    final warnings = <String>[];
    Future<void> restore(
      SourceId id,
      Future<void> Function() revoke,
      Future<void> Function() action,
    ) async {
      // A new account can become writable only after the previous cache and
      // relationships have been removed from persistent storage.
      var cleaned = false;
      try {
        await controller.accountChanged(id);
        cleaned = true;
        await action();
        restoredAccounts.add(id.label);
      } catch (error) {
        sourceDiagnostics.record(id, '迁移后登录验证', error);
        warnings.add('${id.label}账号未能恢复，请在“我的”中重新登录');
        // The import normally revokes the old session before validation.
        if (!cleaned) {
          try {
            await revoke();
          } catch (failure) {
            sourceDiagnostics.record(id, '清除旧账号凭据', failure);
            warnings.add('${id.label}旧账号凭据未能清除，请手动退出登录');
          }
        }
      }
    }

    if (hasXhsSession(checked.xhsCookies)) {
      await restore(
        SourceId.xhs,
        controller.xhs.revokeSession,
        () => controller.xhs.importCookiesFromTransfer(checked.xhsCookies),
      );
    }
    if (checked.tiebaCredential case final credential?) {
      await restore(
        SourceId.tieba,
        controller.tieba.logout,
        () => controller.tieba.importCredentialFromTransfer(credential),
      );
    }
    if (checked.zhihuCredential case final credential?) {
      await restore(
        SourceId.zhihu,
        controller.zhihu.logout,
        () => controller.zhihu.importCredentialFromTransfer(credential),
      );
    }
    await controller.reloadLocalPreferences();
    await _preferences.remove(_journalKey);
    return DeviceTransferImportResult(
      localItems: checked.localItemCount,
      accounts: restoredAccounts,
      warnings: warnings,
    );
  }

  Future<String> _payloadId(DeviceTransferPayload payload) async {
    final digest = await Sha256().hash(utf8.encode(payload.encode()));
    return base64Url.encode(digest.bytes.take(18).toList());
  }

  Future<Set<String>> _readJournal(String payloadId) async {
    try {
      final raw = await _preferences.getString(_journalKey);
      if (raw == null) {
        await _writeJournal(payloadId, const <String>{});
        return <String>{};
      }
      final value = (jsonDecode(raw) as Map).cast<String, Object?>();
      if (value['payloadId'] != payloadId) {
        await _writeJournal(payloadId, const <String>{});
        return <String>{};
      }
      final phases = value['completed'];
      if (phases is! List || phases.any((item) => item is! String)) {
        throw const FormatException('迁移恢复日志无效');
      }
      return phases.cast<String>().toSet();
    } catch (_) {
      await _writeJournal(payloadId, const <String>{});
      return <String>{};
    }
  }

  Future<void> _runPhase(
    String payloadId,
    Set<String> completed,
    String phase,
    Future<void> Function() action,
  ) async {
    if (completed.contains(phase)) return;
    await action();
    completed.add(phase);
    await _writeJournal(payloadId, completed);
  }

  Future<void> _writeJournal(String payloadId, Set<String> completed) =>
      _preferences.setString(
        _journalKey,
        jsonEncode(<String, Object?>{
          'version': 1,
          'payloadId': payloadId,
          'completed': completed.toList()..sort(),
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        }),
      );

  Future<void> _checkLibraryLimits(LibraryBackup backup) async {
    final saved = await controller.savedItems();
    final later = await controller.readLaterItems();
    final organization = await controller.settings.organization.read();
    if ({
          ...saved.map((item) => item.key),
          ...backup.entries
              .where((entry) => entry.saved)
              .map((entry) => entry.item.key),
        }.length >
        300) {
      throw const FormatException('合并后本地收藏超过 300 条，请先整理');
    }
    if ({
          ...later.map((item) => item.key),
          ...backup.entries
              .where((entry) => entry.readLater)
              .map((entry) => entry.item.key),
        }.length >
        300) {
      throw const FormatException('合并后稍后阅读超过 300 条，请先整理');
    }
    if ({
          ...organization.collections.keys.map((name) => name.toLowerCase()),
          ...backup.collections.map((name) => name.toLowerCase()),
        }.length >
        100) {
      throw const FormatException('合并后收藏夹超过 100 个，请先整理');
    }
  }

  Future<void> _mergeLibrary(LibraryBackup backup) async {
    final saved = await controller.savedItems();
    final later = await controller.readLaterItems();
    final store = controller.settings.organization;
    final organization = await store.read();
    final savedKeys = saved.map((item) => item.key).toSet();
    final laterKeys = later.map((item) => item.key).toSet();
    final existing = <String, FeedItem>{
      ...organization.items,
      for (final item in later) item.key: item,
      for (final item in saved) item.key: item,
    };
    for (final name in backup.collections) {
      await store.create(name);
    }
    for (final entry in backup.entries) {
      final item = existing[entry.item.key] ?? entry.item;
      if (entry.saved && savedKeys.add(item.key)) {
        await controller.setLocalSaved(item, true);
      }
      if (entry.readLater && laterKeys.add(item.key)) {
        await controller.setReadLater(item, true);
      }
      for (final name in entry.collections) {
        await store.setMembership(name, <FeedItem>[item], true);
      }
      final tags = LibraryOrganizerStore.normalizeTags(<String>[
        ...?organization.tags[item.key],
        ...entry.tags,
      ]);
      if (tags.isNotEmpty) await store.setTags(item, tags);
    }
  }
}
