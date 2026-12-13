// Which local notification a stored frame gets (docs/ux/journeys.md tiers,
// docs/protocol.md "tier" rules). Pure function, unit-tested.

import 'package:clock/clock.dart';

import '../protocol/frames.dart';
import '../store/thread_store.dart';

enum NotifyForm {
  none,

  /// Tier 2: silent notification.
  silent,

  /// Tier 3: ringing notification with action buttons.
  ring,

  /// Tier 4: full-screen incoming-call notification.
  call,

  /// Tier 4 while the app is in front: open the call screen directly.
  callInApp,
}

class NotifyPrefs {
  const NotifyPrefs({this.silent = true, this.ring = true, this.call = true});
  final bool silent;
  final bool ring;

  /// Off: tier 4 falls back to a ringing notification.
  final bool call;

  Map<String, dynamic> toJson() => {'silent': silent, 'ring': ring, 'call': call};
  factory NotifyPrefs.fromJson(Map<String, dynamic> j) =>
      NotifyPrefs(silent: j['silent'] != false, ring: j['ring'] != false, call: j['call'] != false);

  NotifyPrefs copyWith({bool? silent, bool? ring, bool? call}) =>
      NotifyPrefs(silent: silent ?? this.silent, ring: ring ?? this.ring, call: call ?? this.call);
}

/// [age] is how old the frame's `at` is. Only call this for frames seen for
/// the first time — replays of known keys never notify.
NotifyForm decideNotification({
  required ThreadItem item,
  required bool foreground,
  required Duration age,
  NotifyPrefs prefs = const NotifyPrefs(),
}) {
  int tier;
  switch (item.type) {
    case ItemType.outgoing:
      return NotifyForm.none;
    case ItemType.approval:
      if (!item.isPendingApproval) return NotifyForm.none;
      final expiry = DateTime.tryParse(item.approval.expiresAt ?? '');
      if (expiry != null && !clock.now().isBefore(expiry)) return NotifyForm.none;
      tier = 3;
    case ItemType.deliver:
      final d = item.deliver;
      // Replies are never a system notification in front; in the background
      // they count as tier 2.
      tier = d.kind == DeliverKind.reply ? 2 : d.tier;
  }

  if (tier <= 1) return NotifyForm.none;

  // Stale frames (e.g. after a long time offline) don't ring or call.
  if (age > const Duration(hours: 1)) return NotifyForm.none;
  if (tier == 4 && age > const Duration(minutes: 5)) tier = 3;

  if (foreground) {
    return tier == 4 && prefs.call ? NotifyForm.callInApp : NotifyForm.none;
  }

  if (tier == 4) {
    if (prefs.call) return NotifyForm.call;
    tier = 3;
  }
  if (tier == 3) return prefs.ring ? NotifyForm.ring : (prefs.silent ? NotifyForm.silent : NotifyForm.none);
  return prefs.silent ? NotifyForm.silent : NotifyForm.none;
}

/// Strips the most common markdown so notification text reads cleanly.
String plainText(String md) => md
    .replaceAllMapped(RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!)
    .replaceAll(RegExp(r'[*_`>#]+'), '')
    .replaceAll(RegExp(r'\n{2,}'), '\n')
    .trim();
