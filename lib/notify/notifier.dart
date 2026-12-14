// Business notifications delivered by the paired control connection.

import 'dart:convert';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart' show Color;

import '../protocol/frames.dart';
import '../store/thread_store.dart';
import 'android_sync.dart';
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
  LocalNotifier({this.androidSync});

  final AndroidSync? androidSync;
  final FlutterLocalNotificationsPlugin _p = FlutterLocalNotificationsPlugin();
  String? _guard;
  Map<String, String?> sound = const {};
  Map<String, String?> packSound = const {};
  static const _runtime = MethodChannel('dev.paopen.pa_mobile/runtime');

  static const _silent = AndroidNotificationChannel(
    'pa_silent',
    '通知',
    description: '她要你知道，今天内看就行',
    importance: Importance.low,
    playSound: false,
    enableVibration: false,
  );
  static const _ring = AndroidNotificationChannel(
    'pa_ring',
    '提醒',
    description: '要你拍板的事，带「同意」「不同意」按钮',
    importance: Importance.high,
  );
  static const _call = AndroidNotificationChannel(
    'pa_call',
    '紧急',
    description: '几分钟内只有你能定的事，直接亮屏来电',
    importance: Importance.max,
  );

  static const _accent = Color(0xFF4655D4);

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  @override
  Future<void> init(void Function(NotificationTap tap) onTap) async {
    _guard = await androidSync?.notificationGuard();
    await _p.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_pa_notification'),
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
      if (_guard != null && j['guard'] != _guard) return null;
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
    final expires = DateTime.tryParse(
      (isApproval ? item.approval.expiresAt : item.deliver.callExpiresAt) ?? '',
    );
    final now = DateTime.now();
    final remaining = expires?.difference(now);
    if (remaining != null && remaining <= Duration.zero) return;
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
        actions.add(AndroidNotificationAction(
          'btn:${b.id}', b.label, showsUserInterface: true, cancelNotification: !isApproval,
        ));
      }
      if (isApproval) {
        actions.add(const AndroidNotificationAction(
          'open', '看全文', showsUserInterface: true, cancelNotification: false,
        ));
      }
    }

    final channel = switch (form) {
      NotifyForm.silent => _silent,
      NotifyForm.ring => _ring,
      _ => _call,
    };
    final gentle = form == NotifyForm.call && !isApproval && item.deliver.callTone != 'urgent';
    final soundGroup = gentle ? 'gentle' : form == NotifyForm.call ? '4' : form == NotifyForm.ring ? '3' : '2';
    final choice = form == NotifyForm.silent ? 'silent' : sound[soundGroup];
    final followsPack = choice == null || choice == 'pack';
    final path = packSound[soundGroup];
    String? packed;
    if (followsPack && path != null) {
      try {
        packed = await _runtime.invokeMethod<String>('packSound', {'group': soundGroup, 'path': path});
      } on PlatformException {
        // An inaccessible sound must not prevent delivering the notification.
      }
    }
    final tone = !followsPack ? choice : packed != null ? 'pack'
        : const {'4': 'alarm', 'gentle': 'chime', '3': 'bell'}[soundGroup]!;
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
      sound: !audible ? null : packed == null
          ? RawResourceAndroidNotificationSound('pa_$tone') : UriAndroidNotificationSound(packed),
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
      timeoutAfter: remaining?.inMilliseconds ?? (form == NotifyForm.call ? 60000 : null),
      visibility: NotificationVisibility.private,
      actions: actions,
    );
    await _p.show(
      id: notificationIdFor(item.id),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: details,
        iOS: DarwinNotificationDetails(
          presentSound: audible,
          sound: audible ? packed ?? 'pa_$tone.wav' : null,
        ),
      ),
      payload: jsonEncode({
        'key': item.id,
        'approval': isApproval,
        'call': form == NotifyForm.call,
        if (form == NotifyForm.call) 'until': (expires ?? now.add(const Duration(minutes: 1))).millisecondsSinceEpoch,
        if (_guard != null) 'guard': _guard,
      }),
    );
  }

  @override
  Future<void> cancel(String key) => _p.cancel(id: notificationIdFor(key));

  @override
  Future<void> cancelAll() async {
    if (androidSync == null) {
      await _p.cancelAll();
      return;
    }
    for (final notice in await _p.getActiveNotifications()) {
      final id = notice.id;
      if (id != null && id != AndroidSync.notificationId) {
        await _p.cancel(id: id);
      }
    }
  }

  @override
  Future<bool> requestPermission() async => await _android?.requestNotificationsPermission() ?? true;

  @override
  Future<bool> requestFullScreenPermission() async => await _android?.requestFullScreenIntentPermission() ?? true;

  @override
  Future<bool> enabled() async => await _android?.areNotificationsEnabled() ?? true;
}
