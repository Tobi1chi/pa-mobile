import 'package:flutter/services.dart';

import '../net/connection.dart';

class AndroidSync {
  static const _channel = MethodChannel('dev.paopen.pa_mobile/sync');
  static const _settings = MethodChannel('dev.paopen.pa_mobile/settings');
  static const notificationId = -1;

  void init({
    required void Function() activityReady,
    required void Function() activityDetached,
    required void Function(bool available) networkChanged,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'activityReady':
          activityReady();
        case 'activityDetached':
          activityDetached();
        case 'networkChanged':
          networkChanged(call.arguments as bool);
      }
    });
  }

  Future<void> connection(String? host, ConnPhase phase, {bool offline = false}) => _channel
      .invokeMethod<void>('connection', {'host': host, 'phase': phase.name, 'offline': offline});

  Future<Map<String, dynamic>?> clientVersion() =>
      _channel.invokeMapMethod<String, dynamic>('clientVersion');

  Future<String?> notificationGuard() =>
      _channel.invokeMethod<String>('notificationGuard');

  Future<void> consumeNotification() =>
      _channel.invokeMethod<void>('consumeNotification');

  Future<void> revealCallWindow() =>
      _channel.invokeMethod<void>('revealCallWindow');

  Future<void> clearCallWindow() =>
      _channel.invokeMethod<void>('clearCallWindow');

  Future<void> clearSignals() => _channel.invokeMethod<void>('clearSignals');

  Future<bool> batteryExempt() async =>
      await _channel.invokeMethod<bool>('batteryExempt') ?? false;

  /// Null before Android 14, where installing the app already allows it.
  Future<bool?> fullScreenAllowed() =>
      _settings.invokeMethod<bool>('fullScreenAllowed');

  Future<void> openBatterySettings() => _settings.invokeMethod<void>('battery');
}
