import 'dart:async';

/// One retry timer, never two simultaneous writers. A save while uploading
/// requests exactly one extra pass for items not in the original snapshot.
class SyncLoop {
  SyncLoop(this.perform, {bool automatic = true}) : _automatic = automatic;
  final Future<bool> Function() perform;
  static const backoff = [5, 10, 20, 30, 60];
  int _failures = 0;
  Timer? _timer;
  bool _running = false, _again = false, _paused = false, _closed = false;
  bool _automatic;

  // Pausing for backgrounding or pairing is temporary. Resuming the app
  // must not undo a user's choice to sync manually.
  set automatic(bool enabled) {
    _automatic = enabled;
    if (!enabled) {
      _timer?.cancel();
      _again = false;
      _failures = 0;
    }
  }

  void pause() {
    _paused = true;
    _timer?.cancel();
  }

  Future<void> resume({bool manual = false}) {
    _paused = false;
    return request(manual: manual);
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }

  Future<void> request({bool manual = false}) async {
    if (_closed || _paused || (!_automatic && !manual)) return;
    if (_running) {
      _again = _automatic;
      return;
    }
    _timer?.cancel();
    _running = true;
    var ok = false;
    try {
      ok = await perform();
    } finally {
      _running = false;
      if (_automatic && !_closed && !_paused) {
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
        _timer = Timer(Duration(seconds: seconds), request);
      }
      _again = false;
    }
  }
}
