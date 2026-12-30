import 'dart:async';

import 'package:mixsocial_core/mixsocial_core.dart';

/// The WebView has a single document. A new foreground read may supersede
/// another read, but must never interrupt an interaction awaiting confirmation.
class WebOperationQueue {
  WebOperationQueue(this.stopLoading);
  final void Function() stopLoading;
  Future<void> _tail = Future.value();
  CoreRequest? _read;

  Future<T> exclusive<T>(Future<T> Function() operation) async {
    final previous = _tail;
    final released = Completer<void>();
    _tail = released.future;
    await previous;
    try {
      return await operation();
    } finally {
      released.complete();
    }
  }

  void cancelRead() => _read?.cancel();

  Future<T> read<T>(Future<T> Function() operation) {
    cancelRead();
    final scope = CoreRequest.current;
    final request = _read = scope ?? CoreRequest(const Duration(seconds: 45));
    Future<T> queued() => exclusive(() async {
      request.check();
      request.onCancel = stopLoading;
      try {
        return await operation();
      } finally {
        request.onCancel = null;
        if (identical(_read, request)) _read = null;
      }
    });
    return scope == null ? request.run(queued) : queued();
  }

  static Future<T> wait<T>(Future<T> Function() operation) =>
      CoreRequest.current?.waitFor(operation) ?? operation();
}
