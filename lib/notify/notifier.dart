// Local notifications by tier, while the app process is alive
// (flutter_local_notifications). No FCM and no background service in v1.

import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart' show Color;

import '../protocol/frames.dart';
import '../store/thread_store.dart';
import 'tier_policy.dart';

/// What the user did with a notification.
class NotificationTap {
  const NotificationTap({required this.key, this.buttonId, this.isApproval = false, this.isCall = false});
  final String key;

  /// Set when an action button was pressed.
  final String? buttonId;
  final bool isApproval;
  final bool isCall;
}

abstract class Notifier {
  Future<void> init(void Function(NotificationTap tap) onTap);

  /// The tap that launched the app, if any.
  Future<NotificationTap?> launchTap();
  Future<void> show(ThreadItem item, NotifyForm form, {required String agentName, String? avatarPath});
  Future<void> cancel(String key);
  Future<void> cancelAll();
  Future<bool> requestPermission();
  Future<bool> requestFullScreenPermission();
  Future<bool> enabled();
}

class NoopNotifier implements Notifier {
  final List<(ThreadItem, NotifyForm)> shown = [];
  @override
  Future<void> cancel(String key) async {}
  @override
  Future<void> cancelAll() async {}
  @override
  Future<void> init(void Function(NotificationTap tap) onTap) async {}
  @override
  Future<NotificationTap?> launchTap() async => null;
  @override
  Future<void> show(ThreadItem item, NotifyForm form, {required String agentName, String? avatarPath}) async =>
      shown.add((item, form));
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<bool> requestFullScreenPermission() async => true;
  @override
  Future<bool> enabled() async => true;
}

/// Notification id for a key (stable, positive 31-bit).
int notificationIdFor(String key) {
  var h = 0x811c9dc5;
  for (final c in key.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0x7fffffff;
  }
  return h;
}

class LocalNotifier implements Notifier {
  final FlutterLocalNotificationsPlugin _p = FlutterLocalNotificationsPlugin();
  Map<String, String?> sound = const {};

  static const _silent = AndroidNotificationChannel(
    'pa_silent',
    '通知',
    description: '她要你知道，今天内看就行（2 档，静默）',
    importance: Importance.low,
    playSound: false,
    enableVibration: false,
  );
  static const _ring = AndroidNotificationChannel(
    'pa_ring',
    '提醒',
    description: '要你拍板的事，带按钮（3 档，响铃）',
    importance: Importance.high,
  );
  static const _call = AndroidNotificationChannel(
    'pa_call',
    '紧急',
    description: '几分钟内只有你能定的事（4 档，全屏）',
    importance: Importance.max,
  );

  static const _accent = Color(0xFF4655D4);

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<void> init(void Function(NotificationTap tap) onTap) async {
    await _p.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        final t = _decode(r.payload, r.actionId);
        if (t != null) onTap(t);
      },
    );
    final a = _android;
    if (a != null) {
      await a.createNotificationChannel(_silent);
      await a.createNotificationChannel(_ring);
      await a.createNotificationChannel(_call);
    }
  }

  NotificationTap? _decode(String? payload, String? actionId) {
    if (payload == null) return null;
    try {
      final j = jsonDecode(payload) as Map<String, dynamic>;
      final btn = actionId != null && actionId.startsWith('btn:') ? actionId.substring(4) : null;
      return NotificationTap(
        key: j['key'] as String,
        buttonId: btn,
        isApproval: j['approval'] == true,
        isCall: j['call'] == true && actionId == null,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<NotificationTap?> launchTap() async {
    final d = await _p.getNotificationAppLaunchDetails();
    if (d == null || !d.didNotificationLaunchApp) return null;
    final r = d.notificationResponse;
    return r == null ? null : _decode(r.payload, r.actionId);
  }

  @override
  Future<void> show(ThreadItem item, NotifyForm form, {required String agentName, String? avatarPath}) async {
    if (form == NotifyForm.none || form == NotifyForm.callInApp) return;
    final isApproval = item.type == ItemType.approval;
    final String title;
    final String body;
    final List<FrameButton> buttons;
    if (isApproval) {
      final a = item.approval;
      title = a.title.isEmpty ? '$agentName 等你' : a.title;
      body = plainText(a.body);
      buttons = a.buttons;
    } else {
      final d = item.deliver;
      final text = plainText(d.text);
      final firstLine = text.split('\n').first;
      // Tier 3/4: first line as title, like the lock-screen design.
      if (form != NotifyForm.silent && text.contains('\n')) {
        title = firstLine;
        body = text.substring(firstLine.length).trim();
      } else {
        title = agentName;
        body = text;
      }
      buttons = d.buttons;
    }

    final actions = <AndroidNotificationAction>[];
    if (form != NotifyForm.silent) {
      for (final b in buttons.take(isApproval ? 2 : 3)) {
        // showsUserInterface: the action runs in the app's main isolate (no
        // background isolate in v1); Android asks to unlock first.
        actions.add(AndroidNotificationAction('btn:${b.id}', b.label, showsUserInterface: true));
      }
      if (isApproval) actions.add(const AndroidNotificationAction('open', '看全文', showsUserInterface: true));
    }

    final channel = switch (form) {
      NotifyForm.silent => _silent,
      NotifyForm.ring => _ring,
      _ => _call,
    };
    final gentle = form == NotifyForm.call && !isApproval && item.deliver.callTone == 'gentle';
    final soundGroup = gentle ? 'gentle' : form == NotifyForm.call ? '4' : form == NotifyForm.ring ? '3' : '2';
    final tone = sound[soundGroup] ?? const {'4': 'alarm', 'gentle': 'chime', '3': 'bell', '2': 'silent'}[soundGroup]!;
    final vibrate = sound['vibrate'] != 'false' && form != NotifyForm.silent;
    final audible = tone != 'silent';
    final details = AndroidNotificationDetails(
      '${channel.id}_${soundGroup}_${tone}_${vibrate ? 'v' : 'n'}',
      gentle ? '主动来点' : channel.name,
      channelDescription: channel.description,
      importance: channel.importance,
      priority: switch (form) {
        NotifyForm.silent => Priority.low,
        NotifyForm.ring => Priority.high,
        _ => Priority.max,
      },
      silent: !audible && !vibrate,
      playSound: audible,
      sound: audible ? RawResourceAndroidNotificationSound('pa_$tone') : null,
      enableVibration: vibrate,
      color: _accent,
      largeIcon: avatarPath != null ? FilePathAndroidBitmap(avatarPath) : null,
      styleInformation: BigTextStyleInformation(body),
      subText: isApproval ? '等你' : null,
      category: form == NotifyForm.call
          ? AndroidNotificationCategory.call
          : (isApproval ? AndroidNotificationCategory.reminder : AndroidNotificationCategory.message),
      fullScreenIntent: form == NotifyForm.call,
      ongoing: form == NotifyForm.call,
      timeoutAfter: form == NotifyForm.call ? 60 * 1000 : null,
      visibility: NotificationVisibility.private,
      actions: actions,
    );
    await _p.show(
      id: notificationIdFor(item.id),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(android: details),
      payload: jsonEncode({'key': item.id, 'approval': isApproval, 'call': form == NotifyForm.call}),
    );
  }

  @override
  Future<void> cancel(String key) => _p.cancel(id: notificationIdFor(key));

  @override
  Future<void> cancelAll() => _p.cancelAll();

  @override
  Future<bool> requestPermission() async => await _android?.requestNotificationsPermission() ?? true;

  @override
  Future<bool> requestFullScreenPermission() async => await _android?.requestFullScreenIntentPermission() ?? true;

  @override
  Future<bool> enabled() async => await _android?.areNotificationsEnabled() ?? true;
}
