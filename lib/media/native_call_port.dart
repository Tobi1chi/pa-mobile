import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import '../net/host_api.dart';
import '../util/uuid.dart';
import 'call_media.dart';
import 'pa_remote_call_port.dart';

/// One application subscription, including calls answered before Flutter started.
class NativeCalls {
  static const _channel = MethodChannel('dev.paopen.pa_mobile/call');
  final _events = StreamController<Map<Object?, Object?>>.broadcast(sync: true);
  Stream<Map<Object?, Object?>> get events => _events.stream;
  int _revision = 0;

  Future<void> attach() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'state') {
        _revision++;
        _events.add(call.arguments as Map<Object?, Object?>);
      }
    });
    final revision = _revision;
    final view = await _channel.invokeMapMethod<Object?, Object?>('snapshot', {});
    if (view != null && revision == _revision && !_events.isClosed) _events.add(view);
  }

  void detach() {
    _channel.setMethodCallHandler(null);
    unawaited(_events.close());
  }
}

/// View adapter only. Native WebRTC owns the microphone, peer, ICE and call
/// lifetime. Removing the view stops camera preview but never hangs up.
class NativeCallPort implements CallMediaPort {
  NativeCallPort(NativeCalls calls, this._ticket, {Map<Object?, Object?>? restored})
      : _id = restored?['id'] as String? ?? 'voice-${uuidV4()}' {
    _sub = calls.events.where((view) => view['id'] == _id).listen(_apply);
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _syncLevels());
    if (restored != null) _apply(restored);
  }

  final String _id;
  final Future<String> Function(String?) _ticket;
  late final StreamSubscription<Map<Object?, Object?>> _sub;
  final _snapshots = StreamController<CallMediaSnapshot>.broadcast();
  late final AppLifecycleListener _lifecycle;
  late final _levels = StreamController<double>.broadcast(onListen: _syncLevels, onCancel: _syncLevels);
  Timer? _timer;
  bool _sampling = false;
  CallMediaSnapshot _snapshot = const CallMediaSnapshot(phase: CallPhase.connecting);
  bool _disposed = false;
  bool _openingCamera = false;
  MediaStream? _camera;
  RTCVideoRenderer? _preview;

  @override
  Stream<CallMediaSnapshot> get snapshots => _snapshots.stream;
  @override
  Stream<double> get audioLevels => _levels.stream;

  void _syncLevels() {
    if (_disposed || !_levels.hasListener || current.phase != CallPhase.live ||
        current.videoEnabled || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(milliseconds: 160), (timer) async {
      if (_sampling) return;
      _sampling = true;
      try {
        final peak = await NativeCalls._channel.invokeMethod<double>('level', {'id': _id});
        if (timer.isActive) _levels.add(peak ?? 0);
      } finally {
        _sampling = false;
      }
    });
  }
  @override
  CallMediaSnapshot get current => _snapshot;

  void _emit(CallMediaSnapshot next) {
    if (_disposed || current.phase == CallPhase.ended) return;
    _snapshot = next;
    _syncLevels();
    _snapshots.add(next);
  }

  void _apply(Map<Object?, Object?> view) {
    var next = CallMediaSnapshot(
      phase: CallPhase.connecting,
      muted: view['muted'] == true,
      speakerphone: view['speakerphone'] == true,
      videoEnabled: _camera != null,
      startedAt: view['startedAt'] is int ? DateTime.fromMillisecondsSinceEpoch(view['startedAt'] as int) : null,
    );
    for (final event in (view['controls'] as List).cast<String>()) {
      next = PaRemoteCallMediaPort.reduceVoiceControl(next, jsonDecode(event) as Map<String, dynamic>) ?? next;
    }
    _emit(next.copyWith(phase: CallPhase.values.byName(view['phase'] as String), notice: view['notice'] as String?));
  }

  @override
  Future<void> start({String? callKey, bool withVideo = false}) async {
    try {
      final recorder = AudioRecorder();
      final bool allowed;
      try {
        allowed = await recorder.hasPermission();
      } finally {
        await recorder.dispose();
      }
      if (!allowed) {
        _emit(current.copyWith(phase: CallPhase.ended, notice: '请允许 PA 使用麦克风'));
        return;
      }
      if (_disposed || current.phase == CallPhase.ended) return;
      final ticket = await _ticket(callKey);
      if (_disposed || current.phase == CallPhase.ended) return;
      await NativeCalls._channel.invokeMethod<void>('start', {'id': _id, 'ticket': ticket});
      if (withVideo) await setVideoEnabled(true);
    } on HostApiException catch (e) {
      _emit(current.copyWith(phase: CallPhase.ended, notice: e.status == 409 ? '来电已结束或主机忙线' : '语音服务暂时不可用'));
    } on Exception {
      _emit(current.copyWith(phase: CallPhase.ended, notice: '通话未接通，请检查连接和麦克风权限'));
    }
  }

  Future<void> _control(Map<String, dynamic> data) =>
      NativeCalls._channel.invokeMethod<void>('control', {'id': _id, 'data': jsonEncode(data)});

  @override
  Future<void> setMuted(bool muted) => _control({'type': 'mute', 'muted': muted});
  @override
  Future<void> setSpeakerphone(bool enabled) => _control({'type': 'speaker', 'enabled': enabled});
  @override
  Future<void> interrupt() => _control({'type': 'interrupt'});
  @override
  Future<void> sendText(String text) => _control({'type': 'text', 'id': uuidV4(), 'text': text});
  @override
  Future<void> cancelTask(String taskId) => _control({'type': 'task.cancel', 'taskId': taskId});
  @override
  Future<void> hangup() async {
    _emit(current.copyWith(phase: CallPhase.ended, clearNotice: true));
    await NativeCalls._channel.invokeMethod<void>('hangup', {'id': _id});
  }

  @override
  Future<void> setVideoEnabled(bool enabled) async {
    if (!enabled) {
      await _closeCamera();
      _emit(current.copyWith(videoEnabled: false));
      return;
    }
    if (_openingCamera || _camera != null || _disposed) return;
    _openingCamera = true;
    try {
      final camera = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {'facingMode': 'user', 'width': 640, 'height': 480, 'frameRate': 24},
      });
      _camera = camera;
      if (_disposed || current.phase == CallPhase.ended) return;
      final preview = RTCVideoRenderer();
      await preview.initialize();
      _preview = preview;
      if (_disposed || current.phase == CallPhase.ended) return;
      preview.srcObject = camera;
      _emit(current.copyWith(videoEnabled: true));
    } catch (_) {
      _emit(current.copyWith(videoEnabled: false, notice: '摄像头暂不可用'));
    } finally {
      _openingCamera = false;
      if (_disposed || !current.videoEnabled || current.phase == CallPhase.ended) await _closeCamera();
    }
  }

  Future<void> _closeCamera() async {
    final camera = _camera;
    final preview = _preview;
    _camera = null;
    _preview = null;
    preview?.srcObject = null;
    if (camera != null) {
      for (final track in camera.getTracks()) {
        await track.stop();
      }
      await camera.dispose();
    }
    await preview?.dispose();
  }

  @override
  Widget buildRemoteVideo(BuildContext context, CallMediaSnapshot snapshot) =>
      const ColoredBox(color: Color(0xFF141524), child: Center(
        child: Text('本机预览 · 当前仅传输语音', style: TextStyle(color: Colors.white70)),
      ));
  @override
  Widget buildLocalVideo(BuildContext context, CallMediaSnapshot snapshot) =>
      _preview == null ? const SizedBox.shrink() : RTCVideoView(_preview!, mirror: true);

  @override
  Future<void> dispose() async {
    _disposed = true;
    _lifecycle.dispose();
    _timer?.cancel();
    await _levels.close();
    await _sub.cancel();
    await _closeCamera();
    await _snapshots.close();
  }
}
