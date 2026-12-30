import 'dart:async';

/// One absolute deadline spans source startup, executor queueing and native I/O.
/// The zone carries it through asynchronous FeedSource implementations.
final class CoreRequest {
  CoreRequest(this.limit)
    : id = '${DateTime.now().microsecondsSinceEpoch}-${_sequence++}',
      deadlineMillis = DateTime.now().add(limit).millisecondsSinceEpoch;

  static int _sequence = 0;
  static CoreRequest? get current => Zone.current[CoreRequest] as CoreRequest?;

  final String id;
  final int deadlineMillis;
  final Duration limit;
  final _cancelled = Completer<void>();
  Object? _reason;
  void Function()? onCancel;

  void cancel([Object? reason]) {
    if (_cancelled.isCompleted) return;
    _reason = reason ?? const MixsocialCoreException('CANCELLED', '读取已被新的请求替代');
    _cancelled.complete();
    onCancel?.call();
  }

  void check() {
    if (_reason case final reason?) throw reason;
  }

  Future<T> waitFor<T>(Future<T> Function() start) {
    check();
    return Future.any([
      start(),
      _cancelled.future.then<T>((_) => throw _reason!),
    ]);
  }

  Future<T> run<T>(Future<T> Function() operation) async {
    final timer = Timer(limit, () => cancel(TimeoutException('读取超时', limit)));
    try {
      return await runZoned(
        () => waitFor(operation),
        zoneValues: {CoreRequest: this},
      );
    } finally {
      timer.cancel();
      onCancel = null;
    }
  }
}

class MixsocialCoreException implements Exception {
  const MixsocialCoreException(this.code, this.message);

  final String code;
  final String message;

  bool get cancelled => code == 'CANCELLED';
  bool get timedOut => code == 'TIMEOUT';

  @override
  String toString() => message;
}
