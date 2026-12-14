import 'dart:async';

import 'package:flutter/services.dart';

import '../net/host_api.dart';

typedef EdgeMap = Map<String, dynamic>;

/// Owns just one in-flight exchange. Native storage survives process loss,
/// so a lost response leaves reports pending and a command can be replayed.
class EdgeSync {
  EdgeSync(this._post, {this.nativeRefresh}) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'dirty') request();
    });
  }

  static const _channel = MethodChannel('dev.paopen.pa_mobile/edge');
  final Future<EdgeMap> Function(EdgeMap batch) _post;
  final void Function()? nativeRefresh;
  Timer? _timer;
  String? _scope;
  bool _online = false;
  bool _busy = false;
  bool _dirty = false;
  bool _refresh = true;
  int _retry = 0;
  int _quickPolls = 0;
  int _epoch = 0;
  String? error;

  Future<void> bind(String? scope) async {
    _epoch++;
    _timer?.cancel();
    _scope = null;
    _online = false;
    _quickPolls = 0;
    _retry = 0;
    _dirty = false;
    error = null;
    final epoch = _epoch;
    try {
      await _channel.invokeMethod<void>('bind', {'scope': scope});
      if (_epoch == epoch) _scope = scope;
    } on MissingPluginException {
      error = '此版本未安装感知组件';
    } on PlatformException {
      error = '手机感知组件启动失败';
    }
  }

  void connection(bool online) {
    if (_online == online) return;
    _online = online;
    _dirty = false;
    _epoch++;
    _timer?.cancel();
    if (online) {
      _retry = 0;
      request(refresh: true);
    }
  }

  void request({bool refresh = false}) {
    if (nativeRefresh != null) {
      if (refresh) nativeRefresh!();
      return;
    }
    if (!_online || _scope == null) return;
    _refresh |= refresh;
    if (_dirty && _timer?.isActive == true) return;
    _dirty = true;
    if (_busy || (_retry != 0 && _timer?.isActive == true)) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 180), _exchange);
  }

  Future<void> _exchange() async {
    final scope = _scope;
    if (!_online || scope == null || _busy) return;
    final epoch = _epoch;
    _busy = true;
    _dirty = false;
    final refresh = _refresh;
    _refresh = false;
    Duration? next;
    try {
      final raw = await _channel.invokeMethod<Object?>('batch', {'scope': scope, 'refresh': refresh});
      if (epoch != _epoch || raw == null) return;
      final response = await _post(_stringKeys(raw) as EdgeMap);
      if (epoch != _epoch) return;
      final more = await _channel.invokeMethod<bool>('accept', {'scope': scope, 'response': response});
      if (epoch != _epoch) return;
      _retry = 0;
      error = null;
      // Keep the idle interval within the host's 24 s command wait. Reports
      // and receipts have their own immediate path, independent of chat.
      if ((response['commands'] as List?)?.isNotEmpty == true) _quickPolls = 3;
      if (more == true) {
        next = const Duration(milliseconds: 350);
      } else if (_quickPolls > 0) {
        _quickPolls--;
        next = const Duration(seconds: 3);
      } else {
        next = const Duration(seconds: 18);
      }
    } on Exception catch (e) {
      if (epoch != _epoch) return;
      _refresh = true;
      error = e is HostApiException && e.status == 404 ? '主机尚未支持感知同步' : '同步失败，稍后自动重试';
      next = Duration(seconds: 2 << _retry);
      if (_retry < 5) _retry++;
    } finally {
      _busy = false;
      if (_online && _scope != null) {
        if (_dirty && _retry == 0) {
          _dirty = false;
          request();
        } else if (epoch == _epoch && next != null) {
          _timer = Timer(next, _exchange);
        }
      }
    }
  }

  // StandardMethodCodec returns nested Map<Object?, Object?>. The protocol
  // accepts only JSON values with string keys.
  static Object? _stringKeys(Object? value) => switch (value) {
    Map m => {for (final e in m.entries) e.key as String: _stringKeys(e.value)},
    List l => l.map(_stringKeys).toList(),
    _ => value,
  };

  Future<EdgeMap> status() async => _stringKeys(await _channel.invokeMethod<Object?>('status')) as EdgeMap;

  Future<void> grant(String id, bool enabled) async {
    await _channel.invokeMethod<void>('grant', {'id': id, 'enabled': enabled});
    request(refresh: true);
  }

  Future<Object?> command(EdgeMap request) async =>
      _stringKeys(await _channel.invokeMethod<Object?>('command', request));

  void dispose() {
    _epoch++;
    _online = false;
    _timer?.cancel();
    _channel.setMethodCallHandler(null);
  }
}
