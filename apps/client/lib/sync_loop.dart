import 'dart:async';

/// One retry timer, never two simultaneous writers. A save while uploading
/// requests exactly one extra pass for items not in the original snapshot.
class SyncLoop {
  SyncLoop(this.perform);
  final Future<bool> Function() perform;
  static const backoff = [5, 10, 20, 30, 60];
  int _failures = 0;
  Timer? _timer;
  bool _running = false, _again = false, _paused = false, _closed = false;

  void pause() {
    _paused = true;
    _timer?.cancel();
  }

  Future<void> resume() {
    _paused = false;
    return request();
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }

  Future<void> request() async {
    if (_closed || _paused) return;
    if (_running) {
      _again = true;
      return;
    }
    _timer?.cancel();
    _running = true;
    var ok = false;
    try {
      ok = await perform();
    } finally {
      _running = false;
      if (ok) {
        _failures = 0;
      } else if (_failures < backoff.length) {
        _failures++;
      }
      final seconds = _again
          ? 0
          : ok
          ? 25
          : backoff[_failures - 1];
      _again = false;
      if (!_closed && !_paused) {
        _timer = Timer(Duration(seconds: seconds), request);
      }
    }
  }
}
