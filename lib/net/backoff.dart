/// Reconnect delays from docs/protocol.md: 1 s, 2 s, 4 s … capped at 30 s.
class Backoff {
  Backoff({this.initial = const Duration(seconds: 1), this.max = const Duration(seconds: 30)});

  final Duration initial;
  final Duration max;
  int _attempt = 0;

  int get attempt => _attempt;

  /// Delay before the next attempt; advances the counter.
  Duration next() {
    final shift = _attempt.clamp(0, 20);
    _attempt++;
    final ms = initial.inMilliseconds * (1 << shift);
    return ms >= max.inMilliseconds ? max : Duration(milliseconds: ms);
  }

  void reset() => _attempt = 0;
}
