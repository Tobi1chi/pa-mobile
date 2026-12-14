// Live flutter_webrtc + Noise IK implementation of [BrowserMediaPort] talking
// directly to the Go pa-remote sidecar (SDP-over-Noise, H.264 VideoTrack,
// GT-04 lease-gated `browser-input` DataChannel).

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../net/remote_transport.dart';
import '../util/uuid.dart';
import 'browser_media.dart';

typedef TunnelProvider = Future<RemoteTunnel> Function();

class PaRemoteBrowserMediaPort implements BrowserMediaPort {
  PaRemoteBrowserMediaPort({
    required this.tunnelProvider,
    required this.deviceId,
    required this.authToken,
    this.defaultWidth = 1440,
    this.defaultHeight = 900,
  });

  final TunnelProvider tunnelProvider;
  final String deviceId;
  final String authToken;
  final int defaultWidth;
  final int defaultHeight;

  final _snapCtrl = StreamController<BrowserMediaSnapshot>.broadcast();
  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  bool _rendererReady = false;
  bool _hasVideoStream = false;
  bool _disposed = false;
  int _generation = 0;

  RemoteTunnel? _tunnel;
  RTCPeerConnection? _pc;
  RTCDataChannel? _inputDc;
  StreamSubscription<RtcIceCandidateEvent>? _iceSub;
  StreamSubscription<void>? _tunnelCloseSub;
  String? _sessionId;

  BrowserMediaSnapshot _current = const BrowserMediaSnapshot(mode: BrowserControlMode.connecting);

  @override
  Stream<BrowserMediaSnapshot> get snapshots => _snapCtrl.stream;

  @override
  BrowserMediaSnapshot get current => _current;

  void _emit(BrowserMediaSnapshot next) {
    if (_disposed) return;
    _current = next;
    _snapCtrl.add(next);
  }

  Map<String, String> get _authHeaders => {
        if (authToken.isNotEmpty) 'Authorization': 'Bearer $authToken',
        'Content-Type': 'application/json',
      };

  Future<void> _ensureRenderer() async {
    if (_rendererReady) return;
    await _renderer.initialize();
    if (_disposed) return _renderer.dispose();
    _rendererReady = true;
  }

  Future<List<BrowserTaskInfo>> _fetchTasks(RemoteTunnel tunnel) async {
    try {
      final res = await tunnel.request('GET', '/pa-app/mobile/browser', headers: _authHeaders);
      if (res.status == 200) {
        final j = jsonDecode(res.bodyText) as Map<String, dynamic>;
        final rawTasks = j['tasks'];
        if (rawTasks is List) {
          return [
            for (final map in rawTasks.whereType<Map>())
              if (map case {'taskId': String task, 'sessionId': String session, 'windowId': String window}
                  when task.isNotEmpty && session.isNotEmpty && window.isNotEmpty)
              BrowserTaskInfo(
              taskId: task,
              sessionId: session,
              windowId: window,
              title: (map['title'] ?? '浏览器任务').toString(),
              statusLabel: (map['status'] ?? '运行中').toString(),
              handoffReason: map['handoffReason'] as String?,
              ),
          ];
        }
        if (j['running'] != true) return const [];
        final title = (j['title'] as String?) ?? 'PA 浏览器';
        final paused = j['paused'] == true;
        return [
          BrowserTaskInfo(
            taskId: 'browser-main',
            sessionId: 'browser-main',
            windowId: 'browser-main',
            title: title,
            statusLabel: paused ? '已暂停' : '运行中',
            handoffReason: j['reason'] as String?,
            supportsTakeover: false,
          ),
        ];
      }
    } catch (_) {}
    return const [];
  }

  @override
  Future<void> connect({String? initialTaskId}) async {
    final generation = ++_generation;
    bool active() => !_disposed && generation == _generation;
    await _closePeerOnly();
    if (!active()) return;
    _emit(_current.copyWith(mode: BrowserControlMode.connecting, clearLease: true, clearError: true));
    try {
      await _ensureRenderer();
      if (!active()) return;
      final tunnel = await tunnelProvider();
      if (!active()) return;
      _tunnel = tunnel;
      _tunnelCloseSub = tunnel.onClosed.listen((_) {
        if (active()) _disconnect('远程隧道已断开，写权限已收回');
      });

      final tasks = await _fetchTasks(tunnel);
      if (!active()) return;
      if (tasks.isEmpty) {
        _emit(const BrowserMediaSnapshot(mode: BrowserControlMode.disconnected, error: '主机暂无可观看的浏览器'));
        return;
      }
      final target = initialTaskId == null
          ? tasks.first
          : tasks.where((t) => t.taskId == initialTaskId).firstOrNull;
      if (target == null) {
        _emit(BrowserMediaSnapshot(mode: BrowserControlMode.disconnected, tasks: tasks, error: '主机已结束这个浏览器任务'));
        return;
      }
      _emit(_current.copyWith(tasks: tasks, activeTaskId: target.taskId));

      final iceServers = await tunnel.fetchIceServers();
      if (!active()) return;
      final pc = await createPeerConnection({
        'iceServers': iceServers.isEmpty
            ? [
                {'urls': 'stun:stun.cloudflare.com:3478'}
              ]
            : iceServers.map((s) => s.toWebRtcMap()).toList(),
      });
      if (!active()) return await pc.dispose();
      _pc = pc;

      final sessionId = 'br-${uuidV4()}';
      _sessionId = sessionId;

      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      pc.onTrack = (RTCTrackEvent event) {
        if (!active()) return;
        if (event.track.kind == 'video' && event.streams.isNotEmpty) {
          _renderer.srcObject = event.streams.first;
          _hasVideoStream = true;
          _emit(_current.copyWith(mode: _current.mode == BrowserControlMode.connecting ? BrowserControlMode.watching : _current.mode));
        }
      };

      pc.onIceCandidate = (RTCIceCandidate cand) {
        if (!active()) return;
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
        if (!active()) return;
        switch (state) {
          case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
            if (_current.mode == BrowserControlMode.connecting) {
              _emit(_current.copyWith(mode: BrowserControlMode.watching, clearError: true));
            }
          case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
            _disconnect('画面连接已断开，写权限已自动收回');
          default:
            break;
        }
      };

      final dc = await pc.createDataChannel('browser-input', RTCDataChannelInit());
      if (!active()) return await dc.close();
      _inputDc = dc;
      dc.onDataChannelState = (state) {
        if (active() && state == RTCDataChannelState.RTCDataChannelClosed) {
          _disconnect('输入连接已断开，写权限已收回');
        }
      };
      dc.onMessage = (RTCDataChannelMessage msg) {
        if (!active() || msg.isBinary) return;
        try {
          final parsed = jsonDecode(msg.text) as Map<String, dynamic>;
          if (parsed['ok'] == false && parsed['error'] == 'read-only' && _current.mode == BrowserControlMode.takenOver) {
            _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
          }
        } catch (_) {}
      };

      _iceSub = tunnel.rtcIceCandidates(sessionId).listen((evt) {
        unawaited(pc.addCandidate(RTCIceCandidate(evt.candidate, evt.sdpMid, evt.sdpMLineIndex)));
      });

      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      if (!active()) return;
      final answer = await tunnel.sendRtcOffer(
        sessionId: sessionId,
        kind: 'browser',
        sdp: offer.sdp ?? '',
        taskId: target.taskId,
        windowId: target.windowId,
      );
      await pc.setRemoteDescription(RTCSessionDescription(answer.sdp, 'answer'));
      if (!active()) return;
      _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, clearError: true));
    } catch (_) {
      if (active()) _disconnect('无法连接浏览器画面');
    }
  }

  @override
  Future<void> selectTask(String taskId) async {
    await connect(initialTaskId: taskId);
  }

  Future<void> _postBrowserControl(String action, {String? token}) async {
    final tunnel = _tunnel;
    if (tunnel == null || tunnel.isClosed) return;
    await tunnel.request(
      'POST',
      '/pa-ui/browser/control',
      headers: _authHeaders,
      body: Uint8List.fromList(utf8.encode(jsonEncode({
        'action': action,
        'token': ?token,
      }))),
    );
  }

  @override
  Future<void> pause() async {
    final generation = _generation;
    await _postBrowserControl('pause');
    if (_disposed || generation != _generation) return;
    _emit(_current.copyWith(mode: BrowserControlMode.paused, clearLease: true));
  }

  @override
  Future<void> resume() async {
    final generation = _generation;
    await _postBrowserControl('resume');
    if (_disposed || generation != _generation) return;
    _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
  }

  @override
  Future<BrowserLease?> requestTakeover(String taskId) async {
    final tunnel = _tunnel;
    final task = _current.tasks.where((t) => t.taskId == taskId).firstOrNull;
    if (tunnel == null || tunnel.isClosed || task == null || !task.supportsTakeover) return null;
    final generation = _generation;
    bool active() => !_disposed && generation == _generation && !tunnel.isClosed;
    String? grantedToken;

    _emit(_current.copyWith(mode: BrowserControlMode.requestingTakeover, clearLease: true, clearError: true));
    try {
      // The host returns a token only after its browser has reached the takeover boundary.
      final ctrlRes = await tunnel.request(
        'POST',
        '/pa-ui/browser/control',
        headers: _authHeaders,
        body: Uint8List.fromList(utf8.encode(jsonEncode({'action': 'takeOver'}))),
      );
      if (ctrlRes.status != 200) {
        if (!active()) return null;
        final message = ctrlRes.status == 409 ? '浏览器仍处于接管中，请稍后重试' : '主机未确认接管';
        _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, error: message));
        return null;
      }
      final decoded = jsonDecode(ctrlRes.bodyText) as Map<String, dynamic>;
      final leaseToken = decoded['token'];
      if (decoded['takenOver'] != true || leaseToken is! String || leaseToken.isEmpty) {
        if (!active()) return null;
        _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, error: '主机未确认接管'));
        return null;
      }
      grantedToken = leaseToken;
      if (!active()) {
        unawaited(_release(tunnel, taskId, leaseToken));
        return null;
      }

      // 2. Grant device+task+window write lease inside Go pa-remote sidecar (GT-04).
      final leaseRes = await tunnel.request(
        'POST',
        '/pa-remote/browser/lease',
        headers: _authHeaders,
        body: Uint8List.fromList(utf8.encode(jsonEncode({
          'deviceId': deviceId,
          'taskId': task.taskId,
          'windowId': task.windowId,
          'leaseToken': leaseToken,
        }))),
      );
      if (leaseRes.status != 200 || (jsonDecode(leaseRes.bodyText) as Map)['granted'] != true) {
        unawaited(_release(tunnel, taskId, leaseToken));
        if (!active()) return null;
        _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, error: '接管授权被拒绝'));
        return null;
      }
      if (!active() || _current.activeTaskId != task.taskId ||
          _current.mode != BrowserControlMode.requestingTakeover) {
        unawaited(_release(tunnel, taskId, leaseToken));
        return null;
      }

      final lease = BrowserLease(
        leaseId: leaseToken,
        deviceId: deviceId,
        taskId: task.taskId,
        windowId: task.windowId,
        grantedAt: DateTime.now(),
      );
      _emit(_current.copyWith(mode: BrowserControlMode.takenOver, lease: lease, clearError: true));
      return lease;
    } catch (_) {
      if (grantedToken != null) unawaited(_release(tunnel, taskId, grantedToken));
      if (active()) _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, error: '请求接管失败'));
      return null;
    }
  }

  @override
  Future<void> handBack(String leaseId) async {
    final tunnel = _tunnel;
    final generation = _generation;
    final lease = _current.lease;
    if (lease == null || lease.leaseId != leaseId) return;
    _emit(_current.copyWith(mode: BrowserControlMode.handingBack, clearLease: true));
    if (tunnel != null) await _release(tunnel, lease.taskId, leaseId);
    if (!_disposed && generation == _generation) {
      _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
    }
  }

  Future<void> _release(RemoteTunnel tunnel, String taskId, String leaseId) async {
    if (!tunnel.isClosed) {
      try {
        await tunnel.request(
          'DELETE',
          '/pa-remote/browser/lease',
          headers: _authHeaders,
          body: Uint8List.fromList(utf8.encode(jsonEncode({
            'leaseToken': leaseId,
            'taskId': taskId,
            'reason': 'hand-back',
          }))),
        );
      } catch (_) {}
      try {
        await tunnel.request('POST', '/pa-ui/browser/control', headers: _authHeaders,
          body: utf8.encode(jsonEncode({'action': 'handBack', 'token': leaseId})));
      } catch (_) {}
    }
  }

  double get _remoteWidth => _renderer.videoWidth > 0 ? _renderer.videoWidth.toDouble() : defaultWidth.toDouble();
  double get _remoteHeight => _renderer.videoHeight > 0 ? _renderer.videoHeight.toDouble() : defaultHeight.toDouble();

  @override
  Future<void> sendPointer(String leaseId, BrowserPointerEvent event) async {
    final dc = _inputDc;
    if (dc == null || dc.state != RTCDataChannelState.RTCDataChannelOpen) return;
    if (_current.lease?.leaseId != leaseId) return;
    final kind = switch (event.kind) {
      BrowserPointerKind.tap => 'tap',
      BrowserPointerKind.longPress => 'tap',
      BrowserPointerKind.scroll => 'scroll',
    };
    final payload = jsonEncode({
      'kind': kind,
      'x': event.nx * _remoteWidth,
      'y': event.ny * _remoteHeight,
      if (event.kind == BrowserPointerKind.scroll) 'dx': event.deltaX,
      if (event.kind == BrowserPointerKind.scroll) 'dy': event.deltaY,
    });
    await dc.send(RTCDataChannelMessage(payload));
  }

  @override
  Future<void> sendText(String leaseId, String text) async {
    final dc = _inputDc;
    if (dc == null || dc.state != RTCDataChannelState.RTCDataChannelOpen) return;
    if (_current.lease?.leaseId != leaseId || text.isEmpty) return;
    final payload = jsonEncode({'kind': 'text', 'text': text});
    await dc.send(RTCDataChannelMessage(payload));
  }

  @override
  Widget buildVideoSurface(BuildContext context, BrowserMediaSnapshot snapshot) {
    if (_rendererReady && _hasVideoStream) {
      return RTCVideoView(
        _renderer,
        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
      );
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(color: dark ? const Color(0xFF151824) : const Color(0xFFECEDF7)),
      child: Center(
        child: Text(
          snapshot.mode == BrowserControlMode.disconnected ? '画面已断开' : '等待主机推流 H.264 画面…',
          style: TextStyle(fontSize: 13, color: dark ? const Color(0xFF9C9EB0) : const Color(0xFF6E6F7E)),
        ),
      ),
    );
  }

  void _disconnect(String reason) {
    _generation++;
    final lease = _current.lease;
    _emit(_current.copyWith(mode: BrowserControlMode.disconnected, clearLease: true, error: reason));
    unawaited(_closePeerOnly(lease));
  }

  Future<void> _closePeerOnly([BrowserLease? oldLease]) async {
    final sid = _sessionId;
    final tunnel = _tunnel;
    final lease = oldLease ?? _current.lease;
    final pc = _pc;
    final dc = _inputDc;
    final ice = _iceSub;
    final close = _tunnelCloseSub;
    _tunnel = null;
    _sessionId = null;
    _tunnelCloseSub = null;
    _iceSub = null;
    _inputDc = null;
    _pc = null;
    _hasVideoStream = false;
    if (_rendererReady) _renderer.srcObject = null;
    if (tunnel != null && !tunnel.isClosed) {
      if (lease != null) unawaited(_release(tunnel, lease.taskId, lease.leaseId));
      if (sid != null) tunnel.closeRtcSession(sid);
    }
    await close?.cancel();
    await ice?.cancel();
    try {
      await dc?.close();
      await pc?.close();
    } finally {
      await pc?.dispose();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _closePeerOnly();
    if (_rendererReady) {
      await _renderer.dispose();
      _rendererReady = false;
    }
    await _snapCtrl.close();
  }
}
