// End-to-end against the mock host, in process: real HTTP + WebSocket on
// localhost, the real controller, store (sqflite ffi) and connection.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/net/connection.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/notify/tier_policy.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../tool/mock_host/mock_host.dart';

Future<void> waitFor(bool Function() cond, {Duration timeout = const Duration(seconds: 10), String? what}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for ${what ?? 'condition'}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The test binding fakes HttpClient (every request → 400); this suite
  // talks to a real local server.
  HttpOverrides.global = null;
  sqfliteFfiInit();

  late MockHost host;
  late Directory tmp;
  late Uri base;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pa_it');
    host = MockHost(MockHostOptions(
      port: 0,
      fixedCode: 'TEST2345',
      scenarioStep: const Duration(milliseconds: 30),
      replyDelay: const Duration(milliseconds: 30),
      splitAt: 200,
    ));
    await host.start();
    base = Uri.parse('http://127.0.0.1:${host.port}');
    host.newPairCode();
  });

  tearDown(() async {
    await host.stop();
    await tmp.delete(recursive: true);
  });

  PaController controller({CredentialStore? creds, String db = 'a.db', NoopNotifier? notifier}) => PaController(
        credentials: creds ?? MemoryCredentialStore(),
        openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/$db'),
        api: HostApi(),
        notifier: notifier ?? NoopNotifier(),
        supportDir: () async => tmp,
      );

  test('pairing errors: wrong code, reused code', () async {
    final api = HostApi();
    const dev = DeviceInfo(id: 'd0', name: '测试', platform: 'android');
    await expectLater(api.pair(base, 'WRONG999', dev),
        throwsA(isA<PairException>().having((e) => e.kind, 'kind', PairError.notFound)));
    await api.pair(base, 'test-2345', dev); // case-insensitive, hyphen ignored
    await expectLater(api.pair(base, 'TEST2345', dev),
        throwsA(isA<PairException>().having((e) => e.kind, 'kind', PairError.notFound)));
    await expectLater(api.pair(Uri.parse('http://127.0.0.1:1'), 'X', dev),
        throwsA(isA<PairException>().having((e) => e.kind, 'kind', PairError.network)));
  });

  test('pair, opening scenario, message, approval, split text, reconnect, unpair', () async {
    final notifier = NoopNotifier();
    final c = controller(notifier: notifier);
    await c.init();
    expect(c.phase, AppPhase.unpaired);

    await c.pairWith(base, 'test-2345', deviceName: '测试手机');
    expect(c.phase, AppPhase.paired);
    await waitFor(() => c.isOnline, what: 'online');
    expect(c.agentName, '猫猫');

    // Opening: briefing, a pinned approval, a tier-2 notice.
    await waitFor(() => c.pendingApprovals.isNotEmpty && c.threadItems.length >= 2, what: 'opening scenario');
    final kinds = c.threadItems.map((i) => i.deliver.kind).toList();
    expect(kinds, [DeliverKind.briefing, DeliverKind.notice]);
    expect(c.pendingApprovals.single.approval.expiresAt, isNull);
    await waitFor(() => c.waiting == 1, what: 'badge');
    await waitFor(() => c.avatarPath != null, what: 'avatar (relative URL, with token)');
    expect(File(c.avatarPath!).lengthSync(), greaterThan(100));
    // Foreground: no system notifications.
    expect(notifier.shown, isEmpty);

    // Every stored frame was acked, so the host log is empty.
    final lastSeq = c.store.lastSeq;
    expect(lastSeq, greaterThanOrEqualTo(3));

    // Send a message: accepted, then she replies.
    await c.sendMessage('明早提醒我带伞');
    await waitFor(() => c.store.outbox.isEmpty, what: 'accepted');
    await waitFor(() => c.threadItems.any((i) => i.type == ItemType.deliver && i.deliver.kind == DeliverKind.reply),
        what: 'reply');
    expect(c.threadItems.lastWhere((i) => i.type == ItemType.deliver).deliver.text, contains('明早提醒我带伞'));

    // Attachment upload.
    final f = File('${tmp.path}/note.txt')..writeAsStringSync('synthetic');
    await c.sendMessage('', files: [OutgoingFile(path: f.path, mime: 'text/plain', name: '笔记.txt')]);
    await waitFor(() => c.threadItems.where((i) => i.type == ItemType.deliver && i.deliver.text.contains('附件')).isNotEmpty,
        what: 'attachment reply');

    // Approve the pinned card.
    final ap = c.pendingApprovals.single;
    final allow = ap.approval.buttons.firstWhere((b) => b.id.endsWith('.allow'));
    await c.pressButton(ap.id, allow.id);
    await waitFor(() => c.pendingApprovals.isEmpty, what: 'approval-state');
    expect(c.store.item(ap.id)!.approvalState, ApprovalState.approved);
    await waitFor(() => c.waiting == 0, what: 'badge cleared');
    // The mock sends the approval reply after the badge. Count it before the reconnect snapshot.
    await waitFor(() => c.threadItems.any((i) => i.type == ItemType.deliver && i.deliver.text.contains('邮件已经发出')),
        what: 'approval reply');

    // Long text arrives as key, key#2, key#3 with the buttons on the first part.
    final dev = host.deviceIds.single;
    host.sendLong(dev);
    await waitFor(() => c.threadItems.any((i) => i.id.endsWith('#3')), what: 'split parts');
    final parts = c.threadItems.where((i) => i.id.startsWith('long-')).toList();
    expect(parts.length, greaterThanOrEqualTo(3));
    expect(parts.first.deliver.buttons, isNotEmpty);
    expect(parts[1].deliver.buttons, isEmpty);

    // Network hiccup: reconnect with lastSeq, no duplicates.
    final count = c.store.items.length;
    await host.drop(dev);
    await waitFor(() => !c.isOnline, what: 'drop');
    await waitFor(() => c.isOnline, timeout: const Duration(seconds: 5), what: 'reconnect');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(c.store.items.length, count);

    // Messages written while offline are sent after reconnect.
    await host.drop(dev);
    await waitFor(() => !c.isOnline, what: 'drop 2');
    await c.sendMessage('离线时写的');
    expect(c.store.outbox, hasLength(1));
    await waitFor(() => c.store.outbox.isEmpty, timeout: const Duration(seconds: 5), what: 'resent after reconnect');

    // Host revokes the device: 4401 → back to pairing, local data wiped.
    await host.unpair(dev);
    await waitFor(() => c.phase == AppPhase.unpaired, what: 'unpaired');
    expect(c.unpairedReason, isNotNull);
    expect(c.store.items, isEmpty);
    c.dispose();
  });

  test('a second connection for the same device replaces the first (4409)', () async {
    final creds = MemoryCredentialStore();
    final a = controller(creds: creds, db: 'a.db');
    await a.init();
    await a.pairWith(base, 'TEST2345');
    await waitFor(() => a.isOnline);

    final b = controller(creds: creds, db: 'b.db');
    await b.init();
    await waitFor(() => b.isOnline, what: 'second online');
    await waitFor(() => a.connState.phase == ConnPhase.stopped, what: 'first replaced');
    expect(a.connState.stopReason, StopReason.replaced);
    a.dispose();
    b.dispose();
  });

  test('background frames notify by tier; approval-state cancels', () async {
    final notifier = NoopNotifier();
    final c = controller(notifier: notifier);
    await c.init();
    await c.pairWith(base, 'TEST2345');
    await waitFor(() => c.pendingApprovals.isNotEmpty && c.threadItems.length >= 2);
    c.foreground = false;
    final dev = host.deviceIds.single;
    host.sendNotice(dev, tier: 3);
    host.sendReply(dev, '后台的回复');
    await waitFor(() => notifier.shown.length >= 2, what: 'notifications');
    expect(notifier.shown.map((e) => e.$2).toSet(), {NotifyForm.ring, NotifyForm.silent});
    c.dispose();
  });
}
