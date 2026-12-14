// Transport-agnostic contract and independent session controller for native
// voice & video calls (replaces AndroidVoiceCall WebView + voice_runtime.js).
//
// Designed for pa-remote WebRTC (Opus AudioTrack + optional VideoTrack) with
// decoupled lifecycle so minimizing the call never drops the media session,
// and an isolated ValueNotifier<double> for 60fps orb animation without
// rebuilding captions or controls.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

enum CallPhase { idle, connecting, live, reconnecting, ended }

enum CallSpeakerMode { listening, assistantSpeaking, userSpeaking }

@immutable
class CallTaskItem {
  const CallTaskItem({
    required this.id,
    required this.title,
    required this.running,
    this.detail,
  });

  final String id;
  final String title;
  final bool running;
  final String? detail;
}

@immutable
class CallMediaSnapshot {
  const CallMediaSnapshot({
    required this.phase,
    this.speaker = CallSpeakerMode.listening,
    this.muted = false,
    this.speakerphone = true,
    this.videoEnabled = false,
    this.assistantCaption = '',
    this.userCaption = '',
    this.notice,
    this.tasks = const [],
    this.resumeToken,
    this.startedAt,
  });

  final CallPhase phase;
  final CallSpeakerMode speaker;
  final bool muted;
  final bool speakerphone;
  final bool videoEnabled;
  final String assistantCaption;
  final String userCaption;
  final String? notice;
  final List<CallTaskItem> tasks;
  final String? resumeToken;
  final DateTime? startedAt;

  CallMediaSnapshot copyWith({
    CallPhase? phase,
    CallSpeakerMode? speaker,
    bool? muted,
    bool? speakerphone,
    bool? videoEnabled,
    String? assistantCaption,
    String? userCaption,
    String? notice,
    bool clearNotice = false,
    List<CallTaskItem>? tasks,
    String? resumeToken,
  }) =>
      CallMediaSnapshot(
        phase: phase ?? this.phase,
        speaker: speaker ?? this.speaker,
        muted: muted ?? this.muted,
        speakerphone: speakerphone ?? this.speakerphone,
        videoEnabled: videoEnabled ?? this.videoEnabled,
        assistantCaption: assistantCaption ?? this.assistantCaption,
        userCaption: userCaption ?? this.userCaption,
        notice: clearNotice ? null : (notice ?? this.notice),
        tasks: tasks ?? this.tasks,
        resumeToken: resumeToken ?? this.resumeToken,
        startedAt: startedAt,
      );
}

/// Port implemented by pa-remote WebRTC voice/video adapter (or demo/fake).
abstract class CallMediaPort {
  Stream<CallMediaSnapshot> get snapshots;
  Stream<double> get audioLevels;
  CallMediaSnapshot get current;

  Future<void> start({String? callKey, bool withVideo = false});
  Future<void> setMuted(bool muted);
  Future<void> setSpeakerphone(bool enabled);
  Future<void> setVideoEnabled(bool enabled);
  Future<void> interrupt();
  Future<void> sendText(String text);
  Future<void> cancelTask(String taskId);
  Future<void> hangup();
  Future<void> dispose();

  /// Optional remote / local video surfaces when video calling is active.
  Widget buildRemoteVideo(BuildContext context, CallMediaSnapshot snapshot);
  Widget buildLocalVideo(BuildContext context, CallMediaSnapshot snapshot);
}

/// Independent call controller owned at app-shell level so minimizing or
/// switching routes never interrupts audio/video transport.
class CallSessionController extends ChangeNotifier {
  CallSessionController(this._port, {required this.agentName, this.avatarPath})
      : _snapshot = _port.current {
    _snapSub = _port.snapshots.listen(_onSnapshot);
    showLevels(true);
    _onSnapshot(_snapshot);
  }

  void showLevels(bool visible) {
    if (!visible) {
      unawaited(_levelSub?.cancel());
      _levelSub = null;
    } else {
      _levelSub ??= _port.audioLevels.listen((v) {
        if (!_disposed) audioLevel.value = v.clamp(0.0, 1.0);
      });
    }
  }

  final CallMediaPort _port;
  final String agentName;
  final String? avatarPath;

  StreamSubscription<CallMediaSnapshot>? _snapSub;
  StreamSubscription<double>? _levelSub;
  Timer? _clock;
  DateTime? _connectedAt;
  bool _disposed = false;

  CallMediaSnapshot _snapshot;
  CallMediaSnapshot get snapshot => _snapshot;

  /// High-frequency audio amplitude [0.0, 1.0] isolated from widget tree rebuilds.
  final ValueNotifier<double> audioLevel = ValueNotifier<double>(0.0);

  /// Elapsed duration updated once per second only while live/reconnecting.
  final ValueNotifier<Duration> elapsed = ValueNotifier<Duration>(Duration.zero);

  bool get isActive =>
      _snapshot.phase == CallPhase.connecting ||
      _snapshot.phase == CallPhase.live ||
      _snapshot.phase == CallPhase.reconnecting;

  Widget buildRemoteVideo(BuildContext context) => _port.buildRemoteVideo(context, _snapshot);
  Widget buildLocalVideo(BuildContext context) => _port.buildLocalVideo(context, _snapshot);

  void _onSnapshot(CallMediaSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    if ((next.phase == CallPhase.live || next.phase == CallPhase.reconnecting && next.startedAt != null) && _connectedAt == null) {
      _connectedAt = next.startedAt ?? DateTime.now();
      elapsed.value = DateTime.now().difference(_connectedAt!);
      _clock?.cancel();
      _clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_disposed && _connectedAt != null) {
          elapsed.value = DateTime.now().difference(_connectedAt!);
        }
      });
    } else if (next.phase == CallPhase.ended) {
      _clock?.cancel();
      _clock = null;
      audioLevel.value = 0;
    }
    notifyListeners();
  }

  Future<void> start({String? callKey, bool withVideo = false}) =>
      _port.start(callKey: callKey, withVideo: withVideo);

  Future<void> toggleMute() => _port.setMuted(!_snapshot.muted);
  Future<void> toggleSpeakerphone() => _port.setSpeakerphone(!_snapshot.speakerphone);
  Future<void> toggleVideo() => _port.setVideoEnabled(!_snapshot.videoEnabled);
  Future<void> interrupt() => _port.interrupt();
  Future<void> sendText(String text) => text.trim().isEmpty ? Future.value() : _port.sendText(text.trim());
  Future<void> cancelTask(String taskId) => _port.cancelTask(taskId);

  Future<void> hangup() async {
    await _port.hangup();
    _onSnapshot(_port.current);
  }

  @override
  void dispose() {
    _disposed = true;
    _clock?.cancel();
    unawaited(_snapSub?.cancel());
    unawaited(_levelSub?.cancel());
    audioLevel.dispose();
    elapsed.dispose();
    unawaited(_port.dispose());
    super.dispose();
  }
}

/// Local demo/mock media port for testing the native call UI without external
/// network or WebView dependencies.
class DemoCallMediaPort implements CallMediaPort {
  DemoCallMediaPort({this.connectDelay = const Duration(milliseconds: 180)});

  final Duration connectDelay;
  final _snapController = StreamController<CallMediaSnapshot>.broadcast();
  final _levelController = StreamController<double>.broadcast();
  final List<String> sentTexts = [];
  final List<String> cancelledTasks = [];
  Timer? _pulse;
  double _phase = 0;
  bool _disposed = false;

  CallMediaSnapshot _current = const CallMediaSnapshot(phase: CallPhase.idle);

  @override
  Stream<CallMediaSnapshot> get snapshots => _snapController.stream;

  @override
  Stream<double> get audioLevels => _levelController.stream;

  @override
  CallMediaSnapshot get current => _current;

  void _emit(CallMediaSnapshot next) {
    if (_disposed) return;
    _current = next;
    _snapController.add(next);
  }

  @override
  Future<void> start({String? callKey, bool withVideo = false}) async {
    _emit(CallMediaSnapshot(
      phase: CallPhase.connecting,
      videoEnabled: withVideo,
      notice: '正在建立 WebRTC Opus 低延迟通道…',
    ));
    if (connectDelay > Duration.zero) {
      await Future<void>.delayed(connectDelay);
    }
    if (_disposed) return;
    _emit(CallMediaSnapshot(
      phase: CallPhase.live,
      speaker: CallSpeakerMode.assistantSpeaking,
      videoEnabled: withVideo,
      assistantCaption: '我在听，直接说就行，随时可以打断我。',
      tasks: const [
        CallTaskItem(id: 't1', title: '查周六晚上 8 点的空位', running: true),
      ],
      resumeToken: 'demo-resume',
    ));
    _pulse?.cancel();
    _pulse = Timer.periodic(const Duration(milliseconds: 90), (_) {
      if (_disposed || _current.phase != CallPhase.live) return;
      _phase += 0.35;
      final level = _current.muted ? 0.06 : (0.28 + 0.38 * (0.5 + 0.5 * math.sin(_phase)));
      _levelController.add(level);
    });
  }

  @override
  Future<void> setMuted(bool muted) async {
    _emit(_current.copyWith(muted: muted));
  }

  @override
  Future<void> setSpeakerphone(bool enabled) async {
    _emit(_current.copyWith(speakerphone: enabled));
  }

  @override
  Future<void> setVideoEnabled(bool enabled) async {
    _emit(_current.copyWith(videoEnabled: enabled));
  }

  @override
  Future<void> interrupt() async {
    _emit(_current.copyWith(speaker: CallSpeakerMode.listening, notice: '已打断当前播报'));
  }

  @override
  Future<void> sendText(String text) async {
    sentTexts.add(text);
    _emit(_current.copyWith(
      userCaption: text,
      speaker: CallSpeakerMode.userSpeaking,
      clearNotice: true,
    ));
  }

  @override
  Future<void> cancelTask(String taskId) async {
    cancelledTasks.add(taskId);
    _emit(_current.copyWith(
      tasks: _current.tasks.where((t) => t.id != taskId).toList(),
    ));
  }

  @override
  Future<void> hangup() async {
    _pulse?.cancel();
    _emit(_current.copyWith(phase: CallPhase.ended));
  }

  @override
  Widget buildRemoteVideo(BuildContext context, CallMediaSnapshot snapshot) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF20223A), Color(0xFF141524)],
          ),
        ),
        alignment: Alignment.center,
        child: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.videocam_rounded, size: 40, color: Color(0xFF8A94FF)),
            SizedBox(height: 10),
            Text('远端视频轨已就绪', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600)),
          ],
        ),
      );

  @override
  Widget buildLocalVideo(BuildContext context, CallMediaSnapshot snapshot) => Container(
        color: const Color(0xFF2A2D42),
        alignment: Alignment.center,
        child: const Icon(Icons.person_rounded, color: Colors.white70, size: 28),
      );

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pulse?.cancel();
    await _snapController.close();
    await _levelController.close();
  }
}
