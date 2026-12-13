// WebSocket client for protocol v1: hello/welcome, heartbeat, backoff,
// close codes, ack after write, resend of unaccepted client frames.
//
// Pure Dart; timers go through `clock` / zone timers so fake_async can drive it.

import 'dart:async';

import 'package:clock/clock.dart';

import '../protocol/frames.dart';
import '../protocol/pair_uri.dart';
import 'backoff.dart';
import 'ws_channel.dart';

enum ConnPhase {
  /// Not started or stopped by the app.
  idle,
  connecting,

  /// Socket open, hello sent, waiting for welcome.
  authenticating,
  online,

  /// Disconnected; a reconnect is scheduled.
  waiting,

  /// Gave up because of a close code that retrying can't fix.
  stopped,
}

enum StopReason { unauthorized, replaced, version }

class ConnSnapshot {
  const ConnSnapshot({
    required this.phase,
    this.stopReason,
    this.retryAt,
    this.rtt,
    this.lastError,
    this.attempt = 0,
  });
  final ConnPhase phase;
  final StopReason? stopReason;
  final DateTime? retryAt;
  final Duration? rtt;
  final String? lastError;
  final int attempt;
}

/// What the connection needs from the rest of the app.
abstract class ConnectionDelegate {
  /// Highest stored seq, sent in hello.
  int get lastSeq;

  /// Persist a seq frame. The ack goes out only after this completes.
  Future<void> storeSeqFrame(SeqFrame frame);

  /// welcome.seq is lower than our lastSeq: the host log was reset.
  Future<void> hostSeqBehind(int hostSeq);

  /// Client frames that still need an `accepted`, oldest first.
  List<ClientFrame> pendingClientFrames();

  Future<void> accepted(AcceptedFrame frame);

  void welcome(WelcomeFrame frame);

  /// status, badge and unknown frames.
  void ephemeral(Frame frame);

  void stateChanged(ConnSnapshot snapshot);
}

class ConnectionConfig {
  const ConnectionConfig({required this.baseUrl, required this.token, required this.device});
  final Uri baseUrl;
  final String token;
  final DeviceInfo device;
}

class Connection {
  Connection({
    required this.config,
    required this.delegate,
    WsConnector? connector,
    Backoff? backoff,
    this.pingAfter = const Duration(seconds: 25),
    this.deadAfter = const Duration(seconds: 60),
    this.tick = const Duration(seconds: 5),
    this.log,
  })  : _connector = connector ?? IoWsChannel.connect,
        _backoff = backoff ?? Backoff();

  final ConnectionConfig config;
  final ConnectionDelegate delegate;
  final WsConnector _connector;
  final Backoff _backoff;
  final Duration pingAfter;
  final Duration deadAfter;
  final Duration tick;
  final void Function(String)? log;

  WsChannel? _ch;
  StreamSubscription<String>? _sub;
  Timer? _retryTimer;
  Timer? _heartbeat;
  DateTime _lastRx = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastPing;
  String? _pendingPingTs;
  DateTime? _pendingPingAt;
  bool _running = false;
  int _generation = 0;

  ConnSnapshot _snap = const ConnSnapshot(phase: ConnPhase.idle);
  ConnSnapshot get snapshot => _snap;
  ConnPhase get phase => _snap.phase;
  bool get isOnline => _snap.phase == ConnPhase.online;

  // Seq frames are written strictly in arrival order, then acked.
  Future<void> _queue = Future.value();
  int _queued = 0;

  void start() {
    if (_running) return;
    _running = true;
    _backoff.reset();
    _connect();
  }

  /// Retry now (user tapped 重试, app came to foreground, network back).
  void retryNow() {
    if (!_running) {
      start();
      return;
    }
    if (_snap.phase == ConnPhase.waiting) {
      _retryTimer?.cancel();
      _backoff.reset();
      _connect();
    }
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    _retryTimer?.cancel();
    _heartbeat?.cancel();
    await _sub?.cancel();
    _sub = null;
    final ch = _ch;
    _ch = null;
    await ch?.close(1000, 'bye');
    _set(const ConnSnapshot(phase: ConnPhase.idle));
  }

  /// Sends a message / action now if online. Either way it stays in the
  /// delegate's outbox and is resent after every welcome until `accepted`.
  void sendClientFrame(ClientFrame f) {
    if (isOnline) _send(f);
  }

  // ---- internals ---------------------------------------------------------

  void _set(ConnSnapshot s) {
    _snap = s;
    delegate.stateChanged(s);
  }

  Future<void> _connect() async {
    final gen = ++_generation;
    _set(ConnSnapshot(phase: ConnPhase.connecting, attempt: _backoff.attempt, rtt: _snap.rtt));
    WsChannel ch;
    try {
      ch = await _connector(wsUrlFor(config.baseUrl));
    } catch (e) {
      if (gen != _generation || !_running) return;
      log?.call('connect failed: ${e.runtimeType}');
      _scheduleReconnect(error: 'connect');
      return;
    }
    if (gen != _generation || !_running) {
      await ch.close(1000);
      return;
    }
    _ch = ch;
    _lastRx = clock.now();
    _lastPing = null;
    _pendingPingTs = null;
    _sub = ch.messages.listen(
      (raw) => _onRaw(gen, raw),
      onDone: () => _onClosed(gen, ch),
      onError: (_) {},
      cancelOnError: false,
    );
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(tick, (_) => _onTick(gen));
    _set(ConnSnapshot(phase: ConnPhase.authenticating, attempt: _backoff.attempt, rtt: _snap.rtt));
    _send(HelloFrame(token: config.token, device: config.device, lastSeq: delegate.lastSeq));
  }

  void _send(Frame f) => _ch?.send(f.encode());

  void _onRaw(int gen, String raw) {
    if (gen != _generation) return;
    _lastRx = clock.now();
    final Frame f;
    try {
      f = Frame.decode(raw);
    } on FrameFormatException catch (e) {
      log?.call('bad frame from host: ${e.message}');
      return;
    }
    switch (f) {
      case WelcomeFrame():
        _onWelcome(gen, f);
      case PingFrame():
        _send(PongFrame(f.ts));
      case PongFrame():
        if (_pendingPingTs != null && '${f.ts}' == _pendingPingTs && _pendingPingAt != null) {
          _set(ConnSnapshot(phase: _snap.phase, attempt: _snap.attempt, rtt: clock.now().difference(_pendingPingAt!)));
          _pendingPingTs = null;
        }
      case ErrorFrame():
        // The close (with its code) follows; remember why.
        _set(ConnSnapshot(phase: _snap.phase, attempt: _snap.attempt, rtt: _snap.rtt, lastError: f.code));
      case AcceptedFrame a:
        _enqueue(gen, () => delegate.accepted(a), ack: false);
      case SeqFrame s:
        _enqueue(gen, () => delegate.storeSeqFrame(s), ack: true);
      default:
        delegate.ephemeral(f);
    }
  }

  void _onWelcome(int gen, WelcomeFrame w) {
    if (w.v != protocolVersion) {
      log?.call('host speaks v${w.v}');
    }
    _backoff.reset();
    _enqueue(gen, () async {
      if (w.hostSeq < delegate.lastSeq) await delegate.hostSeqBehind(w.hostSeq);
      delegate.welcome(w);
      _set(ConnSnapshot(phase: ConnPhase.online, rtt: _snap.rtt));
      for (final f in delegate.pendingClientFrames()) {
        _send(f);
      }
      // Measure latency right away.
      _sendPing();
    }, ack: false);
  }

  void _enqueue(int gen, Future<void> Function() job, {required bool ack}) {
    _queued++;
    _queue = _queue.then((_) async {
      try {
        if (gen != _generation) return;
        await job();
      } catch (e) {
        log?.call('frame handling failed: $e');
        return;
      } finally {
        _queued--;
      }
      // Cumulative ack once the burst of writes drains.
      if (ack && _queued == 0 && gen == _generation) {
        _send(AckFrame(delegate.lastSeq));
      }
    });
  }

  /// Wait until queued frames are handled (tests).
  Future<void> get idle => _queue;

  void _sendPing() {
    final now = clock.now();
    final ts = now.toUtc().toIso8601String();
    _lastPing = now;
    _pendingPingTs = ts;
    _pendingPingAt = now;
    _send(PingFrame(ts));
  }

  void _onTick(int gen) {
    if (gen != _generation || _ch == null) return;
    final now = clock.now();
    final silent = now.difference(_lastRx);
    if (silent >= deadAfter) {
      log?.call('no frames for ${silent.inSeconds}s, reconnecting');
      _drop(gen, error: 'timeout');
      return;
    }
    if (silent >= pingAfter && (_lastPing == null || now.difference(_lastPing!) >= pingAfter)) {
      _sendPing();
    }
  }

  void _drop(int gen, {String? error}) {
    final ch = _ch;
    _teardown();
    ch?.close(1000);
    _generation++;
    _scheduleReconnect(error: error);
  }

  void _teardown() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _sub?.cancel();
    _sub = null;
    _ch = null;
  }

  void _onClosed(int gen, WsChannel ch) {
    if (gen != _generation) return;
    _teardown();
    final code = ch.closeCode;
    log?.call('closed: $code');
    switch (code) {
      case CloseCodes.unauthorized:
        _halt(StopReason.unauthorized);
      case CloseCodes.replaced:
        _halt(StopReason.replaced);
      case CloseCodes.version:
        _halt(StopReason.version);
      default:
        _scheduleReconnect(error: code == CloseCodes.badFrame ? 'bad-frame' : _snap.lastError);
    }
  }

  void _halt(StopReason r) {
    _running = false;
    _generation++;
    _retryTimer?.cancel();
    _set(ConnSnapshot(phase: ConnPhase.stopped, stopReason: r));
  }

  void _scheduleReconnect({String? error}) {
    if (!_running) return;
    final delay = _backoff.next();
    _retryTimer?.cancel();
    _set(ConnSnapshot(
      phase: ConnPhase.waiting,
      retryAt: clock.now().add(delay),
      lastError: error,
      attempt: _backoff.attempt,
    ));
    _retryTimer = Timer(delay, () {
      if (_running) _connect();
    });
  }
}
