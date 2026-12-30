import 'dart:async';
import 'package:mixsocial_core/mixsocial_core.dart';

import 'models.dart';
import 'source.dart';
import 'source_diagnostics.dart';

class FeedCoordinator {
  final _requests = <CoreRequest>{};

  void cancel() {
    for (final request in _requests) {
      request.cancel();
    }
    _requests.clear();
  }

  Future<FeedPage> fetch(
    FeedSource source,
    FeedChannel channel,
    String query,
    String cursor,
    Duration limit,
  ) async {
    final request = CoreRequest(limit);
    _requests.add(request);
    try {
      return await request.run(
        () => query.isEmpty
            ? source.browse(channel, cursor: cursor)
            : source.search(query, cursor: cursor),
      );
    } finally {
      _requests.remove(request);
    }
  }

  static bool _timeout(Object error) =>
      error is TimeoutException ||
      (error is MixsocialCoreException && error.timedOut);

  static String readFailure(Object error, Duration limit) => _timeout(error)
      ? '读取超时，点按重试（等待上限 ${limit.inMilliseconds / 1000} 秒）'
      : SourceFailure.from(error).message;

  Future<PageBatch> load({
    required SourceId selectedSource,
    required FeedChannel selectedChannel,
    required String query,
    Map<SourceId, String> cursors = const <SourceId, String>{},
    required List<FeedSource> sources,
    required Duration Function(SourceId) waitLimitFor,
    void Function(SourcePage)? onPage,
    void Function(SourceId, String)? onFailure,
  }) async {
    if (sources.isEmpty) {
      return const PageBatch(<SourcePage>[], <String>[], <SourceId>{});
    }

    final batchId = sourceDiagnostics.beginLoad(selectedSource);
    final batchClock = Stopwatch()..start();
    final results = await Future.wait<_PageResult>(
      sources.map((FeedSource item) async {
        final waitLimit = waitLimitFor(item.id);
        final sourceClock = Stopwatch()..start();
        late final FeedPage page;
        try {
          final cursor = cursors[item.id] ?? '';
          page = await fetch(item, selectedChannel, query, cursor, waitLimit);
        } catch (error) {
          sourceDiagnostics.recordLoad(
            batchId,
            item.id,
            _timeout(error) ? 'timeout' : 'failed',
            sourceClock.elapsed,
          );
          if (error is! MixsocialCoreException || !error.cancelled) {
            sourceDiagnostics.record(item.id, '读取内容', error);
          }
          final message = readFailure(error, waitLimit);
          onFailure?.call(item.id, message);
          return _PageResult(null, '${item.id.label}：$message', item.id);
        }
        sourceDiagnostics.recordLoad(
          batchId,
          item.id,
          'ready',
          sourceClock.elapsed,
          itemCount: page.items.length,
        );
        final result = SourcePage(item.id, page);
        onPage?.call(result);
        return _PageResult(result, null);
      }),
    );
    final pages = results
        .where((result) => result.page != null)
        .map((result) => result.page!)
        .toList();
    final failures = results
        .where((result) => result.error != null)
        .map((result) => result.error!)
        .toList();
    sourceDiagnostics.recordLoad(
      batchId,
      selectedSource,
      'complete',
      batchClock.elapsed,
      itemCount: pages.fold(0, (count, page) => count + page.page.items.length),
    );
    if (pages.isEmpty) throw PageLoadFailure(failures.join('\n'));
    return PageBatch(
      pages,
      failures,
      results
          .where((result) => result.failedSource != null)
          .map((result) => result.failedSource!)
          .toSet(),
    );
  }
}

/// Accumulates one refresh or pagination batch in selection order. A refresh
/// replaces one provider at a time. Pagination keeps the existing prefix fixed.
class FeedPublication {
  FeedPublication(
    List<FeedSource> sources, {
    List<FeedItem> previous = const [],
    this.append = false,
  }) : _order = sources.map((source) => source.id).toList(),
       _prefix = append
           ? previous.map((item) => item.key).toSet()
           : <String>{} {
    if (!append) {
      for (final item in previous) {
        (_groups[item.ref.source] ??= []).add(item);
      }
    }
  }

  final bool append;
  final List<SourceId> _order;
  final Set<String> _prefix;
  final _groups = <SourceId, List<FeedItem>>{};
  final _notices = <SourceId, List<String>>{};
  List<FeedItem> merged = [];
  List<String> get notices => [for (final id in _order) ...?_notices[id]];
  bool hasAdditions(SourceId id) => _groups[id]!.isNotEmpty;

  List<FeedItem> publish(
    SourcePage result, {
    required List<FeedItem> visible,
    required Map<SourceId, int> weights,
    required Set<String>? readKeys,
  }) {
    if (append) {
      // A retry can publish outside this batch. Only replace the additions
      // produced by this pagination batch when re-interleaving the pages.
      final published = merged.map((item) => item.key).toSet();
      _prefix.addAll(
        visible
            .map((item) => item.key)
            .where((key) => !published.contains(key)),
      );
    }
    final seen = Set.of(_prefix);
    _groups[result.source] = result.page.items
        .where((item) => seen.add(item.key))
        .toList();
    _notices[result.source] = result.page.notices;
    merged = _mix(
      [for (final id in _order) _groups[id] ?? []],
      weights,
      readKeys,
    );
    // Retain confirmed interactions made while other providers were loading.
    final live = {
      for (final item in visible)
        if (item.ref.source != result.source) item.key: item,
    };
    return [
      for (final item in visible)
        if (_prefix.contains(item.key)) item,
      for (final item in merged) live[item.key] ?? item,
    ];
  }

  static List<FeedItem> _mix(
    List<List<FeedItem>> groups,
    Map<SourceId, int> sourceWeights,
    Set<String>? readKeys,
  ) {
    final result = <FeedItem>[];
    final positions = List.filled(groups.length, 0);
    while (true) {
      var added = false;
      for (var index = 0; index < groups.length; index++) {
        final group = groups[index];
        if (group.isEmpty) continue;
        final weight = sourceWeights[group.first.ref.source] ?? 1;
        for (
          var count = 0;
          count < weight && positions[index] < group.length;
          count++
        ) {
          result.add(group[positions[index]++]);
          added = true;
        }
      }
      if (!added) break;
    }
    return readKeys != null
        ? [
            ...result.where((item) => !readKeys.contains(item.key)),
            ...result.where((item) => readKeys.contains(item.key)),
          ]
        : result;
  }
}

class _PageResult {
  const _PageResult(this.page, this.error, [this.failedSource]);
  final SourcePage? page;
  final String? error;
  final SourceId? failedSource;
}

class SourcePage {
  const SourcePage(this.source, this.page);
  final SourceId source;
  final FeedPage page;
}

class PageBatch {
  const PageBatch(this.pages, this.failures, this.failedSources);
  final List<SourcePage> pages;
  final List<String> failures;
  final Set<SourceId> failedSources;
}

class PageLoadFailure {
  const PageLoadFailure(this.message);
  final String message;
}
