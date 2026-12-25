import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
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
  static const _browser = MethodChannel('dev.paopen.pa_mobile/browser');
  int? _texture;
  Timer? _timeout;
  bool _rendered = false;
  late double _remoteWidth;
  late double _remoteHeight;
  bool _disposed = false;
  int _generation = 0;

  RemoteTunnel? _tunnel;
  StreamSubscription<Map<String,dynamic>>? _mediaSub;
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

      final sessionId = 'br-${uuidV4()}';
      _sessionId = sessionId;
      void show() {
        if (!active() || !_rendered || _texture == null) return;
        _timeout?.cancel();
        _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true, clearError: true));
      }
      _browser.setMethodCallHandler((call) async {
        if (!active() || call.arguments != sessionId) return;
        if (call.method == 'rendered') {
          _rendered = true;
          show();
        } else if (call.method == 'failed') {
          _disconnect('浏览器视频解码或传输中断');
        }
      });
      _timeout = Timer(const Duration(seconds: 20), () {
        if (active()) _disconnect('等待主机画面超时');
      });
      _mediaSub = tunnel.media.listen((message) async {
        if (!active() || message['sessionId'] != sessionId) return;
        switch (message['t']) {
          case 'media.close':
            _disconnect('浏览器画面已断开');
          case 'media.denied':
            final lease = _current.lease;
            if (lease != null) unawaited(_release(tunnel, lease.taskId, lease.leaseId));
            _emit(_current.copyWith(mode: BrowserControlMode.watching, clearLease: true));
          case 'media.opened':
            final size = jsonDecode(message['data'] as String) as Map;
            final width = (size['width'] as int) > 0 ? size['width'] as int : defaultWidth;
            final height = (size['height'] as int) > 0 ? size['height'] as int : defaultHeight;
            _remoteWidth = width.toDouble();
            _remoteHeight = height.toDouble();
            _emit(_current.copyWith(videoAspectRatio: width / height, fps: size['fps'] as int?));
            try {
              final texture = await _browser.invokeMethod<int>('open', {'id': sessionId, 'width': width, 'height': height});
              if (!active()) return;
              _texture = texture;
              show();
            } on PlatformException {
              if (active()) _disconnect('无法启动浏览器画面');
            }
        }
      });
      tunnel.sendMedia({'t':'media.open','sessionId':sessionId,'kind':'browser','taskId':target.taskId,'windowId':target.windowId});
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
    if (!_rendered || _texture == null || _current.activeTaskId != taskId || tunnel == null || tunnel.isClosed || task == null || !task.supportsTakeover) return null;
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

  void _input(String leaseId, String payload) {
    if (!_rendered || _current.lease?.leaseId != leaseId || _tunnel?.isClosed != false) return;
    _tunnel!.sendMedia({'t':'media.input', 'sessionId':_sessionId, 'leaseToken':leaseId,'data':payload});
  }

  @override
  Future<void> sendPointer(String leaseId, BrowserPointerEvent event) async {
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
      if (event.kind == BrowserPointerKind.scroll) 'dx': event.deltaX * _remoteWidth,
      if (event.kind == BrowserPointerKind.scroll) 'dy': event.deltaY * _remoteHeight,
    });
    _input(leaseId, payload);
  }

  @override
  Future<void> sendText(String leaseId, String text) async {
    if (_current.lease?.leaseId != leaseId || text.isEmpty) return;
    final payload = jsonEncode({'kind': 'text', 'text': text});
    _input(leaseId, payload);
  }

  @override
  Future<void> sendKey(String leaseId, BrowserKey key) async =>
      _input(leaseId, jsonEncode({'kind': 'key', 'key': key.key}));

  @override
  Widget buildVideoSurface(BuildContext context, BrowserMediaSnapshot snapshot) {
    if (_texture case final texture?) {
      return Center(child: AspectRatio(aspectRatio: _remoteWidth / _remoteHeight, child: Texture(textureId: texture)));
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
    final media = _mediaSub;
    final close = _tunnelCloseSub;
    _tunnel = null;
    _sessionId = null;
    _mediaSub = null;
    _tunnelCloseSub = null;
    _texture = null;
    _rendered = false;
    _timeout?.cancel();
    if (sid != null) {
      _browser.setMethodCallHandler(null);
      unawaited(_browser.invokeMethod<void>('close', {'id':sid}));
    }
    if (tunnel != null && !tunnel.isClosed) {
      if (lease != null) unawaited(_release(tunnel, lease.taskId, lease.leaseId));
      if (sid != null) tunnel.sendMedia({'t':'media.close','sessionId':sid});
    }
    await close?.cancel();
    await media?.cancel();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _closePeerOnly();
    await _snapCtrl.close();
  }
}
