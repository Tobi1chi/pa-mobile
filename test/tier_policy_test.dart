import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/notify/tier_policy.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/store/thread_store.dart';

ThreadItem d({DeliverKind kind = DeliverKind.notice, int tier = 2}) {
  final f = DeliverFrame(seq: 1, key: 'k', text: 't', kind: kind, tier: tier, at: '');
  return ThreadItem(id: 'k', ord: 1, type: ItemType.deliver, at: '', data: f.toJson());
}

ThreadItem a({ApprovalState? state}) {
  const f = ApprovalFrame(seq: 1, key: 'a', title: 't', body: 'b', buttons: [], at: '');
  return ThreadItem(id: 'a', ord: 1, type: ItemType.approval, at: '', data: f.toJson(), approvalState: state);
}

NotifyForm decide(ThreadItem i, {bool fg = false, Duration age = Duration.zero, NotifyPrefs prefs = const NotifyPrefs()}) =>
    decideNotification(item: i, foreground: fg, age: age, prefs: prefs);

void main() {
  test('background: tiers map to forms', () {
    expect(decide(d(tier: 0)), NotifyForm.none);
    expect(decide(d(tier: 1)), NotifyForm.none);
    expect(decide(d(tier: 2)), NotifyForm.silent);
    expect(decide(d(tier: 3)), NotifyForm.ring);
    expect(decide(d(tier: 4)), NotifyForm.call);
    expect(decide(a()), NotifyForm.ring, reason: 'approvals are tier 3');
    expect(decide(a(state: ApprovalState.approved)), NotifyForm.none);
  });

  test('replies: nothing in front, tier 2 behind', () {
    expect(decide(d(kind: DeliverKind.reply, tier: 2), fg: true), NotifyForm.none);
    expect(decide(d(kind: DeliverKind.reply, tier: 3), fg: false), NotifyForm.silent);
  });

  test('foreground: no system notifications, tier 4 opens the call screen', () {
    expect(decide(d(tier: 2), fg: true), NotifyForm.none);
    expect(decide(d(tier: 3), fg: true), NotifyForm.none);
    expect(decide(a(), fg: true), NotifyForm.none);
    expect(decide(d(tier: 4), fg: true), NotifyForm.callInApp);
  });

  test('stale frames are downgraded or dropped', () {
    expect(decide(d(tier: 4), age: const Duration(minutes: 10)), NotifyForm.ring);
    expect(decide(d(tier: 4), fg: true, age: const Duration(minutes: 10)), NotifyForm.none);
    expect(decide(d(tier: 3), age: const Duration(hours: 2)), NotifyForm.none);
  });

  test('local preferences', () {
    const noCall = NotifyPrefs(call: false);
    expect(decide(d(tier: 4), prefs: noCall), NotifyForm.ring);
    expect(decide(d(tier: 4), fg: true, prefs: noCall), NotifyForm.none);
    expect(decide(d(tier: 3), prefs: const NotifyPrefs(ring: false)), NotifyForm.silent);
    expect(decide(d(tier: 2), prefs: const NotifyPrefs(silent: false)), NotifyForm.none);
  });

  test('plainText strips markdown', () {
    expect(plainText('**早**，看 [这里](https://example.com) `x`\n\n\n下一行'), '早，看 这里 x\n下一行');
  });
}
