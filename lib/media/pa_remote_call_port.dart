// Live flutter_webrtc + Noise IK implementation of [CallMediaPort] talking
// directly to the Go pa-remote sidecar (SDP-over-Noise, Opus AudioTrack,
// reserved H.264 VideoTrack, and `pa-voice-ctrl` DataChannel).

import 'dart:async';
import 'dart:convert';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../net/host_api.dart';
import '../net/remote_transport.dart';
import '../util/uuid.dart';
import 'call_media.dart';
import 'pa_remote_browser_port.dart' show TunnelProvider;

class PaRemoteCallMediaPort implements CallMediaPort {
  PaRemoteCallMediaPort({
    required this.tunnelProvider,
    required this.ticketProvider,
    required this.deviceId,
  });

  final TunnelProvider tunnelProvider;
  final Future<String> Function(String? key) ticketProvider;
  final String deviceId;

  final _snapCtrl = StreamController<CallMediaSnapshot>.broadcast();
  final _levelCtrl = StreamController<double>.broadcast();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();

  bool _renderersReady = false;
  bool _hasRemoteVideo = false;
  bool _hasLocalVideo = false;
  bool _disposed = false;
  bool _hangingUp = false;

  RemoteTunnel? _tunnel;
  RTCPeerConnection? _pc;
  RTCDataChannel? _ctrlDc;
  MediaStream? _localStream;
  StreamSubscription<RtcIceCandidateEvent>? _iceSub;
  StreamSubscription<void>? _tunnelCloseSub;
  Timer? _statsTimer;
  Timer? _joinTimer;
  Timer? _reconnectTimer;
  bool get _finished => _disposed || _hangingUp || _current.phase == CallPhase.ended;
  bool _transportLost = false;
  CallPhase _voicePhase = CallPhase.connecting;
  String? _voiceError;
  String? _sessionId;

  CallMediaSnapshot _current = const CallMediaSnapshot(phase: CallPhase.idle);

  @override
  Stream<CallMediaSnapshot> get snapshots => _snapCtrl.stream;

  @override
  Stream<double> get audioLevels => _levelCtrl.stream;

  @override
  CallMediaSnapshot get current => _current;

  void _emit(CallMediaSnapshot next) {
    if (_disposed || _current.phase == CallPhase.ended) return;
    if (next.phase == CallPhase.ended) {
      _joinTimer?.cancel();
      _reconnectTimer?.cancel();
    }
    _current = next;
    _snapCtrl.add(next);
  }

  Future<void> _ensureRenderers() async {
    if (_renderersReady) return;
    await _remoteRenderer.initialize();
    await _localRenderer.initialize();
    if (_disposed) {
      await _remoteRenderer.dispose();
      await _localRenderer.dispose();
      return;
    }
    _renderersReady = true;
  }

  @override
  Future<void> start({String? callKey, bool withVideo = false}) async {
    _emit(CallMediaSnapshot(
      phase: CallPhase.connecting,
      videoEnabled: withVideo,
    ));

    try {
      await _ensureRenderers();
      if (_finished) return;
      final tunnel = await tunnelProvider();
      if (_finished) return;
      if (tunnel.isClosed) return _end('主机连接已断开');
      _tunnel = tunnel;
      _tunnelCloseSub = tunnel.onClosed.listen((_) => _end('主机连接已断开'));

      final iceServers = await tunnel.fetchIceServers();
      if (_finished) return;
      final pc = await createPeerConnection({
        'iceServers': iceServers.isEmpty
            ? [
                {'urls': 'stun:stun.cloudflare.com:3478'}
              ]
            : iceServers.map((s) => s.toWebRtcMap()).toList(),
      });
      if (_finished) return await pc.dispose();
      _pc = pc;

      final local = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': withVideo
            ? {'facingMode': 'user', 'width': 640, 'height': 480, 'frameRate': 24}
            : false,
      });
      if (_finished) {
        for (final track in local.getTracks()) {
          await track.stop();
        }
        return await local.dispose();
      }
      _localStream = local;
      for (final track in local.getTracks()) {
        await pc.addTrack(track, local);
        if (_finished) return;
      }
      if (withVideo && local.getVideoTracks().isNotEmpty) {
        _localRenderer.srcObject = local;
        _hasLocalVideo = true;
      }

      try {
        await Helper.setSpeakerphoneOn(_current.speakerphone);
      } catch (_) {}

      if (_finished) return;
      final sessionId = 'voice-${uuidV4()}';
      _sessionId = sessionId;

      pc.onTrack = (RTCTrackEvent event) {
        if (event.track.kind == 'video' && event.streams.isNotEmpty) {
          _remoteRenderer.srcObject = event.streams.first;
          _hasRemoteVideo = true;
          _emit(_current.copyWith(videoEnabled: true));
        }
      };

      pc.onIceCandidate = (RTCIceCandidate cand) {
        final raw = cand.candidate;
        if (raw == null || raw.isEmpty) return;
        tunnel.sendRtcIce(
          sessionId: sessionId,
          candidate: raw,
          sdpMid: cand.sdpMid ?? '',
          sdpMLineIndex: cand.sdpMLineIndex ?? 0,
        );
      };

      pc.onConnectionState = (RTCPeerConnectionState state) {
        if (_finished) return;
        switch (state) {
          case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
            _reconnectTimer?.cancel();
            _transportLost = false;
            if (_voicePhase == CallPhase.live) _joinTimer?.cancel();
            _emit(_current.copyWith(phase: _voicePhase));
            _startAudioStatsLoop();
          case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
            _reconnectTimer?.cancel();
            _reconnectTimer = Timer(const Duration(seconds: 12), () => _end('通话重连超时'));
            _transportLost = true;
            _emit(_current.copyWith(phase: CallPhase.reconnecting));
          case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
            _end('通话连接已断开');
          default:
            break;
        }
      };

      final dc = await pc.createDataChannel('pa-voice-ctrl', RTCDataChannelInit());
      if (_finished) return await dc.close();
      _ctrlDc = dc;
      dc.onDataChannelState = (state) {
        if (state == RTCDataChannelState.RTCDataChannelClosed) _end('语音通道已断开');
      };
      dc.onMessage = (RTCDataChannelMessage msg) {
        if (!msg.isBinary) _handleControlMessage(msg.text);
      };

      _iceSub = tunnel.rtcIceCandidates(sessionId).listen((evt) {
        unawaited(pc.addCandidate(RTCIceCandidate(evt.candidate, evt.sdpMid, evt.sdpMLineIndex)));
      });

      final offer = await pc.createOffer();
      if (_finished) return;
      await pc.setLocalDescription(offer);
      if (_finished) return;
      final ticket = await ticketProvider(callKey);
      if (_finished || tunnel.isClosed) return;
      final answer = await tunnel.sendRtcOffer(
        sessionId: sessionId,
        kind: 'voice',
        sdp: offer.sdp ?? '',
        resumeToken: _current.resumeToken,
        voiceTicket: ticket,
      );
      if (_finished) return;
      _joinTimer = Timer(const Duration(seconds: 25), () => _end('语音服务未响应，请稍后再试'));
      await pc.setRemoteDescription(RTCSessionDescription(answer.sdp, 'answer'));
    } on HostApiException catch (e) {
      final notice = switch (e.status) {
        409 when callKey != null => '来电已结束或已被处理',
        409 => '主机正在通话，稍后再试',
        _ => '语音服务暂时不可用',
      };
      _emit(_current.copyWith(phase: CallPhase.ended, notice: notice));
    } catch (_) {
      _emit(_current.copyWith(phase: CallPhase.ended, notice: '通话未接通，请检查网络和麦克风权限'));
    }
  }

  void _end(String notice) {
    if (!_finished) _emit(_current.copyWith(phase: CallPhase.ended, notice: _voiceError ?? notice));
  }

  // Control messages from pa-voice (packages/core/src/types.ts PeerMessage),
  // relayed by pa-remote. Playback control (flush, duck, output.*) stays on
  // the host, which paces the audio.
  void _handleControlMessage(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final next = reduceVoiceControl(_current.copyWith(phase: _voicePhase), j);
      if (next == null) return;
      if (j['type'] == 'notice') {
        final pendingWarning = j['level'] == 'warn' && _joinTimer?.isActive == true && _voiceError == null;
        if (j['level'] == 'error' || pendingWarning) _voiceError = next.notice;
      }
      if (next.phase == CallPhase.ended) {
        final reason = _voiceError ?? (_joinTimer?.isActive == true ? '语音尚未接通，连接已关闭' : null);
        return _emit(next.copyWith(notice: reason, clearNotice: reason == null));
      }
      if (next.phase == CallPhase.live && _voicePhase != CallPhase.live) _voiceError = null;
      _voicePhase = next.phase;
      if (!_transportLost && _voicePhase == CallPhase.live) _joinTimer?.cancel();
      _emit(_transportLost ? next.copyWith(phase: CallPhase.reconnecting) : next);
    } catch (_) {}
  }

  /// Applies one pa-voice control message to [s]; null when it changes nothing.
  static CallMediaSnapshot? reduceVoiceControl(CallMediaSnapshot s, Map<String, dynamic> j) {
    switch (j['type']) {
      case 'hello.ok':
      case 'welcome':
        var next = s.copyWith(
          resumeToken: j['resumeToken'] as String? ?? s.resumeToken,
        );
        if (j['tasks'] case final List<dynamic> tasks) {
          next = next.copyWith(tasks: _tasksAfter(const [], tasks.whereType<Map<String, dynamic>>()));
        }
        if (j['captions'] case final List<dynamic> captions) {
          for (final c in captions.whereType<Map<String, dynamic>>()) {
            next = _withCaption(next, c);
          }
        }
        return next;
      case 'caption':
      case 'transcript':
        return _withCaption(s, j);
      case 'state':
        if (j['connection'] == 'ended') return s.copyWith(phase: CallPhase.ended);
        final speaker = switch (j['floor'] ?? j['mode']) {
          'assistant' || 'speaking' => CallSpeakerMode.assistantSpeaking,
          'user' || 'both' => CallSpeakerMode.userSpeaking,
          'quiet' || 'listening' => CallSpeakerMode.listening,
          _ => s.speaker,
        };
        final phase = switch (j['connection']) {
          'live' => CallPhase.live,
          'reconnecting' => CallPhase.reconnecting,
          'idle' || 'connecting' => CallPhase.connecting,
          _ => s.phase,
        };
        return s.copyWith(phase: phase, speaker: speaker, clearNotice: phase == CallPhase.live && s.phase != phase);
      case 'task':
        final task = j['task'];
        return task is Map<String, dynamic> ? s.copyWith(tasks: _tasksAfter(s.tasks, [task])) : null;
      case 'notice':
        return s.copyWith(notice: j['text'] as String?);
    }
    return null;
  }

  static CallMediaSnapshot _withCaption(CallMediaSnapshot s, Map<String, dynamic> c) {
    final text = (c['text'] as String?) ?? '';
    if (c['role'] == 'user') {
      return s.copyWith(userCaption: text, speaker: c['final'] == true ? null : CallSpeakerMode.userSpeaking);
    }
    return s.copyWith(assistantCaption: text);
  }

  /// pa-voice TaskView: {id, request, state, progress?, result?}.
  static List<CallTaskItem> _tasksAfter(List<CallTaskItem> current, Iterable<Map<String, dynamic>> updates) {
    final list = [...current];
    for (final t in updates) {
      final id = (t['id'] ?? '').toString();
      if (id.isEmpty) continue;
      list.removeWhere((e) => e.id == id);
      final state = (t['state'] ?? '').toString();
      if (state == 'cancelled') continue;
      final running = const {'requested', 'running', 'question', 'cancelling'}.contains(state);
      final detail = switch (state) {
        'failed' || 'undelivered' => '没办成',
        _ => (t['progress'] ?? t['result']) as String?,
      };
      list.insert(
        0,
        CallTaskItem(id: id, title: (t['request'] ?? '').toString().trim(), running: running, detail: detail),
      );
    }
    return list;
  }

  void _startAudioStatsLoop() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(milliseconds: 120), (_) async {
      final pc = _pc;
      if (_disposed || pc == null || _current.phase != CallPhase.live) return;
      try {
        final stats = await pc.getStats();
        double peak = 0;
        for (final report in stats) {
          final level = report.values['audioLevel'];
          if (level is num && level.toDouble() > peak) {
            peak = level.toDouble();
          }
        }
        if (!_disposed) _levelCtrl.add(peak.clamp(0.0, 1.0));
      } catch (_) {}
    });
  }

  void _sendCtrl(Map<String, dynamic> payload) {
    final dc = _ctrlDc;
    if (dc == null || dc.state != RTCDataChannelState.RTCDataChannelOpen) return;
    unawaited(dc.send(RTCDataChannelMessage(jsonEncode(payload))));
  }

  @override
  Future<void> setMuted(bool muted) async {
    final tracks = _localStream?.getAudioTracks() ?? const [];
    for (final t in tracks) {
      t.enabled = !muted;
    }
    _sendCtrl({'type': 'mute', 'muted': muted});
    _emit(_current.copyWith(muted: muted));
  }

  @override
  Future<void> setSpeakerphone(bool enabled) async {
    try {
      await Helper.setSpeakerphoneOn(enabled);
    } catch (_) {}
    _emit(_current.copyWith(speakerphone: enabled));
  }

  @override
  Future<void> setVideoEnabled(bool enabled) async {
    final local = _localStream;
    final pc = _pc;
    if (enabled && local != null && local.getVideoTracks().isEmpty && pc != null) {
      try {
        final cam = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': {'facingMode': 'user', 'width': 640, 'height': 480, 'frameRate': 24},
        });
        for (final t in cam.getVideoTracks()) {
          local.addTrack(t);
          await pc.addTrack(t, local);
        }
        _localRenderer.srcObject = local;
        _hasLocalVideo = true;
      } catch (_) {}
    } else if (local != null) {
      for (final t in local.getVideoTracks()) {
        t.enabled = enabled;
      }
    }
    _emit(_current.copyWith(videoEnabled: enabled));
  }

  @override
  Future<void> interrupt() async {
    _sendCtrl({'type': 'interrupt'});
    _emit(_current.copyWith(speaker: CallSpeakerMode.listening));
  }

  @override
  Future<void> sendText(String text) async {
    _sendCtrl({'type': 'text', 'id': uuidV4(), 'text': text});
    _emit(_current.copyWith(userCaption: text));
  }

  @override
  Future<void> cancelTask(String taskId) async {
    _sendCtrl({'type': 'task.cancel', 'taskId': taskId});
    _emit(_current.copyWith(tasks: _current.tasks.where((t) => t.id != taskId).toList()));
  }

  @override
  Future<void> hangup() async {
    if (_hangingUp) return;
    _hangingUp = true;
    _sendCtrl({'type': 'hangup'});
    final sid = _sessionId;
    _sessionId = null;
    if (sid != null && _tunnel != null && !_tunnel!.isClosed) {
      _tunnel!.closeRtcSession(sid);
    }
    await _teardownMedia();
    _emit(_current.copyWith(phase: CallPhase.ended, clearNotice: true));
  }

  @override
  Widget buildRemoteVideo(BuildContext context, CallMediaSnapshot snapshot) {
    if (_renderersReady && _hasRemoteVideo) {
      return RTCVideoView(_remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover);
    }
    return Container(
      color: const Color(0xFF141524),
      alignment: Alignment.center,
      child: const Text('等待远端视频轨…', style: TextStyle(color: Colors.white70, fontSize: 14)),
    );
  }

  @override
  Widget buildLocalVideo(BuildContext context, CallMediaSnapshot snapshot) {
    if (_renderersReady && _hasLocalVideo) {
      return RTCVideoView(_localRenderer, mirror: true, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover);
    }
    return Container(
      color: const Color(0xFF2A2D42),
      alignment: Alignment.center,
      child: const Icon(Icons.person_rounded, color: Colors.white70, size: 28),
    );
  }

  Future<void> _teardownMedia() async {
    _joinTimer?.cancel();
    _joinTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    await _iceSub?.cancel();
    _iceSub = null;
    await _ctrlDc?.close();
    _ctrlDc = null;
    await _pc?.close();
    // close() alone leaves flutter_webrtc's Android audio session active:
    // MODE_IN_COMMUNICATION and voice-call audio focus outlive the call and
    // other apps stay paused. dispose() is what releases them.
    await _pc?.dispose();
    _pc = null;
    if (_localStream != null) {
      for (final t in _localStream!.getTracks()) {
        await t.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
    }
    _hasRemoteVideo = false;
    _hasLocalVideo = false;
    if (_renderersReady) {
      _remoteRenderer.srcObject = null;
      _localRenderer.srcObject = null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _tunnelCloseSub?.cancel();
    await _teardownMedia();
    if (_renderersReady) {
      await _remoteRenderer.dispose();
      await _localRenderer.dispose();
      _renderersReady = false;
    }
    await _snapCtrl.close();
    await _levelCtrl.close();
  }
}
