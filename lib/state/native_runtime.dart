import 'dart:async';

import 'package:flutter/services.dart';

import '../net/connection.dart';
import '../net/noise_ik.dart';
import '../net/remote_transport.dart';
import '../protocol/frames.dart';
import 'credentials.dart';

/// One UI subscription. Native code owns the authenticated socket, cursor and
/// durable writes even when there is no Flutter engine.
class NativeRuntime {
  static const _channel = MethodChannel('dev.paopen.pa_mobile/runtime');
  final _incoming = StreamController<String>.broadcast();
  String? _scope;
  Future<void> _frames = Future.value();

  Future<void> bind({
    required Pairing pairing,
    required X25519Keypair keys,
    required String scope,
    required String dbPath,
    required bool foreground,
    required void Function(ConnSnapshot state, String? path) onState,
    required Future<void> Function(Frame frame, bool isNew) onFrame,
    required Future<void> Function() onCallHandled,
  }) async {
    _scope = scope;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'event') return;
      final e = call.arguments as Map;
      if (e['scope'] != scope || _scope != scope) return;
      switch (e['kind']) {
        case 'state':
          onState(_state(e), e['path'] as String?);
        case 'frame':
          final frame = Frame.decode(e['data'] as String);
          final job = _frames.then((_) async {
            if (_scope == scope) await onFrame(frame, e['isNew'] == true);
          });
          _frames = job.catchError((Object _) {});
          await job;
        case 'filesChanged':
        case 'callHandled':
          await onCallHandled();
        case 'envelope':
          _incoming.add(e['data'] as String);
      }
    });
    await _invoke('bind', {
      'dbPath': dbPath,
      'device': pairing.device.toJson(),
      'token': pairing.token,
      'remote': pairing.remote!.toJson(),
      'privateKey': encodeBase64UrlUnpadded(keys.privateKey),
      'publicKey': encodeBase64UrlUnpadded(keys.publicKey),
      'foreground': foreground,
    });
  }

  static ConnSnapshot _state(Map e) => ConnSnapshot(
        phase: ConnPhase.values.byName(e['phase'] as String),
        stopReason: e['stopReason'] == null ? null : StopReason.values.byName(e['stopReason'] as String),
        lastError: e['lastError'] as String?,
        attempt: e['attempt'] as int? ?? 0,
        retryAt: e['retryAt'] == null ? null : DateTime.fromMillisecondsSinceEpoch(e['retryAt'] as int),
        rtt: e['rttMs'] == null ? null : Duration(milliseconds: e['rttMs'] as int),
      );

  RemoteTunnel tunnel(String path) {
    final scope = _scope;
    return RemoteTunnel.native(
      transportPath: path,
      send: (data) async {
        if (_scope != scope || scope == null) throw StateError('配对已变更');
        await _invoke('envelope', {'data': data});
      },
      incoming: _incoming.stream,
    );
  }

  Future<void> _invoke(String method, [Map<String, Object?> args = const {}]) =>
      _channel.invokeMethod<void>(method, {'scope': _scope, ...args});

  Future<Map> hubStatus({bool diagnose = false}) async => await _channel.invokeMapMethod('hubStatus', {'scope': _scope, 'diagnose': diagnose}) ?? {};
  Future<Object?> transfer(String method, [Map<String, Object?> args = const {}]) =>
      _channel.invokeMethod(method, {'scope': _scope, ...args});

  Future<void> refreshEdge() => _invoke('refreshEdge');
  Future<void> retry() => _invoke('retry');
  Future<void> visibility(bool foreground) => _invoke('visibility', {'foreground': foreground});
  Future<void> enqueue(ClientFrame frame, [Map<String,String> local = const {}]) =>
      _invoke('enqueue', {'frame': frame.encode(), 'local': local});
  Future<void> dismiss(String key) => _invoke('dismiss', {'key': key});

  Future<void> handoff() => _channel.invokeMethod<void>(
      'handoff', const {});

  Future<void> unbind() async {
    _scope = null;
    _channel.setMethodCallHandler(null);
    await _channel.invokeMethod<void>('unbind', const {});
    await _frames;
  }

  void dispose() {
    _scope = null;
    _channel.setMethodCallHandler(null);
    _incoming.close();
  }
}
