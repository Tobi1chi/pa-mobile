// Transport-agnostic contract and state machine for native browser watching &
// takeover (WebWatch / WebYou). Strictly enforces GT-04:
// - Read-only by default (no input forwarded until server confirms a device +
//   task + window lease at a tool step boundary).
// - Disconnecting or handing back immediately revokes write access and clears
//   any staged SMS verification code.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

enum BrowserControlMode {
  connecting,
  watching,
  paused,
  requestingTakeover,
  takenOver,
  handingBack,
  disconnected,
}

enum BrowserStepState { completed, active, approval, pending }

@immutable
class BrowserStepInfo {
  const BrowserStepInfo({
    required this.title,
    this.detail = '',
    required this.state,
  });

  final String title;
  final String detail;
  final BrowserStepState state;
}

@immutable
class BrowserTaskInfo {
  const BrowserTaskInfo({
    required this.taskId,
    required this.sessionId,
    required this.windowId,
    required this.title,
    required this.statusLabel,
    this.handoffReason,
    this.steps = const [],
    this.viewportAspectRatio = 1440 / 900,
    this.isPayment = false,
    this.supportsTakeover = true,
  });

  final String taskId;
  final String sessionId;
  final String windowId;
  final String title;
  final String statusLabel;
  final String? handoffReason;
  final List<BrowserStepInfo> steps;
  final double viewportAspectRatio;
  final bool isPayment;
  final bool supportsTakeover;
}

@immutable
class BrowserLease {
  const BrowserLease({
    required this.leaseId,
    required this.deviceId,
    required this.taskId,
    required this.windowId,
    required this.grantedAt,
  });

  final String leaseId;
  final String deviceId;
  final String taskId;
  final String windowId;
  final DateTime grantedAt;
}

enum BrowserPointerKind { tap, longPress, scroll }

/// Keys the page needs beside plain text; [key] is the DOM key name.
enum BrowserKey {
  enter('Enter'),
  backspace('Backspace');

  const BrowserKey(this.key);
  final String key;
}

@immutable
class BrowserPointerEvent {
  const BrowserPointerEvent({
    required this.kind,
    required this.nx,
    required this.ny,
    this.deltaX = 0,
    this.deltaY = 0,
  });

  /// Normalized coordinates in [0.0, 1.0] relative to remote viewport.
  final double nx;
  final double ny;
  final BrowserPointerKind kind;

  /// How far to scroll, in the same units: 1.0 is a whole viewport.
  final double deltaX;
  final double deltaY;
}

@immutable
class BrowserMediaSnapshot {
  const BrowserMediaSnapshot({
    required this.mode,
    this.tasks = const [],
    this.activeTaskId,
    this.lease,
    this.error,
    this.fps,
    this.bitrateKbps,
    this.videoAspectRatio,
  });

  final BrowserControlMode mode;
  final List<BrowserTaskInfo> tasks;
  final String? activeTaskId;
  final BrowserLease? lease;
  final String? error;
  final int? fps;
  final int? bitrateKbps;
  final double? videoAspectRatio;

  BrowserTaskInfo? get activeTask {
    if (tasks.isEmpty) return null;
    if (activeTaskId == null) return tasks.first;
    return tasks.where((t) => t.taskId == activeTaskId).firstOrNull ?? tasks.first;
  }

  BrowserMediaSnapshot copyWith({
    BrowserControlMode? mode,
    List<BrowserTaskInfo>? tasks,
    String? activeTaskId,
    BrowserLease? lease,
    bool clearLease = false,
    String? error,
    bool clearError = false,
    int? fps,
    int? bitrateKbps,
    double? videoAspectRatio,
  }) =>
      BrowserMediaSnapshot(
        mode: mode ?? this.mode,
        tasks: tasks ?? this.tasks,
        activeTaskId: activeTaskId ?? this.activeTaskId,
        lease: clearLease ? null : (lease ?? this.lease),
        error: clearError ? null : (error ?? this.error),
        fps: fps ?? this.fps,
        bitrateKbps: bitrateKbps ?? this.bitrateKbps,
        videoAspectRatio: videoAspectRatio ?? this.videoAspectRatio,
      );
}

/// Port implemented by pa-remote MoQ adapter (or a local fake/demo for tests).
abstract class BrowserMediaPort {
  Stream<BrowserMediaSnapshot> get snapshots;
  BrowserMediaSnapshot get current;

  Future<void> connect({String? initialTaskId});
  Future<void> selectTask(String taskId);
  Future<void> pause();
  Future<void> resume();
  Future<BrowserLease?> requestTakeover(String taskId);
  Future<void> handBack(String leaseId);
  Future<void> sendPointer(String leaseId, BrowserPointerEvent event);
  Future<void> sendText(String leaseId, String text);
  Future<void> sendKey(String leaseId, BrowserKey key);
  Future<void> dispose();

  /// Builds the live video surface (e.g. a native decoder texture).
  Widget buildVideoSurface(BuildContext context, BrowserMediaSnapshot snapshot);
}

/// Controller owned by [BrowserTakeoverScreen]. Hard-gates every write call on
/// an active server-issued lease and automatically revokes write state & clears
/// SMS verification code on disconnect.
class BrowserSessionController extends ChangeNotifier {
  BrowserSessionController(this._port) : _snapshot = _port.current {
    _sub = _port.snapshots.listen(_onSnapshot);
  }

  final BrowserMediaPort _port;
  StreamSubscription<BrowserMediaSnapshot>? _sub;
  BrowserMediaSnapshot _snapshot;
  String? _pendingSmsCode;
  bool _busy = false;
  bool _disposed = false;

  BrowserMediaSnapshot get snapshot => _snapshot;
  BrowserControlMode get mode => _snapshot.mode;
  BrowserTaskInfo? get activeTask => _snapshot.activeTask;
  BrowserLease? get lease => _snapshot.lease;
  bool get busy => _busy;
  String? get pendingSmsCode => canWrite ? _pendingSmsCode : null;

  /// GT-04: write input is ONLY allowed once the server confirmed a lease for
  /// the active task/window and the session is in [BrowserControlMode.takenOver].
  bool get canWrite {
    final l = _snapshot.lease;
    final t = _snapshot.activeTask;
    return _snapshot.mode == BrowserControlMode.takenOver &&
        l != null &&
        t != null &&
        l.taskId == t.taskId &&
        l.windowId == t.windowId;
  }

  Widget buildVideoSurface(BuildContext context) => _port.buildVideoSurface(context, _snapshot);

  void _onSnapshot(BrowserMediaSnapshot next) {
    if (_disposed) return;
    final previousLease = _snapshot.lease;
    final sanitized = next.mode == BrowserControlMode.disconnected
        ? next.copyWith(clearLease: true)
        : next;
    _snapshot = sanitized;
    if (!canWrite || previousLease?.leaseId != sanitized.lease?.leaseId) {
      // Never retain an OTP outside an authorized takeover session.
      _pendingSmsCode = null;
    }
    notifyListeners();
  }

  /// Sets a one-time SMS verification code received from Android SMS User
  /// Consent API. Ignored unless currently authorized to write.
  void setDetectedSmsCode(String? code) {
    if (!canWrite) {
      _pendingSmsCode = null;
      return;
    }
    _pendingSmsCode = code?.trim().isEmpty ?? true ? null : code!.trim();
    notifyListeners();
  }

  Future<void> connect({String? initialTaskId}) async {
    await _port.connect(initialTaskId: initialTaskId);
    _onSnapshot(_port.current);
  }

  Future<void> selectTask(String taskId) async {
    if (_busy || _snapshot.activeTaskId == taskId) return;
    // Switching task while holding a lease revokes the old lease first.
    if (canWrite) {
      await handBack();
    }
    await _port.selectTask(taskId);
    _onSnapshot(_port.current);
  }

  Future<void> togglePause() async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      if (_snapshot.mode == BrowserControlMode.paused) {
        await _port.resume();
      } else if (_snapshot.mode == BrowserControlMode.watching) {
        await _port.pause();
      }
      _onSnapshot(_port.current);
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> requestTakeover() async {
    final task = activeTask;
    if (_busy || task == null || !task.supportsTakeover) return;
    if (_snapshot.mode != BrowserControlMode.watching && _snapshot.mode != BrowserControlMode.paused) return;
    _busy = true;
    _snapshot = _snapshot.copyWith(mode: BrowserControlMode.requestingTakeover, clearError: true);
    notifyListeners();
    try {
      await _port.requestTakeover(task.taskId);
      _onSnapshot(_port.current);
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> handBack() async {
    final activeLease = _snapshot.lease;
    if (_busy || activeLease == null) return;
    _busy = true;
    _pendingSmsCode = null;
    _snapshot = _snapshot.copyWith(mode: BrowserControlMode.handingBack, clearLease: true);
    notifyListeners();
    try {
      await _port.handBack(activeLease.leaseId);
      _onSnapshot(_port.current);
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> sendPointer(BrowserPointerEvent event) async {
    if (!canWrite) return false;
    final clamped = BrowserPointerEvent(
      kind: event.kind,
      nx: event.nx.clamp(0.0, 1.0),
      ny: event.ny.clamp(0.0, 1.0),
      deltaX: event.deltaX,
      deltaY: event.deltaY,
    );
    await _port.sendPointer(_snapshot.lease!.leaseId, clamped);
    return true;
  }

  Future<bool> sendText(String text) async {
    if (!canWrite || text.isEmpty) return false;
    await _port.sendText(_snapshot.lease!.leaseId, text);
    return true;
  }

  Future<bool> sendKey(BrowserKey key) async {
    if (!canWrite) return false;
    await _port.sendKey(_snapshot.lease!.leaseId, key);
    return true;
  }

  Future<bool> injectPendingSmsCode() async {
    final code = pendingSmsCode;
    if (!canWrite || code == null) return false;
    _pendingSmsCode = null;
    notifyListeners();
    await _port.sendText(_snapshot.lease!.leaseId, code);
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingSmsCode = null;
    unawaited(_sub?.cancel());
    unawaited(_port.dispose());
    super.dispose();
  }
}

/// Interactive synthetic implementation for UI development and widget testing
/// before pa-remote's MoQ video adapter is attached.
class DemoBrowserMediaPort implements BrowserMediaPort {
  DemoBrowserMediaPort({this.stepBoundaryDelay = const Duration(milliseconds: 220)}) {
    _current = BrowserMediaSnapshot(
      mode: BrowserControlMode.connecting,
      tasks: _demoTasks,
      activeTaskId: _demoTasks.first.taskId,
    );
  }

  final Duration stepBoundaryDelay;
  final _controller = StreamController<BrowserMediaSnapshot>.broadcast();
  late BrowserMediaSnapshot _current;
  final List<BrowserPointerEvent> recordedPointers = [];
  final List<String> recordedTexts = [];
  final List<BrowserKey> recordedKeys = [];
  int _leaseSeq = 0;
  bool _disposed = false;

  static const _demoTasks = [
    BrowserTaskInfo(
      taskId: 'task-12306',
      sessionId: 'sess-1',
      windowId: 'win-1',
      title: '12306 改签',
      statusLabel: '等你验证',
      handoffReason: '页面要求短信验证码确认',
      steps: [
        BrowserStepInfo(title: '打开 12306 订单页', detail: '已完成', state: BrowserStepState.completed),
        BrowserStepInfo(title: '核验短信验证码', detail: '等你接手', state: BrowserStepState.approval),
        BrowserStepInfo(title: '确认改签提交', state: BrowserStepState.pending),
      ],
    ),
    BrowserTaskInfo(
      taskId: 'task-luma',
      sessionId: 'sess-2',
      windowId: 'win-2',
      title: 'Luma 活动报名',
      statusLabel: '填写中',
      steps: [
        BrowserStepInfo(title: '打开活动页面', detail: '已完成', state: BrowserStepState.completed),
        BrowserStepInfo(title: '填写参会信息', detail: '进行中', state: BrowserStepState.active),
        BrowserStepInfo(title: '提交报名', state: BrowserStepState.pending),
      ],
    ),
  ];

  @override
  Stream<BrowserMediaSnapshot> get snapshots => _controller.stream;

  @override
  BrowserMediaSnapshot get current => _current;

  void _emit(BrowserMediaSnapshot next) {
    if (_disposed) return;
    _current = next;
    _controller.add(next);
  }

  /// Simulates an unexpected network drop (for tests / fault verification).
  void simulateDisconnect() {
    _emit(_current.copyWith(mode: BrowserControlMode.disconnected, clearLease: true, error: '连接已断开，写权限已自动收回'));
  }

  @override
  Future<void> connect({String? initialTaskId}) async {
    _emit(_current.copyWith(
      mode: BrowserControlMode.watching,
      activeTaskId: initialTaskId ?? _current.activeTaskId,
      clearLease: true,
      clearError: true,
      fps: 30,
      bitrateKbps: 640,
    ));
  }

  @override
  Future<void> selectTask(String taskId) async {
    _emit(_current.copyWith(
      activeTaskId: taskId,
      mode: BrowserControlMode.watching,
      clearLease: true,
      clearError: true,
    ));
  }

  @override
  Future<void> pause() async {
    _emit(_current.copyWith(mode: BrowserControlMode.paused, clearLease: true));
  }

  @override
  Future<void> resume() async {
    _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
  }

  @override
  Future<BrowserLease?> requestTakeover(String taskId) async {
    _emit(_current.copyWith(mode: BrowserControlMode.requestingTakeover, clearLease: true));
    if (stepBoundaryDelay > Duration.zero) {
      await Future<void>.delayed(stepBoundaryDelay);
    }
    if (_disposed || _current.mode == BrowserControlMode.disconnected) return null;
    final task = _current.tasks.where((t) => t.taskId == taskId).firstOrNull;
    if (task == null) return null;
    final lease = BrowserLease(
      leaseId: 'lease-${++_leaseSeq}',
      deviceId: 'local-device',
      taskId: task.taskId,
      windowId: task.windowId,
      grantedAt: DateTime.now(),
    );
    _emit(_current.copyWith(mode: BrowserControlMode.takenOver, lease: lease, clearError: true));
    return lease;
  }

  @override
  Future<void> handBack(String leaseId) async {
    if (stepBoundaryDelay > Duration.zero) {
      await Future<void>.delayed(stepBoundaryDelay);
    }
    if (_disposed) return;
    _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
  }

  @override
  Future<void> sendPointer(String leaseId, BrowserPointerEvent event) async {
    if (_current.lease?.leaseId != leaseId) return;
    recordedPointers.add(event);
  }

  @override
  Future<void> sendText(String leaseId, String text) async {
    if (_current.lease?.leaseId != leaseId) return;
    recordedTexts.add(text);
  }

  @override
  Future<void> sendKey(String leaseId, BrowserKey key) async {
    if (_current.lease?.leaseId != leaseId) return;
    recordedKeys.add(key);
  }

  @override
  Widget buildVideoSurface(BuildContext context, BrowserMediaSnapshot snapshot) {
    final task = snapshot.activeTask;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF1F2233), Color(0xFF151824)]
              : const [Color(0xFFF3F4FB), Color(0xFFE7E9F7)],
        ),
      ),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                snapshot.mode == BrowserControlMode.disconnected
                    ? Icons.portable_wifi_off_rounded
                    : Icons.web_asset_rounded,
                size: 36,
                color: dark ? const Color(0xFF8A94FF) : const Color(0xFF4655D4),
              ),
              const SizedBox(height: 10),
              Text(
                task?.title ?? '等待浏览器画面',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: dark ? const Color(0xFFF3F4FA) : const Color(0xFF15161E),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                snapshot.mode == BrowserControlMode.disconnected
                    ? '画面已断开'
                    : '${task?.handoffReason ?? 'MoQ H.264 视频轨就绪'} · ${snapshot.fps ?? 30} fps',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: dark ? const Color(0xFF9C9EB0) : const Color(0xFF6E6F7E),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _controller.close();
  }
}
