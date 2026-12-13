import 'package:flutter/services.dart';

import '../net/connection.dart';

class AndroidSync {
  static const _channel = MethodChannel('dev.paopen.pa_mobile/sync');
  static const _settings = MethodChannel('dev.paopen.pa_mobile/settings');
  static const notificationId = -1;

  void init({
    required void Function() activityReady,
    required void Function() activityDetached,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'activityReady':
          activityReady();
        case 'activityDetached':
          activityDetached();
      }
    });
  }

  Future<void> connection(String? host, ConnPhase phase) => _channel
      .invokeMethod<void>('connection', {'host': host, 'phase': phase.name});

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

  Future<void> openBatterySettings() => _settings.invokeMethod<void>('battery');
}
