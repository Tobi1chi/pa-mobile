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

  FutureOr<void> welcome(WelcomeFrame frame);

  /// status, badge and unknown frames.
  void ephemeral(Frame frame);

  void stateChanged(ConnSnapshot snapshot);
}

class ConnectionConfig {
  const ConnectionConfig({required this.baseUrl, required this.token, required this.device, this.client});
  final Map<String, dynamic>? client;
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
    this.log,
  })  : _connector = connector ?? IoWsChannel.connect,
        _backoff = backoff ?? Backoff();

  final ConnectionConfig config;
  final ConnectionDelegate delegate;
  final WsConnector _connector;
  final Backoff _backoff;
  final Duration pingAfter;
  final Duration deadAfter;
  final void Function(String)? log;

  WsChannel? _ch;
  StreamSubscription<String>? _sub;
  Timer? _retryTimer;
  Timer? _heartbeat;
  Timer? _probeTimeout;
  bool _hasRoute = true;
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
  int? _ackGeneration;

  void start() {
    if (_running) return;
    _running = true;
    _backoff.reset();
    if (_hasRoute) {
      _connect();
    } else {
      _scheduleReconnect(error: 'offline');
    }
  }

  /// Retry now (user tapped 重试, app came to foreground, network back).
  void retryNow() {
    if (!_hasRoute) return;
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

  /// The Android service stays attached to this isolate after the UI leaves.
  /// A route change can leave a socket half-open without delivering onDone.
  void networkChanged(bool available) {
    _hasRoute = available;
    if (!_running) return;
    if (!available) {
      _retryTimer?.cancel();
      if (_snap.lastError != 'offline') _drop(_generation, error: 'offline');
    } else {
      checkConnection(routeChanged: true);
    }
  }

  void checkConnection({bool routeChanged = false}) {
    if (!_running || !_hasRoute) return;
    if (phase == ConnPhase.waiting) {
      retryNow();
      return;
    }
    if (!isOnline || _probeTimeout != null) return;
    if (!routeChanged && clock.now().difference(_lastRx) < const Duration(seconds: 10)) return;
    final gen = _generation;
    _probeTimeout = Timer(const Duration(seconds: 6), () {
      if (_generation == gen) _drop(gen, error: 'probe');
    });
    _sendPing();
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    _retryTimer?.cancel();
    _heartbeat?.cancel();
    _probeTimeout?.cancel();
    _probeTimeout = null;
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
    if (!_hasRoute) return;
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
      onError: (_) => _drop(gen, error: 'socket'),
      cancelOnError: false,
    );
    _armHeartbeat(gen);
    _set(ConnSnapshot(phase: ConnPhase.authenticating, attempt: _backoff.attempt, rtt: _snap.rtt));
    _send(HelloFrame(token: config.token, device: config.device, lastSeq: delegate.lastSeq, client: config.client));
  }

  void _send(Frame f) {
    try {
      _ch?.send(f.encode());
    } on Exception {
      _drop(_generation, error: 'send');
    }
  }

  void _onRaw(int gen, String raw) {
    if (gen != _generation) return;
    _lastRx = clock.now();
    _probeTimeout?.cancel();
    _probeTimeout = null;
    _armHeartbeat(gen);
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
      if (gen != _generation) return;
      await delegate.welcome(w);
      if (gen != _generation) return;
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
        if (ack && gen == _generation) _ackGeneration = gen;
      } catch (e) {
        log?.call('frame handling failed: $e');
        if (ack || _snap.phase == ConnPhase.authenticating) _drop(gen, error: 'store');
      } finally {
        _queued--;
      }
      // An accepted frame can be the last write after a replay burst.
      if (_queued == 0 && _ackGeneration == _generation) {
        _ackGeneration = null;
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

  // Only wake at an actual ping or silence deadline, never every five seconds.
  void _armHeartbeat(int gen) {
    _heartbeat?.cancel();
    final last = _lastPing;
    final ping = (last != null && last.isAfter(_lastRx) ? last : _lastRx).add(pingAfter);
    final dead = _lastRx.add(deadAfter);
    final next = ping.isBefore(dead) ? ping : dead;
    _heartbeat = Timer(next.difference(clock.now()), () => _onTick(gen));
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
    if (_generation == gen) _armHeartbeat(gen);
  }

  void _drop(int gen, {String? error}) {
    if (gen != _generation || !_running) return;
    final ch = _ch;
    _teardown();
    ch?.close(1000);
    _generation++;
    _scheduleReconnect(error: error);
  }

  void _teardown() {
    _probeTimeout?.cancel();
    _probeTimeout = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _sub?.cancel();
    _sub = null;
    _ch = null;
  }

  void _onClosed(int gen, WsChannel ch) {
    if (gen != _generation) return;
    _generation++;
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
    if (!_hasRoute) {
      _set(const ConnSnapshot(phase: ConnPhase.waiting, lastError: 'offline'));
      return;
    }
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
